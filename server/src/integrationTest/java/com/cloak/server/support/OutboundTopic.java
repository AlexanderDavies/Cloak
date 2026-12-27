package com.cloak.server.support;

import static org.awaitility.Awaitility.await;

import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.atomic.AtomicReference;
import org.apache.kafka.clients.consumer.ConsumerConfig;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.apache.kafka.clients.consumer.KafkaConsumer;
import org.apache.kafka.common.serialization.ByteArrayDeserializer;
import org.apache.kafka.common.serialization.StringDeserializer;

/** Reads {@code cloak.messages.outbound} as raw bytes, straight off the broker. */
public final class OutboundTopic {

  /** Longer than another context's publisher can hold a row: a failed delivery, or its lease. */
  private static final Duration PATIENCE = Duration.ofSeconds(100);

  private OutboundTopic() {}

  /** The record that names {@code messageId}, among those of every other test. */
  public static ConsumerRecord<String, byte[]> awaitRecord(String messageId) {
    var props =
        Map.<String, Object>of(
            ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG,
            IntegrationTestBase.kafkaBootstrapServers(),
            ConsumerConfig.GROUP_ID_CONFIG,
            "outbound-topic-" + UUID.randomUUID(),
            ConsumerConfig.AUTO_OFFSET_RESET_CONFIG,
            "earliest");
    var found = new AtomicReference<ConsumerRecord<String, byte[]>>();
    try (var consumer =
        new KafkaConsumer<>(props, new StringDeserializer(), new ByteArrayDeserializer())) {
      consumer.subscribe(List.of("cloak.messages.outbound"));
      await()
          .atMost(PATIENCE)
          .until(
              () -> {
                for (var each : consumer.poll(Duration.ofMillis(500))) {
                  // Avro writes a string as its UTF-8 bytes.
                  if (new String(each.value(), StandardCharsets.ISO_8859_1).contains(messageId)) {
                    found.compareAndSet(null, each);
                  }
                }
                return found.get() != null;
              });
    }
    return found.get();
  }
}
