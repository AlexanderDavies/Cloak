package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.cloak.server.support.IntegrationTestBase;
import java.sql.SQLException;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.jdbc.core.JdbcTemplate;

/**
 * The schema bounds its text columns, closed sets and contract ranges itself
 * (keel-postgres:schema-and-data), so a write that skipped the domain's checks still cannot store
 * an out-of-contract value. Inserts run as {@code cloak_app}, the role the server uses.
 */
class SchemaConstraintsIntegrationTest extends IntegrationTestBase {

  private static final String CHECK_VIOLATION = "23514";
  private static final String NOT_NULL_VIOLATION = "23502";
  private static final String UNIQUE_VIOLATION = "23505";
  private static final String CONVERSATION = "a".repeat(64);

  @Autowired JdbcTemplate jdbc;

  private int insertDevice(String ownerSub, String algorithm, Integer registrationId, int number) {
    return jdbc.update(
        "insert into device (id, owner_sub, public_key, algorithm, registration_id, device_number)"
            + " values (?, ?, ?, ?, ?, ?)",
        UUID.randomUUID(),
        ownerSub,
        UUID.randomUUID().toString().getBytes(),
        algorithm,
        registrationId,
        number);
  }

  private int insertMessage(String sender, String recipient, String conversation, int type) {
    return jdbc.update(
        "insert into encrypted_message (id, sender_sub, recipient_sub, ciphertext,"
            + " conversation_id, sender_device_id, recipient_device_id, message_type)"
            + " values (?, ?, ?, ?, ?, 1, 1, ?)",
        UUID.randomUUID(),
        sender,
        recipient,
        new byte[] {1},
        conversation,
        type);
  }

  /** A unique {@code sub} of the given length, so rows never collide on (owner, device number). */
  private static String sub(int length) {
    return (UUID.randomUUID() + "o".repeat(length)).substring(0, length);
  }

  /** The conversation id a test row names: the valid shape, or one of two broken ones. */
  private static String conversation(String kind) {
    return switch (kind) {
      case "canonical" -> CONVERSATION;
      case "not-hex" -> "z".repeat(64);
      case "too-long" -> "a".repeat(65);
      default -> throw new IllegalArgumentException(kind);
    };
  }

  private static String sqlState(Throwable thrown) {
    for (Throwable t = thrown; t != null; t = t.getCause()) {
      if (t instanceof SQLException e) {
        return e.getSQLState();
      }
    }
    return null;
  }

  @Test
  void inContractRows_areStored() {
    assertThat(insertDevice(sub(255), "CURVE25519", 16383, 1)).isEqualTo(1);
    assertThat(insertDevice(sub(36), "CURVE25519", 1, 2)).isEqualTo(1);
    assertThat(insertMessage(sub(255), sub(255), CONVERSATION, 2)).isEqualTo(1);
    assertThat(insertMessage(sub(36), sub(36), CONVERSATION, 3)).isEqualTo(1);
  }

  @Test
  void registrationIdNotNull_keepsPostgresDefaultName() {
    // V5's temporary check must not take the name Postgres 18 gives the NOT NULL constraint.
    assertThat(
            jdbc.queryForList(
                "select conname from pg_constraint where conrelid = 'device'::regclass"
                    + " and contype = 'n' and conname like 'device_registration_id%'",
                String.class))
        .containsExactly("device_registration_id_not_null");
  }

  @ParameterizedTest(name = "device {0}")
  @CsvSource({
    "owner_sub over 255, 256, CURVE25519, 1, 1",
    "unknown algorithm, 36, X448, 1, 1",
    "registration_id 0, 36, CURVE25519, 0, 1",
    "registration_id 16384, 36, CURVE25519, 16384, 1",
    "device_number 0, 36, CURVE25519, 1, 0",
  })
  void outOfContractDevice_isRefused(
      String why, int ownerLength, String algorithm, int registrationId, int number) {
    assertThatThrownBy(() -> insertDevice(sub(ownerLength), algorithm, registrationId, number))
        .satisfies(t -> assertThat(sqlState(t)).as(why).isEqualTo(CHECK_VIOLATION));
  }

  @Test
  void deviceWithoutRegistrationId_isRefused() {
    assertThatThrownBy(() -> insertDevice(sub(36), "CURVE25519", null, 1))
        .satisfies(t -> assertThat(sqlState(t)).isEqualTo(NOT_NULL_VIOLATION));
  }

  @ParameterizedTest(name = "message {0}")
  @CsvSource({
    "sender_sub over 255, 256, 36, canonical, 2",
    "recipient_sub over 255, 36, 256, canonical, 2",
    "conversation_id not hex, 36, 36, not-hex, 2",
    "conversation_id too long, 36, 36, too-long, 2",
    "message_type 1, 36, 36, canonical, 1",
    "message_type 4, 36, 36, canonical, 4",
  })
  void outOfContractMessage_isRefused(
      String why, int senderLength, int recipientLength, String kind, int type) {
    assertThatThrownBy(
            () -> insertMessage(sub(senderLength), sub(recipientLength), conversation(kind), type))
        .satisfies(t -> assertThat(sqlState(t)).as(why).isEqualTo(CHECK_VIOLATION));
  }

  @ParameterizedTest(name = "recipient_identity_key of {0} bytes")
  @CsvSource({"32", "34"})
  void recipientIdentityKeyOfTheWrongLength_isRefused(int length) {
    insertMessage(sub(36), sub(36), CONVERSATION, 2);

    assertThatThrownBy(
            () ->
                jdbc.update(
                    "update encrypted_message set recipient_identity_key = ?",
                    (Object) new byte[length]))
        .satisfies(t -> assertThat(sqlState(t)).isEqualTo(CHECK_VIOLATION));
  }

  @Test
  void secondOutboxRowOfOneMessage_isRefused() {
    var id = UUID.randomUUID();
    jdbc.update(
        "insert into encrypted_message (id, sender_sub, recipient_sub, ciphertext,"
            + " conversation_id, sender_device_id, recipient_device_id, message_type)"
            + " values (?, 's', 'r', '\\x01', ?, 1, 1, 2)",
        id,
        CONVERSATION);
    // Never due, so that no publisher takes the first row meanwhile.
    String insert = "insert into message_outbox (message_id, available_at) values (?, 'infinity')";

    try {
      assertThat(jdbc.update(insert, id)).isOne();
      assertThatThrownBy(() -> jdbc.update(insert, id))
          .satisfies(t -> assertThat(sqlState(t)).isEqualTo(UNIQUE_VIOLATION));
    } finally {
      jdbc.update("delete from encrypted_message where id = ?", id);
    }
  }

  @Test
  void everyConstraint_isValidated() {
    assertThat(
            jdbc.queryForObject(
                "select count(*) from pg_constraint c join pg_class t on t.oid = c.conrelid"
                    + " where t.relname in ('device', 'encrypted_message') and not c.convalidated",
                Integer.class))
        .isZero();
  }
}
