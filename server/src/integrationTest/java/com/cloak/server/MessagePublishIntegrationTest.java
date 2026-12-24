package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.awaitility.Awaitility.await;

import com.cloak.server.adapter.output.kafka.message.OutboundEnvelope;
import com.cloak.server.domain.message.Ciphertext;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessagePublisherPort;
import com.cloak.server.support.IntegrationTestBase;
import io.confluent.kafka.serializers.KafkaAvroDeserializer;
import io.confluent.kafka.serializers.KafkaAvroDeserializerConfig;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.apache.kafka.clients.consumer.ConsumerConfig;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.apache.kafka.clients.consumer.KafkaConsumer;
import org.apache.kafka.common.serialization.StringDeserializer;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

class MessagePublishIntegrationTest extends IntegrationTestBase {

  @Autowired MessagePublisherPort publisher;

  @Test
  @Tag("spec:messaging/published-record-is-keyed-by-recipient")
  void publishedMessage_isAvroEnvelope_keyedByRecipient() {
    byte[] cipher = {1, 2, 3};
    var messageId = UUID.randomUUID().toString();
    publisher.publish(
        Message.create(
            new MessageId(messageId),
            "alice-sub",
            "bob-sub",
            ConversationId.canonical("alice-sub", "bob-sub"),
            1,
            1,
            3,
            new Ciphertext(cipher),
            null));

    var props =
        Map.<String, Object>of(
            ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG,
            kafkaBootstrapServers(),
            ConsumerConfig.GROUP_ID_CONFIG,
            "test-verify",
            ConsumerConfig.AUTO_OFFSET_RESET_CONFIG,
            "earliest",
            "schema.registry.url",
            schemaRegistryUrl(),
            KafkaAvroDeserializerConfig.SPECIFIC_AVRO_READER_CONFIG,
            true);
    var valueDeserializer = new KafkaAvroDeserializer();
    valueDeserializer.configure(props, false);
    try (var consumer =
        new KafkaConsumer<String, Object>(props, new StringDeserializer(), valueDeserializer)) {
      consumer.subscribe(List.of("cloak.messages.outbound"));
      // Other tests publish to this topic too: keep this message's record, whichever poll has it.
      var mine = new ArrayList<ConsumerRecord<String, Object>>();
      await()
          .atMost(Duration.ofSeconds(15))
          .untilAsserted(
              () -> {
                consumer
                    .poll(Duration.ofMillis(500))
                    .forEach(
                        r -> {
                          var env = (OutboundEnvelope) r.value();
                          if (messageId.equals(env.getMessageId().toString())) {
                            mine.add(r);
                          }
                        });
                assertThat(mine).isNotEmpty();
              });
      mine.forEach(
          r -> {
            assertThat(r.key()).isEqualTo("bob-sub");
            var env = (OutboundEnvelope) r.value();
            assertThat(env.getCiphertext().array()).containsExactly(cipher);
            assertThat(env.getFromSub().toString()).isEqualTo("alice-sub");
            assertThat(env.getToDeviceId()).isEqualTo(1);
            assertThat(env.getFromDeviceId()).isEqualTo(1);
            assertThat(env.getMessageType()).isEqualTo(3);
          });
    }
  }
}
