package com.cloak.server.support;

import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.List;
import java.util.Map;
import org.apache.kafka.clients.consumer.ConsumerConfig;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.apache.kafka.clients.consumer.KafkaConsumer;
import org.apache.kafka.common.TopicPartition;
import org.apache.kafka.common.serialization.ByteArrayDeserializer;
import org.springframework.kafka.support.KafkaHeaders;

/** Reads {@code cloak.messages.dlq} as raw bytes, straight off the broker. */
public final class DeadLetterTopic {

  private static final TopicPartition PARTITION = new TopicPartition("cloak.messages.dlq", 0);

  private DeadLetterTopic() {}

  /**
   * The records set aside so far by one consumer group whose key is {@code recipient}. Every
   * context's consumer sets aside what it cannot decode, so the group tells them apart.
   */
  public static List<ConsumerRecord<byte[], byte[]>> records(String group, String recipient) {
    var props =
        Map.<String, Object>of(
            ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG, IntegrationTestBase.kafkaBootstrapServers());
    var found = new ArrayList<ConsumerRecord<byte[], byte[]>>();
    try (var consumer =
        new KafkaConsumer<>(props, new ByteArrayDeserializer(), new ByteArrayDeserializer())) {
      consumer.assign(List.of(PARTITION));
      consumer.seekToBeginning(List.of(PARTITION));
      long end = consumer.endOffsets(List.of(PARTITION)).get(PARTITION);
      while (consumer.position(PARTITION) < end) {
        for (var each : consumer.poll(Duration.ofMillis(500))) {
          if (Arrays.equals(each.key(), recipient.getBytes(StandardCharsets.UTF_8))
              && group.equals(header(each, KafkaHeaders.DLT_ORIGINAL_CONSUMER_GROUP))) {
            found.add(each);
          }
        }
      }
    }
    return found;
  }

  /** The last value of a header as text, or null. */
  public static String header(ConsumerRecord<?, ?> letter, String name) {
    var header = letter.headers().lastHeader(name);
    return header == null ? null : new String(header.value(), StandardCharsets.UTF_8);
  }
}
