package com.cloak.server.support;

import static org.awaitility.Awaitility.await;

import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.UUID;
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
    return readUntil(messageId).getLast();
  }

  /**
   * How often {@code messageId} was published before {@code laterId}, a message to the same
   * recipient: their records share a partition, so what came before has been read by then.
   */
  public static long timesPublishedBefore(String laterId, String messageId) {
    return readUntil(laterId).stream().filter(each -> names(each, messageId)).count();
  }

  /** Every record read up to the first that names {@code messageId}, which is the last. */
  private static List<ConsumerRecord<String, byte[]>> readUntil(String messageId) {
    var props =
        Map.<String, Object>of(
            ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG,
            IntegrationTestBase.kafkaBootstrapServers(),
            ConsumerConfig.GROUP_ID_CONFIG,
            "outbound-topic-" + UUID.randomUUID(),
            ConsumerConfig.AUTO_OFFSET_RESET_CONFIG,
            "earliest");
    var read = new ArrayList<ConsumerRecord<String, byte[]>>();
    try (var consumer =
        new KafkaConsumer<>(props, new StringDeserializer(), new ByteArrayDeserializer())) {
      consumer.subscribe(List.of("cloak.messages.outbound"));
      await()
          .atMost(PATIENCE)
          .until(
              () -> {
                for (var each : consumer.poll(Duration.ofMillis(500))) {
                  read.add(each);
                  if (names(each, messageId)) {
                    return true;
                  }
                }
                return false;
              });
    }
    return read;
  }

  /** Avro writes a string as its UTF-8 bytes. */
  private static boolean names(ConsumerRecord<String, byte[]> each, String messageId) {
    return new String(each.value(), StandardCharsets.ISO_8859_1).contains(messageId);
  }
}
