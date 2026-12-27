package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.awaitility.Awaitility.await;
import static org.mockito.Mockito.clearInvocations;
import static org.mockito.Mockito.timeout;
import static org.mockito.Mockito.verify;

import com.cloak.server.domain.device.DeviceKeyBundle;
import com.cloak.server.domain.device.KyberPreKey;
import com.cloak.server.domain.device.OneTimePreKey;
import com.cloak.server.domain.device.SignedPreKey;
import com.cloak.server.domain.message.Ciphertext;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.device.DeviceKeyRepositoryPort;
import com.cloak.server.port.output.device.RecipientKeyLockPort;
import com.cloak.server.port.output.message.MessageExpiryPort;
import com.cloak.server.port.output.message.MessageOutboxPort;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import com.cloak.server.port.output.message.SaveOutcome;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import com.cloak.server.usecase.ExpireMessagesUseCase;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.micrometer.core.instrument.MeterRegistry;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.SecureRandom;
import java.time.Duration;
import java.time.Instant;
import java.time.OffsetDateTime;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.locks.LockSupport;
import java.util.stream.IntStream;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Nested;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.context.ConfigurableApplicationContext;
import org.springframework.core.env.ConfigurableEnvironment;
import org.springframework.http.HttpHeaders;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.scheduling.config.FixedDelayTask;
import org.springframework.scheduling.config.ScheduledTask;
import org.springframework.scheduling.config.ScheduledTaskHolder;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.context.bean.override.convention.TestBean;
import org.springframework.test.context.bean.override.mockito.MockitoSpyBean;
import org.springframework.test.web.servlet.client.RestTestClient;
import org.springframework.transaction.support.TransactionTemplate;

/**
 * Messages nobody fetched are deleted after 30 days. The tests back-date rows and expire by hand:
 * no context's own job runs ({@link IntegrationTestBase}). Each has a user of its own.
 */
@TestPropertySource(properties = "cloak.messages.expiry-batch-size=2")
class MessageExpiryIntegrationTest extends IntegrationTestBase {

  private static final SecureRandom RANDOM = new SecureRandom();
  private static final ObjectMapper MAPPER = new ObjectMapper();
  private static final Path FIXTURE =
      Path.of("../docs/contracts/fixtures/slice3-message-history.json");

  private static final Duration RETENTION = Duration.ofDays(30);
  private static final Duration EXPIRED = RETENTION.plusMinutes(1);
  private static final Duration NOT_YET = RETENTION.minusHours(1);

  @LocalServerPort int port;
  @Autowired ExpireMessagesUseCase expireMessages;
  @Autowired MessageExpiryPort expiry;
  @Autowired MessageRepositoryPort messages;
  @Autowired MessageOutboxPort outbox;
  @Autowired DeviceKeyRepositoryPort devices;
  @Autowired RecipientKeyLockPort recipientKeys;
  @Autowired TransactionTemplate tx;
  @Autowired JdbcTemplate jdbc;
  @Autowired MeterRegistry meters;
  @Autowired ScheduledTaskHolder scheduledTasks;
  @Autowired ConfigurableEnvironment environment;

  private final String sender = "sender-" + UUID.randomUUID();
  private String userId;
  private String token;
  private String me;

  @BeforeEach
  void createCaller() {
    String username = "expiry-" + UUID.randomUUID();
    userId = createUser(username, Tokens.PASSWORD);
    token = Tokens.accessToken(issuerUri(), username);
    me = Tokens.subject(token);
  }

  @AfterEach
  void deleteCaller() {
    deleteUser(userId);
  }

  @Test
  @Tag("spec:message-history/old-message-is-deleted")
  void messageOlderThan30Days_isDeleted() {
    String old = seed(register(), EXPIRED);
    final double countedBefore = meters.get("cloak.messages.expired").counter().count();
    final long runsBefore = runs();

    int deleted = expireAll();

    assertThat(stored(old)).isFalse();
    assertThat(deleted).isPositive();
    assertThat(meters.get("cloak.messages.expired").counter().count())
        .isEqualTo(countedBefore + deleted);
    assertThat(runs()).isEqualTo(runsBefore + 1);
  }

  @Test
  @Tag("spec:message-history/newer-message-is-kept")
  void newerMessage_isKept() throws Exception {
    String newer = seed(register(), NOT_YET);

    expireAll();

    assertThat(ids(backlog(null, 50))).containsExactly(newer);
    assertThat(expiredAt()).isNull();
  }

  @Test
  @Tag("spec:message-history/backlog-tells-of-expired-messages")
  void backlog_givesTheTimeOfTheLatestExpiry() throws Exception {
    byte[] key = register();

    seed(key, EXPIRED);
    final Instant beforeFirst = databaseTime();
    expireAll();
    final Instant afterFirst = databaseTime();
    assertThat(expiredAt()).isBetween(beforeFirst, afterFirst);

    seed(null, EXPIRED);
    seed(key, NOT_YET);
    seed(key, NOT_YET);
    expireAll();
    Instant latest = expiredAt();
    assertThat(latest).isBetween(afterFirst, databaseTime());

    JsonNode firstPage = backlog(null, 1);
    String cursor = firstPage.get("messages").get(0).get("cursor").asText();
    assertThat(List.of(firstPage, backlog(cursor, 1)))
        .allSatisfy(
            page ->
                assertThat(page.get("messagesExpiredAt").asText()).isEqualTo(latest.toString()));
  }

  @Test
  @Tag("spec:message-history/no-expiry-is-reported-without-one")
  void noExpiry_reportsNull() throws Exception {
    register();
    String other = "other-" + UUID.randomUUID();
    seed(other, register(other), EXPIRED);
    expireAll();

    JsonNode page = backlog(null, 50);

    assertThat(page.has("messagesExpiredAt")).isTrue();
    assertThat(page.get("messagesExpiredAt").isNull()).isTrue();
    JsonNode fixture = MAPPER.readTree(Files.readString(FIXTURE)).get("data");
    assertThat(page.fieldNames())
        .toIterable()
        .containsExactlyInAnyOrderElementsOf(fixture::fieldNames);
  }

  @Test
  void callerWithoutDevice_reportsNull() throws Exception {
    String old = seed(null, EXPIRED);

    expireAll();

    assertThat(stored(old)).isFalse();
    assertThat(expiredAt()).isNull();
  }

  @Test
  @Tag("spec:message-history/expired-message-for-earlier-keys-is-not-reported")
  void expiredMessageForEarlierKeys_isNotReported() throws Exception {
    byte[] earlier = register();
    register();
    String old = seed(earlier, EXPIRED);

    expireAll();

    assertThat(stored(old)).isFalse();
    assertThat(expiredAt()).isNull();
  }

  @Test
  @Tag("spec:message-history/new-keys-clear-the-expiry-time")
  void newIdentityKey_clearsTheTime() throws Exception {
    byte[] key = register();
    seed(key, EXPIRED);
    expireAll();
    Instant time = expiredAt();
    assertThat(time).isNotNull();

    register(me, key);
    assertThat(expiredAt()).as("same key again").isEqualTo(time);

    register();
    assertThat(expiredAt()).as("new key").isNull();
  }

  @Test
  void moreThanOneBatch_isDeletedInOneRun() {
    byte[] key = register();
    List<String> old = IntStream.range(0, 5).mapToObj(i -> seed(key, EXPIRED)).toList();

    expireAll();

    assertThat(old).noneMatch(this::stored);
  }

  @Test
  void outboxRowOfAnExpiredMessage_goesWithIt() {
    String old = seed(register(), EXPIRED);
    // Not free yet, so that no publisher takes it.
    jdbc.update(
        "INSERT INTO message_outbox (message_id, available_at)"
            + " VALUES (?::uuid, now() + interval '1 hour')",
        old);

    expireAll();

    assertThat(
            jdbc.queryForObject(
                "SELECT count(*) FROM message_outbox WHERE message_id = ?::uuid",
                Integer.class,
                old))
        .isZero();
  }

  /** Two servers can end their batches in another order than they began them. */
  @Test
  void laterTime_isNotReplacedByAnEarlierOne() throws Exception {
    byte[] key = register();
    Instant later = databaseTime().plusSeconds(60);
    jdbc.update(
        "UPDATE device SET messages_expired_at = ?::timestamptz WHERE owner_sub = ?",
        later.toString(),
        me);
    seed(key, EXPIRED);

    expireAll();

    assertThat(expiredAt()).isEqualTo(later);
  }

  @Test
  void twoServersAtOnce_expireEverything() throws Exception {
    List<String> old =
        IntStream.range(0, 12)
            .mapToObj(
                i -> {
                  String recipient = "recipient-" + UUID.randomUUID();
                  return seed(recipient, register(recipient), EXPIRED);
                })
            .toList();

    var one = CompletableFuture.supplyAsync(this::expireAll);
    var two = CompletableFuture.supplyAsync(this::expireAll);

    assertThat(one.get(30, TimeUnit.SECONDS) + two.get(30, TimeUnit.SECONDS)).isGreaterThan(11);
    assertThat(old).noneMatch(this::stored);
  }

  /** The message was made for the key being replaced, so by then the device cannot open it. */
  @Test
  void expiryDuringRegistration_waits_andNotesNothing() throws Exception {
    String old = seed(register(), EXPIRED);

    CompletableFuture<Integer> expiring =
        tx.execute(
            status -> {
              register();
              var waiting = CompletableFuture.supplyAsync(this::expireAll);
              awaitBlockedBy(backendPid());
              return waiting;
            });

    expiring.get(10, TimeUnit.SECONDS);
    assertThat(stored(old)).isFalse();
    assertThat(expiredAt()).isNull();
  }

  @Test
  void registrationDuringExpiry_waits_andClearsTheTime() throws Exception {
    seed(register(), EXPIRED);

    CompletableFuture<byte[]> registering =
        tx.execute(
            status -> {
              expiry.expireBatch(RETENTION, 500);
              assertThat(notedAt()).as("noted, not committed").isNotNull();
              var waiting = CompletableFuture.supplyAsync(() -> register(me));
              awaitBlockedBy(backendPid());
              return waiting;
            });

    registering.get(10, TimeUnit.SECONDS);
    assertThat(expiredAt()).isNull();
  }

  /**
   * Storing a message locks its device, then the copy it finds. An expiry that locked them the
   * other way round would deadlock with it here.
   */
  @Test
  void repeatOfAnExpiringMessage_doesNotDeadlock() throws Exception {
    byte[] key = register();
    String id = seed(key, EXPIRED);

    SaveOutcome outcome = saveWhileExpiryWaits(message(id, key));

    assertThat(outcome).isEqualTo(SaveOutcome.ALREADY_STORED);
    assertThat(stored(id)).isFalse();
    assertThat(expiredAt()).isNotNull();
  }

  /** The new copy has the id of the one that was due, and is not due itself. */
  @Test
  void copyReplacedDuringExpiry_isKept() throws Exception {
    byte[] earlier = register();
    byte[] current = register();
    String id = seed(earlier, EXPIRED);

    SaveOutcome outcome = saveWhileExpiryWaits(message(id, current));

    assertThat(outcome).isEqualTo(SaveOutcome.STORED);
    assertThat(ids(backlog(null, 50))).containsExactly(id);
    assertThat(expiredAt()).isNull();
  }

  /** Stores the message as routing does, with an expiry waiting for its device. Ends both. */
  private SaveOutcome saveWhileExpiryWaits(Message message) throws Exception {
    var expiring = new CompletableFuture<Integer>();
    SaveOutcome outcome =
        tx.execute(
            status -> {
              assertThat(recipientKeys.lockIdentityKey(me, 1)).isPresent();
              expiring.completeAsync(this::expireAll);
              awaitBlockedBy(backendPid());
              return messages.save(message);
            });
    expiring.get(10, TimeUnit.SECONDS);
    return outcome;
  }

  /**
   * Whoever keeps a message locked goes first: the run neither waits for it nor goes round for
   * ever, and a message its device has confirmed is not one that was lost.
   */
  @Test
  void confirmationDuringExpiry_goesFirst_andNothingIsNoted() throws Exception {
    String id = seed(register(), EXPIRED);

    tx.executeWithoutResult(
        status -> {
          assertThat(messages.deleteSaved(me, 1, List.of(UUID.fromString(id)))).isEqualTo(1);
          assertThat(CompletableFuture.supplyAsync(this::expireAll))
              .succeedsWithin(Duration.ofSeconds(2)); // the confirmation is not committed yet
        });

    assertThat(stored(id)).isFalse();
    assertThat(expiredAt()).isNull();
  }

  @Test
  void sameKeyRegisteredDuringExpiry_keepsTheTime() throws Exception {
    byte[] key = register();
    seed(key, EXPIRED);

    whileOpen(() -> expiry.expireBatch(RETENTION, 500), () -> register(me, key));

    assertThat(expiredAt()).isNotNull();
  }

  @Test
  void expiryDuringRegistrationOfTheSameKey_notesTheTime() throws Exception {
    byte[] key = register();
    String old = seed(key, EXPIRED);

    whileOpen(() -> register(me, key), this::expireAll);

    assertThat(stored(old)).isFalse();
    assertThat(expiredAt()).isNotNull();
  }

  /** Runs {@code second} while the transaction of {@code first} is open, and ends both. */
  private void whileOpen(Runnable first, Runnable second) throws Exception {
    CompletableFuture<Void> running =
        tx.execute(
            status -> {
              first.run();
              int pid = backendPid();
              var overlapping = CompletableFuture.runAsync(second);
              await()
                  .pollInterval(Duration.ofMillis(50))
                  .atMost(Duration.ofSeconds(4))
                  .until(() -> overlapping.isDone() || isBlocking(pid));
              return overlapping;
            });
    running.get(10, TimeUnit.SECONDS);
  }

  @Test
  void job_isScheduledHourly() {
    FixedDelayTask job =
        scheduledTasks.getScheduledTasks().stream()
            .map(ScheduledTask::getTask)
            .filter(task -> task.toString().contains("ExpireMessagesJob"))
            .map(FixedDelayTask.class::cast)
            .findFirst()
            .orElseThrow();

    assertThat(job.getIntervalDuration()).isEqualTo(Duration.ofHours(1));
    // The tests hold the first run off, so the server's own setting is read from its file.
    assertThat(job.getInitialDelayDuration()).isEqualTo(Duration.ofDays(1));
    assertThat(environment.getPropertySources().stream())
        .filteredOn(source -> source.getName().contains("application.yml"))
        .singleElement()
        .satisfies(
            source -> {
              assertThat(source.getProperty("cloak.messages.expiry-initial-delay")).isEqualTo("1m");
              assertThat(source.getProperty("cloak.messages.retention")).isEqualTo("30d");
            });
  }

  /** A context of its own, closed afterwards: its job really runs, and one run never ends. */
  @Nested
  @DirtiesContext
  @TestPropertySource(
      properties = {
        "cloak.messages.expiry-initial-delay=100ms",
        "cloak.messages.expiry-delay=100ms"
      })
  class WhileTheJobRuns {

    private static final CountDownLatch STARTED = new CountDownLatch(1);
    private static final CompletableFuture<Integer> RELEASE = new CompletableFuture<>();

    @TestBean MessageExpiryPort slowExpiry;
    @MockitoSpyBean MessageOutboxPort polledOutbox;

    // Not a spy: the job may already be calling it while a test sets up its answer.
    static MessageExpiryPort slowExpiry() {
      return (retention, limit) -> {
        STARTED.countDown();
        return RELEASE.join();
      };
    }

    @Test
    void outboxIsStillPolled() throws Exception {
      try {
        assertThat(STARTED.await(5, TimeUnit.SECONDS)).isTrue();
        clearInvocations(polledOutbox);

        verify(polledOutbox, timeout(5_000).atLeast(2)).oldestAge();
      } finally {
        RELEASE.complete(0);
      }
    }
  }

  /** A context of its own, closed afterwards: its job always finds more to delete. */
  @Nested
  @DirtiesContext
  @TestPropertySource(
      properties = {
        "cloak.messages.expiry-initial-delay=100ms",
        "cloak.messages.expiry-delay=100ms"
      })
  class WhenTheServerStops {

    private static final AtomicInteger BATCHES = new AtomicInteger();

    @Autowired ConfigurableApplicationContext context;
    @TestBean MessageExpiryPort endlessExpiry;

    // Not a spy, for the same reason as above.
    static MessageExpiryPort endlessExpiry() {
      return (retention, limit) -> {
        BATCHES.incrementAndGet();
        LockSupport.parkNanos(Duration.ofMillis(20).toNanos());
        return 1;
      };
    }

    @Test
    void runEndsAfterItsBatch() {
      await().atMost(Duration.ofSeconds(5)).until(() -> BATCHES.get() >= 3);

      long start = System.nanoTime();
      context.stop(); // what closing does first, and waits 30 s for a job that goes on

      assertThat(Duration.ofNanos(System.nanoTime() - start)).isLessThan(Duration.ofSeconds(15));
      int batches = BATCHES.get();
      await()
          .during(Duration.ofMillis(500))
          .atMost(Duration.ofSeconds(2))
          .until(() -> BATCHES.get() == batches);
    }
  }

  private int expireAll() {
    return expireMessages.expireAll(() -> false);
  }

  private JsonNode backlog(String cursor, int limit) throws Exception {
    String uri = "/v1/messages?limit=" + limit + (cursor == null ? "" : "&cursor=" + cursor);
    String body =
        RestTestClient.bindToServer()
            .baseUrl("http://localhost:" + port)
            .build()
            .get()
            .uri(uri)
            .header(HttpHeaders.AUTHORIZATION, "Bearer " + token)
            .exchange()
            .expectStatus()
            .isOk()
            .expectBody(String.class)
            .returnResult()
            .getResponseBody();
    return MAPPER.readTree(body).get("data");
  }

  private static List<String> ids(JsonNode page) {
    return page.get("messages").findValuesAsText("messageId");
  }

  /** What the backlog tells the caller; null when it says null. */
  private Instant expiredAt() throws Exception {
    JsonNode time = backlog(null, 50).get("messagesExpiredAt");
    return time.isNull() ? null : Instant.parse(time.asText());
  }

  private OffsetDateTime notedAt() {
    return jdbc.queryForObject(
        "SELECT messages_expired_at FROM device WHERE owner_sub = ?", OffsetDateTime.class, me);
  }

  private Instant databaseTime() {
    return jdbc.queryForObject("SELECT clock_timestamp()", OffsetDateTime.class).toInstant();
  }

  private long runs() {
    return meters.find("cloak.messages.expire").timers().stream().mapToLong(t -> t.count()).sum();
  }

  private boolean stored(String id) {
    return messages.find(new MessageId(id)).isPresent();
  }

  private byte[] register() {
    return register(me);
  }

  /** Registers device 1 of {@code sub} with new keys and returns its identity key. */
  private byte[] register(String sub) {
    byte[] identityKey = randomKey();
    register(sub, identityKey);
    return identityKey;
  }

  private void register(String sub, byte[] identityKey) {
    devices.upsert(
        sub,
        DeviceKeyBundle.of(
            1,
            1,
            identityKey,
            new SignedPreKey(1, randomKey(), new byte[64]),
            new KyberPreKey(1, new byte[1569], new byte[64]),
            List.of(new OneTimePreKey(1, randomKey()))));
  }

  private static byte[] randomKey() {
    byte[] key = new byte[33];
    RANDOM.nextBytes(key);
    key[0] = 0x05;
    return key;
  }

  private String seed(byte[] recipientKey, Duration age) {
    return seed(me, recipientKey, age);
  }

  /** Stores a message made for {@code recipientKey}, or naming no key, and back-dates it. */
  private String seed(String recipient, byte[] recipientKey, Duration age) {
    String id = UUID.randomUUID().toString();
    messages.save(message(id, recipient, recipientKey));
    jdbc.update(
        "UPDATE encrypted_message SET created_at = now() - make_interval(secs => ?)"
            + " WHERE id = ?::uuid",
        (double) age.toSeconds(),
        id);
    return id;
  }

  private Message message(String id, byte[] recipientKey) {
    return message(id, me, recipientKey);
  }

  private Message message(String id, String recipient, byte[] recipientKey) {
    return Message.create(
        new MessageId(id),
        sender,
        recipient,
        ConversationId.canonical(sender, recipient),
        1,
        1,
        2,
        new Ciphertext(new byte[] {1, 2, 3}),
        recipientKey);
  }

  private int backendPid() {
    return jdbc.queryForObject("SELECT pg_backend_pid()", Integer.class);
  }

  /** Waits until another connection waits for a lock that {@code pid} holds. */
  private void awaitBlockedBy(int pid) {
    await()
        .pollInterval(Duration.ofMillis(50))
        .atMost(Duration.ofSeconds(4))
        .until(() -> isBlocking(pid));
  }

  private boolean isBlocking(int pid) {
    return jdbc.queryForObject(
            "SELECT count(*) FROM pg_stat_activity WHERE ? = ANY (pg_blocking_pids(pid))",
            Integer.class,
            pid)
        > 0;
  }
}
