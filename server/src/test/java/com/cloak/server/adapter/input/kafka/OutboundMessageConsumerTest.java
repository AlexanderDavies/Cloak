package com.cloak.server.adapter.input.kafka;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.catchThrowable;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import com.cloak.server.adapter.input.websocket.SessionFrameSender;
import com.cloak.server.adapter.input.websocket.WebSocketSessionRegistry;
import com.cloak.server.adapter.output.kafka.message.OutboundEnvelope;
import com.cloak.server.common.config.DeliveryFailure;
import com.cloak.server.common.config.DeliveryOutages;
import com.cloak.server.domain.message.Ciphertext;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.io.PrintWriter;
import java.io.StringWriter;
import java.nio.ByteBuffer;
import java.nio.file.Files;
import java.nio.file.Path;
import java.util.LinkedHashSet;
import java.util.List;
import java.util.Optional;
import java.util.Set;
import org.apache.avro.Schema;
import org.apache.avro.generic.GenericData;
import org.apache.avro.generic.GenericDatumWriter;
import org.apache.avro.io.DecoderFactory;
import org.apache.avro.io.EncoderFactory;
import org.apache.avro.specific.SpecificDatumReader;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.mockito.ArgumentCaptor;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.core.io.ClassPathResource;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.web.socket.CloseStatus;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.handler.SessionLimitExceededException;
import tools.jackson.databind.json.JsonMapper;

@ExtendWith(OutputCaptureExtension.class)
class OutboundMessageConsumerTest {

  private static final Path DELIVERY_FIXTURE =
      Path.of("../docs/contracts/fixtures/slice3-message-delivery.json");

  /** The record's schema before it lost everything but the message id and its recipient. */
  private static final String OLD_SCHEMA = "avro/outbound-envelope-before-the-outbox.avsc";

  private static final String ID = "11111111-1111-1111-1111-111111111111";

  private final MessageRepositoryPort messages = mock(MessageRepositoryPort.class);
  private final WebSocketSessionRegistry registry = mock(WebSocketSessionRegistry.class);
  private final OutboundMessageConsumer consumer =
      new OutboundMessageConsumer(
          messages, registry, new SessionFrameSender(), JsonMapper.builder().build());

  @BeforeEach
  void messageIsStored() {
    when(messages.findDeliverable(new MessageId(ID)))
        .thenReturn(
            Optional.of(
                Message.create(
                    new MessageId(ID),
                    "alice-sub",
                    "bob-sub",
                    "a".repeat(64),
                    2,
                    1,
                    3,
                    new Ciphertext(new byte[] {1, 2, 3}),
                    new byte[33])));
  }

  /** Names the stored message; its other fields differ from that, so a frame shows its source. */
  private OutboundEnvelope envelope() {
    return OutboundEnvelope.newBuilder()
        .setMessageId(ID)
        .setToSub("record-sub")
        .setToDeviceId(9)
        .build();
  }

  @Test
  void openSession_receivesFrameBuiltFromTheStoredMessage() throws Exception {
    WebSocketSession session = mock(WebSocketSession.class);
    when(session.isOpen()).thenReturn(true);
    when(registry.sessionsFor("bob-sub")).thenReturn(Set.of(session));

    consumer.onOutbound(envelope());

    var captor = ArgumentCaptor.forClass(TextMessage.class);
    verify(session).sendMessage(captor.capture());
    var frame = JsonMapper.builder().build().readTree(captor.getValue().getPayload());
    assertThat(frame.get("messageId").asString()).isEqualTo("11111111-1111-1111-1111-111111111111");
    assertThat(frame.get("toSub").asString()).isEqualTo("bob-sub");
    assertThat(frame.get("fromSub").asString()).isEqualTo("alice-sub");
    assertThat(frame.get("toDeviceId").asInt()).isEqualTo(1);
    assertThat(frame.get("fromDeviceId").asInt()).isEqualTo(2);
    assertThat(frame.get("messageType").asInt()).isEqualTo(3);
    assertThat(frame.get("conversationId").asString()).isEqualTo("a".repeat(64));
    assertThat(frame.get("ciphertext").asString()).isEqualTo("AQID");
    // These fields and no others: the recipient's key, for one, is not the recipient's to receive.
    var contract = JsonMapper.builder().build().readTree(Files.readString(DELIVERY_FIXTURE));
    assertThat(frame.propertyNames()).containsExactlyInAnyOrderElementsOf(contract.propertyNames());
  }

  @Test
  void notDeliverable_sendsNothing() throws Exception {
    WebSocketSession session = openSession();
    recipientHas(session);
    when(registry.sessionsFor("record-sub")).thenReturn(Set.of(session));
    when(messages.findDeliverable(new MessageId(ID))).thenReturn(Optional.empty());

    consumer.onOutbound(envelope());

    verify(session, never()).sendMessage(any());
  }

  /** Spring puts what the listener throws in logs and in the span. */
  @Test
  void failure_reachesTheErrorHandler_withoutTheMessageThatNamesSomeone() {
    var cause = new IllegalArgumentException("Key (recipient_sub)=(bob-sub)");
    when(messages.findDeliverable(any())).thenThrow(new IllegalStateException("bob-sub", cause));

    Throwable thrown = catchThrowable(() -> consumer.onRecord(record(envelope())));

    assertThat(thrown)
        .isInstanceOf(DeliveryFailure.class)
        .hasMessage(IllegalArgumentException.class.getName());
    assertThat(thrown.getStackTrace()).isEqualTo(cause.getStackTrace());
    var printed = new StringWriter();
    thrown.printStackTrace(new PrintWriter(printed));
    assertThat(printed.toString()).doesNotContain("bob-sub");
  }

  @Test
  void outage_isStillOneForTheErrorHandler() {
    when(messages.findDeliverable(any())).thenThrow(new DataAccessResourceFailureException("down"));

    Throwable thrown = catchThrowable(() -> consumer.onRecord(record(envelope())));

    assertThat(DeliveryOutages.isOutage(thrown)).isTrue();
  }

  @Test
  void emptyRecord_fails() {
    assertThat(catchThrowable(() -> consumer.onRecord(record(null))))
        .isInstanceOf(DeliveryFailure.class);
  }

  private static ConsumerRecord<byte[], OutboundEnvelope> record(OutboundEnvelope value) {
    return new ConsumerRecord<>("cloak.messages.outbound", 0, 0, new byte[] {1}, value);
  }

  @Test
  void recordFromBeforeTheUpgrade_isStillRead() throws Exception {
    var before = new Schema.Parser().parse(new ClassPathResource(OLD_SCHEMA).getInputStream());
    var old = new GenericData.Record(before);
    old.put("messageId", ID);
    old.put("toSub", "bob-sub");
    old.put("fromSub", "alice-sub");
    old.put("toDeviceId", 1);
    old.put("fromDeviceId", 2);
    old.put("messageType", 3);
    old.put("conversationId", "a".repeat(64));
    old.put("ciphertext", ByteBuffer.wrap(new byte[] {1, 2, 3}));
    var bytes = new ByteArrayOutputStream();
    new GenericDatumWriter<>(before)
        .write(old, EncoderFactory.get().directBinaryEncoder(bytes, null));

    var read =
        new SpecificDatumReader<OutboundEnvelope>(before, OutboundEnvelope.getClassSchema())
            .read(null, DecoderFactory.get().binaryDecoder(bytes.toByteArray(), null));

    assertThat(read.getToSub().toString()).isEqualTo("bob-sub");
    assertThat(read.getToDeviceId()).isEqualTo(1);
    WebSocketSession session = openSession();
    recipientHas(session);
    consumer.onOutbound(read);
    verify(session).sendMessage(any(TextMessage.class));
  }

  @Test
  @Tag("spec:messaging/closed-session-is-skipped")
  void closedSession_isSkipped() throws Exception {
    WebSocketSession session = mock(WebSocketSession.class);
    when(session.isOpen()).thenReturn(false);
    when(registry.sessionsFor("bob-sub")).thenReturn(Set.of(session));

    consumer.onOutbound(envelope());

    verify(session, never()).sendMessage(any());
  }

  @Test
  @Tag("spec:messaging/failing-session-does-not-block-others")
  void failingSession_doesNotAbortDeliveryToOthers() throws Exception {
    WebSocketSession bad = mock(WebSocketSession.class);
    WebSocketSession good = mock(WebSocketSession.class);
    when(bad.isOpen()).thenReturn(true);
    when(good.isOpen()).thenReturn(true);
    doThrow(new IOException("socket closed")).when(bad).sendMessage(any());
    when(registry.sessionsFor("bob-sub")).thenReturn(Set.of(bad, good));

    consumer.onOutbound(envelope()); // must not throw despite the failing session

    verify(good).sendMessage(any(TextMessage.class));
  }

  @Test
  void sessionOverItsSendLimit_isSkipped_andTheOthersStillReceive() throws Exception {
    WebSocketSession slow = openSession();
    WebSocketSession good = openSession();
    doThrow(new SessionLimitExceededException("too slow", CloseStatus.SESSION_NOT_RELIABLE))
        .when(slow)
        .sendMessage(any());
    recipientHas(slow, good);

    consumer.onOutbound(envelope());

    // The decorator ignores every later send, so the session must not stay open.
    verify(slow).close(CloseStatus.SESSION_NOT_RELIABLE);
    verify(good).sendMessage(any(TextMessage.class));
    verify(good, never()).close(any(CloseStatus.class));
  }

  @Test
  void sessionThatCannotBeClosed_doesNotStopTheOthers() throws Exception {
    WebSocketSession stuck = openSession();
    WebSocketSession good = openSession();
    doThrow(new SessionLimitExceededException("too slow", CloseStatus.SESSION_NOT_RELIABLE))
        .when(stuck)
        .sendMessage(any());
    doThrow(new IOException("close failed")).when(stuck).close(any(CloseStatus.class));
    recipientHas(stuck, good);

    consumer.onOutbound(envelope());

    verify(good).sendMessage(any(TextMessage.class));
  }

  @Test
  void sessionClosingAsItIsSentTo_isClosed_doesNotStopTheOthers_andIsLoggedByKind(
      CapturedOutput output) throws Exception {
    WebSocketSession closing = openSession();
    WebSocketSession good = openSession();
    doThrow(new IllegalStateException("bob-sub has gone")).when(closing).sendMessage(any());
    recipientHas(closing, good);

    consumer.onOutbound(envelope());

    verify(good).sendMessage(any(TextMessage.class));
    verify(closing).close(CloseStatus.SESSION_NOT_RELIABLE);
    assertThat(output.getAll().lines().filter(line -> line.contains("Session failed")))
        .singleElement()
        .asString()
        .contains(
            "while sending Delivery for 11111111-1111-1111-1111-111111111111",
            IllegalStateException.class.getName())
        .doesNotContain("bob-sub", "has gone");
  }

  // The failure may be of another thread's buffered frame, which is then lost: only a close makes
  // the app fetch it.
  @Test
  void sessionWhoseWriteFails_isClosed() throws Exception {
    WebSocketSession broken = openSession();
    doThrow(new IOException("broken pipe")).when(broken).sendMessage(any());
    recipientHas(broken);

    consumer.onOutbound(envelope());

    verify(broken).close(CloseStatus.SESSION_NOT_RELIABLE);
  }

  @Test
  void failureWithStatus_closesWithIt() throws Exception {
    WebSocketSession session = openSession();
    doThrow(new SessionLimitExceededException("limit", CloseStatus.SERVICE_OVERLOAD))
        .when(session)
        .sendMessage(any());
    recipientHas(session);

    consumer.onOutbound(envelope());

    verify(session).close(CloseStatus.SERVICE_OVERLOAD);
  }

  // NO_STATUS_CODE is what such an exception holds, and it may not be sent in a close frame.
  @Test
  void limitFailureWithoutStatus_closesAsNotReliable() throws Exception {
    WebSocketSession session = openSession();
    doThrow(new SessionLimitExceededException("limit", null)).when(session).sendMessage(any());
    recipientHas(session);

    consumer.onOutbound(envelope());

    verify(session).close(CloseStatus.SESSION_NOT_RELIABLE);
  }

  @Test
  void closeThatThrowsAtRuntime_doesNotEscape_andIsLoggedByClass(CapturedOutput output)
      throws Exception {
    WebSocketSession stuck = openSession();
    doThrow(new IOException("broken pipe")).when(stuck).sendMessage(any());
    doThrow(new IllegalStateException("bob-sub stuck")).when(stuck).close(any(CloseStatus.class));
    recipientHas(stuck);

    consumer.onOutbound(envelope());

    assertThat(output.getAll())
        .contains("not closed", IllegalStateException.class.getName())
        .doesNotContain("bob-sub stuck");
  }

  private static WebSocketSession openSession() {
    WebSocketSession session = mock(WebSocketSession.class);
    when(session.isOpen()).thenReturn(true);
    return session;
  }

  /** In this order, so the failing session is always tried first. */
  private void recipientHas(WebSocketSession... sessions) {
    Set<WebSocketSession> ordered = new LinkedHashSet<>(List.of(sessions));
    when(registry.sessionsFor("bob-sub")).thenReturn(ordered);
  }
}
