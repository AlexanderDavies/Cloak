package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.adapter.output.kafka.message.OutboundEnvelope;
import com.cloak.server.support.IntegrationTestBase;
import java.util.Map;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.kafka.core.KafkaTemplate;

/**
 * The message producer's delivery settings (keel-kafka:producers-and-consumers §1): every record is
 * acknowledged by all in-sync replicas, sent idempotently, and neither {@code send()} nor delivery
 * waits longer than a bounded time (Kafka's defaults: 60 s and 2 minutes) (Kafka itself refuses a
 * delivery timeout below linger plus request timeout). Read from the template the publisher
 * actually uses.
 */
class KafkaProducerSettingsIntegrationTest extends IntegrationTestBase {

  @Autowired KafkaTemplate<String, OutboundEnvelope> template;

  @Test
  void messageProducer_isDurableAndBounded() {
    Map<String, Object> config = template.getProducerFactory().getConfigurationProperties();

    assertThat(setting(config, ProducerConfig.ACKS_CONFIG)).isEqualTo("all");
    assertThat(setting(config, ProducerConfig.ENABLE_IDEMPOTENCE_CONFIG)).isEqualTo("true");
    assertThat(setting(config, ProducerConfig.MAX_BLOCK_MS_CONFIG)).isEqualTo("10000");
    assertThat(setting(config, ProducerConfig.DELIVERY_TIMEOUT_MS_CONFIG)).isEqualTo("30000");
    assertThat(setting(config, ProducerConfig.REQUEST_TIMEOUT_MS_CONFIG)).isEqualTo("10000");
  }

  // Values arrive as strings or numbers depending on where they were bound.
  private static String setting(Map<String, Object> config, String key) {
    Object value = config.get(key);
    return value == null ? null : String.valueOf(value);
  }
}
