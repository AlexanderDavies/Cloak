package com.cloak.server.adapter.input.websocket;

import com.cloak.server.common.config.DeliveryOutages;
import com.cloak.server.common.config.LoggableFailure;
import com.cloak.server.usecase.InvalidFrameException;
import com.cloak.server.usecase.RouteMessageCommand;
import com.cloak.server.usecase.RouteMessageUseCase;
import io.micrometer.observation.Observation;
import io.micrometer.observation.ObservationRegistry;
import java.util.Base64;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.security.oauth2.server.resource.authentication.JwtAuthenticationToken;
import org.springframework.stereotype.Component;
import org.springframework.web.socket.CloseStatus;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.handler.TextWebSocketHandler;
import tools.jackson.databind.json.JsonMapper;

/**
 * Authenticated inbound WebSocket adapter. The {@code /ws} HTTP upgrade is authenticated by the
 * resource-server filter chain, so {@link WebSocketSession#getPrincipal()} carries the {@link
 * JwtAuthenticationToken}. The sender is always derived from that validated token's {@code sub} —
 * never from the client frame (sender-spoofing trust rule; see slice2-message-envelope.md).
 *
 * <p>Each frame that parses and names a message is answered with a {@link ReceiptFrame}.
 *
 * <p>The {@code ciphertext} is opaque base64; it is decoded only to pass the raw bytes to the use
 * case and is never logged or inspected (§0.6.4 privacy).
 */
@Component
public class MessageWebSocketHandler extends TextWebSocketHandler {

  private static final Logger log = LoggerFactory.getLogger(MessageWebSocketHandler.class);

  /**
   * The message may be stored later (slice3-message-envelope 1.7). A code of our own, as the
   * registered one for this, 1013, reaches an app that uses Apple's URLSession as 1005, "no code".
   */
  private static final CloseStatus CANNOT_STORE_NOW =
      new CloseStatus(4503, "cannot store messages for now");

  private final RouteMessageUseCase useCase;
  private final WebSocketSessionRegistry registry;
  private final SessionFrameSender sender;
  private final JsonMapper jsonMapper;
  private final ObservationRegistry observationRegistry;

  /**
   * Creates the handler.
   *
   * @param useCase the routing use case (persist-then-publish)
   * @param registry the session registry, populated on connect for outbound delivery
   * @param sender sends the receipts
   * @param jsonMapper the shared Jackson 3 mapper for parsing inbound frames
   * @param observationRegistry registry for the WS-ingest span (start of the message trace)
   */
  public MessageWebSocketHandler(
      RouteMessageUseCase useCase,
      WebSocketSessionRegistry registry,
      SessionFrameSender sender,
      JsonMapper jsonMapper,
      ObservationRegistry observationRegistry) {
    this.useCase = useCase;
    this.registry = registry;
    this.sender = sender;
    this.jsonMapper = jsonMapper;
    this.observationRegistry = observationRegistry;
  }

  /** Extracts the authenticated Keycloak {@code sub} from the session's validated JWT principal. */
  private String sub(WebSocketSession session) {
    // The /ws handshake is authenticated() by the resource-server chain, so the principal is always
    // a JwtAuthenticationToken — guard defensively so a future config change fails clearly here
    // rather than as an opaque ClassCastException.
    if (session.getPrincipal() instanceof JwtAuthenticationToken auth) {
      return auth.getToken().getSubject();
    }
    throw new IllegalStateException("WebSocket session has no authenticated JWT principal");
  }

  @Override
  public void afterConnectionEstablished(WebSocketSession session) {
    registry.add(sub(session), session);
  }

  @Override
  public void afterConnectionClosed(WebSocketSession session, CloseStatus status) {
    registry.remove(sub(session), session);
  }

  /** Decodes the optional key; its length is the use case's rule. */
  private static byte[] identityKey(String base64) {
    if (base64 == null) {
      return null;
    }
    try {
      return Base64.getDecoder().decode(base64);
    } catch (IllegalArgumentException e) {
      throw new InvalidFrameException("toIdentityKey is not base64");
    }
  }

  // Both readers below drop the cause: what the handler throws is logged by Spring and recorded on
  // the observation, and these libraries' messages quote the client's text.
  private InboundEnvelope envelope(String payload) {
    InboundEnvelope env;
    try {
      env = jsonMapper.readValue(payload, InboundEnvelope.class);
    } catch (RuntimeException e) {
      env = null;
    }
    if (env == null) { // also what the JSON text "null" reads as
      throw new IllegalArgumentException("unreadable frame");
    }
    return env;
  }

  private static byte[] ciphertext(String base64) {
    if (base64 != null) {
      try {
        return Base64.getDecoder().decode(base64);
      } catch (IllegalArgumentException e) {
        // Fall through to the fixed message.
      }
    }
    throw new IllegalArgumentException("ciphertext is missing or not base64");
  }

  /** Answers on the connection the frame came from, and on no other of the sender's. */
  private void sendReceipt(WebSocketSession session, ReceiptFrame receipt) {
    registry
        .find(sub(session), session.getId())
        .ifPresentOrElse(
            registered ->
                sender.send(
                    registered,
                    new TextMessage(jsonMapper.writeValueAsString(receipt)),
                    "Receipt",
                    receipt.messageId()),
            () ->
                log.warn(
                    "Receipt not sent for {}: session gone",
                    SessionFrameSender.loggable(receipt.messageId())));
  }

  /**
   * Tells the client to keep the message and try later, and logs that here, within the trace.
   * Spring would log what is thrown outside it, with a stack trace.
   *
   * @return whether the session is closed. If not, the failure has to be thrown on: Spring then
   *     closes with 1011
   */
  private boolean closeForNow(WebSocketSession session, String messageId, RuntimeException outage) {
    log.warn(
        "Message {} cannot be stored for now: {}",
        SessionFrameSender.loggable(messageId),
        LoggableFailure.describe(outage));
    registry
        .find(sub(session), session.getId())
        .ifPresent(registered -> sender.close(registered, CANNOT_STORE_NOW, messageId));
    return !session.isOpen();
  }

  @Override
  protected void handleTextMessage(WebSocketSession session, TextMessage message) {
    // Frames read before the close still arrive. They could not be answered, each would wait for
    // the database again, and one could be stored before the message that failed.
    if (!session.isOpen()) {
      return;
    }
    // Open the message trace at the WS hop so the whole path (route → JDBC → Kafka → delivery)
    // forms one connected trace. Never attach ciphertext or message content (§0.6.4 privacy).
    var observation = Observation.createNotStarted("cloak.ws.ingest", observationRegistry);
    observation.observe(
        () -> {
          InboundEnvelope env = envelope(message.getPayload());
          // Read outside the try below, so that an unreadable frame is never mistaken for a
          // rejected one.
          byte[] ciphertext = ciphertext(env.ciphertext());
          try {
            var cmd =
                new RouteMessageCommand(
                    env.messageId(),
                    sub(session), // sender = authenticated principal, never a client field
                    env.toSub(),
                    env.conversationId(),
                    env.fromDeviceId(),
                    env.toDeviceId(),
                    env.messageType(),
                    ciphertext,
                    identityKey(env.toIdentityKey()));
            useCase.route(
                cmd, outcome -> sendReceipt(session, ReceiptFrame.of(env.messageId(), outcome)));
          } catch (InvalidFrameException e) {
            // Validation rejection only — the frame was never persisted or published, so this
            // log line is true. Anything else propagates and closes the connection. Log routing
            // context only, never the sub, ciphertext, or any message content (§0.6.4 privacy).
            log.warn(
                "Dropped inbound frame {}: {}",
                SessionFrameSender.loggable(env.messageId()),
                e.getMessage());
            if (env.messageId() != null) { // without one there is nothing to answer
              sendReceipt(session, ReceiptFrame.rejected(env.messageId()));
            }
          } catch (RuntimeException e) {
            // The message could not be checked or stored, or its id is missing or not a UUID.
            if (DeliveryOutages.isOutage(e) && closeForNow(session, env.messageId(), e)) {
              observation.error(e);
              return;
            }
            throw e; // logged by Spring and recorded on the observation
          }
        });
  }
}
