package com.cloak.server.adapter.input.kafka;

import com.cloak.server.adapter.input.websocket.SessionFrameSender;
import com.cloak.server.adapter.input.websocket.WebSocketSessionRegistry;
import com.cloak.server.adapter.output.kafka.message.OutboundEnvelope;
import com.cloak.server.common.config.DeliveryFailure;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import java.util.Base64;
import java.util.LinkedHashMap;
import java.util.Map;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.kafka.annotation.KafkaListener;
import org.springframework.stereotype.Component;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;
import tools.jackson.databind.json.JsonMapper;

/**
 * Outbound delivery adapter. Each record on {@code cloak.messages.outbound} names a stored message;
 * this reads it, builds the cleartext delivery envelope JSON of {@code
 * docs/contracts/slice3-message-envelope.md} from the stored copy, and fans it out to every open
 * WebSocket session the recipient currently holds. A message that has since been deleted, or that
 * nobody can open any more, is not delivered.
 *
 * <p>The {@code ciphertext} is opaque: it is only encoded as base64 and forwarded. It is never
 * decoded for inspection, never logged, never decrypted (§0.6 privacy).
 */
@Component
public class OutboundMessageConsumer {

  private static final Logger log = LoggerFactory.getLogger(OutboundMessageConsumer.class);

  private final MessageRepositoryPort messages;
  private final WebSocketSessionRegistry registry;
  private final SessionFrameSender sender;
  private final JsonMapper jsonMapper;

  /**
   * Creates the consumer.
   *
   * @param messages the stored messages
   * @param registry the live WebSocket session registry used to address connected recipients
   * @param sender sends the delivery frames
   * @param jsonMapper the shared Jackson 3 mapper for building the delivery frame
   */
  public OutboundMessageConsumer(
      MessageRepositoryPort messages,
      WebSocketSessionRegistry registry,
      SessionFrameSender sender,
      JsonMapper jsonMapper) {
    this.messages = messages;
    this.registry = registry;
    this.sender = sender;
    this.jsonMapper = jsonMapper;
  }

  /**
   * Delivers what a record names. A failure goes to the container's error handler ({@code
   * KafkaConsumerConfig}), which tries again or sets the record aside.
   *
   * @param record keyed by recipient {@code sub}. Taken as it is: Spring's own conversion fails
   *     with exceptions that quote the key.
   */
  // One thread is enough for now: a record costs one read by primary key and a few socket writes,
  // and there is one server. If its lag grows, raise this, up to the topic's 12 partitions: each
  // recipient's records share a partition, so they stay in order.
  @KafkaListener(topics = "cloak.messages.outbound", concurrency = "1")
  public void onRecord(ConsumerRecord<?, OutboundEnvelope> record) {
    try {
      onOutbound(record.value());
    } catch (RuntimeException e) {
      throw new DeliveryFailure(e);
    }
  }

  /**
   * Delivers the stored copy of the message a record names. Delivery is best-effort per session: a
   * failing send is logged and its session closed (see {@link SessionFrameSender}) so it neither
   * aborts delivery to the recipient's other sessions nor fails the Kafka record (which would
   * redeliver duplicates to sessions already served).
   *
   * @param env the Avro envelope published from the outbox
   */
  void onOutbound(OutboundEnvelope env) {
    var id = new MessageId(env.getMessageId().toString());
    messages
        .findDeliverable(id)
        .ifPresentOrElse(
            this::deliver, () -> log.debug("Message {} is no longer deliverable", id.value()));
  }

  private void deliver(Message message) {
    String messageId = message.id().value();
    Map<String, Object> payload = new LinkedHashMap<>();
    payload.put("messageId", messageId);
    payload.put("toSub", message.recipientSub());
    payload.put("fromSub", message.senderSub());
    payload.put("toDeviceId", message.recipientDeviceId());
    payload.put("fromDeviceId", message.senderDeviceId());
    payload.put("messageType", message.messageType());
    payload.put("conversationId", message.conversationId());
    // Opaque ciphertext encoded as base64 and forwarded unchanged — never decrypted/inspected.
    payload.put("ciphertext", Base64.getEncoder().encodeToString(message.ciphertext().value()));
    TextMessage frame = new TextMessage(jsonMapper.writeValueAsString(payload));

    for (WebSocketSession session : registry.sessionsFor(message.recipientSub())) {
      if (!session.isOpen()) {
        continue;
      }
      sender.send(session, frame, "Delivery", messageId);
    }
  }
}
