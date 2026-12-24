package com.cloak.server.adapter.input.websocket;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.verifyNoInteractions;
import static org.mockito.Mockito.when;

import com.cloak.server.usecase.InvalidFrameException;
import com.cloak.server.usecase.RouteMessageCommand;
import com.cloak.server.usecase.RouteMessageUseCase;
import io.micrometer.observation.ObservationRegistry;
import java.security.Principal;
import java.time.Instant;
import java.util.Base64;
import org.junit.jupiter.api.Test;
import org.mockito.ArgumentCaptor;
import org.springframework.security.oauth2.jwt.Jwt;
import org.springframework.security.oauth2.server.resource.authentication.JwtAuthenticationToken;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;
import tools.jackson.databind.json.JsonMapper;

class MessageWebSocketHandlerTest {

  private final RouteMessageUseCase useCase = mock(RouteMessageUseCase.class);

  private final MessageWebSocketHandler handler =
      new MessageWebSocketHandler(
          useCase,
          new WebSocketSessionRegistry(),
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

  private WebSocketSession authenticatedSession() {
    WebSocketSession session = mock(WebSocketSession.class);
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
