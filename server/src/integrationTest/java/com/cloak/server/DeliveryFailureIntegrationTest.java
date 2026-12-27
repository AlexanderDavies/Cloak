package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.awaitility.Awaitility.await;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import com.cloak.server.adapter.input.websocket.WebSocketSessionRegistry;
import com.cloak.server.adapter.output.kafka.message.OutboundEnvelope;
import com.cloak.server.domain.message.Ciphertext;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageOutboxPort.OutboxEntry;
import com.cloak.server.port.output.message.MessagePublisherPort;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import com.cloak.server.support.DeadLetterTopic;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.OutboundTopic;
import com.cloak.server.support.Telemetry;
import io.confluent.kafka.schemaregistry.avro.AvroSchema;
import io.confluent.kafka.schemaregistry.client.CachedSchemaRegistryClient;
import io.micrometer.core.instrument.MeterRegistry;
import java.io.ByteArrayOutputStream;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.TimeUnit;
import org.apache.avro.Schema;
import org.apache.avro.generic.GenericData;
import org.apache.avro.generic.GenericDatumWriter;
import org.apache.avro.io.EncoderFactory;
import org.apache.kafka.clients.producer.KafkaProducer;
import org.apache.kafka.clients.producer.ProducerConfig;
import org.apache.kafka.clients.producer.ProducerRecord;
import org.apache.kafka.common.serialization.ByteArraySerializer;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.ArgumentMatchers;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.logging.LogLevel;
import org.springframework.boot.logging.LoggingSystem;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.kafka.KafkaException;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.kafka.support.KafkaHeaders;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.context.bean.override.mockito.MockitoSpyBean;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;

/**
 * What happens to a published record whose delivery fails. The consumer has a group of its own, so
 * it reads every record whatever other contexts' consumers do. Each test has its own recipient, so
 * its records share a partition and are handled in order.
 */
@ExtendWith(OutputCaptureExtension.class)
@DirtiesContext
@TestPropertySource(
    properties = {
      "spring.kafka.consumer.group-id=" + DeliveryFailureIntegrationTest.GROUP,
      "cloak.delivery.outage-retry-delay=200ms"
    })
class DeliveryFailureIntegrationTest extends IntegrationTestBase {

  static final String GROUP = "delivery-failure-test";

  private static final Duration PATIENCE = Duration.ofSeconds(60);
  private static final String SPRING_KAFKA = "org.springframework.kafka";
  private static final byte[] UNDECODABLE = {9, 9, 9};

  @MockitoSpyBean MessageRepositoryPort messages;

  @MockitoSpyBean(name = "deadLetterTemplate")
  KafkaTemplate<byte[], byte[]> deadLetterTemplate;

  @Autowired MessagePublisherPort publisher;
  @Autowired WebSocketSessionRegistry sessions;
  @Autowired MeterRegistry meters;

  private final String sender = "sender-" + UUID.randomUUID();
  private final String recipient = "recipient-" + UUID.randomUUID();
  private final MessageId id = new MessageId(UUID.randomUUID().toString());
  private final MessageId next = new MessageId(UUID.randomUUID().toString());
  private final List<String> frames = new CopyOnWriteArrayList<>();
  private final WebSocketSession session = mock(WebSocketSession.class);

  @BeforeEach
  void recipientIsConnected() throws Exception {
    when(session.getId()).thenReturn("session");
    when(session.isOpen()).thenReturn(true);
    doAnswer(call -> frames.add(call.<TextMessage>getArgument(0).getPayload()))
        .when(session)
        .sendMessage(any());
    sessions.add(recipient, session);
    store(id);
    store(next);
  }

  @AfterEach
  void recipientDisconnects() {
    sessions.remove(recipient, session);
  }

  @Test
  @Tag("spec:messaging/failing-record-is-set-aside")
  void recordFailingEveryTry_isSetAside_andTheNextIsDelivered() throws Exception {
    doThrow(new IllegalStateException("broken")).when(messages).findDeliverable(id);

    publish(id);
    publish(next);

    awaitDelivered(next);
    verify(messages, times(3)).findDeliverable(id);
    assertThat(frames).hasSize(1);
    assertThat(DeadLetterTopic.records(GROUP, recipient))
        .singleElement()
        .satisfies(
            letter -> {
              assertThat(letter.value()).isEqualTo(OutboundTopic.awaitRecord(id.value()).value());
              assertThat(DeadLetterTopic.header(letter, KafkaHeaders.DLT_EXCEPTION_FQCN))
                  .isEqualTo(IllegalStateException.class.getName());
            });
  }

  @Test
  @Tag("spec:messaging/undecodable-record-is-set-aside")
  void undecodableRecord_isSetAsideAtOnce_andTheNextIsDelivered() throws Exception {
    assertSetAsideAtOnce(UNDECODABLE);
  }

  /** Its schema is known, but its first text claims to be 2 GB long. */
  @Test
  @Tag("spec:messaging/undecodable-record-is-set-aside")
  void recordWithGarbledLength_isSetAsideAtOnce_andTheNextIsDelivered() throws Exception {
    var garbled = new ByteArrayOutputStream();
    garbled.write(encodedWithNewSchema(id), 0, 5); // the zero and the schema's id
    EncoderFactory.get().directBinaryEncoder(garbled, null).writeLong(Integer.MAX_VALUE - 8);

    assertSetAsideAtOnce(garbled.toByteArray());
  }

  private void assertSetAsideAtOnce(byte[] record) throws Exception {
    publishRaw(record);
    publish(next);

    awaitDelivered(next);
    assertThat(DeadLetterTopic.records(GROUP, recipient)) // by key: the recipient's bytes
        .singleElement()
        .satisfies(letter -> assertThat(letter.value()).isEqualTo(record));
  }

  /** The record names a schema this consumer has not read yet, so it has to ask the registry. */
  @Test
  void registryOutage_recordIsDeliveredAfterwards_notSetAside() throws Exception {
    byte[] record = encodedWithNewSchema(id);

    whileSchemaRegistryIsPaused(
        () -> {
          publishRaw(record);
          await()
              .during(Duration.ofSeconds(7)) // the lookup times out more than twice
              .atMost(Duration.ofSeconds(20))
              .until(() -> frames.isEmpty() && DeadLetterTopic.records(GROUP, recipient).isEmpty());
        });

    awaitDelivered(id);
    assertThat(DeadLetterTopic.records(GROUP, recipient)).isEmpty();
  }

  @Test
  void recordThatCannotBeSetAside_isTriedAgain_andSetAsideOnce() throws Exception {
    final double before = deadLettered();
    doThrow(new KafkaException("no broker"))
        .doCallRealMethod()
        .when(deadLetterTemplate)
        .send(ArgumentMatchers.<ProducerRecord<byte[], byte[]>>any());

    publishRaw(UNDECODABLE);
    publish(next);

    awaitDelivered(next);
    assertThat(DeadLetterTopic.records(GROUP, recipient)).hasSize(1);
    assertThat(deadLettered()).isEqualTo(before + 1);
  }

  @Test
  @Tag("spec:observability/dead-lettered-record-is-counted")
  void recordSetAside_isCounted() {
    final double before = deadLettered();

    publishRaw(UNDECODABLE);

    await().atMost(PATIENCE).until(() -> deadLettered() == before + 1);
  }

  /** Spring Kafka runs at DEBUG here, so that its own lines are held to the same rule. */
  @Test
  void recordSetAside_namesNobodyInHeadersLogOrTrace(CapturedOutput output) throws Exception {
    final String traceId = UUID.randomUUID().toString().replace("-", "");
    doThrow(new IllegalStateException("no device for " + recipient))
        .when(messages)
        .findDeliverable(id);
    LoggingSystem logging = LoggingSystem.get(getClass().getClassLoader());
    logging.setLogLevel(SPRING_KAFKA, LogLevel.DEBUG);
    try {
      publish(id, "00-" + traceId + "-00f067aa0ba902b7-01");
      publishRaw(UNDECODABLE);
      publish(next);
      awaitDelivered(next);
    } finally {
      logging.setLogLevel(SPRING_KAFKA, null);
    }

    var letters = DeadLetterTopic.records(GROUP, recipient);
    assertThat(letters).hasSize(2);
    for (var letter : letters) {
      assertThat(letter.headers())
          .isNotEmpty()
          .allSatisfy(
              header ->
                  assertThat(new String(header.value(), StandardCharsets.ISO_8859_1))
                      .doesNotContain(recipient));
    }
    // Positive control: the failure was logged, so an absent sub means "not logged".
    assertThat(output.getAll())
        .contains(IllegalStateException.class.getName())
        .doesNotContain(recipient);
    // The trace has a span of each try by then; the same control says that they hold the failure.
    assertThat(awaitTraceOfThreeTries(traceId))
        .doesNotContain(recipient)
        .contains(IllegalStateException.class.getName());
  }

  private static String awaitTraceOfThreeTries(String traceId) {
    return await()
        .atMost(PATIENCE)
        .pollInterval(Duration.ofSeconds(1))
        .until(
            () -> String.valueOf(Telemetry.getTraceById(traceId)),
            trace -> trace.split("cloak.messages.outbound process", -1).length > 3);
  }

  private void store(MessageId messageId) {
    messages.save(
        Message.create(
            messageId,
            sender,
            recipient,
            ConversationId.canonical(sender, recipient),
            1,
            1,
            2,
            new Ciphertext(new byte[] {1, 2, 3}),
            null));
  }

  private void publish(MessageId messageId) throws Exception {
    publish(messageId, null);
  }

  private void publish(MessageId messageId, String traceparent) throws Exception {
    publisher
        .publish(new OutboxEntry(1, messageId, recipient, 1, traceparent))
        .get(30, TimeUnit.SECONDS);
  }

  /** Under the recipient's key, so on the partition of its other records. */
  private void publishRaw(byte[] value) {
    var props =
        Map.<String, Object>of(ProducerConfig.BOOTSTRAP_SERVERS_CONFIG, kafkaBootstrapServers());
    byte[] key = recipient.getBytes(StandardCharsets.UTF_8);
    try (var producer =
        new KafkaProducer<>(props, new ByteArraySerializer(), new ByteArraySerializer())) {
      producer.send(new ProducerRecord<>("cloak.messages.outbound", key, value));
    }
  }

  private byte[] encodedWithNewSchema(MessageId messageId) throws Exception {
    Schema schema =
        new Schema.Parser()
            .parse(
                OutboundEnvelope.getClassSchema()
                    .toString()
                    .replaceFirst("\"doc\":\"", "\"doc\":\"" + UUID.randomUUID() + " "));
    int schemaId;
    try (var client = new CachedSchemaRegistryClient(schemaRegistryUrl(), 10)) {
      schemaId = client.register("delivery-failure-" + UUID.randomUUID(), new AvroSchema(schema));
    }
    var envelope = new GenericData.Record(schema);
    envelope.put("messageId", messageId.value());
    envelope.put("toSub", recipient);
    envelope.put("toDeviceId", 1);
    var bytes = new ByteArrayOutputStream();
    bytes.write(0); // the serializer's format: a zero, the schema's id, the record
    bytes.write(ByteBuffer.allocate(4).putInt(schemaId).array());
    new GenericDatumWriter<>(schema)
        .write(envelope, EncoderFactory.get().directBinaryEncoder(bytes, null));
    return bytes.toByteArray();
  }

  private void awaitDelivered(MessageId messageId) {
    await()
        .atMost(PATIENCE)
        .until(() -> frames.stream().anyMatch(frame -> frame.contains(messageId.value())));
  }

  private double deadLettered() {
    return meters.get("cloak.messages.dead_lettered").counter().count();
  }
}
