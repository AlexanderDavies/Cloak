package com.cloak.server.usecase;

import com.cloak.server.domain.message.Ciphertext;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.device.RecipientKeyLockPort;
import com.cloak.server.port.output.message.MessagePublisherPort;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.observation.annotation.Observed;
import java.util.Arrays;
import java.util.UUID;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.stereotype.Component;
import org.springframework.transaction.support.TransactionTemplate;

/**
 * Persists then publishes a routed message (§5.2 persist-then-publish), unless it was encrypted for
 * a key the recipient has since replaced.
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
  private final MessagePublisherPort publisher;
  private final RecipientKeyLockPort recipientKeys;
  private final TransactionTemplate tx;
  // Business-event counters (§10.4). They carry no sub, key or ciphertext: counts only.
  private final Counter routed;
  private final Counter refused;

  /**
   * Creates the use case.
   *
   * @param repository persistence port (stores ciphertext byte-for-byte)
   * @param publisher delivery-backbone port (Kafka)
   * @param recipientKeys locks and returns the recipient's current identity key
   * @param tx transaction template wrapping the key check and the persist step
   * @param registry meter registry for the routed and refused counters
   */
  public RouteMessageUseCase(
      MessageRepositoryPort repository,
      MessagePublisherPort publisher,
      RecipientKeyLockPort recipientKeys,
      TransactionTemplate tx,
      MeterRegistry registry) {
    this.repository = repository;
    this.publisher = publisher;
    this.recipientKeys = recipientKeys;
    this.tx = tx;
    this.routed =
        Counter.builder("cloak.messages.routed")
            .description("Count of messages persisted and published for delivery.")
            .register(registry);
    this.refused =
        Counter.builder("cloak.messages.refused")
            .description("Count of messages refused because the recipient's keys had changed.")
            .register(registry);
  }

  /**
   * Persists the message in a transaction, then tells the sender and publishes it for delivery
   * after commit. A message naming an identity key other than the recipient's current one is
   * neither stored nor published.
   *
   * @param cmd the routing command (sender already resolved from the authenticated principal)
   * @param receipt told the outcome exactly once; not at all if the frame is invalid, the message
   *     id is not a UUID, or checking or storing fails, in which case the exception propagates
   * @throws InvalidFrameException if {@code cmd.conversationId()} does not match {@link
   *     ConversationId#canonical(String, String)} for the sender/recipient pair, or if {@code
   *     cmd.messageType()} is not a supported libsignal type, or if {@code cmd.recipientSub()} is
   *     longer than 255 characters, or if {@code cmd.recipientIdentityKey()} is present and not 33
   *     bytes — the frame is rejected before persistence or publication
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
    if (!storeUnlessKeyReplaced(message)) {
      refused.increment();
      // The id only, a checked UUID by now: never a sub or a key.
      log.info("Refused message {}: recipient keys changed", message.id().value());
      send(receipt, message.id(), RouteOutcome.RECIPIENT_KEYS_CHANGED);
      return;
    }
    send(receipt, message.id(), RouteOutcome.ACCEPTED); // stored: true whatever Kafka then does
    publisher.publish(message); // publish after commit (§5.2 persist-then-publish)
    routed.increment();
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

  /** The check and the insert share a transaction, so a registration cannot slip between them. */
  private boolean storeUnlessKeyReplaced(Message message) {
    return Boolean.TRUE.equals(
        tx.execute(
            status -> {
              if (!namesCurrentKey(message)) {
                return false;
              }
              repository.save(message);
              return true;
            }));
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
