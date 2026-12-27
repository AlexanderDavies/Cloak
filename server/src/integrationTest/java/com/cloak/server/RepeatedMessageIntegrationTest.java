package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.awaitility.Awaitility.await;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

import com.cloak.server.adapter.input.websocket.WebSocketSessionRegistry;
import com.cloak.server.domain.device.DeviceKeyBundle;
import com.cloak.server.domain.device.KyberPreKey;
import com.cloak.server.domain.device.OneTimePreKey;
import com.cloak.server.domain.device.SignedPreKey;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.port.output.device.DeviceKeyRepositoryPort;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.OutboundTopic;
import com.cloak.server.support.Tokens;
import com.cloak.server.usecase.InvalidFrameException;
import com.cloak.server.usecase.RouteMessageCommand;
import com.cloak.server.usecase.RouteMessageUseCase;
import com.cloak.server.usecase.RouteOutcome;
import io.micrometer.core.instrument.MeterRegistry;
import java.io.IOException;
import java.net.URI;
import java.security.SecureRandom;
import java.time.Duration;
import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.TimeUnit;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketHttpHeaders;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.client.standard.StandardWebSocketClient;
import org.springframework.web.socket.handler.TextWebSocketHandler;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.json.JsonMapper;

/**
 * A message sent again with the same id is the same message (slice3-message-envelope.md 1.4): a
 * client resends what it got no receipt for.
 */
class RepeatedMessageIntegrationTest extends IntegrationTestBase {

  private static final SecureRandom RANDOM = new SecureRandom();

  /** Longer than another context's publisher can hold a row: a failed delivery, or its lease. */
  private static final Duration PATIENCE = Duration.ofSeconds(100);

  @LocalServerPort int port;
  @Autowired RouteMessageUseCase useCase;
  @Autowired DeviceKeyRepositoryPort devices;
  @Autowired TransactionTemplate tx;
  @Autowired WebSocketSessionRegistry sessions;
  @Autowired JdbcTemplate jdbc;
  @Autowired MeterRegistry meters;
  @Autowired JsonMapper json;

  private final String sender = "sender-" + UUID.randomUUID();
  private final String recipient = "recipient-" + UUID.randomUUID();
  private final WebSocketSession session = mock(WebSocketSession.class);

  @AfterEach
  void recipientDisconnects() {
    sessions.remove(recipient, session);
  }

  @Test
  @Tag("spec:messaging/repeated-message-is-accepted-once")
  void repeat_isAccepted_andTheFirstCopyIsKept() {
    var id = UUID.randomUUID().toString();
    final double routedBefore = routed();

    var first = route(command(id, recipient, 1, null, 1));
    final var stored = row(id);
    awaitPublished(id);
    var repeat = route(command(id, recipient, 1, null, 2));

    assertThat(first).containsExactly(RouteOutcome.ACCEPTED);
    assertThat(repeat).containsExactly(RouteOutcome.ACCEPTED);
    assertThat(stored).containsEntry("ciphertext", "01");
    assertThat(row(id)).isEqualTo(stored);
    assertThat(routed()).isEqualTo(routedBefore + 1);
    assertThat(timesPublished(id)).isOne();
  }

  @Test
  @Tag("spec:messaging/repeats-at-the-same-moment")
  void repeatsAtTheSameMoment_bothAccepted_oneCopy() throws Exception {
    try (ExecutorService threads = Executors.newFixedThreadPool(2)) {
      for (int round = 0; round < 20; round++) {
        var id = UUID.randomUUID().toString();
        var release = new CountDownLatch(1);
        var sends = new ArrayList<CompletableFuture<List<RouteOutcome>>>();
        for (int i = 0; i < 2; i++) {
          sends.add(
              CompletableFuture.supplyAsync(
                  () -> {
                    awaitUninterrupted(release);
                    return route(command(id, recipient, 1, null, 1));
                  },
                  threads));
        }

        final double routedBefore = routed();

        release.countDown();

        for (var send : sends) {
          assertThat(send.get(10, TimeUnit.SECONDS)).containsExactly(RouteOutcome.ACCEPTED);
        }
        assertThat(copies(id)).isOne();
        assertThat(routed()).isEqualTo(routedBefore + 1);
      }
    }
  }

  @Test
  @Tag("spec:messaging/repeat-made-for-new-keys-replaces-the-old-copy")
  void repeatForNewKeys_replacesTheOldCopy() throws Exception {
    final List<String> delivered = connectRecipient();
    byte[] earlier = register(recipient);
    var id = UUID.randomUUID().toString();
    final double routedBefore = routed();
    route(command(id, recipient, 1, earlier, 1));
    final var replaced = createdAt(id);
    awaitPublished(id);
    await().atMost(PATIENCE).until(() -> delivered.size() == 1);
    byte[] current = register(recipient);

    var outcomes = route(command(id, recipient, 1, current, 2));

    assertThat(outcomes).containsExactly(RouteOutcome.ACCEPTED);
    assertThat(timesPublished(id)).isEqualTo(2);
    await().atMost(PATIENCE).until(() -> delivered.size() >= 2);
    assertThat(delivered.subList(0, 2)).containsExactly("AQ==", "Ag=="); // the bytes 1 and 2
    assertThat(copies(id)).isOne();
    assertThat(row(id)).containsEntry("ciphertext", "02");
    assertThat(
            jdbc.queryForObject(
                "SELECT recipient_identity_key FROM encrypted_message WHERE id = ?::uuid",
                byte[].class,
                id))
        .containsExactly(current);
    assertThat(createdAt(id)).isAfter(replaced);
    assertThat(routed()).isEqualTo(routedBefore + 3); // the replacement too, and the marker
  }

  // Nothing says which keys such a repeat was made for, so it cannot stand in for the stored copy.
  @Test
  void repeatNamingNoKey_keepsTheCopyMadeForReplacedKeys() {
    byte[] earlier = register(recipient);
    var id = UUID.randomUUID().toString();
    route(command(id, recipient, 1, earlier, 1));
    final var stored = row(id);
    register(recipient);
    final double routedBefore = routed();

    var outcomes = route(command(id, recipient, 1, null, 2));

    assertThat(outcomes).containsExactly(RouteOutcome.ACCEPTED);
    assertThat(row(id)).isEqualTo(stored);
    assertThat(routed()).isEqualTo(routedBefore);
  }

  // The recipient confirming a message deletes it, which can happen while a repeat is being stored.
  @Test
  void repeatWhileTheStoredCopyIsBeingDeleted_isStoredAgain() throws Exception {
    var id = UUID.randomUUID().toString();
    route(command(id, recipient, 1, null, 1));
    var holderPid = new CompletableFuture<Integer>();
    var release = new CountDownLatch(1);
    var deleting =
        CompletableFuture.runAsync(
            () ->
                tx.executeWithoutResult(
                    status -> {
                      jdbc.queryForList(
                          "SELECT id FROM encrypted_message WHERE id = ?::uuid FOR UPDATE", id);
                      holderPid.complete(
                          jdbc.queryForObject("select pg_backend_pid()", Integer.class));
                      awaitUninterrupted(release);
                      jdbc.update("DELETE FROM encrypted_message WHERE id = ?::uuid", id);
                    }));
    CompletableFuture<List<RouteOutcome>> repeating;
    try {
      int holder = holderPid.get(10, TimeUnit.SECONDS);
      repeating = CompletableFuture.supplyAsync(() -> route(command(id, recipient, 1, null, 2)));
      awaitBlockedBy(holder);
    } finally {
      release.countDown();
    }
    deleting.get(10, TimeUnit.SECONDS);

    assertThat(repeating.get(10, TimeUnit.SECONDS)).containsExactly(RouteOutcome.ACCEPTED);
    assertThat(row(id)).containsEntry("ciphertext", "02");
  }

  @Test
  @Tag("spec:messaging/another-sender-s-id-is-rejected")
  void anotherSendersId_isRejected_andTheMessageIsUnchanged() throws Exception {
    try (var alice = connect("alice");
        var bob = connect("bob")) {
      var id = UUID.randomUUID().toString();
      alice.send(id, bob.sub(), "AQID");
      assertThat(alice.awaitReceipt(id)).isEqualTo("accepted");
      final var stored = row(id);

      bob.send(id, alice.sub(), "BAUG");

      assertThat(bob.awaitReceipt(id)).isEqualTo("rejected");
      assertThat(row(id)).isEqualTo(stored);
    }
  }

  @Test
  void sameSenderOtherRecipient_isRejected() {
    var id = UUID.randomUUID().toString();
    route(command(id, recipient, 1, null, 1));

    assertRejected(id, command(id, "other-" + UUID.randomUUID(), 1, null, 2));
  }

  @Test
  void sameSenderOtherDevice_isRejected() {
    var id = UUID.randomUUID().toString();
    route(command(id, recipient, 1, null, 1));

    assertRejected(id, command(id, recipient, 2, null, 2));
  }

  private void assertRejected(String id, RouteMessageCommand repeat) {
    final var stored = row(id);
    final double routedBefore = routed();
    var outcomes = new ArrayList<RouteOutcome>();

    assertThatThrownBy(() -> useCase.route(repeat, outcomes::add))
        .isInstanceOf(InvalidFrameException.class)
        .hasMessage("messageId belongs to another message");

    assertThat(outcomes).isEmpty();
    assertThat(row(id)).isEqualTo(stored);
    assertThat(routed()).isEqualTo(routedBefore);
  }

  private RouteMessageCommand command(
      String id, String toSub, int toDevice, byte[] toIdentityKey, int ciphertext) {
    return new RouteMessageCommand(
        id,
        sender,
        toSub,
        ConversationId.canonical(sender, toSub),
        1,
        toDevice,
        2,
        new byte[] {(byte) ciphertext},
        toIdentityKey);
  }

  private List<RouteOutcome> route(RouteMessageCommand command) {
    var outcomes = new ArrayList<RouteOutcome>();
    useCase.route(command, outcomes::add);
    return outcomes;
  }

  private Map<String, Object> row(String id) {
    return jdbc.queryForMap(
        "SELECT sender_sub, recipient_sub, recipient_device_id,"
            + " encode(ciphertext, 'hex') AS ciphertext, created_at"
            + " FROM encrypted_message WHERE id = ?::uuid",
        id);
  }

  private OffsetDateTime createdAt(String id) {
    return jdbc.queryForObject(
        "SELECT created_at FROM encrypted_message WHERE id = ?::uuid", OffsetDateTime.class, id);
  }

  private int copies(String id) {
    return jdbc.queryForObject(
        "SELECT count(*) FROM encrypted_message WHERE id = ?::uuid", Integer.class, id);
  }

  /** The ciphertexts of the frames sent to {@code recipient} from now on. */
  private List<String> connectRecipient() throws Exception {
    var ciphertexts = new CopyOnWriteArrayList<String>();
    when(session.getId()).thenReturn("session");
    when(session.isOpen()).thenReturn(true);
    doAnswer(
            call -> {
              var frame = json.readTree(call.<TextMessage>getArgument(0).getPayload());
              return ciphertexts.add(frame.path("ciphertext").asString());
            })
        .when(session)
        .sendMessage(any());
    sessions.add(recipient, session);
    return ciphertexts;
  }

  /** Kafka has every record of {@code id} there will be: no outbox row of it is left. */
  private void awaitPublished(String id) {
    await()
        .atMost(PATIENCE)
        .until(
            () ->
                jdbc.queryForObject(
                        "SELECT count(*) FROM message_outbox WHERE message_id = ?::uuid",
                        Integer.class,
                        id)
                    == 0);
  }

  /** Counts the records of {@code id}, up to that of a message sent once all of them are there. */
  private long timesPublished(String id) {
    awaitPublished(id);
    var marker = UUID.randomUUID().toString();
    route(command(marker, recipient, 1, null, 9));
    return OutboundTopic.timesPublishedBefore(marker, id);
  }

  private double routed() {
    return meters.get("cloak.messages.routed").counter().count();
  }

  /** Waits until Postgres itself says a backend is waiting on a lock {@code holder} has. */
  private void awaitBlockedBy(int holder) {
    await()
        .atMost(Duration.ofSeconds(10))
        .pollInterval(Duration.ofMillis(20))
        .until(
            () ->
                jdbc.queryForObject(
                        "select count(*) from pg_stat_activity"
                            + " where ? = any(pg_blocking_pids(pid))",
                        Integer.class,
                        holder)
                    == 1);
  }

  private static void awaitUninterrupted(CountDownLatch latch) {
    try {
      if (!latch.await(20, TimeUnit.SECONDS)) {
        throw new IllegalStateException("never released");
      }
    } catch (InterruptedException e) {
      Thread.currentThread().interrupt();
      throw new IllegalStateException(e);
    }
  }

  /** Registers device 1 of {@code sub} with new keys and returns its identity key. */
  private byte[] register(String sub) {
    byte[] identityKey = new byte[33];
    RANDOM.nextBytes(identityKey);
    identityKey[0] = 0x05;
    devices.upsert(
        sub,
        DeviceKeyBundle.of(
            1,
            1,
            identityKey,
            new SignedPreKey(1, identityKey, new byte[64]),
            new KyberPreKey(1, new byte[1569], new byte[64]),
            List.of(new OneTimePreKey(1, identityKey))));
    return identityKey;
  }

  private Client connect(String username) throws Exception {
    String token = Tokens.accessToken(issuerUri(), username);
    var headers = new WebSocketHttpHeaders();
    headers.setBearerAuth(token);
    var frames = new CopyOnWriteArrayList<JsonNode>();
    WebSocketSession socket =
        new StandardWebSocketClient()
            .execute(
                new TextWebSocketHandler() {
                  @Override
                  protected void handleTextMessage(WebSocketSession s, TextMessage m) {
                    frames.add(json.readTree(m.getPayload()));
                  }
                },
                headers,
                URI.create("ws://localhost:" + port + "/ws"))
            .get();
    return new Client(Tokens.subject(token), socket, frames);
  }

  private record Client(String sub, WebSocketSession socket, List<JsonNode> frames)
      implements AutoCloseable {

    void send(String id, String toSub, String ciphertext) throws IOException {
      socket.sendMessage(
          new TextMessage(
              ("{\"messageId\":\"%s\",\"toSub\":\"%s\",\"toDeviceId\":1,\"fromDeviceId\":1,"
                      + "\"messageType\":3,\"conversationId\":\"%s\",\"ciphertext\":\"%s\"}")
                  .formatted(id, toSub, ConversationId.canonical(sub, toSub), ciphertext)));
    }

    /** The outcome of the receipt for {@code id}; a delivery frame of that id has no type. */
    String awaitReceipt(String id) {
      await().atMost(Duration.ofSeconds(15)).until(() -> receipts(id).findAny().isPresent());
      return receipts(id).findFirst().orElseThrow().path("outcome").asString();
    }

    private Stream<JsonNode> receipts(String id) {
      return frames.stream()
          .filter(f -> f.has("type") && f.path("messageId").asString("").equals(id));
    }

    @Override
    public void close() throws IOException {
      socket.close();
    }
  }
}
