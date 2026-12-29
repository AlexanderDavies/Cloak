package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.catchThrowable;
import static org.awaitility.Awaitility.await;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

import com.cloak.server.adapter.input.websocket.WebSocketSessionRegistry;
import com.cloak.server.common.config.DeliveryOutages;
import com.cloak.server.domain.message.Ciphertext;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageOutboxPort.OutboxEntry;
import com.cloak.server.port.output.message.MessagePublisherPort;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import com.cloak.server.support.DeadLetterTopic;
import com.cloak.server.support.IngestTrace;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.OutboundTopic;
import com.cloak.server.support.Tokens;
import com.github.dockerjava.api.DockerClient;
import com.zaxxer.hikari.HikariDataSource;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.observation.ObservationRegistry;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.net.ServerSocket;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpRequest.BodyPublishers;
import java.net.http.HttpResponse;
import java.net.http.HttpResponse.BodyHandlers;
import java.net.http.WebSocket;
import java.sql.Connection;
import java.sql.DriverManager;
import java.sql.SQLException;
import java.sql.Statement;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.Set;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CompletionStage;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.TimeUnit;
import java.util.regex.Pattern;
import java.util.stream.Collectors;
import javax.sql.DataSource;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.jdbc.autoconfigure.JdbcConnectionDetails;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.context.TestPropertySource;
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.web.socket.CloseStatus;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;
import org.testcontainers.DockerClientFactory;
import org.testcontainers.containers.PostgreSQLContainer;
import tools.jackson.databind.json.JsonMapper;

/**
 * The database really goes away: it is stopped, or stops answering. This context has a Postgres of
 * its own, so no other context notices, and a consumer group of its own, so it reads every record.
 */
@ExtendWith(OutputCaptureExtension.class)
@DirtiesContext
@TestPropertySource(
    properties = {
      "spring.kafka.consumer.group-id=" + DatabaseOutageIntegrationTest.GROUP,
      "cloak.delivery.outage-retry-delay=200ms"
    })
class DatabaseOutageIntegrationTest extends IntegrationTestBase {

  static final String GROUP = "database-outage-test";

  private static final Duration PATIENCE = Duration.ofSeconds(60);

  /** The close code of slice3-message-envelope 1.7. */
  private static final int CANNOT_STORE_NOW = 4503;

  /** How long the app waits for a receipt; a close that comes later costs the message a try. */
  private static final Duration RECEIPT_TIMEOUT = Duration.ofSeconds(10);

  private static final PostgreSQLContainer<?> DATABASE = newPostgres();

  static {
    // A port of our choosing: Docker would pick another one when the container starts again.
    DATABASE.setPortBindings(List.of("127.0.0.1:" + freePort() + ":5432"));
    DATABASE.start();
  }

  @Autowired MessageRepositoryPort messages;
  @Autowired MessagePublisherPort publisher;
  @Autowired WebSocketSessionRegistry sessions;
  @Autowired TransactionTemplate tx;
  @Autowired JdbcTemplate jdbc;
  @Autowired MeterRegistry meters;
  @Autowired ObservationRegistry observations;
  @Autowired JsonMapper json;
  @Autowired DataSource pool;
  @LocalServerPort int port;

  private final DockerClient docker = DockerClientFactory.instance().client();
  private final String sender = "sender-" + UUID.randomUUID();
  private final String recipient = "recipient-" + UUID.randomUUID();
  private final MessageId before = new MessageId(UUID.randomUUID().toString());
  private final MessageId during = new MessageId(UUID.randomUUID().toString());
  private final List<String> frames = new CopyOnWriteArrayList<>();
  private final WebSocketSession session = mock(WebSocketSession.class);
  private final HttpClient http = HttpClient.newHttpClient();
  private final List<WebSocket> sockets = new ArrayList<>();

  /** A bean, as the base class's properties win over ours. Flyway follows it. */
  @TestConfiguration
  static class OwnDatabase {
    @Bean
    @Primary
    JdbcConnectionDetails ownDatabase() {
      return new JdbcConnectionDetails() {
        @Override
        public String getJdbcUrl() {
          return DATABASE.getJdbcUrl();
        }

        @Override
        public String getUsername() {
          return "cloak_app";
        }

        @Override
        public String getPassword() {
          return "local-only-app";
        }
      };
    }
  }

  @BeforeEach
  void recipientIsConnected() throws Exception {
    when(session.getId()).thenReturn("session");
    when(session.isOpen()).thenReturn(true);
    doAnswer(call -> frames.add(call.<TextMessage>getArgument(0).getPayload()))
        .when(session)
        .sendMessage(any());
    sessions.add(recipient, session);
  }

  @AfterEach
  void everyoneDisconnects() {
    sessions.remove(recipient, session);
    sockets.forEach(WebSocket::abort);
    http.close();
  }

  @Test
  @Tag("spec:messaging/outage-delays-delivery")
  void databaseOutage_recordIsDeliveredAfterwards_notSetAside(CapturedOutput output)
      throws Exception {
    store(before);
    store(during);
    publish(before);
    awaitDelivered(before); // so the consumer is reading, over a connection that works

    docker.stopContainerCmd(DATABASE.getContainerId()).exec();
    try {
      publish(during);
      var record = OutboundTopic.awaitRecord(during.value());
      String failed =
          "Delivery of %s-%d@%d failed"
              .formatted(record.topic(), record.partition(), record.offset());
      await()
          .atMost(PATIENCE)
          .until(() -> output.getAll().lines().filter(line -> line.contains(failed)).count() > 4);
      assertThat(output.getAll().lines().filter(line -> line.contains(failed)))
          .allMatch(line -> line.contains("waiting for the outage to end"));
      // Nobody can tell the age now, and the last one known would look healthy.
      await().atMost(PATIENCE).until(() -> Double.isNaN(oldestAge()));
    } finally {
      docker.startContainerCmd(DATABASE.getContainerId()).exec();
      awaitDatabaseAnswers();
    }

    awaitDelivered(during);
    assertThat(DeadLetterTopic.records(GROUP, recipient)).isEmpty();
    await().atMost(PATIENCE).until(() -> oldestAge() >= 0);
  }

  /**
   * Frozen, the database keeps its connections open and says nothing: no timeout of its own runs.
   */
  @Test
  void databaseThatStopsAnswering_isGivenUpOn_asAnOutage() throws Exception {
    var failure = new CompletableFuture<Throwable>();

    try {
      CompletableFuture.runAsync(
              () ->
                  tx.executeWithoutResult(
                      status -> {
                        jdbc.queryForObject("SELECT 1", Integer.class); // holds a connection now
                        docker.pauseContainerCmd(DATABASE.getContainerId()).exec();
                        failure.complete(catchThrowable(() -> messages.findDeliverable(before)));
                      }))
          .whenComplete((done, e) -> failure.completeExceptionally(e)); // failed before the query

      assertThat(failure.get(20, TimeUnit.SECONDS)).isNotNull().matches(DeliveryOutages::isOutage);
    } finally {
      if (isPaused()) {
        docker.unpauseContainerCmd(DATABASE.getContainerId()).exec();
      }
      awaitDatabaseAnswers();
    }
  }

  @Test
  void databaseDown_connectionClosesWith4503_andTheMessageIsAcceptedLater(CapturedOutput output)
      throws Exception {
    Alice alice = connectAlice();
    alice.send(before.value());
    alice.awaitReceipts(accepted(before));
    var invalid = UUID.randomUUID().toString();
    var behind = UUID.randomUUID().toString();
    String early;

    docker.stopContainerCmd(DATABASE.getContainerId()).exec();
    try {
      alice.sendInvalid(invalid);
      alice.send(during.value());
      alice.send(behind); // behind the one that fails: not looked at

      assertThat(alice.awaitClose()).isEqualTo(CANNOT_STORE_NOW);
      assertThat(alice.receipts()).containsExactly(accepted(before), invalid + " rejected");

      // The app comes back during the outage, and now the pool has not even a broken connection.
      pool.unwrap(HikariDataSource.class).getHikariPoolMXBean().softEvictConnections();
      Alice back = connectAlice();
      early = back.serverSession();
      back.send(during.value());
      assertThat(back.awaitClose()).isEqualTo(CANNOT_STORE_NOW);
      assertThat(back.receipts()).isEmpty();
    } finally {
      docker.startContainerCmd(DATABASE.getContainerId()).exec();
      awaitDatabaseAnswers();
    }

    // One for each time it was sent, and none for the frame behind it.
    assertThat(notStored(during.value(), output)).hasSize(2);
    assertThat(notStored(behind, output)).isEmpty();
    // Nothing from Spring, which would log each failure with a stack trace and no trace id.
    assertThat(failedSessions(output)).doesNotContain(alice.serverSession(), early);
    assertThat(messages.find(during)).isEmpty();
    Alice again = connectAlice();
    again.send(during.value());
    again.awaitReceipts(accepted(during));
    assertThat(messages.find(during)).isPresent();
  }

  @Test
  void databaseThatStopsAnswering_connectionClosesWith4503_beforeTheAppGivesUp() throws Exception {
    Alice alice = connectAlice();
    try {
      docker.pauseContainerCmd(DATABASE.getContainerId()).exec();
      alice.send(during.value());

      assertThat(alice.awaitClose()).isEqualTo(CANNOT_STORE_NOW);
      assertThat(alice.receipts()).isEmpty();
    } finally {
      if (isPaused()) {
        docker.unpauseContainerCmd(DATABASE.getContainerId()).exec();
      }
      awaitDatabaseAnswers();
    }
  }

  @Test
  void lockThatIsNotFreeInTime_connectionClosesWith4503_andOneWarningIsInTheTrace(
      CapturedOutput output) throws Exception {
    Alice alice = connectAlice();
    var trace = IngestTrace.ofNextFrame(observations);
    try (var admin = admin()) {
      lockMessages(admin);
      alice.send(during.value());

      assertThat(alice.awaitClose()).isEqualTo(CANNOT_STORE_NOW);
    }
    assertThat(notStored(during.value(), output))
        .singleElement()
        .asString()
        .contains("\"WARN\"", "\"traceId\":\"" + trace.id() + "\"", "Exception, SQLState 55P03")
        .doesNotContain("stack_trace", "encrypted_message", alice.sub(), recipient);
    assertThat(alice.receipts()).isEmpty();
  }

  /** The server's lines about a message it could not store for now. */
  private static List<String> notStored(String messageId, CapturedOutput output) {
    return output
        .getAll()
        .lines()
        .filter(line -> line.contains("Message " + messageId + " cannot be stored for now"))
        .toList();
  }

  /** The rollback then fails as well, and must not take the place of the first failure. */
  @Test
  void connectionLostWhileStoring_connectionClosesWith4503() throws Exception {
    Alice alice = connectAlice();
    try (var admin = admin();
        var watcher = admin();
        var statement = watcher.createStatement()) {
      watcher.setAutoCommit(true); // in a transaction, Postgres would repeat its first answer
      lockMessages(admin);
      alice.send(during.value());
      endConnectionWaitingIn("INSERT INTO encrypted_message%", statement);

      assertThat(alice.awaitClose()).isEqualTo(CANNOT_STORE_NOW);
    }
    assertThat(alice.receipts()).isEmpty();
  }

  /** No wait cures this one, so the app has to count it as a failed try. */
  @Test
  void missingRight_connectionClosesWith1011() throws Exception {
    Alice alice = connectAlice();
    alice.send(before.value());
    alice.awaitReceipts(accepted(before));
    try (var admin = admin();
        var statement = admin.createStatement()) {
      statement.execute("REVOKE INSERT ON encrypted_message FROM cloak_app");
      admin.commit();
      try {
        alice.send(during.value());

        assertThat(alice.awaitClose()).isEqualTo(CloseStatus.SERVER_ERROR.getCode());
      } finally {
        statement.execute("GRANT INSERT ON encrypted_message TO cloak_app");
        admin.commit();
      }
    }
    assertThat(alice.receipts()).containsExactly(accepted(before));
    assertThat(messages.find(during)).isEmpty();
  }

  /** The pool drops a connection for this state (0A000), so the rollback fails here as well. */
  @Test
  void lastingFaultThatCostsTheConnection_connectionClosesWith1011() throws Exception {
    Alice alice = connectAlice();
    try (var admin = admin();
        var statement = admin.createStatement()) {
      admin.setAutoCommit(true);
      statement.execute(
          "CREATE FUNCTION not_supported() RETURNS trigger LANGUAGE plpgsql AS"
              + " $$BEGIN RAISE EXCEPTION 'no' USING ERRCODE = '0A000'; END$$");
      try {
        statement.execute(
            "CREATE TRIGGER not_supported BEFORE INSERT ON encrypted_message"
                + " FOR EACH ROW EXECUTE FUNCTION not_supported()");
        alice.send(during.value());

        assertThat(alice.awaitClose()).isEqualTo(CloseStatus.SERVER_ERROR.getCode());
      } finally {
        statement.execute("DROP FUNCTION not_supported() CASCADE");
      }
    }
    assertThat(alice.receipts()).isEmpty();
  }

  @Test
  void databaseDown_restAnswers503_andKeysComeAgainAfterwards(CapturedOutput output)
      throws Exception {
    String token = Tokens.accessToken(issuerUri(), "alice");
    String keys = "/v1/keys/" + Tokens.subject(token);
    publishKeys(token);
    assertThat(call(token, "GET", keys, "").join().statusCode()).isEqualTo(200);

    docker.stopContainerCmd(DATABASE.getContainerId()).exec();
    try {
      assertUnavailable(call(token, "GET", keys, "").join(), token, "/v1/keys/{sub}", output);

      // From here the pool has not even a broken connection.
      pool.unwrap(HikariDataSource.class).getHikariPoolMXBean().softEvictConnections();
      var saved = "{\"deviceId\":1,\"messageIds\":[\"%s\"]}".formatted(UUID.randomUUID());
      var answers =
          List.of(
              call(token, "GET", keys, ""),
              call(token, "PUT", "/v1/keys", bundle()),
              call(token, "GET", "/v1/messages", ""),
              call(token, "POST", "/v1/messages/saved", saved));
      assertUnavailable(answers.get(0).join(), token, "/v1/keys/{sub}", output);
      assertUnavailable(answers.get(1).join(), token, "/v1/keys", output);
      assertUnavailable(answers.get(2).join(), token, "/v1/messages", output);
      assertUnavailable(answers.get(3).join(), token, "/v1/messages/saved", output);
    } finally {
      docker.startContainerCmd(DATABASE.getContainerId()).exec();
      awaitDatabaseAnswers();
    }

    var again = call(token, "GET", keys, "").join();
    assertThat(again.statusCode()).isEqualTo(200);
    // The first fetch took key 1, and the failed ones none.
    assertThat(json.readTree(again.body()).at("/data/oneTimePreKey/keyId").asInt()).isEqualTo(2);
  }

  /** The prekey is claimed and not committed yet when the connection goes. */
  @Test
  void connectionLostWhileFetchingKeys_answers503_andConsumesNoPreKey(CapturedOutput output)
      throws Exception {
    String token = Tokens.accessToken(issuerUri(), "alice");
    String keys = "/v1/keys/" + Tokens.subject(token);
    publishKeys(token);
    try (var admin = admin();
        var statement = admin.createStatement()) {
      admin.setAutoCommit(true);
      statement.execute("SELECT pg_advisory_lock(1)");
      afterEachClaim(statement, "PERFORM pg_advisory_xact_lock(1); RETURN NULL;");
      try {
        var fetching = call(token, "GET", keys, "");
        endConnectionWaitingIn("UPDATE one_time_prekey%", statement);

        assertUnavailable(fetching.join(), token, "/v1/keys/{sub}", output);
      } finally {
        statement.execute("DROP FUNCTION after_claim() CASCADE");
      }
    }

    var again = call(token, "GET", keys, "").join();
    assertThat(json.readTree(again.body()).at("/data/oneTimePreKey/keyId").asInt()).isEqualTo(1);
  }

  @Test
  void missingRight_keysAnswer500_andTheLogNamesNobody(CapturedOutput output) throws Exception {
    String token = Tokens.accessToken(issuerUri(), "alice");
    publishKeys(token);
    try (var admin = admin();
        var statement = admin.createStatement()) {
      admin.setAutoCommit(true);
      statement.execute("REVOKE UPDATE ON one_time_prekey FROM cloak_app");
      try {
        assertUnexpected(call(token, "GET", "/v1/keys/" + Tokens.subject(token), "").join());
        assertThat(output.getAll())
            .contains("Unexpected error on GET /v1/keys/{sub}")
            .doesNotContain("/v1/keys/" + Tokens.subject(token));
      } finally {
        statement.execute("GRANT UPDATE ON one_time_prekey TO cloak_app");
      }
    }
  }

  /** The pool drops the connection for this state, so the rollback fails as in an outage. */
  @Test
  void lastingFaultThatCostsTheConnection_keysAnswer500() throws Exception {
    String token = Tokens.accessToken(issuerUri(), "alice");
    publishKeys(token);
    try (var admin = admin();
        var statement = admin.createStatement()) {
      admin.setAutoCommit(true);
      afterEachClaim(statement, "RAISE EXCEPTION 'no' USING ERRCODE = '0A000';");
      try {
        assertUnexpected(call(token, "GET", "/v1/keys/" + Tokens.subject(token), "").join());
      } finally {
        statement.execute("DROP FUNCTION after_claim() CASCADE");
      }
    }
  }

  private CompletableFuture<HttpResponse<String>> call(
      String token, String method, String path, String body) {
    var request =
        HttpRequest.newBuilder(URI.create("http://localhost:" + port + path))
            .header("Authorization", "Bearer " + token)
            .header("Content-Type", "application/json")
            .timeout(PATIENCE)
            .method(method, BodyPublishers.ofString(body))
            .build();
    return http.sendAsync(request, BodyHandlers.ofString());
  }

  private void publishKeys(String token) {
    assertThat(call(token, "PUT", "/v1/keys", bundle()).join().statusCode()).isEqualTo(204);
  }

  /** Device 1 with the one-time prekeys 1 and 2. */
  private static String bundle() {
    String key = base64(33, 0x05);
    return """
        { "registrationId": 1, "deviceId": 1, "identityKey": "%1$s",
          "signedPreKey": { "keyId": 1, "publicKey": "%1$s", "signature": "%2$s" },
          "kyberPreKey": { "keyId": 1, "publicKey": "%3$s", "signature": "%2$s" },
          "oneTimePreKeys": [
            { "keyId": 1, "publicKey": "%1$s" }, { "keyId": 2, "publicKey": "%1$s" } ] }
        """
        .formatted(key, base64(64, 1), base64(1569, 8));
  }

  private static String base64(int length, int firstByte) {
    byte[] bytes = new byte[length];
    bytes[0] = (byte) firstByte;
    return Base64.getEncoder().encodeToString(bytes);
  }

  /** Runs PL/pgSQL each time a one-time prekey has been claimed, in the same transaction. */
  private static void afterEachClaim(Statement statement, String body) throws SQLException {
    statement.execute(
        "CREATE FUNCTION after_claim() RETURNS trigger LANGUAGE plpgsql AS $$BEGIN "
            + body
            + " END$$");
    statement.execute(
        "CREATE TRIGGER after_claim AFTER UPDATE ON one_time_prekey"
            + " FOR EACH ROW EXECUTE FUNCTION after_claim()");
  }

  /** Ends the server's connection whose statement, like this pattern, waits for a lock. */
  private static void endConnectionWaitingIn(String statementPattern, Statement admin) {
    await()
        .atMost(RECEIPT_TIMEOUT)
        .pollInterval(Duration.ofMillis(20))
        .until(
            () -> {
              try (var ended =
                  admin.executeQuery(
                      "SELECT pg_terminate_backend(pid) FROM pg_stat_activity"
                          + " WHERE usename = 'cloak_app' AND wait_event_type = 'Lock'"
                          + " AND query ILIKE '%s'".formatted(statementPattern))) {
                return ended.next();
              }
            });
  }

  private void assertUnexpected(HttpResponse<String> response) {
    assertThat(response.statusCode()).isEqualTo(500);
    assertThat(json.readTree(response.body()).at("/errors/0/code").asString())
        .isEqualTo("INTERNAL_ERROR");
  }

  /** The envelope, and in the log one warning that names the route and nobody. */
  private void assertUnavailable(
      HttpResponse<String> response, String token, String route, CapturedOutput output) {
    assertThat(response.statusCode()).isEqualTo(503);
    var body = json.readTree(response.body());
    String traceId = body.path("traceId").asString();
    assertThat(traceId).isNotBlank();
    assertThat(body.path("data").isNull()).isTrue();
    assertThat(body.path("errors")).hasSize(1);
    assertThat(body.at("/errors/0/code").asString()).isEqualTo("DEPENDENCY_UNAVAILABLE");
    // Not the pool's: it logs each connection it finds broken, once and with a stack trace.
    var logged =
        output
            .getAll()
            .lines()
            .filter(
                line -> line.contains(traceId) && !line.contains("\"logger\":\"com.zaxxer.hikari"))
            .toList();
    assertThat(logged)
        .noneMatch(line -> line.contains("stack_trace"))
        .noneMatch(line -> line.contains("one_time_prekey") || line.contains("SELECT "))
        .noneMatch(line -> line.contains(Tokens.subject(token)));
    assertThat(logged)
        .filteredOn(line -> line.contains("GlobalExceptionHandler"))
        .singleElement()
        .asString()
        .contains("\"WARN\"", " " + route + ":", "Exception, SQLState ");
  }

  /** The container's superuser, in a transaction. */
  private static Connection admin() throws SQLException {
    Connection admin =
        DriverManager.getConnection(
            DATABASE.getJdbcUrl(), DATABASE.getUsername(), DATABASE.getPassword());
    admin.setAutoCommit(false);
    return admin;
  }

  private static void lockMessages(Connection admin) throws SQLException {
    try (var statement = admin.createStatement()) {
      statement.execute("LOCK TABLE encrypted_message IN ACCESS EXCLUSIVE MODE");
    }
  }

  /** The session of each failure logged. */
  private static List<String> failedSessions(CapturedOutput output) {
    return Pattern.compile("Closing session due to exception for \\w+\\[id=([\\w-]+)")
        .matcher(output.getAll())
        .results()
        .map(failure -> failure.group(1))
        .toList();
  }

  private static String accepted(MessageId id) {
    return id.value() + " accepted";
  }

  /** The JDK's client: it reports the close code as sent, and Tomcat's does not for every code. */
  private Alice connectAlice() {
    String token = Tokens.accessToken(issuerUri(), "alice");
    String sub = Tokens.subject(token);
    Set<String> earlier = serverSessions(sub);
    var receipts = new CopyOnWriteArrayList<String>();
    var closed = new CompletableFuture<Integer>();
    var listener =
        new WebSocket.Listener() {
          private final StringBuilder text = new StringBuilder();

          @Override
          public CompletionStage<?> onText(WebSocket socket, CharSequence part, boolean last) {
            text.append(part);
            if (last) {
              var frame = json.readTree(text.toString());
              receipts.add(
                  frame.path("messageId").asString() + " " + frame.path("outcome").asString());
              text.setLength(0);
            }
            return WebSocket.Listener.super.onText(socket, part, last);
          }

          @Override
          public CompletionStage<?> onClose(WebSocket socket, int code, String reason) {
            closed.complete(code);
            return new CompletableFuture<>(); // never done: a test may still be sending
          }
        };
    WebSocket socket =
        http.newWebSocketBuilder()
            .header("Authorization", "Bearer " + token)
            .buildAsync(URI.create("ws://localhost:" + port + "/ws"), listener)
            .orTimeout(30, TimeUnit.SECONDS)
            .join();
    sockets.add(socket);
    await().atMost(PATIENCE).until(() -> !earlier.containsAll(serverSessions(sub)));
    String serverSession =
        serverSessions(sub).stream().filter(id -> !earlier.contains(id)).findFirst().orElseThrow();
    return new Alice(sub, recipient, serverSession, socket, receipts, closed);
  }

  /** The ids the server knows a user's connections by. */
  private Set<String> serverSessions(String sub) {
    return sessions.sessionsFor(sub).stream()
        .map(WebSocketSession::getId)
        .collect(Collectors.toSet());
  }

  /** A connection of Alice's, with what came back on it: {@code "<messageId> <outcome>"}. */
  private record Alice(
      String sub,
      String recipient,
      String serverSession,
      WebSocket socket,
      List<String> receipts,
      CompletableFuture<Integer> closed) {

    void send(String id) {
      sendFrame(id, ConversationId.canonical(sub, recipient));
    }

    void sendInvalid(String id) {
      sendFrame(id, "0".repeat(64));
    }

    private void sendFrame(String id, String conversationId) {
      String frame =
          ("{\"messageId\":\"%s\",\"toSub\":\"%s\",\"toDeviceId\":1,\"fromDeviceId\":1,"
                  + "\"messageType\":3,\"conversationId\":\"%s\",\"ciphertext\":\"AQID\"}")
              .formatted(id, recipient, conversationId);
      socket.sendText(frame, true).orTimeout(30, TimeUnit.SECONDS).join();
    }

    void awaitReceipts(String... expected) {
      await().atMost(PATIENCE).untilAsserted(() -> assertThat(receipts).containsExactly(expected));
    }

    int awaitClose() throws Exception {
      return closed.get(RECEIPT_TIMEOUT.toMillis(), TimeUnit.MILLISECONDS);
    }
  }

  private boolean isPaused() {
    var state = docker.inspectContainerCmd(DATABASE.getContainerId()).exec().getState();
    return Boolean.TRUE.equals(state.getPaused());
  }

  private void awaitDatabaseAnswers() {
    await()
        .atMost(PATIENCE)
        .ignoreExceptions()
        .until(() -> jdbc.queryForObject("SELECT 1", Integer.class) == 1);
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
    publisher.publish(new OutboxEntry(1, messageId, recipient, 1, null)).get(30, TimeUnit.SECONDS);
  }

  private void awaitDelivered(MessageId messageId) {
    await()
        .atMost(PATIENCE)
        .until(() -> frames.stream().anyMatch(frame -> frame.contains(messageId.value())));
  }

  private double oldestAge() {
    return meters.get("cloak.outbox.oldest.age").gauge().value();
  }

  private static int freePort() {
    try (var socket = new ServerSocket(0)) {
      return socket.getLocalPort();
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
  }
}
