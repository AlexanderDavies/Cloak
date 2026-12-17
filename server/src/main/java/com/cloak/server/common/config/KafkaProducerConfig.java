package com.cloak.server.common.config;

import com.cloak.server.adapter.output.kafka.message.OutboundEnvelope;
import org.springframework.boot.kafka.autoconfigure.KafkaProperties;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.kafka.core.DefaultKafkaProducerFactory;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.kafka.core.ProducerFactory;
import org.springframework.kafka.support.KafkaUtils;
import org.springframework.kafka.support.LoggingProducerListener;

/**
 * Provides a typed {@code KafkaTemplate<String, OutboundEnvelope>} for the message publisher.
 * Spring Boot's auto-configured template is {@code KafkaTemplate<Object, Object>}, which does not
 * satisfy the adapter's generic injection point, so a dedicated factory + template are declared
 * here. Both inherit the resolved {@code spring.kafka.producer.*} properties (Avro serializers,
 * registry URL, delivery bounds). The template logs a failed send by topic and cause only, and
 * Spring Kafka's debug lines name a record by topic and partition, never its key or value: keep
 * both if this is ever simplified back to Boot's defaults.
 */
@Configuration
public class KafkaProducerConfig {

  static {
    // KafkaTemplate's DEBUG and TRACE lines ("Failed to send", "Sending", "Sent ok") print a record
    // with ProducerRecord::toString: its key (the recipient sub) and the envelope. Name only where
    // it went, so turning on DEBUG to chase a send problem logs no one (root invariant 3). The
    // producer factory's own TRACE lines ignore this formatter: never TRACE that package.
    KafkaUtils.setProducerRecordFormatter(r -> r.topic() + "-" + r.partition());
  }

  @Bean
  ProducerFactory<String, OutboundEnvelope> envelopeProducerFactory(KafkaProperties properties) {
    return new DefaultKafkaProducerFactory<>(properties.buildProducerProperties());
  }

  @Bean
  KafkaTemplate<String, OutboundEnvelope> envelopeKafkaTemplate(
      ProducerFactory<String, OutboundEnvelope> factory) {
    KafkaTemplate<String, OutboundEnvelope> template = new KafkaTemplate<>(factory);
    // This template is hand-built, so spring.kafka.template.observation-enabled (which only affects
    // Boot's auto-configured template) does not reach it. Enable it explicitly so the producer span
    // joins the message trace (§10); the ObservationRegistry is resolved from the context.
    template.setObservationEnabled(true);
    // A failed send is logged by topic and cause only. The default listener also logs the key (the
    // recipient sub) and the envelope's text, which names sender and recipient (root invariant 3).
    LoggingProducerListener<String, OutboundEnvelope> failures = new LoggingProducerListener<>();
    failures.setIncludeContents(false);
    template.setProducerListener(failures);
    return template;
  }
}
