package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.awaitility.Awaitility.await;

import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import jakarta.websocket.ContainerProvider;
import jakarta.websocket.WebSocketContainer;
import java.io.IOException;
import java.net.URI;
import java.security.SecureRandom;
import java.time.Duration;
import java.util.Base64;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.function.Predicate;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.web.socket.CloseStatus;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketHttpHeaders;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.client.standard.StandardWebSocketClient;
import org.springframework.web.socket.handler.TextWebSocketHandler;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.json.JsonMapper;

/** A frame may be up to 64 KB, a larger one closes the connection (slice3-message-envelope 1.4). */
class LongMessageIntegrationTest extends IntegrationTestBase {

  private static final int LIMIT = 65_536;
  private static final JsonMapper JSON = JsonMapper.builder().build();
  private static final SecureRandom RANDOM = new SecureRandom();

  @LocalServerPort int port;

  @Test
  @Tag("spec:messaging/long-message-is-delivered")
  void frameOf64Kb_isDelivered_andTheConnectionStaysOpen() throws Exception {
    try (var alice = connect("alice");
        var bob = connect("bob")) {
      String longId = UUID.randomUUID().toString();
      String longCiphertext = randomBase64(48_000);
      alice.send(padded(frame(longId, alice, bob, longCiphertext), LIMIT));

      assertThat(alice.awaitReceipt(longId)).isEqualTo("accepted");
      assertThat(bob.awaitCiphertext(longId)).isEqualTo(longCiphertext);

      String shortId = UUID.randomUUID().toString();
      alice.send(frame(shortId, alice, bob, "AQID"));

      assertThat(alice.awaitReceipt(shortId)).isEqualTo("accepted");
      assertThat(bob.awaitCiphertext(shortId)).isEqualTo("AQID");
    }
  }

  @Test
  void frameOver64Kb_closesTheConnection() throws Exception {
    try (var alice = connect("alice");
        var bob = connect("bob")) {
      String id = UUID.randomUUID().toString();
      alice.send(padded(frame(id, alice, bob, randomBase64(48_000)), LIMIT + 1));

      assertThat(alice.awaitClose().getCode()).isEqualTo(CloseStatus.TOO_BIG_TO_PROCESS.getCode());
      assertThat(alice.frames()).isEmpty();
    }
  }

  private static String randomBase64(int bytes) {
    byte[] content = new byte[bytes];
    RANDOM.nextBytes(content);
    return Base64.getEncoder().encodeToString(content);
  }

  private static String frame(String id, Client from, Client to, String ciphertext) {
    return ("{\"messageId\":\"%s\",\"toSub\":\"%s\",\"toDeviceId\":1,\"fromDeviceId\":1,"
            + "\"messageType\":2,\"conversationId\":\"%s\",\"ciphertext\":\"%s\"}")
        .formatted(id, to.sub(), ConversationId.canonical(from.sub(), to.sub()), ciphertext);
  }

  /** Base64 grows in steps of four, so spaces after the JSON make up the exact length. */
  private static String padded(String frame, int length) {
    return frame + " ".repeat(length - frame.length());
  }

  private Client connect(String username) throws Exception {
    // The client has a limit of its own, 8 KB by default, for what it receives.
    WebSocketContainer container = ContainerProvider.getWebSocketContainer();
    container.setDefaultMaxTextMessageBufferSize(2 * LIMIT);
    String token = Tokens.accessToken(issuerUri(), username);
    var headers = new WebSocketHttpHeaders();
    headers.setBearerAuth(token);
    var frames = new CopyOnWriteArrayList<JsonNode>();
    var closed = new CompletableFuture<CloseStatus>();
    WebSocketSession socket =
        new StandardWebSocketClient(container)
            .execute(
                new TextWebSocketHandler() {
                  @Override
                  protected void handleTextMessage(WebSocketSession s, TextMessage m) {
                    frames.add(JSON.readTree(m.getPayload()));
                  }

                  @Override
                  public void afterConnectionClosed(WebSocketSession s, CloseStatus status) {
                    closed.complete(status);
                  }
                },
                headers,
                URI.create("ws://localhost:" + port + "/ws"))
            .get();
    return new Client(Tokens.subject(token), socket, frames, closed);
  }

  private record Client(
      String sub,
      WebSocketSession socket,
      List<JsonNode> frames,
      CompletableFuture<CloseStatus> closed)
      implements AutoCloseable {

    /** The server may close the connection before the end of a frame that is too long. */
    void send(String frame) {
      try {
        socket.sendMessage(new TextMessage(frame));
      } catch (IOException | IllegalStateException e) {
        assertThat(awaitClose()).as("close status, as the send failed: %s", e).isNotNull();
      }
    }

    String awaitReceipt(String id) {
      return awaitFrame(id, f -> f.has("type")).path("outcome").asString();
    }

    String awaitCiphertext(String id) {
      return awaitFrame(id, f -> f.has("ciphertext")).path("ciphertext").asString();
    }

    CloseStatus awaitClose() {
      return await()
          .atMost(Duration.ofSeconds(15))
          .until(() -> closed.getNow(null), status -> status != null);
    }

    /** Fails at once, with the close status, if the connection closes instead. */
    private JsonNode awaitFrame(String id, Predicate<JsonNode> kind) {
      return await()
          .atMost(Duration.ofSeconds(15))
          .failFast(
              () -> assertThat(closed.getNow(null)).as("close status of the connection").isNull())
          .until(
              () ->
                  frames.stream()
                      .filter(f -> f.path("messageId").asString("").equals(id))
                      .filter(kind)
                      .findFirst()
                      .orElse(null),
              frame -> frame != null);
    }

    @Override
    public void close() throws IOException {
      socket.close();
    }
  }
}
