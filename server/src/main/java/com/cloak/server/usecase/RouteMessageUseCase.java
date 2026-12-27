package com.cloak.server.usecase;

import com.cloak.server.domain.message.Ciphertext;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.device.RecipientKeyLockPort;
import com.cloak.server.port.output.message.MessageOutboxPort;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import com.cloak.server.port.output.message.SaveOutcome;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.observation.annotation.Observed;
import java.util.Arrays;
import java.util.Optional;
import java.util.UUID;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Component;
import org.springframework.transaction.support.TransactionTemplate;

/**
 * Stores a routed message together with an outbox row that has it published after the commit (§5.2
 * persist-then-publish), unless it was encrypted for a key the recipient has since replaced. A
 * repeat of a stored message is accepted and not published again.
 */
@Component
public class RouteMessageUseCase {

  /** libsignal {@code SignalMessage} — a normal message in an established session. */
  private static final int TYPE_SIGNAL_MESSAGE = 2;

  /** libsignal {@code PreKeySignalMessage} — the first message in a new session. */
  private static final int TYPE_PREKEY_SIGNAL_MESSAGE = 3;

  /** Longest recipient {@code sub} (slice3-message-envelope 1.1); the column has the same bound. */
  private static final int MAX_SUB_LENGTH = 255;

  /** A libsignal public identity key: a type byte and 32 bytes of Curve25519. */
  private static final int IDENTITY_KEY_LENGTH = 33;

  private static final Logger log = LoggerFactory.getLogger(RouteMessageUseCase.class);

  private final MessageRepositoryPort repository;
  private final MessageOutboxPort outbox;
  private final RecipientKeyLockPort recipientKeys;
  private final TransactionTemplate tx;
  // Business-event counters (§10.4). They carry no sub, key or ciphertext: counts only.
  private final Counter routed;
  private final Counter refused;

  /**
   * Creates the use case.
   *
   * @param repository persistence port (stores ciphertext byte-for-byte)
   * @param outbox messages to publish onto the delivery backbone
   * @param recipientKeys locks and returns the recipient's current identity key
   * @param tx transaction template wrapping the key check, the persist step and the outbox row
   * @param registry meter registry for the routed and refused counters
   */
  public RouteMessageUseCase(
      MessageRepositoryPort repository,
      MessageOutboxPort outbox,
      RecipientKeyLockPort recipientKeys,
      TransactionTemplate tx,
      MeterRegistry registry) {
    this.repository = repository;
    this.outbox = outbox;
    this.recipientKeys = recipientKeys;
    this.tx = tx;
    this.routed =
        Counter.builder("cloak.messages.routed")
            .description("Count of messages persisted for delivery.")
            .register(registry);
    this.refused =
        Counter.builder("cloak.messages.refused")
            .description("Count of messages refused because the recipient's keys had changed.")
            .register(registry);
  }

  /**
   * Persists the message and its outbox row in a transaction, then tells the sender. Publishing
   * happens on another thread, so the answer never waits for Kafka. A message naming an identity
   * key other than the recipient's current one is neither stored nor published. A repeat of a
   * stored message is answered as accepted, and neither published nor counted.
   *
   * @param cmd the routing command (sender already resolved from the authenticated principal)
   * @param receipt told the outcome exactly once; not at all if the frame is invalid, the message
   *     id is not a UUID, or checking or storing fails, in which case the exception propagates
   * @throws InvalidFrameException if {@code cmd.conversationId()} does not match {@link
   *     ConversationId#canonical(String, String)} for the sender/recipient pair, or if {@code
   *     cmd.messageType()} is not a supported libsignal type, or if {@code cmd.recipientSub()} is
   *     longer than 255 characters, or if {@code cmd.recipientIdentityKey()} is present and not 33
   *     bytes — the frame is rejected before persistence or publication; also if the message id
   *     belongs to another message, which is left unchanged
   */
  @Observed(name = "cloak.message.route") // emits a use-case latency timer + a span (§10.4)
  public void route(RouteMessageCommand cmd, RouteReceipt receipt) {
    // Checked first: a Keycloak sub is a 36-character UUID, and the column refuses longer ones, so
    // an over-long recipient is a bad frame to drop, not a database error that closes the session.
    // Counted in code points, as the column's char_length is.
    String recipient = cmd.recipientSub();
    if (recipient == null || recipient.codePointCount(0, recipient.length()) > MAX_SUB_LENGTH) {
      throw new InvalidFrameException("recipient sub is missing or longer than 255 characters");
    }
    String expectedConversationId = ConversationId.canonical(cmd.senderSub(), cmd.recipientSub());
    if (!expectedConversationId.equals(cmd.conversationId())) {
      throw new InvalidFrameException("conversationId does not match sender/recipient");
    }
    // Only 2 and 3 exist (slice3-message-envelope.md). Rejecting here keeps the SMALLINT column's
    // narrowing cast provably lossless and stops a value the recipient's closed enum cannot decode
    // — one such row fails the decode of the whole backlog page, wedging that device's sync.
    if (cmd.messageType() != TYPE_SIGNAL_MESSAGE
        && cmd.messageType() != TYPE_PREKEY_SIGNAL_MESSAGE) {
      throw new InvalidFrameException("messageType is not a supported libsignal message type");
    }
    byte[] namedKey = cmd.recipientIdentityKey();
    if (namedKey != null && namedKey.length != IDENTITY_KEY_LENGTH) {
      throw new InvalidFrameException("recipient identity key is not 33 bytes");
    }
    var message =
        Message.create(
            new MessageId(cmd.messageId()),
            cmd.senderSub(),
            cmd.recipientSub(),
            cmd.conversationId(),
            cmd.senderDeviceId(),
            cmd.recipientDeviceId(),
            cmd.messageType(),
            new Ciphertext(cmd.ciphertext()),
            namedKey);
    requireUuid(message.id());
    Optional<SaveOutcome> saved = storeUnlessKeyReplaced(message);
    if (saved.isEmpty()) {
      refused.increment();
      // The id only, a checked UUID by now: never a sub or a key.
      log.info("Refused message {}: recipient keys changed", message.id().value());
      send(receipt, message.id(), RouteOutcome.RECIPIENT_KEYS_CHANGED);
      return;
    }
    if (saved.get() == SaveOutcome.ID_TAKEN) {
      throw new InvalidFrameException("messageId belongs to another message");
    }
    send(receipt, message.id(), RouteOutcome.ACCEPTED); // stored: true whatever Kafka then does
    if (saved.get() == SaveOutcome.STORED) {
      routed.increment();
    }
  }

  /**
   * A bad id fails here whatever the recipient's keys are: a refusal would skip the save that
   * parses it, and answer a frame that must close the connection instead. The exception that closes
   * it is logged, so it neither quotes the id, which the client chose, nor carries a cause that
   * does.
   */
  private static void requireUuid(MessageId id) {
    try {
      UUID.fromString(id.value());
    } catch (IllegalArgumentException e) {
      throw new IllegalArgumentException("messageId is not a UUID");
    }
  }

  /**
   * The check and the insert share a transaction, so a registration cannot slip between them. Empty
   * when the message names a replaced key and so was not saved.
   */
  private Optional<SaveOutcome> storeUnlessKeyReplaced(Message message) {
    return tx.execute(
        status -> namesCurrentKey(message) ? Optional.of(store(message)) : Optional.empty());
  }

  private SaveOutcome store(Message message) {
    SaveOutcome outcome = repository.save(message);
    if (outcome == SaveOutcome.STORED) {
      outbox.add(message.id());
    }
    return outcome;
  }

  private boolean namesCurrentKey(Message message) {
    byte[] named = message.recipientIdentityKey();
    return named == null
        || recipientKeys
            .lockIdentityKey(message.recipientSub(), message.recipientDeviceId())
            .filter(current -> Arrays.equals(current, named))
            .isPresent();
  }

  private void send(RouteReceipt receipt, MessageId id, RouteOutcome outcome) {
    try {
      receipt.send(outcome);
    } catch (RuntimeException e) {
      // The exception's class only: a send failure's message can name the session or its user.
      log.warn("Receipt not sent for {} ({}): {}", id.value(), outcome, e.getClass().getName());
    }
  }
}
