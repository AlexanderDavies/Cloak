package com.cloak.server.adapter.input.websocket;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.assertj.core.api.Assertions.catchThrowable;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.argThat;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.doNothing;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.when;

import com.cloak.server.usecase.InvalidFrameException;
import com.cloak.server.usecase.RouteMessageCommand;
import com.cloak.server.usecase.RouteMessageUseCase;
import com.cloak.server.usecase.RouteOutcome;
import com.cloak.server.usecase.RouteReceipt;
import io.micrometer.observation.Observation;
import io.micrometer.observation.ObservationHandler;
import io.micrometer.observation.ObservationRegistry;
import java.io.IOException;
import java.security.Principal;
import java.sql.SQLException;
import java.time.Instant;
import java.util.Base64;
import java.util.List;
import java.util.concurrent.CopyOnWriteArrayList;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.mockito.ArgumentCaptor;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.security.oauth2.server.resource.authentication.JwtAuthenticationToken;
import org.springframework.transaction.CannotCreateTransactionException;
import org.springframework.web.socket.CloseStatus;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;
import tools.jackson.databind.json.JsonMapper;

@ExtendWith(OutputCaptureExtension.class)
class MessageWebSocketHandlerTest {

  /** As written in JSON: the parsed id holds a line break. */
  private static final String FORGED_ID_JSON = "x\\nERROR forged line";

  private final RouteMessageUseCase useCase = mock(RouteMessageUseCase.class);

  private final WebSocketSessionRegistry registry = new WebSocketSessionRegistry();

  private final MessageWebSocketHandler handler =
      new MessageWebSocketHandler(
          useCase,
          registry,
          new SessionFrameSender(),
          JsonMapper.builder().build(),
          ObservationRegistry.NOOP);

  @Test
  void connection_withoutJwtPrincipal_isRejected() {
    WebSocketSession session = mock(WebSocketSession.class);
    when(session.getPrincipal()).thenReturn(mock(Principal.class)); // not a JwtAuthenticationToken

    assertThatThrownBy(() -> handler.afterConnectionEstablished(session))
        .isInstanceOf(IllegalStateException.class);
  }

  @Test
  void rejectedFrame_isSwallowedAsDrop() {
    doThrow(new InvalidFrameException("bad frame")).when(useCase).route(any(), any());

    assertThatCode(() -> handler.handleTextMessage(authenticatedSession(), frame()))
        .doesNotThrowAnyException();
  }

  /**
   * A frame that reaches persistence or publication and then fails is NOT a dropped frame — the row
   * may already be committed. Swallowing it would log a false "dropped" claim and hide a genuine
   * infrastructure fault, so anything other than {@link InvalidFrameException} must propagate.
   */
  @Test
  void infrastructureFailureAfterValidation_propagates() {
    doThrow(new IllegalArgumentException("Invalid UUID string")).when(useCase).route(any(), any());

    assertThatThrownBy(() -> handler.handleTextMessage(authenticatedSession(), frame()))
        .isInstanceOf(IllegalArgumentException.class);
  }

  /** Not thrown on, as Spring would log it with a stack trace and outside the trace. */
  @Test
  void faultThatMayPass_closesTheSessionWith4503_andIsLoggedOnce(CapturedOutput output)
      throws Exception {
    WebSocketSession session = connected("s1");
    doAnswer(call -> when(session.isOpen()).thenReturn(false)).when(session).close(any());
    var outage =
        new CannotCreateTransactionException("secret", new SQLException("secret", "08001"));
    doThrow(outage).when(useCase).route(any(), any());
    var recorded = new CopyOnWriteArrayList<Throwable>();

    observedBy(recorded).handleTextMessage(session, frame());

    verify(session).close(argThat(status -> status.getCode() == 4503));
    verify(session, never()).sendMessage(any());
    assertThat(recorded).containsExactly(outage);
    assertThat(output.getAll().lines().filter(line -> line.contains(" -- ")))
        .singleElement()
        .asString()
        .contains(
            "11111111-1111-1111-1111-111111111111",
            CannotCreateTransactionException.class.getName() + ", SQLState 08001");
    assertThat(output.getAll()).doesNotContain("secret", "alice-sub", "bob-sub");
  }

  @Test
  void faultThatMayPass_forNonUuidMessageId_doesNotLogIt(CapturedOutput output) throws Exception {
    WebSocketSession session = connected("s1");
    doAnswer(call -> when(session.isOpen()).thenReturn(false)).when(session).close(any());
    doThrow(new CannotCreateTransactionException("down")).when(useCase).route(any(), any());

    handler.handleTextMessage(session, frameWithMessageId(FORGED_ID_JSON));

    assertThat(output.getAll()).contains("(not a UUID)").doesNotContain("forged");
  }

  /** Whatever is thrown, Spring closes for with 1011, if the session is still open. */
  @Test
  void closeWith4503Fails_faultIsLeftToSpringToCloseFor() throws Exception {
    WebSocketSession session = connected("s1");
    doThrow(new IOException("unreachable")).when(session).close(any());
    var outage = new CannotCreateTransactionException("no connection");
    doThrow(outage).when(useCase).route(any(), any());
    var recorded = new CopyOnWriteArrayList<Throwable>();

    assertThatThrownBy(() -> observedBy(recorded).handleTextMessage(session, frame()))
        .isSameAs(outage);
    assertThat(recorded).containsExactly(outage);
  }

  @Test
  void sessionNoLongerRegistered_faultThatMayPass_isLeftToSpringToCloseFor() throws Exception {
    WebSocketSession session = authenticatedSession();
    var outage = new CannotCreateTransactionException("no connection");
    doThrow(outage).when(useCase).route(any(), any());

    assertThatThrownBy(() -> handler.handleTextMessage(session, frame())).isSameAs(outage);
  }

  /** Spring closes with 1011 whatever the handler throws and did not close for. */
  @Test
  void faultThatDoesNotPass_isLeftToSpringToCloseFor() throws Exception {
    WebSocketSession session = connected("s1");
    doThrow(new DataIntegrityViolationException("constraint")).when(useCase).route(any(), any());

    assertThatThrownBy(() -> handler.handleTextMessage(session, frame()))
        .isInstanceOf(DataIntegrityViolationException.class);

    verify(session, never()).close(any());
    verify(session, never()).sendMessage(any());
  }

  @Test
  void frameReadAfterTheSessionClosed_isNotLookedAt() throws Exception {
    WebSocketSession session = connected("s1");
    when(session.isOpen()).thenReturn(false);

    handler.handleTextMessage(session, frame());

    verifyNoInteractions(useCase);
  }

  @Test
  void frameNamingKey_passesItsBytesToTheUseCase() throws Exception {
    byte[] key = new byte[33];
    key[0] = 0x05;
    var command = ArgumentCaptor.forClass(RouteMessageCommand.class);

    handler.handleTextMessage(
        authenticatedSession(), frame(Base64.getEncoder().encodeToString(key)));

    verify(useCase).route(command.capture(), any());
    assertThat(command.getValue().recipientIdentityKey()).containsExactly(key);
  }

  @Test
  void frameNamingNoKey_passesNone() throws Exception {
    var command = ArgumentCaptor.forClass(RouteMessageCommand.class);

    handler.handleTextMessage(authenticatedSession(), frame());

    verify(useCase).route(command.capture(), any());
    assertThat(command.getValue().recipientIdentityKey()).isNull();
  }

  @Test
  void keyThatIsNotBase64_isDroppedAsAnInvalidFrame() {
    assertThatCode(() -> handler.handleTextMessage(authenticatedSession(), frame("not base64!")))
        .doesNotThrowAnyException();

    verifyNoInteractions(useCase);
  }

  @Test
  void receipt_goesOnlyToTheSessionTheFrameCameFrom() throws Exception {
    final WebSocketSession sending = connected("s1");
    final WebSocketSession other = connected("s2");
    doAnswer(
            call -> {
              call.<RouteReceipt>getArgument(1).send(RouteOutcome.ACCEPTED);
              return null;
            })
        .when(useCase)
        .route(any(), any());

    handler.handleTextMessage(sending, frame());

    var sent = ArgumentCaptor.forClass(TextMessage.class);
    verify(sending).sendMessage(sent.capture());
    assertThat(sent.getValue().getPayload())
        .isEqualTo(
            "{\"type\":\"receipt\",\"messageId\":\"11111111-1111-1111-1111-111111111111\","
                + "\"outcome\":\"accepted\"}");
    verify(other, never()).sendMessage(any());
  }

  @Test
  void failingReceipt_isLoggedByKind_andDoesNotThrow(CapturedOutput output) throws Exception {
    WebSocketSession session = connected("s1");
    doThrow(new IOException("alice-sub unreachable")).when(session).sendMessage(any());
    doThrow(new InvalidFrameException("bad frame")).when(useCase).route(any(), any());

    assertThatCode(() -> handler.handleTextMessage(session, frame())).doesNotThrowAnyException();

    assertThat(output.getAll().lines().filter(line -> line.contains("Session failed")))
        .singleElement()
        .asString()
        .contains("11111111-1111-1111-1111-111111111111", IOException.class.getName())
        .doesNotContain("alice-sub", "unreachable");
  }

  /** The session stays open here, as it does while a close is under way. */
  @Test
  void receiptThatCannotBeSent_closesTheSession_andNothingLaterIsSentOnIt() throws Exception {
    WebSocketSession session = connected("s1");
    doThrow(new IOException("unreachable")).when(session).sendMessage(any());
    doThrow(new InvalidFrameException("bad frame")).when(useCase).route(any(), any());
    handler.handleTextMessage(session, frame());
    verify(session).close(CloseStatus.SESSION_NOT_RELIABLE);
    doNothing().when(session).sendMessage(any());

    handler.handleTextMessage(session, frame());
    registry.find("alice-sub", "s1").orElseThrow().sendMessage(new TextMessage("a delivery"));

    verify(session).sendMessage(any()); // the one that failed
  }

  @Test
  void sessionGoneBeforeItsReceipt_isLogged_andDoesNotThrow(CapturedOutput output)
      throws Exception {
    WebSocketSession session = connected("s1");
    handler.afterConnectionClosed(session, CloseStatus.NORMAL);
    doThrow(new InvalidFrameException("bad frame")).when(useCase).route(any(), any());

    assertThatCode(() -> handler.handleTextMessage(session, frame())).doesNotThrowAnyException();

    verify(session, never()).sendMessage(any());
    assertThat(output.getAll())
        .contains("Receipt not sent for 11111111-1111-1111-1111-111111111111: session gone");
  }

  @Test
  void rejectedFrameWithoutMessageId_isNotAnswered() throws Exception {
    WebSocketSession session = connected("s1");
    doThrow(new InvalidFrameException("bad frame")).when(useCase).route(any(), any());

    handler.handleTextMessage(
        session,
        new TextMessage(
            "{\"toSub\":\"bob-sub\",\"toDeviceId\":1,\"fromDeviceId\":1,\"messageType\":2,"
                + "\"conversationId\":\"c\",\"ciphertext\":\"AQID\"}"));

    verify(session, never()).sendMessage(any());
  }

  @Test
  void rejectedNonUuidMessageId_isNotLogged_butRepeatedInTheReceipt(CapturedOutput output)
      throws Exception {
    WebSocketSession session = connected("s1");
    doThrow(new InvalidFrameException("bad frame")).when(useCase).route(any(), any());

    handler.handleTextMessage(session, frameWithMessageId(FORGED_ID_JSON));

    var sent = ArgumentCaptor.forClass(TextMessage.class);
    verify(session).sendMessage(sent.capture());
    assertThat(sent.getValue().getPayload()).contains("\"messageId\":\"" + FORGED_ID_JSON + "\"");
    assertThat(output.getAll())
        .contains("Dropped inbound frame (not a UUID): bad frame")
        .doesNotContain("forged");
  }

  @Test
  void failingReceiptForNonUuidMessageId_doesNotLogIt(CapturedOutput output) throws Exception {
    WebSocketSession session = connected("s1");
    doThrow(new IOException("unreachable")).when(session).sendMessage(any());
    doThrow(new InvalidFrameException("bad frame")).when(useCase).route(any(), any());

    handler.handleTextMessage(session, frameWithMessageId(FORGED_ID_JSON));

    assertThat(output.getAll())
        .contains("while sending Receipt for (not a UUID)")
        .doesNotContain("forged");
  }

  @Test
  void sessionGoneBeforeReceiptForNonUuidMessageId_doesNotLogIt(CapturedOutput output)
      throws Exception {
    WebSocketSession session = connected("s1");
    handler.afterConnectionClosed(session, CloseStatus.NORMAL);
    doThrow(new InvalidFrameException("bad frame")).when(useCase).route(any(), any());

    handler.handleTextMessage(session, frameWithMessageId(FORGED_ID_JSON));

    assertThat(output.getAll())
        .contains("Receipt not sent for (not a UUID): session gone")
        .doesNotContain("forged");
  }

  /** So that a frame gets as far as its ciphertext: an absent int is refused before that. */
  private static final String INT_FIELDS = "\"toDeviceId\":1,\"fromDeviceId\":1,\"messageType\":2,";

  // The observation's error reaches the span's exception event, so it must quote nothing either.
  @ParameterizedTest
  @CsvSource(
      delimiter = '|',
      value = {
        "\"marker\" | unreadable frame",
        "{\"toDeviceId\":\"marker\"} | unreadable frame",
        "marker | unreadable frame",
        "null | unreadable frame",
        "{" + INT_FIELDS + "\"ciphertext\":\"marker!\"} | ciphertext is missing or not base64",
        "{" + INT_FIELDS + "\"toSub\":\"marker\"} | ciphertext is missing or not base64"
      })
  void unreadableFrame_failsWithFixedMessage_alsoInTheObservation(String frame, String expected) {
    var recorded = new CopyOnWriteArrayList<Throwable>();
    var observed = observedBy(recorded);

    Throwable thrown =
        catchThrowable(
            () -> observed.handleTextMessage(authenticatedSession(), new TextMessage(frame)));

    // Not an InvalidFrameException: this one closes the connection, with no receipt.
    assertThat(thrown)
        .isExactlyInstanceOf(IllegalArgumentException.class)
        .hasMessage(expected)
        .hasNoCause()
        .hasNoSuppressedExceptions();
    assertThat(recorded).containsExactly(thrown);
    verifyNoInteractions(useCase);
  }

  /** A handler whose observations add each error they are given to this list. */
  private MessageWebSocketHandler observedBy(List<Throwable> recorded) {
    var observations = ObservationRegistry.create();
    observations
        .observationConfig()
        .observationHandler(
            new ObservationHandler<Observation.Context>() {
              @Override
              public void onError(Observation.Context context) {
                recorded.add(context.getError());
              }

              @Override
              public boolean supportsContext(Observation.Context context) {
                return true;
              }
            });
    return new MessageWebSocketHandler(
        useCase, registry, new SessionFrameSender(), JsonMapper.builder().build(), observations);
  }

  private TextMessage frameWithMessageId(String jsonMessageId) {
    return new TextMessage(
        frame().getPayload().replace("11111111-1111-1111-1111-111111111111", jsonMessageId));
  }

  private WebSocketSession connected(String id) {
    WebSocketSession session = authenticatedSession(id);
    handler.afterConnectionEstablished(session);
    return session;
  }

  private WebSocketSession authenticatedSession() {
    return authenticatedSession("unregistered");
  }

  private WebSocketSession authenticatedSession(String id) {
    WebSocketSession session = mock(WebSocketSession.class);
    when(session.getId()).thenReturn(id);
    when(session.isOpen()).thenReturn(true);
    Jwt jwt =
        Jwt.withTokenValue("token")
            .header("alg", "none")
            .subject("alice-sub")
            .issuedAt(Instant.now())
            .expiresAt(Instant.now().plusSeconds(60))
            .build();
    when(session.getPrincipal()).thenReturn(new JwtAuthenticationToken(jwt));
    return session;
  }

  private TextMessage frame() {
    return frameWith("");
  }

  private TextMessage frame(String toIdentityKey) {
    return frameWith(",\"toIdentityKey\":\"%s\"".formatted(toIdentityKey));
  }

  private TextMessage frameWith(String extraFields) {
    String ciphertext = Base64.getEncoder().encodeToString(new byte[] {1, 2, 3});
    return new TextMessage(
        ("{\"messageId\":\"11111111-1111-1111-1111-111111111111\",\"toSub\":\"bob-sub\","
                + "\"toDeviceId\":1,\"fromDeviceId\":1,\"messageType\":2,"
                + "\"conversationId\":\"c\",\"ciphertext\":\"%s\"%s}")
            .formatted(ciphertext, extraFields));
  }
}
