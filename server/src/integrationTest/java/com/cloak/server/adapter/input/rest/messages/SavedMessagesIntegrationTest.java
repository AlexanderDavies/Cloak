package com.cloak.server.adapter.input.rest.messages;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.awaitility.Awaitility.await;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

import com.cloak.server.adapter.input.websocket.WebSocketSessionRegistry;
import com.cloak.server.domain.message.Ciphertext;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageOutboxPort;
import com.cloak.server.port.output.message.MessageOutboxPort.OutboxEntry;
import com.cloak.server.port.output.message.MessagePublisherPort;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.OutboundTopic;
import com.cloak.server.support.Tokens;
import com.cloak.server.usecase.PublishOutboxUseCase;
import com.cloak.server.usecase.RouteMessageCommand;
import com.cloak.server.usecase.RouteMessageUseCase;
import com.cloak.server.usecase.RouteOutcome;
import io.micrometer.core.instrument.MeterRegistry;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.TimeUnit;
import java.util.stream.Collectors;
import java.util.stream.Stream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Named;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.MethodSource;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.logging.LogLevel;
import org.springframework.boot.logging.LoggingSystem;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.web.servlet.client.EntityExchangeResult;
import org.springframework.test.web.servlet.client.RestTestClient;
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;

/**
 * {@code POST /v1/messages/saved}. The consumer has a group of its own, so this context's session
 * sees every record published for the test's user. Other contexts share the database, so each test
 * looks for its own messages only.
 */
@ExtendWith(OutputCaptureExtension.class)
@DirtiesContext
@TestPropertySource(properties = "spring.kafka.consumer.group-id=saved-messages-test")
class SavedMessagesIntegrationTest extends IntegrationTestBase {

  private static final Path FIXTURES = Path.of("../docs/contracts/fixtures");
  private static final Duration PATIENCE = Duration.ofSeconds(100);

  /** A value a client might send by mistake; no response or log line may repeat it. */
  private static final String BAD_VALUE = "do-not-echo-this";

  private static final String STORED = "%STORED%";

  /** The server's side only: the test's own client would log what it sends. */
  private static final String SPRING_MVC = "org.springframework.web.servlet";

  @LocalServerPort int port;
  @Autowired MessageRepositoryPort messages;
  @Autowired MessageOutboxPort outbox;
  @Autowired MessagePublisherPort publisher;
  @Autowired PublishOutboxUseCase publishOutbox;
  @Autowired RouteMessageUseCase routeMessage;
  @Autowired WebSocketSessionRegistry sessions;
  @Autowired TransactionTemplate tx;
  @Autowired JdbcTemplate jdbc;
  @Autowired MeterRegistry meters;

  private final List<String> frames = new CopyOnWriteArrayList<>();
  private final WebSocketSession session = mock(WebSocketSession.class);
  private final String sender = "sender-" + UUID.randomUUID();
  private String userId;
  private String token;
  private String me;

  /** A user of their own, so no other test's rows are in this backlog. */
  @BeforeEach
  void createCallerAndConnect() throws Exception {
    String username = "saved-" + UUID.randomUUID();
    userId = createUser(username, Tokens.PASSWORD);
    token = Tokens.accessToken(issuerUri(), username);
    me = Tokens.subject(token);
    when(session.getId()).thenReturn("session");
    when(session.isOpen()).thenReturn(true);
    doAnswer(call -> frames.add(call.<TextMessage>getArgument(0).getPayload()))
        .when(session)
        .sendMessage(any());
    sessions.add(me, session);
  }

  @AfterEach
  void disconnectAndDeleteCaller() {
    sessions.remove(me, session);
    deleteUser(userId);
  }

  @Test
  @Tag("spec:message-history/confirmed-message-is-deleted")
  void confirmedMessage_isDeleted() throws Exception {
    String first = "11111111-1111-1111-1111-111111111111";
    String second = "22222222-2222-2222-2222-222222222222";
    jdbc.update("DELETE FROM encrypted_message WHERE id IN (?::uuid, ?::uuid)", first, second);
    store(first, me, 1);
    store(second, me, 1);
    String unconfirmed = store(me, 1);
    final double before = confirmed();

    post(fixture("feature4-saved-messages-request.json")).expectStatus().isNoContent();

    assertThat(stored(first)).isFalse();
    assertThat(stored(second)).isFalse();
    assertThat(backlog()).contains(unconfirmed).doesNotContain(first).doesNotContain(second);
    assertThat(confirmed()).isEqualTo(before + 2);
  }

  @Test
  @Tag("spec:message-history/another-user-s-message-is-kept")
  void anotherUsersMessage_isKept_withTheSameAnswer() {
    String theirs = store("other-" + UUID.randomUUID(), 1);
    String mine = store(me, 1);
    final double before = confirmed();

    var forMine = answer(body(1, List.of(mine)));
    var forTheirs = answer(body(1, List.of(theirs)));
    var forUnknown = answer(body(1, List.of(UUID.randomUUID().toString())));

    assertThat(List.of(forMine, forTheirs, forUnknown))
        .allSatisfy(
            result -> {
              assertThat(result.getStatus().value()).isEqualTo(204);
              assertThat(result.getResponseBody()).isNull();
            });
    assertThat(stored(theirs)).isTrue();
    assertThat(stored(mine)).isFalse();
    assertThat(confirmed()).isEqualTo(before + 1);
  }

  @Test
  @Tag("spec:message-history/another-device-s-copy-is-kept")
  void anotherDevicesCopy_isKept() {
    String other = store(me, 2);
    String mine = store(me, 1);

    post(body(1, List.of(other, mine))).expectStatus().isNoContent();

    assertThat(stored(other)).isTrue();
    assertThat(stored(mine)).isFalse();
  }

  @Test
  @Tag("spec:message-history/repeated-confirmation-succeeds")
  void repeatedConfirmation_succeeds() {
    String id = store(me, 1);
    final double before = confirmed();

    post(body(1, List.of(id))).expectStatus().isNoContent();
    post(body(1, List.of(id))).expectStatus().isNoContent();

    assertThat(stored(id)).isFalse();
    assertThat(confirmed()).isEqualTo(before + 1);
  }

  /** {@code %STORED%} stands for the id of a stored message, which must still be there. */
  static Stream<Named<String>> invalidRequests() throws IOException {
    String tooMany =
        Stream.concat(Stream.of(STORED), Stream.generate(SavedMessagesIntegrationTest::randomId))
            .limit(201)
            .map(id -> "\"" + id + "\"")
            .collect(Collectors.joining(",", "[", "]"));
    return Stream.of(
        Named.of("the invalid fixture", fixture("feature4-saved-messages-invalid.json")),
        Named.of("an id that is not a UUID", json(1, "[\"%STORED%\",\"" + BAD_VALUE + "\"]")),
        Named.of("a UUID with short groups", json(1, "[\"%STORED%\",\"1-1-1-1-1\"]")),
        Named.of(
            "a UUID with an over-long group",
            json(1, "[\"%STORED%\",\"911111111-1111-1111-1111-11111111111\"]")),
        Named.of("a null id", json(1, "[\"%STORED%\",null]")),
        Named.of("no ids", json(1, "[]")),
        Named.of("201 ids", json(1, tooMany)),
        Named.of("no messageIds", "{\"deviceId\":1}"),
        Named.of("no deviceId", "{\"messageIds\":[\"%STORED%\"]}"),
        Named.of("deviceId 0", json(0, "[\"%STORED%\"]")));
  }

  @ParameterizedTest
  @MethodSource("invalidRequests")
  @Tag("spec:message-history/malformed-confirmation-is-rejected")
  void malformedConfirmation_returns400_andDeletesNothing(String request, CapturedOutput output) {
    String id = store(me, 1);

    LoggingSystem logging = LoggingSystem.get(getClass().getClassLoader());
    logging.setLogLevel(SPRING_MVC, LogLevel.DEBUG); // Spring logs the body it read
    String response;
    try {
      response = rejected(request.replace(STORED, id), "INVALID_REQUEST");
    } finally {
      logging.setLogLevel(SPRING_MVC, null);
    }

    assertThat(response).doesNotContain(BAD_VALUE).doesNotContain("not-a-uuid");
    assertThat(output.getAll())
        .contains("/v1/messages/saved") // positive control: the refusal was logged
        .doesNotContain(BAD_VALUE)
        .doesNotContain("not-a-uuid");
    assertThat(stored(id)).isTrue();
  }

  @Test
  void unreadableBody_returns400_withoutRepeatingIt(CapturedOutput output) {
    String id = store(me, 1);
    String request = "{\"deviceId\":\"" + BAD_VALUE + "\",\"messageIds\":[\"" + id + "\"]}";

    String response = rejected(request, "MALFORMED_REQUEST");

    assertThat(response).doesNotContain(BAD_VALUE);
    assertThat(output.getAll()).contains("/v1/messages/saved").doesNotContain(BAD_VALUE);
    assertThat(stored(id)).isTrue();
  }

  @Test
  void confirmationOf200Ids_deletesEveryStoredOne() {
    List<String> saved = Stream.generate(() -> store(me, 1)).limit(5).toList();
    List<String> ids = new ArrayList<>(saved);
    ids.add(saved.getFirst()); // listed twice, deleted once
    Stream.generate(SavedMessagesIntegrationTest::randomId).limit(194).forEach(ids::add);
    assertThat(ids).hasSize(200);
    final double before = confirmed();

    post(body(1, ids)).expectStatus().isNoContent();

    assertThat(saved).noneMatch(this::stored);
    assertThat(confirmed()).isEqualTo(before + saved.size());
  }

  @Test
  void uppercaseId_isAccepted() {
    String id = store(me, 1);

    post(body(1, List.of(id.toUpperCase(Locale.ROOT)))).expectStatus().isNoContent();

    assertThat(stored(id)).isFalse();
  }

  /**
   * Two confirmations of the same messages cannot deadlock if both lock them in one order. The
   * higher id is stored first and held locked here: by the time the deletion waits for it, it must
   * hold the lower one.
   */
  @Test
  void deletion_locksInIdOrder() throws Exception {
    String[] sorted = Stream.of(randomId(), randomId()).sorted().toArray(String[]::new);
    String lower = sorted[0];
    String higher = sorted[1];
    store(higher, me, 1);
    store(lower, me, 1);
    var ids = List.of(UUID.fromString(higher), UUID.fromString(lower));

    CompletableFuture<Integer> deletion =
        tx.execute(
            status -> {
              int holder = jdbc.queryForObject("SELECT pg_backend_pid()", Integer.class);
              assertThat(lock(higher)).hasSize(1);
              var waiting = CompletableFuture.supplyAsync(() -> messages.deleteSaved(me, 1, ids));
              await().atMost(Duration.ofSeconds(4)).until(() -> isBlocking(holder));
              assertThat(lock(lower)).as("lower id, locked by the deletion").isEmpty();
              return waiting;
            });

    assertThat(deletion.get(10, TimeUnit.SECONDS)).isEqualTo(2);
  }

  /** Locks the row if no other transaction has; empty when one does. */
  private List<String> lock(String id) {
    return jdbc.queryForList(
        "SELECT id::text FROM encrypted_message WHERE id = ?::uuid FOR UPDATE SKIP LOCKED",
        String.class,
        id);
  }

  private boolean isBlocking(int pid) {
    // Another connection than the holder's: this runs on the polling thread.
    return jdbc.queryForObject(
            "SELECT count(*) FROM pg_stat_activity WHERE ? = ANY (pg_blocking_pids(pid))",
            Integer.class,
            pid)
        > 0;
  }

  @Test
  @Tag("spec:message-history/unauthenticated-confirmation-is-rejected")
  void noToken_returns401() {
    String id = store(me, 1);

    client()
        .post()
        .uri("/v1/messages/saved")
        .contentType(MediaType.APPLICATION_JSON)
        .body(body(1, List.of(id)))
        .exchange()
        .expectStatus()
        .isUnauthorized();

    assertThat(stored(id)).isTrue();
  }

  @Test
  @Tag("spec:messaging/saved-message-is-not-delivered-again")
  void recordReadAgainAfterConfirmation_isNotDelivered() throws Exception {
    String id = store(me, 1);
    final String marker = store(me, 1);
    publish(id);
    awaitDelivered(id);

    post(body(1, List.of(id))).expectStatus().isNoContent();
    publish(id);
    publish(marker); // same key, so handled after the repeated record

    awaitDelivered(marker);
    assertThat(frames).filteredOn(frame -> frame.contains(id)).hasSize(1);
  }

  @Test
  void confirmedBeforePublishing_removesTheOutboxRow_andPublishingGoesOn() {
    String id = randomId();
    long row = storeAndClaim(id);

    post(body(1, List.of(id))).expectStatus().isNoContent();

    assertThat(outboxRows(id)).isZero();
    assertThatCode(() -> outbox.remove(row)).doesNotThrowAnyException();
    assertThatCode(() -> outbox.retryAfter(row, Duration.ofSeconds(5))).doesNotThrowAnyException();
    String next = randomId();
    assertThat(route(next)).containsExactly(RouteOutcome.ACCEPTED);
    publishOutbox.publishPending(() -> false);
    assertThat(OutboundTopic.awaitRecord(next)).isNotNull();
    awaitDelivered(next);
    assertThat(frames).noneMatch(frame -> frame.contains(id));
  }

  @Test
  void repeatAfterConfirmation_isAcceptedAndStoredAgain() {
    String id = randomId();
    assertThat(route(id)).containsExactly(RouteOutcome.ACCEPTED);
    awaitDelivered(id);
    post(body(1, List.of(id))).expectStatus().isNoContent();
    assertThat(stored(id)).isFalse();
    frames.clear();

    assertThat(route(id)).containsExactly(RouteOutcome.ACCEPTED);

    assertThat(stored(id)).isTrue();
    awaitDelivered(id);
  }

  private RestTestClient client() {
    return RestTestClient.bindToServer().baseUrl("http://localhost:" + port).build();
  }

  private RestTestClient.ResponseSpec post(String body) {
    return client()
        .post()
        .uri("/v1/messages/saved")
        .header(HttpHeaders.AUTHORIZATION, "Bearer " + token)
        .contentType(MediaType.APPLICATION_JSON)
        .body(body)
        .exchange();
  }

  private EntityExchangeResult<String> answer(String body) {
    return post(body).expectBody(String.class).returnResult();
  }

  private String rejected(String request, String code) {
    var result = answer(request);
    assertThat(result.getStatus().value()).isEqualTo(400);
    assertThat(result.getResponseBody()).contains("\"code\":\"" + code + "\"");
    return result.getResponseBody();
  }

  private String backlog() {
    return client()
        .get()
        .uri("/v1/messages")
        .header(HttpHeaders.AUTHORIZATION, "Bearer " + token)
        .exchange()
        .expectStatus()
        .isOk()
        .expectBody(String.class)
        .returnResult()
        .getResponseBody();
  }

  private static String fixture(String name) throws IOException {
    return Files.readString(FIXTURES.resolve(name));
  }

  private static String body(int deviceId, List<String> ids) {
    return json(
        deviceId, ids.stream().map(id -> "\"" + id + "\"").toList().toString()); // a JSON array
  }

  private static String json(int deviceId, String messageIds) {
    return "{\"deviceId\":" + deviceId + ",\"messageIds\":" + messageIds + "}";
  }

  private static String randomId() {
    return UUID.randomUUID().toString();
  }

  private String store(String recipient, int deviceId) {
    String id = randomId();
    store(id, recipient, deviceId);
    return id;
  }

  private void store(String id, String recipient, int deviceId) {
    messages.save(
        Message.create(
            new MessageId(id),
            sender,
            recipient,
            ConversationId.canonical(sender, recipient),
            1,
            deviceId,
            2,
            new Ciphertext(new byte[] {1, 2, 3}),
            null));
  }

  private boolean stored(String id) {
    return messages.find(new MessageId(id)).isPresent();
  }

  private List<RouteOutcome> route(String id) {
    var outcomes = new ArrayList<RouteOutcome>();
    routeMessage.route(
        new RouteMessageCommand(
            id,
            sender,
            me,
            ConversationId.canonical(sender, me),
            1,
            1,
            2,
            new byte[] {1, 2, 3},
            null),
        outcomes::add);
    return outcomes;
  }

  /**
   * Stores a message with its outbox row and claims the row in the same transaction, so that no
   * publisher sees it free. The claim's other rows are freed again before the commit.
   */
  private long storeAndClaim(String id) {
    return tx.execute(
        status -> {
          store(id, me, 1);
          outbox.add(new MessageId(id));
          long claimed = 0;
          for (OutboxEntry entry : outbox.claim(1000, Duration.ofSeconds(60))) {
            if (entry.messageId().value().equals(id)) {
              claimed = entry.id();
            } else {
              outbox.retryAfter(entry.id(), Duration.ZERO);
            }
          }
          assertThat(claimed).isPositive();
          return claimed;
        });
  }

  private int outboxRows(String id) {
    return jdbc.queryForObject(
        "SELECT count(*) FROM message_outbox WHERE message_id = ?::uuid", Integer.class, id);
  }

  private void publish(String id) throws Exception {
    publisher.publish(new OutboxEntry(1, new MessageId(id), me, 1, null)).get(30, TimeUnit.SECONDS);
  }

  private void awaitDelivered(String id) {
    await().atMost(PATIENCE).until(() -> frames.stream().anyMatch(frame -> frame.contains(id)));
  }

  private double confirmed() {
    return meters.get("cloak.messages.confirmed").counter().count();
  }
}
