package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.awaitility.Awaitility.await;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.mock;

import com.cloak.server.adapter.output.kafka.message.OutboundEnvelope;
import com.cloak.server.domain.device.DeviceKeyBundle;
import com.cloak.server.domain.device.KyberPreKey;
import com.cloak.server.domain.device.OneTimePreKey;
import com.cloak.server.domain.device.SignedPreKey;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.device.DeviceKeyRepositoryPort;
import com.cloak.server.port.output.device.RecipientKeyLockPort;
import com.cloak.server.port.output.message.MessageOutboxPort;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import com.cloak.server.port.output.message.SaveOutcome;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.usecase.InvalidFrameException;
import com.cloak.server.usecase.RouteMessageCommand;
import com.cloak.server.usecase.RouteMessageUseCase;
import com.cloak.server.usecase.RouteOutcome;
import io.confluent.kafka.serializers.KafkaAvroDeserializer;
import io.confluent.kafka.serializers.KafkaAvroDeserializerConfig;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.simple.SimpleMeterRegistry;
import java.security.SecureRandom;
import java.time.Duration;
import java.time.OffsetDateTime;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.Map;
import java.util.Optional;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.apache.kafka.clients.consumer.ConsumerConfig;
import org.apache.kafka.clients.consumer.KafkaConsumer;
import org.apache.kafka.common.serialization.ByteArrayDeserializer;
import org.apache.kafka.common.serialization.StringDeserializer;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.transaction.support.TransactionSynchronizationManager;
import org.springframework.transaction.support.TransactionTemplate;

/** A message that names a key the recipient has replaced is refused: nobody could open it. */
@ExtendWith(OutputCaptureExtension.class)
class OutdatedRecipientKeysIntegrationTest extends IntegrationTestBase {

  private static final SecureRandom RANDOM = new SecureRandom();

  @Autowired RouteMessageUseCase useCase;
  @Autowired MessageRepositoryPort repository;
  @Autowired MessageOutboxPort outbox;
  @Autowired DeviceKeyRepositoryPort devices;
  @Autowired RecipientKeyLockPort recipientKeys;
  @Autowired TransactionTemplate tx;
  @Autowired JdbcTemplate jdbc;
  @Autowired MeterRegistry meters;

  private final String sender = "sender-" + UUID.randomUUID();
  private final String recipient = "recipient-" + UUID.randomUUID();

  @Test
  @Tag("spec:messaging/message-for-replaced-keys-is-refused")
  void replacedKey_isRefused_andNothingIsStoredOrPublished() {
    byte[] earlier = register(recipient);
    register(recipient);
    var id = UUID.randomUUID().toString();
    double refusedBefore = count("cloak.messages.refused");
    double routedBefore = count("cloak.messages.routed");

    var outcomes = route(id, earlier);

    assertThat(outcomes).containsExactly(RouteOutcome.RECIPIENT_KEYS_CHANGED);
    assertThat(count("cloak.messages.refused")).isEqualTo(refusedBefore + 1);
    assertThat(count("cloak.messages.routed")).isEqualTo(routedBefore);
    assertThat(repository.find(new MessageId(id))).isEmpty();
    // Records of one recipient share a partition: once a later one is read, an earlier one would
    // be.
    var later = UUID.randomUUID().toString();
    route(later, null);
    assertThat(publishedIdsUpTo(later)).doesNotContain(id);
  }

  @Test
  void refusal_isLoggedByMessageIdOnly(CapturedOutput output) {
    byte[] earlier = register(recipient);
    register(recipient);
    var id = UUID.randomUUID().toString();

    route(id, earlier);

    assertThat(output.getAll().lines().filter(line -> line.contains(id)))
        .singleElement()
        .asString()
        .contains("INFO", "Refused message " + id + ": recipient keys changed")
        .doesNotContain(sender, recipient, Base64.getEncoder().encodeToString(earlier));
  }

  @Test
  @Tag("spec:messaging/message-for-current-keys-is-accepted")
  void currentKey_isStoredWithTheKey_andPublished() {
    register(recipient);
    byte[] current = register(recipient);
    var id = UUID.randomUUID().toString();

    var outcomes = route(id, current);

    assertThat(outcomes).containsExactly(RouteOutcome.ACCEPTED);
    assertThat(storedKey(id)).containsExactly(current);
    assertThat(publishedIdsUpTo(id)).contains(id);
  }

  @Test
  @Tag("spec:messaging/message-naming-no-key-is-accepted")
  void noKey_isStored_andPublished() {
    register(recipient);
    register(recipient);
    var id = UUID.randomUUID().toString();

    var outcomes = route(id, null);

    assertThat(outcomes).containsExactly(RouteOutcome.ACCEPTED);
    assertThat(repository.find(new MessageId(id))).isPresent();
    assertThat(storedKey(id)).isNull();
    assertThat(publishedIdsUpTo(id)).contains(id);
  }

  @Test
  void recipientWithoutDevice_namedKey_isRefused() {
    var id = UUID.randomUUID().toString();

    var outcomes = route(id, randomKey());

    assertThat(outcomes).containsExactly(RouteOutcome.RECIPIENT_KEYS_CHANGED);
    assertThat(repository.find(new MessageId(id))).isEmpty();
  }

  @Test
  @Tag("spec:messaging/registration-racing-a-message")
  void registrationDuringRouting_waits_andTheMessageKeepsTheOldKey() throws Exception {
    byte[] old = register(recipient);
    var id = UUID.randomUUID().toString();
    var holderPid = new CompletableFuture<Integer>();
    var release = new CountDownLatch(1);
    // The real adapters, with the save held open so the routing transaction stays after the lock.
    MessageRepositoryPort heldRepository =
        new MessageRepositoryPort() {
          @Override
          public SaveOutcome save(Message message) {
            holderPid.complete(jdbc.queryForObject("select pg_backend_pid()", Integer.class));
            awaitUninterrupted(release);
            return repository.save(message);
          }

          @Override
          public Optional<Message> find(MessageId messageId) {
            return repository.find(messageId);
          }

          @Override
          public Optional<Message> findDeliverable(MessageId messageId) {
            return repository.findDeliverable(messageId);
          }

          @Override
          public int deleteSaved(String recipientSub, int deviceId, List<UUID> ids) {
            return repository.deleteSaved(recipientSub, deviceId, ids);
          }
        };
    var held = useCaseWith(heldRepository, outbox);
    var outcomes = new ArrayList<RouteOutcome>();

    var routing = CompletableFuture.runAsync(() -> held.route(command(id, old), outcomes::add));
    CompletableFuture<byte[]> registering;
    try {
      int holder = holderPid.get(10, TimeUnit.SECONDS);
      registering = CompletableFuture.supplyAsync(() -> register(recipient));
      awaitBlockedBy(holder);
      assertThat(registering).isNotDone();
    } finally {
      release.countDown();
    }
    routing.get(10, TimeUnit.SECONDS);
    byte[] replacement = registering.get(10, TimeUnit.SECONDS);

    assertThat(outcomes).containsExactly(RouteOutcome.ACCEPTED);
    assertThat(storedKey(id)).containsExactly(old);
    assertThat(currentKey(recipient)).containsExactly(replacement);
  }

  @Test
  @Tag("spec:messaging/registration-racing-a-message")
  void routingDuringRegistration_waits_andTheOldKeyIsRefused() throws Exception {
    byte[] old = register(recipient);
    var id = UUID.randomUUID().toString();
    var holderPid = new CompletableFuture<Integer>();
    var release = new CountDownLatch(1);
    var outcomes = new ArrayList<RouteOutcome>();

    // The upsert joins this transaction, so the device row stays locked until the release.
    var registering =
        CompletableFuture.runAsync(
            () ->
                tx.executeWithoutResult(
                    status -> {
                      register(recipient);
                      holderPid.complete(
                          jdbc.queryForObject("select pg_backend_pid()", Integer.class));
                      awaitUninterrupted(release);
                    }));
    CompletableFuture<Void> routing;
    try {
      int holder = holderPid.get(10, TimeUnit.SECONDS);
      routing = CompletableFuture.runAsync(() -> useCase.route(command(id, old), outcomes::add));
      awaitBlockedBy(holder);
      assertThat(routing).isNotDone();
    } finally {
      release.countDown();
    }
    registering.get(10, TimeUnit.SECONDS);
    routing.get(10, TimeUnit.SECONDS);

    assertThat(outcomes).containsExactly(RouteOutcome.RECIPIENT_KEYS_CHANGED);
    assertThat(repository.find(new MessageId(id))).isEmpty();
  }

  /**
   * The backlog withholds rows younger than 3 s, so that none can turn up behind a client's cursor.
   * That holds only if the time spent waiting for locks does not count.
   */
  @Test
  void messageStoredAfterWaitingForLock_isStampedAfterTheWait() throws Exception {
    byte[] key = register(recipient);
    var id = UUID.randomUUID().toString();
    var holderPid = new CompletableFuture<Integer>();
    var release = new CountDownLatch(1);
    var holding =
        CompletableFuture.runAsync(
            () ->
                tx.executeWithoutResult(
                    status -> {
                      jdbc.queryForList(
                          "select id from device where owner_sub = ? for update", recipient);
                      holderPid.complete(
                          jdbc.queryForObject("select pg_backend_pid()", Integer.class));
                      awaitUninterrupted(release);
                    }));
    CompletableFuture<List<RouteOutcome>> routing;
    OffsetDateTime stillWaiting;
    try {
      int holder = holderPid.get(10, TimeUnit.SECONDS);
      routing = CompletableFuture.supplyAsync(() -> route(id, key));
      awaitBlockedBy(holder);
      stillWaiting = jdbc.queryForObject("select clock_timestamp()", OffsetDateTime.class);
    } finally {
      release.countDown();
    }
    holding.get(10, TimeUnit.SECONDS);

    assertThat(routing.get(10, TimeUnit.SECONDS)).containsExactly(RouteOutcome.ACCEPTED);
    assertThat(
            jdbc.queryForObject(
                "select created_at from encrypted_message where id = ?::uuid",
                OffsetDateTime.class,
                id))
        .isAfter(stillWaiting);
  }

  @Test
  void idThatIsNotUuid_withReplacedKey_failsAsAnyBadIdDoes() {
    byte[] earlier = register(recipient);
    register(recipient);
    var outcomes = new ArrayList<RouteOutcome>();
    double refusedBefore = count("cloak.messages.refused");

    // Not an InvalidFrameException: the handler lets this one close the connection.
    assertThatThrownBy(() -> useCase.route(command("not-a-uuid", earlier), outcomes::add))
        .isExactlyInstanceOf(IllegalArgumentException.class)
        .hasMessage("messageId is not a UUID")
        .hasNoCause();

    assertThat(outcomes).isEmpty();
    assertThat(count("cloak.messages.refused")).isEqualTo(refusedBefore);
  }

  @Test
  void receipt_isSentOnceMessageAndOutboxRowAreStored_andItsFailureIsOnlyLogged(
      CapturedOutput output) {
    var steps = new ArrayList<String>();
    MessageRepositoryPort orderedStore =
        new MessageRepositoryPort() {
          @Override
          public SaveOutcome save(Message message) {
            steps.add("store");
            return SaveOutcome.STORED;
          }

          @Override
          public Optional<Message> find(MessageId messageId) {
            return Optional.empty();
          }

          @Override
          public Optional<Message> findDeliverable(MessageId messageId) {
            return Optional.empty();
          }

          @Override
          public int deleteSaved(String recipientSub, int deviceId, List<UUID> ids) {
            return 0;
          }
        };
    MessageOutboxPort orderedOutbox = mock(MessageOutboxPort.class);
    doAnswer(
            add ->
                steps.add(
                    TransactionSynchronizationManager.isActualTransactionActive()
                        ? "outbox row"
                        : "outbox row outside the transaction"))
        .when(orderedOutbox)
        .add(any());
    var fake = useCaseWith(orderedStore, orderedOutbox);
    var receipts = new AtomicInteger();
    var id = UUID.randomUUID().toString();

    assertThatCode(
            () ->
                fake.route(
                    command(id, null),
                    outcome -> {
                      receipts.incrementAndGet();
                      steps.add(
                          TransactionSynchronizationManager.isActualTransactionActive()
                              ? "receipt inside the transaction"
                              : "receipt " + outcome);
                      throw new IllegalStateException("socket closed");
                    }))
        .doesNotThrowAnyException();

    assertThat(steps).containsExactly("store", "outbox row", "receipt ACCEPTED");
    assertThat(receipts).hasValue(1);
    assertThat(output.getAll().lines().filter(line -> line.contains("Receipt not sent")))
        .singleElement()
        .asString()
        .contains(id, "ACCEPTED", IllegalStateException.class.getName())
        .doesNotContain("socket closed", sender, recipient);
  }

  @Test
  void wrongLengthKey_throwsInvalidFrame() {
    for (int length : new int[] {32, 34}) {
      var id = UUID.randomUUID().toString();
      var outcomes = new ArrayList<RouteOutcome>();

      assertThatThrownBy(() -> useCase.route(command(id, new byte[length]), outcomes::add))
          .isInstanceOf(InvalidFrameException.class);

      assertThat(outcomes).isEmpty();
      assertThat(repository.find(new MessageId(id))).isEmpty();
    }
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

  private double count(String counter) {
    return meters.get(counter).counter().count();
  }

  private RouteMessageUseCase useCaseWith(
      MessageRepositoryPort store, MessageOutboxPort outboxRows) {
    return new RouteMessageUseCase(store, outboxRows, recipientKeys, tx, new SimpleMeterRegistry());
  }

  private RouteMessageCommand command(String id, byte[] recipientKey) {
    return new RouteMessageCommand(
        id,
        sender,
        recipient,
        ConversationId.canonical(sender, recipient),
        1,
        1,
        2,
        new byte[] {1, 2, 3},
        recipientKey);
  }

  private List<RouteOutcome> route(String id, byte[] recipientKey) {
    var outcomes = new ArrayList<RouteOutcome>();
    useCase.route(command(id, recipientKey), outcomes::add);
    return outcomes;
  }

  /** Registers device 1 of {@code sub} with new keys and returns its identity key. */
  private byte[] register(String sub) {
    byte[] identityKey = randomKey();
    devices.upsert(
        sub,
        DeviceKeyBundle.of(
            1,
            1,
            identityKey,
            new SignedPreKey(1, randomKey(), new byte[64]),
            new KyberPreKey(1, new byte[1569], new byte[64]),
            List.of(new OneTimePreKey(1, randomKey()))));
    return identityKey;
  }

  private static byte[] randomKey() {
    byte[] key = new byte[33];
    RANDOM.nextBytes(key);
    key[0] = 0x05;
    return key;
  }

  private byte[] storedKey(String id) {
    return jdbc.queryForObject(
        "select recipient_identity_key from encrypted_message where id = ?::uuid",
        byte[].class,
        id);
  }

  private byte[] currentKey(String sub) {
    return jdbc.queryForObject(
        "select public_key from device where owner_sub = ?", byte[].class, sub);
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

  /**
   * Ids published for this test's recipient, read until {@code lastId} has arrived. Decodes only
   * those: other tests put undecodable records on the topic.
   */
  private List<String> publishedIdsUpTo(String lastId) {
    var props =
        Map.<String, Object>of(
            ConsumerConfig.BOOTSTRAP_SERVERS_CONFIG,
            kafkaBootstrapServers(),
            ConsumerConfig.GROUP_ID_CONFIG,
            "outdated-keys-" + UUID.randomUUID(),
            ConsumerConfig.AUTO_OFFSET_RESET_CONFIG,
            "earliest",
            "schema.registry.url",
            schemaRegistryUrl(),
            KafkaAvroDeserializerConfig.SPECIFIC_AVRO_READER_CONFIG,
            true);
    var valueDeserializer = new KafkaAvroDeserializer();
    valueDeserializer.configure(props, false);
    var ids = new ArrayList<String>();
    try (var consumer =
        new KafkaConsumer<>(props, new StringDeserializer(), new ByteArrayDeserializer())) {
      consumer.subscribe(List.of("cloak.messages.outbound"));
      await()
          .atMost(Duration.ofSeconds(100)) // another context's publisher may hold a row for 60 s
          .until(
              () -> {
                consumer
                    .poll(Duration.ofMillis(500))
                    .forEach(
                        r -> {
                          if (recipient.equals(r.key())) {
                            var envelope =
                                (OutboundEnvelope)
                                    valueDeserializer.deserialize(r.topic(), r.value());
                            ids.add(envelope.getMessageId().toString());
                          }
                        });
                return ids.contains(lastId);
              });
    }
    return ids;
  }
}
