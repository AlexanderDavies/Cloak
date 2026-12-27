package com.cloak.server.common.config;

import io.micrometer.core.instrument.MeterRegistry;
import java.time.Duration;
import java.util.Map;
import org.apache.kafka.common.serialization.ByteArraySerializer;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.kafka.autoconfigure.KafkaProperties;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.kafka.core.DefaultKafkaProducerFactory;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.kafka.core.ProducerFactory;
import org.springframework.kafka.listener.DefaultErrorHandler;
import org.springframework.kafka.support.LoggingProducerListener;

/**
 * What the consumer does with a record it cannot deliver: {@link DeliveryRetries} says when it is
 * tried again, {@link DeadLetterRecoverer} sets it aside. Boot gives the {@link
 * DefaultErrorHandler} to every listener container.
 */
@Configuration
public class KafkaConsumerConfig {

  /**
   * Keeps Spring's default of seeking back after a failure. A wait is then at most one delay long
   * and followed by a poll, which keeps the consumer in its group, and the record is read and
   * decoded anew each time: a registry outage would otherwise stay with it for ever. The wait ends
   * at once when the container stops.
   */
  @Bean
  DefaultErrorHandler deliveryErrorHandler(
      KafkaTemplate<byte[], byte[]> deadLetterTemplate,
      MeterRegistry registry,
      @Value("${cloak.delivery.outage-retry-delay:5s}") Duration outageRetryDelay) {
    var retries = new DeliveryRetries(outageRetryDelay);
    var handler =
        new DefaultErrorHandler(new DeadLetterRecoverer(deadLetterTemplate, registry), retries);
    handler.setRetryListeners(retries);
    // Every failure of a record goes to the same DeliveryRetries, whatever its class, and also
    // after the record could not be set aside.
    handler.setResetStateOnExceptionChange(false);
    handler.setResetStateOnRecoveryFailure(false);
    // Spring would never try a DeserializationException again, and it can be a registry outage.
    handler.setClassifications(Map.of(), true);
    return handler;
  }

  @Bean
  ProducerFactory<byte[], byte[]> deadLetterProducerFactory(KafkaProperties properties) {
    return new DefaultKafkaProducerFactory<>(
        properties.buildProducerProperties(), new ByteArraySerializer(), new ByteArraySerializer());
  }

  /** Not observed: the record keeps the trace context it came with. */
  @Bean
  KafkaTemplate<byte[], byte[]> deadLetterTemplate(
      ProducerFactory<byte[], byte[]> deadLetterProducerFactory) {
    var template = new KafkaTemplate<>(deadLetterProducerFactory);
    // As in KafkaProducerConfig: the default listener logs the key, which is the recipient.
    var failures = new LoggingProducerListener<byte[], byte[]>();
    failures.setIncludeContents(false);
    template.setProducerListener(failures);
    return template;
  }
}
