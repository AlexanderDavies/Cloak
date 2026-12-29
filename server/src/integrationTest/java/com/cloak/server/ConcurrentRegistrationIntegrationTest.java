package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.awaitility.Awaitility.await;

import com.cloak.server.domain.device.DeviceKeyBundle;
import com.cloak.server.domain.device.KyberPreKey;
import com.cloak.server.domain.device.OneTimePreKey;
import com.cloak.server.domain.device.SignedPreKey;
import com.cloak.server.port.output.device.DeviceKeyRepositoryPort;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import java.security.SecureRandom;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Base64;
import java.util.HexFormat;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.web.servlet.client.RestTestClient;
import org.springframework.transaction.support.TransactionTemplate;

/**
 * Two registrations of one device at the same moment: one is stored whole, the other is told so. A
 * third transaction holds the race open until both have read the device. Each test has a user of
 * its own.
 */
@ExtendWith(OutputCaptureExtension.class)
class ConcurrentRegistrationIntegrationTest extends IntegrationTestBase {

  private static final SecureRandom RANDOM = new SecureRandom();
  private static final String CONFLICT_MESSAGE =
      "Another registration of this device was in progress. Please try again.";

  @LocalServerPort int port;
  @Autowired DeviceKeyRepositoryPort devices;
  @Autowired TransactionTemplate tx;
  @Autowired JdbcTemplate jdbc;

  private String userId;
  private String token;
  private String me;
  private long versionBeforeRace;

  @BeforeEach
  void createCaller() {
    String username = "registration-" + UUID.randomUUID();
    userId = createUser(username, Tokens.PASSWORD);
    token = Tokens.accessToken(issuerUri(), username);
    me = Tokens.subject(token);
  }

  @AfterEach
  void deleteCaller() {
    deleteUser(userId);
  }

  @Test
  @Tag("spec:device-keys/bundles-published-at-the-same-moment-do-not-mix")
  void twoBundlesAtOnce_oneIsStoredWhole_theOtherGets409(CapturedOutput output) throws Exception {
    assertThat(publish(Bundle.random(1)).status()).isEqualTo(204);
    var first = Bundle.random(1);
    var second = Bundle.random(2);

    var answers = publishBothBehind(this::lockDevice, first, second);

    assertOneStoredWholeAndTheOtherRefused(answers);
    assertThat(version()).isGreaterThan(versionBeforeRace);
    assertThat(output.getAll())
        .doesNotContain(me, first.identityKey(), second.identityKey())
        .doesNotContain(first.identityKeyHex(), second.identityKeyHex());
  }

  /** The device's own columns do not change here, so only the version tells the two apart. */
  @Test
  void twoBundlesOfOneIdentityAtOnce_oneIsStoredWhole_theOtherGets409() throws Exception {
    var stored = Bundle.random(1);
    assertThat(publish(stored).status()).isEqualTo(204);

    var answers =
        publishBothBehind(
            this::lockDevice,
            Bundle.random(1).withIdentityKey(stored.identityKey()),
            Bundle.random(2).withIdentityKey(stored.identityKey()));

    assertOneStoredWholeAndTheOtherRefused(answers);
  }

  @Test
  void twoFirstBundlesAtOnce_oneIsStored_theOtherGets409() throws Exception {
    // A registration that will be rolled back: both wait for it, and neither has seen a device.
    var answers =
        publishBothBehind(
            () -> devices.upsert(me, Bundle.random(1).toDomain()),
            Bundle.random(1),
            Bundle.random(2));

    assertOneStoredWholeAndTheOtherRefused(answers);
  }

  /** A client that repeats its first request too early also breaks the unique public_key. */
  @Test
  void sameFirstBundleTwiceAtOnce_theOtherGets409() throws Exception {
    var bundle = Bundle.random(1);

    CompletableFuture<Answer> repeating =
        tx.execute(
            status -> {
              devices.upsert(me, bundle.toDomain());
              var waiting = CompletableFuture.supplyAsync(() -> publish(bundle));
              awaitWaitingBehind(backendPid(), 1);
              return waiting;
            });

    assertRefused(repeating.get(10, TimeUnit.SECONDS));
    assertThat(stored()).isEqualTo(bundle.keys());
  }

  @Test
  void sameBundleAgain_raisesTheVersion() {
    var bundle = Bundle.random(1);
    assertThat(publish(bundle).status()).isEqualTo(204);
    long before = version();

    assertThat(publish(bundle).status()).isEqualTo(204);

    assertThat(version()).isGreaterThan(before);
    assertThat(stored()).isEqualTo(bundle.keys());
  }

  @Test
  void newDevice_hasTimeOrderedId() {
    assertThat(publish(Bundle.random(1)).status()).isEqualTo(204);

    UUID id = jdbc.queryForObject("select id from device where owner_sub = ?", UUID.class, me);
    assertThat(id.version()).isEqualTo(7);
  }

  @Test
  void deviceFromBeforeTheVersion_isUpdated() {
    var id = UUID.randomUUID();
    jdbc.update(
        "insert into device (id, owner_sub, public_key, algorithm, registration_id)"
            + " values (?, ?, ?, 'CURVE25519', 1)",
        id,
        me,
        Base64.getDecoder().decode(Bundle.random(1).identityKey()));
    assertThat(version()).isZero();
    var bundle = Bundle.random(1);

    assertThat(publish(bundle).status()).isEqualTo(204);

    assertThat(stored()).isEqualTo(bundle.keys());
    assertThat(version()).isPositive();
    assertThat(jdbc.queryForObject("select id from device where owner_sub = ?", UUID.class, me))
        .isEqualTo(id);
  }

  @Test
  void keyOfAnotherUsersDevice_isNotAnsweredAsConflict(CapturedOutput output) {
    var others = Bundle.random(1);
    devices.upsert("other-" + UUID.randomUUID(), others.toDomain());
    var taken = Bundle.random(1).withIdentityKey(others.identityKey());

    // For a new device, then for one that exists.
    assertInternalError(publish(taken));
    assertThat(jdbc.queryForList("select id from device where owner_sub = ?", me)).isEmpty();

    var mine = Bundle.random(1);
    assertThat(publish(mine).status()).isEqualTo(204);
    assertInternalError(publish(taken));
    assertThat(stored()).isEqualTo(mine.keys());

    assertThat(output.getAll())
        .contains("device_public_key_key")
        .doesNotContain(me, others.identityKey(), others.identityKeyHex());
  }

  @Test
  void registrationWaitingForAnExpiry_isStored() throws Exception {
    assertThat(publish(Bundle.random(1)).status()).isEqualTo(204);
    var bundle = Bundle.random(1);

    CompletableFuture<Answer> registering =
        tx.execute(
            status -> {
              jdbc.update("update device set messages_expired_at = now() where owner_sub = ?", me);
              var waiting = CompletableFuture.supplyAsync(() -> publish(bundle));
              awaitWaitingBehind(backendPid(), 1);
              return waiting;
            });

    assertThat(registering.get(10, TimeUnit.SECONDS).status()).isEqualTo(204);
    assertThat(stored()).isEqualTo(bundle.keys());
  }

  @Test
  void deviceLockedTooLong_isNotAnsweredAsConflict() {
    var mine = Bundle.random(1);
    assertThat(publish(mine).status()).isEqualTo(204);

    assertUnavailable(
        tx.execute(
            status -> {
              lockDevice();
              return publishElsewhere(Bundle.random(1));
            }));

    assertThat(stored()).isEqualTo(mine.keys());
  }

  /** The new identity key is written by then, and the signed and Kyber prekeys are gone. */
  @Test
  void failurePartWay_keepsTheOldBundleWhole() {
    var mine = Bundle.random(1);
    assertThat(publish(mine).status()).isEqualTo(204);
    long before = version();

    assertUnavailable(
        tx.execute(
            status -> {
              jdbc.queryForList(
                  "select o.key_id from one_time_prekey o join device d on d.id = o.device_id"
                      + " where d.owner_sub = ? for update of o",
                  me);
              return publishElsewhere(Bundle.random(5));
            }));

    assertThat(stored()).isEqualTo(mine.keys());
    assertThat(version()).isEqualTo(before);
  }

  /** Publishes both while {@code hold}'s transaction is open; it is rolled back once both wait. */
  private List<Answer> publishBothBehind(Runnable hold, Bundle first, Bundle second)
      throws Exception {
    versionBeforeRace = version();
    List<CompletableFuture<Answer>> racing =
        tx.execute(
            status -> {
              hold.run();
              var both =
                  List.of(
                      CompletableFuture.supplyAsync(() -> publish(first)),
                      CompletableFuture.supplyAsync(() -> publish(second)));
              awaitWaitingBehind(backendPid(), 2);
              status.setRollbackOnly();
              return both;
            });
    var answers = new ArrayList<Answer>();
    for (var answer : racing) {
      answers.add(answer.get(10, TimeUnit.SECONDS));
    }
    return answers;
  }

  private void assertOneStoredWholeAndTheOtherRefused(List<Answer> answers) {
    assertThat(answers).extracting(Answer::status).containsExactlyInAnyOrder(204, 409);
    for (Answer answer : answers) {
      if (answer.status() == 204) {
        assertThat(stored()).isEqualTo(answer.bundle().keys());
      } else {
        assertRefused(answer);
      }
    }
  }

  private void assertRefused(Answer answer) {
    assertThat(answer.status()).isEqualTo(409);
    assertThat(answer.body())
        .contains("\"code\":\"CONFLICT\"", "\"message\":\"" + CONFLICT_MESSAGE + "\"", "traceId")
        .doesNotContain(me, answer.bundle().identityKey());
  }

  private static void assertInternalError(Answer answer) {
    assertThat(answer.status()).isEqualTo(500);
    assertThat(answer.body()).contains("\"code\":\"INTERNAL_ERROR\"");
  }

  /** A lock that is not free in time may be free later. */
  private static void assertUnavailable(Answer answer) {
    assertThat(answer.status()).isEqualTo(503);
    assertThat(answer.body()).contains("\"code\":\"DEPENDENCY_UNAVAILABLE\"");
  }

  private Answer publish(Bundle bundle) {
    var result =
        RestTestClient.bindToServer()
            .baseUrl("http://localhost:" + port)
            .build()
            .put()
            .uri("/v1/keys")
            .header(HttpHeaders.AUTHORIZATION, "Bearer " + token)
            .contentType(MediaType.APPLICATION_JSON)
            .body(bundle.json())
            .exchange()
            .expectBody(String.class)
            .returnResult();
    return new Answer(bundle, result.getStatus().value(), result.getResponseBody());
  }

  /** On another thread, so that nothing of the caller's transaction can reach it. */
  private Answer publishElsewhere(Bundle bundle) {
    return CompletableFuture.supplyAsync(() -> publish(bundle))
        .orTimeout(10, TimeUnit.SECONDS)
        .join();
  }

  private void lockDevice() {
    jdbc.queryForList("select id from device where owner_sub = ? for update", me);
  }

  private int backendPid() {
    return jdbc.queryForObject("select pg_backend_pid()", Integer.class);
  }

  /** Waits until {@code count} backends wait for {@code holder}, directly or one for the other. */
  private void awaitWaitingBehind(int holder, int count) {
    await()
        .atMost(Duration.ofSeconds(10))
        .pollInterval(Duration.ofMillis(20))
        .until(
            () ->
                jdbc.queryForObject(
                        """
                        with recursive waiting(pid) as (
                          select pid from pg_stat_activity where ? = any(pg_blocking_pids(pid))
                          union
                          select a.pid from pg_stat_activity a
                            join waiting w on w.pid = any(pg_blocking_pids(a.pid)))
                        select count(*) from waiting
                        """,
                        Integer.class,
                        holder)
                    == count);
  }

  private long version() {
    return jdbc
        .queryForList("select version from device where owner_sub = ?", Long.class, me)
        .stream()
        .findFirst()
        .orElse(-1L);
  }

  /** Every public key stored for the caller, device first; one-time prekeys by id. */
  private List<String> stored() {
    return jdbc.query(
        """
        select k.public_key from device d cross join lateral (
          select 1 as kind, 0 as key_id, d.public_key
          union all select 2, key_id, public_key from signed_prekey where device_id = d.id
          union all select 3, key_id, public_key from kyber_prekey where device_id = d.id
          union all select 4, key_id, public_key from one_time_prekey where device_id = d.id) k
        where d.owner_sub = ? order by k.kind, k.key_id
        """,
        (rs, n) -> Base64.getEncoder().encodeToString(rs.getBytes("public_key")),
        me);
  }

  private record Answer(Bundle bundle, int status, String body) {}

  /** Keys as base64, no two alike; {@code firstId} is the lowest prekey id. */
  private record Bundle(
      int firstId, String identityKey, String signed, String kyber, List<String> oneTime) {

    static Bundle random(int firstId) {
      return new Bundle(firstId, key(33), key(33), key(1569), List.of(key(33), key(33), key(33)));
    }

    Bundle withIdentityKey(String other) {
      return new Bundle(firstId, other, signed, kyber, oneTime);
    }

    String identityKeyHex() {
      return HexFormat.of().formatHex(Base64.getDecoder().decode(identityKey));
    }

    List<String> keys() {
      var keys = new ArrayList<>(List.of(identityKey, signed, kyber));
      keys.addAll(oneTime);
      return keys;
    }

    DeviceKeyBundle toDomain() {
      var decoder = Base64.getDecoder();
      var oneTimeKeys = new ArrayList<OneTimePreKey>();
      for (String key : oneTime) {
        oneTimeKeys.add(new OneTimePreKey(firstId + oneTimeKeys.size(), decoder.decode(key)));
      }
      return DeviceKeyBundle.of(
          12345,
          1,
          decoder.decode(identityKey),
          new SignedPreKey(firstId, decoder.decode(signed), new byte[64]),
          new KyberPreKey(firstId, decoder.decode(kyber), new byte[64]),
          oneTimeKeys);
    }

    String json() {
      String signature = Base64.getEncoder().encodeToString(new byte[64]);
      return """
      { "registrationId": 12345, "deviceId": 1, "identityKey": "%s",
        "signedPreKey": { "keyId": %d, "publicKey": "%s", "signature": "%s" },
        "kyberPreKey": { "keyId": %d, "publicKey": "%s", "signature": "%s" },
        "oneTimePreKeys": [ { "keyId": %d, "publicKey": "%s" },
          { "keyId": %d, "publicKey": "%s" }, { "keyId": %d, "publicKey": "%s" } ] }
      """
          .formatted(
              identityKey,
              firstId,
              signed,
              signature,
              firstId,
              kyber,
              signature,
              firstId,
              oneTime.get(0),
              firstId + 1,
              oneTime.get(1),
              firstId + 2,
              oneTime.get(2));
    }

    private static String key(int length) {
      byte[] key = new byte[length];
      RANDOM.nextBytes(key);
      key[0] = 0x05;
      return Base64.getEncoder().encodeToString(key);
    }
  }
}
