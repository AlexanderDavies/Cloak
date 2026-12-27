package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageOutboxPort.OutboxEntry;
import com.cloak.server.port.output.message.MessagePublisherPort;
import com.cloak.server.support.IntegrationTestBase;
import java.time.Duration;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.kafka.autoconfigure.KafkaConnectionDetails;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;
import org.springframework.kafka.KafkaException;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.context.TestPropertySource;

/**
 * The server starts while Kafka is unreachable. Until a send has once learned the cluster id, each
 * asks the admin client for it first, which the producer's {@code max.block.ms} does not bound.
 * Together they must leave room for the delivery timeout (30 s) in the outbox publisher's lease (60
 * s) and stop timeout (45 s). The poll is an hour away, so that this context's producer takes no
 * other test's outbox rows.
 */
@DirtiesContext
@TestPropertySource(
    properties = {
      "spring.kafka.producer.bootstrap-servers=" + KafkaDownStartupIntegrationTest.NOBODY,
      "cloak.outbox.poll-delay=1h"
    })
class KafkaDownStartupIntegrationTest extends IntegrationTestBase {

  /** Port 1 refuses every connection. */
  static final String NOBODY = "localhost:1";

  private static final Logger log = LoggerFactory.getLogger(KafkaDownStartupIntegrationTest.class);

  @Autowired MessagePublisherPort publisher;

  /** For the admin and consumer clients; a bean, as the base class's properties win over ours. */
  @TestConfiguration
  static class UnreachableKafka {
    @Bean
    @Primary
    KafkaConnectionDetails unreachable() {
      return () -> List.of(NOBODY);
    }
  }

  @Test
  void sends_giveUpWithinTheBudget() {
    for (int attempt = 1; attempt <= 2; attempt++) {
      var entry = new OutboxEntry(1, new MessageId(UUID.randomUUID().toString()), "bob", 1, null);
      long start = System.nanoTime();

      assertThatThrownBy(() -> publisher.publish(entry)).isInstanceOf(KafkaException.class);

      Duration blocked = Duration.ofNanos(System.nanoTime() - start);
      log.info("Send {} blocked for {} ms", attempt, blocked.toMillis());
      assertThat(blocked).isLessThan(Duration.ofSeconds(15));
    }
  }
}
