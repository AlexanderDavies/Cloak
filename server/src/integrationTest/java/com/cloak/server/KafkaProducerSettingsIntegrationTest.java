package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.cloak.server.adapter.output.kafka.message.OutboundEnvelope;
import com.cloak.server.support.IntegrationTestBase;
import io.confluent.kafka.serializers.KafkaAvroSerializer;
import java.time.Duration;
import java.util.Map;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.common.KafkaException;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.kafka.core.KafkaTemplate;

/**
 * The message producer's delivery settings (keel-kafka:producers-and-consumers §1): every record is
 * acknowledged by all in-sync replicas, sent idempotently, and neither {@code send()} nor delivery
 * waits longer than a bounded time (Kafka's defaults: 60 s and 2 minutes). Kafka itself refuses a
 * delivery timeout below linger plus request timeout. Read from the template the publisher actually
 * uses.
 */
class KafkaProducerSettingsIntegrationTest extends IntegrationTestBase {

  @Autowired KafkaTemplate<String, OutboundEnvelope> template;

  @Test
  void messageProducer_isDurableAndBounded() {
    Map<String, Object> config = template.getProducerFactory().getConfigurationProperties();

    assertThat(setting(config, ProducerConfig.ACKS_CONFIG)).isEqualTo("all");
    assertThat(setting(config, ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG)).isEqualTo("true");
    assertThat(setting(config, ProducerConfig.MAX_BLOCK_MS_CONFIG)).isEqualTo("5000");
    assertThat(setting(config, ProducerConfig.DELIVERY_TIMEOUT_MS_CONFIG)).isEqualTo("30000");
    assertThat(setting(config, ProducerConfig.REQUEST_TIMEOUT_MS_CONFIG)).isEqualTo("10000");
  }

  /**
   * A producer's first send looks its schema up over HTTP, which none of Kafka's own timeouts
   * bounds (the client's defaults: 60 s to connect, 60 s to read). With what else a send can wait
   * for, it must fit the outbox publisher's stop timeout and lease.
   */
  @Test
  void hangingRegistry_lookupGivesUpWithinTheBudget() {
    var envelope =
        OutboundEnvelope.newBuilder().setMessageId("id").setToSub("bob").setToDeviceId(1).build();
    try (var serializer = new KafkaAvroSerializer()) {
      serializer.configure(template.getProducerFactory().getConfigurationProperties(), false);

      whileSchemaRegistryIsPaused(
          () -> {
            long start = System.nanoTime();
            assertThatThrownBy(() -> serializer.serialize("cloak.messages.outbound", envelope))
                .isInstanceOf(KafkaException.class);
            assertThat(Duration.ofNanos(System.nanoTime() - start))
                .isLessThan(Duration.ofSeconds(4));
          });
    }
  }

  // Values arrive as strings or numbers depending on where they were bound.
  private static String setting(Map<String, Object> config, String key) {
    Object value = config.get(key);
    return value == null ? null : String.valueOf(value);
  }
}
