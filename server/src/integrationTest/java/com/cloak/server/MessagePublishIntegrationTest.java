package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.adapter.output.kafka.message.OutboundEnvelope;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.OutboundTopic;
import com.cloak.server.usecase.RouteMessageCommand;
import com.cloak.server.usecase.RouteMessageUseCase;
import io.confluent.kafka.serializers.KafkaAvroDeserializer;
import io.confluent.kafka.serializers.KafkaAvroDeserializerConfig;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.util.Map;
import java.util.UUID;
import org.apache.avro.Schema;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

class MessagePublishIntegrationTest extends IntegrationTestBase {

  @Autowired RouteMessageUseCase useCase;

  @Test
  @Tag("spec:messaging/published-record-is-keyed-by-recipient")
  void publishedRecord_isKeyedByRecipient_withoutCiphertext() {
    byte[] ciphertext = new byte[32];
    new SecureRandom().nextBytes(ciphertext);
    var id = UUID.randomUUID().toString();
    String sender = "sender-" + UUID.randomUUID();
    String recipient = "recipient-" + UUID.randomUUID();

    useCase.route(
        new RouteMessageCommand(
            id,
            sender,
            recipient,
            ConversationId.canonical(sender, recipient),
            1,
            1,
            3,
            ciphertext,
            null),
        outcome -> {});

    var published = OutboundTopic.awaitRecord(id);
    assertThat(published.key()).isEqualTo(recipient);
    assertThat(text(published.value())).doesNotContain(text(ciphertext));
    OutboundEnvelope envelope = decode(published.value());
    assertThat(envelope.getSchema().getFields())
        .extracting(Schema.Field::name)
        .containsExactly("messageId", "toSub", "toDeviceId");
    assertThat(envelope.getMessageId().toString()).isEqualTo(id);
    assertThat(envelope.getToSub().toString()).isEqualTo(recipient);
    assertThat(envelope.getToDeviceId()).isEqualTo(1);
  }

  /** One character per byte, so that text containment is byte containment. */
  private static String text(byte[] bytes) {
    return new String(bytes, StandardCharsets.ISO_8859_1);
  }

  private static OutboundEnvelope decode(byte[] value) {
    try (var deserializer = new KafkaAvroDeserializer()) {
      deserializer.configure(
          Map.of(
              "schema.registry.url",
              schemaRegistryUrl(),
              KafkaAvroDeserializerConfig.SPECIFIC_AVRO_READER_CONFIG,
              true),
          false);
      return (OutboundEnvelope) deserializer.deserialize("cloak.messages.outbound", value);
    }
  }
}
