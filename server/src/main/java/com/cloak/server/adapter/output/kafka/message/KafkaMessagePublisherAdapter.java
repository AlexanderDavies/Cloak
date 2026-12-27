package com.cloak.server.adapter.output.kafka.message;

import com.cloak.server.port.output.message.MessageOutboxPort.OutboxEntry;
import com.cloak.server.port.output.message.MessagePublisherPort;
import io.micrometer.tracing.Span;
import io.micrometer.tracing.Tracer;
import io.micrometer.tracing.propagation.Propagator;
import java.util.Map;
import java.util.concurrent.CompletableFuture;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.stereotype.Component;

/**
 * Publishes an {@link OutboxEntry} as an Avro {@link OutboundEnvelope} on {@code
 * cloak.messages.outbound}, keyed by the recipient {@code sub} (fan-out / per-recipient ordering,
 * {@code queue/CLAUDE.md}, Project notes). The record names the message and never carries its
 * ciphertext.
 */
@Component
class KafkaMessagePublisherAdapter implements MessagePublisherPort {

  static final String TOPIC = "cloak.messages.outbound";

  private final KafkaTemplate<String, OutboundEnvelope> kafka;
  private final Tracer tracer;
  private final Propagator propagator;

  KafkaMessagePublisherAdapter(
      KafkaTemplate<String, OutboundEnvelope> kafka, Tracer tracer, Propagator propagator) {
    this.kafka = kafka;
    this.tracer = tracer;
    this.propagator = propagator;
  }

  @Override
  public CompletableFuture<Void> publish(OutboxEntry entry) {
    var envelope =
        OutboundEnvelope.newBuilder()
            .setMessageId(entry.messageId().value())
            .setToSub(entry.recipientSub())
            .setToDeviceId(entry.recipientDeviceId())
            .build();
    // Continues the trace the message was stored under: the template's own span, and so the
    // consumer's, become its children.
    Span span = spanUnder(entry.traceparent());
    try (var scope = tracer.withSpan(span)) {
      return kafka.send(TOPIC, entry.recipientSub(), envelope).thenAccept(sent -> {});
    } finally {
      span.end();
    }
  }

  private Span spanUnder(String traceparent) {
    Map<String, String> headers =
        traceparent == null ? Map.of() : Map.of("traceparent", traceparent);
    return propagator.extract(headers, Map::get).name("cloak.outbox.publish").start();
  }
}
