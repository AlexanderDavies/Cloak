package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.catchThrowable;
import static org.awaitility.Awaitility.await;

import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.WebSocket;
import java.net.http.WebSocketHandshakeException;
import java.time.Duration;
import java.util.Base64;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketHttpHeaders;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.client.standard.StandardWebSocketClient;
import org.springframework.web.socket.handler.TextWebSocketHandler;

class WebSocketIngestIntegrationTest extends IntegrationTestBase {

  @LocalServerPort int port;
  @Autowired MessageRepositoryPort repository;

  @Test
  @Tag("spec:messaging/authenticated-client-s-message-is-persisted")
  void authenticatedClient_sendsEnvelope_serverPersists() throws Exception {
    String token = Tokens.accessToken(issuerUri(), "alice");
    WebSocketHttpHeaders headers = new WebSocketHttpHeaders();
    headers.setBearerAuth(token);

    WebSocketSession session =
        new StandardWebSocketClient()
            .execute(
                new TextWebSocketHandler() {},
                headers,
                URI.create("ws://localhost:" + port + "/ws"))
            .get();

    String id = "66666666-6666-6666-6666-666666666666";
    String ciphertext = Base64.getEncoder().encodeToString(new byte[] {5, 5, 5});
    String conversationId = ConversationId.canonical(Tokens.subject(token), "bob-sub");
    session.sendMessage(
        new TextMessage(
            ("{\"messageId\":\"%s\",\"toSub\":\"bob-sub\","
                    + "\"toDeviceId\":1,\"fromDeviceId\":1,"
                    + "\"messageType\":3,\"conversationId\":\"%s\",\"ciphertext\":\"%s\"}")
                .formatted(id, conversationId, ciphertext)));

    await()
        .atMost(Duration.ofSeconds(10))
        .untilAsserted(() -> assertThat(repository.find(new MessageId(id))).isPresent());
    session.close();
  }

  @Test
  @Tag("spec:messaging/unauthenticated-client-is-rejected")
  void unauthenticatedClient_isRejected() {
    assertThat(refusedHandshakeStatus(handshake())).isEqualTo(401);
  }

  @Test
  @Tag("spec:messaging/unauthenticated-client-is-rejected")
  void invalidTokenClient_isRejected() {
    WebSocket.Builder handshake = handshake().header("Authorization", "Bearer not-a-token");

    assertThat(refusedHandshakeStatus(handshake)).isEqualTo(401);
  }

  // The JDK client, because a failed handshake keeps the server's response: the app renews its
  // token and retries only on a 401.
  private static WebSocket.Builder handshake() {
    return HttpClient.newHttpClient().newWebSocketBuilder().connectTimeout(Duration.ofSeconds(30));
  }

  private int refusedHandshakeStatus(WebSocket.Builder handshake) {
    Throwable failure =
        catchThrowable(
            () ->
                handshake
                    .buildAsync(
                        URI.create("ws://localhost:" + port + "/ws"), new WebSocket.Listener() {})
                    .join());
    assertThat(failure).hasCauseInstanceOf(WebSocketHandshakeException.class);
    return ((WebSocketHandshakeException) failure.getCause()).getResponse().statusCode();
  }
}
