package com.cloak.server.common.config;

import java.time.Duration;
import org.apache.kafka.clients.admin.NewTopic;
import org.apache.kafka.common.config.TopicConfig;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.kafka.config.TopicBuilder;

/**
 * Declares Kafka topics so Spring's {@code KafkaAdmin} creates them idempotently on startup, and
 * alters the settings of those that exist. Keep in step with {@code queue/create-topics.sh}.
 * Records say who received a message and when, so they are kept for a short time only.
 */
@Configuration
public class KafkaTopicsConfig {

  static final String DEAD_LETTERS = "cloak.messages.dlq";

  /** Kafka deletes whole segments only, so a short retention needs short segments. */
  @Bean
  NewTopic outbound() {
    return TopicBuilder.name("cloak.messages.outbound")
        .partitions(12)
        .replicas(1)
        .config(TopicConfig.RETENTION_MS_CONFIG, millis(Duration.ofHours(1)))
        .config(TopicConfig.SEGMENT_MS_CONFIG, millis(Duration.ofMinutes(10)))
        .build();
  }

  @Bean
  NewTopic deadLetters() {
    return TopicBuilder.name(DEAD_LETTERS)
        .partitions(1)
        .replicas(1)
        .config(TopicConfig.RETENTION_MS_CONFIG, millis(Duration.ofDays(7)))
        .config(TopicConfig.SEGMENT_MS_CONFIG, millis(Duration.ofDays(1)))
        .build();
  }

  private static String millis(Duration duration) {
    return String.valueOf(duration.toMillis());
  }
}
