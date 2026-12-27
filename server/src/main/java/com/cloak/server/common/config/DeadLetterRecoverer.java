package com.cloak.server.common.config;

import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import java.nio.charset.StandardCharsets;
import org.apache.kafka.clients.consumer.Consumer;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.TopicPartition;
import org.apache.kafka.common.header.Headers;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.kafka.listener.DeadLetterPublishingRecoverer;
import org.springframework.kafka.support.KafkaUtils;

/**
 * Sets a record aside on {@code cloak.messages.dlq}: its original key and value bytes, where it
 * came from, and the class of what went wrong. Never an exception's message or stack trace, which
 * can name people. Waits for Kafka to confirm, and throws if it does not, so the record is tried
 * again.
 */
final class DeadLetterRecoverer extends DeadLetterPublishingRecoverer {

  private static final Logger log = LoggerFactory.getLogger(DeadLetterRecoverer.class);

  private final Counter deadLettered;

  DeadLetterRecoverer(KafkaTemplate<byte[], byte[]> template, MeterRegistry registry) {
    super(template, (record, failure) -> new TopicPartition(KafkaTopicsConfig.DEAD_LETTERS, 0));
    this.deadLettered =
        Counter.builder("cloak.messages.dead_lettered")
            .description(
                "Count of published records set aside because they could not be delivered.")
            .register(registry);
    setExceptionHeadersCreator(
        (headers, failure, isKey, names) -> {
          String name = names.getExceptionInfo().getExceptionFqcn();
          headers.remove(name); // of an earlier time, if the record was replayed
          headers.add(name, DeliveryFailure.classOf(failure).getBytes(StandardCharsets.UTF_8));
        });
  }

  @Override
  public void accept(ConsumerRecord<?, ?> record, Consumer<?, ?> consumer, Exception failure) {
    super.accept(record, consumer, failure);
    deadLettered.increment();
    log.error("Set aside {}: {}", KafkaUtils.format(record), DeliveryFailure.classOf(failure));
  }

  @Override
  protected ProducerRecord<Object, Object> createProducerRecord(
      ConsumerRecord<?, ?> record,
      TopicPartition topicPartition,
      Headers headers,
      byte[] key,
      byte[] value) {
    byte[] original = OriginalBytesAvroDeserializer.takeFrom(headers);
    return new ProducerRecord<>(
        topicPartition.topic(), topicPartition.partition(), record.key(), original, headers);
  }
}
