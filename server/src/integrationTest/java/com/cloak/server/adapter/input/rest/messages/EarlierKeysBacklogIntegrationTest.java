package com.cloak.server.adapter.input.rest.messages;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.domain.device.DeviceKeyBundle;
import com.cloak.server.domain.device.KyberPreKey;
import com.cloak.server.domain.device.OneTimePreKey;
import com.cloak.server.domain.device.SignedPreKey;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.port.output.device.DeviceKeyRepositoryPort;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import java.security.SecureRandom;
import java.time.OffsetDateTime;
import java.time.ZoneOffset;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.core.ParameterizedTypeReference;
import org.springframework.http.HttpHeaders;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.web.servlet.client.RestTestClient;

/** The backlog leaves out messages for keys the caller has replaced: nobody can open them. */
class EarlierKeysBacklogIntegrationTest extends IntegrationTestBase {

  private static final SecureRandom RANDOM = new SecureRandom();

  @LocalServerPort int port;
  @Autowired DeviceKeyRepositoryPort devices;
  @Autowired JdbcTemplate jdbc;

  private final OffsetDateTime start = OffsetDateTime.now(ZoneOffset.UTC).minusMinutes(5);
  private int seeded;
  private String userId;
  private String token;
  private String me;

  private record Item(String messageId, String cursor) {}

  // Boxed, so a response without the field does not read as false.
  private record HistoryPage(
      List<Item> messages, boolean hasMore, Boolean hasMessagesForEarlierKeys) {
    List<String> ids() {
      return messages.stream().map(Item::messageId).toList();
    }

    String lastCursor() {
      return messages.get(messages.size() - 1).cursor();
    }
  }

  private record Envelope(HistoryPage data) {}

  /** A user of their own, so no other test's rows or devices are in this backlog. */
  @BeforeEach
  void createCaller() {
    String username = "earlier-keys-" + UUID.randomUUID();
    userId = createUser(username, Tokens.PASSWORD);
    token = Tokens.accessToken(issuerUri(), username);
    me = Tokens.subject(token);
  }

  @AfterEach
  void deleteCaller() {
    deleteUser(userId);
  }

  @Test
  @Tag("spec:message-history/messages-for-replaced-keys-are-left-out")
  void messagesForReplacedKeys_areLeftOut_andReported() {
    byte[] earlier = register(me);
    byte[] current = register(me);
    String forEarlierKey = seed(me, earlier);
    String forCurrentKey = seed(me, current);
    String forNoKey = seed(me, null);

    var page = history(null, 50);

    assertThat(page.ids()).containsExactly(forCurrentKey, forNoKey).doesNotContain(forEarlierKey);
    assertThat(page.hasMessagesForEarlierKeys()).isTrue();
  }

  @Test
  @Tag("spec:message-history/no-earlier-messages-are-reported-without-a-key-change")
  void unchangedKeys_reportNone() {
    byte[] current = register(me);
    String forCurrentKey = seed(me, current);
    String forNoKey = seed(me, null);
    // Another user's unreadable message is not the caller's to hear about.
    seed("other-" + UUID.randomUUID(), randomKey());

    var page = history(null, 50);

    assertThat(page.ids()).containsExactly(forCurrentKey, forNoKey);
    assertThat(page.hasMessagesForEarlierKeys()).isFalse();
  }

  @Test
  void replacedKeys_withOnlyUnkeyedMessages_reportNone() {
    register(me);
    register(me);
    String forNoKey = seed(me, null);

    var page = history(null, 50);

    assertThat(page.ids()).containsExactly(forNoKey);
    assertThat(page.hasMessagesForEarlierKeys()).isFalse();
  }

  @Test
  void callerWithoutThatDevice_keyedMessagesAreLeftOut_andReported() {
    byte[] current = register(me);
    seed(me, 2, current, nextTime());
    String forNoKey = seed(me, 2, null, nextTime());

    var page = history(null, 50);

    assertThat(page.ids()).containsExactly(forNoKey);
    assertThat(page.hasMessagesForEarlierKeys()).isTrue();
  }

  @Test
  void flag_isTrueOnEveryPage_whateverTheCursor() {
    byte[] earlier = register(me);
    byte[] current = register(me);
    seed(me, earlier);
    String first = seed(me, current);
    String second = seed(me, current);

    var page1 = history(null, 1);
    var page2 = history(page1.lastCursor(), 1);
    var pastTheEnd = history(page2.lastCursor(), 1);

    assertThat(page1.ids()).containsExactly(first);
    assertThat(page2.ids()).containsExactly(second);
    assertThat(pastTheEnd.ids()).isEmpty();
    assertThat(List.of(page1, page2, pastTheEnd))
        .allSatisfy(page -> assertThat(page.hasMessagesForEarlierKeys()).isTrue());
  }

  @Test
  void flag_isTrue_whileTheEarlierMessageHasNotSettled() {
    byte[] earlier = register(me);
    register(me);
    seed(me, 1, earlier, OffsetDateTime.now(ZoneOffset.UTC).plusHours(1));

    var page = history(null, 50);

    assertThat(page.ids()).isEmpty();
    assertThat(page.hasMessagesForEarlierKeys()).isTrue();
  }

  @Test
  void pagesStayFull_whenEarlierRowsLieBetweenThem() {
    byte[] earlier = register(me);
    byte[] current = register(me);
    final String first = seed(me, current);
    seed(me, earlier);
    seed(me, earlier);
    String second = seed(me, current);
    seed(me, earlier);
    String third = seed(me, current);
    String fourth = seed(me, current);

    var page1 = history(null, 2);
    var page2 = history(page1.lastCursor(), 2);

    assertThat(page1.ids()).containsExactly(first, second);
    assertThat(page1.hasMore()).isTrue();
    assertThat(page2.ids()).containsExactly(third, fourth);
  }

  private HistoryPage history(String cursor, int limit) {
    String uri = "/v1/messages?limit=" + limit + (cursor == null ? "" : "&cursor=" + cursor);
    return RestTestClient.bindToServer()
        .baseUrl("http://localhost:" + port)
        .build()
        .get()
        .uri(uri)
        .header(HttpHeaders.AUTHORIZATION, "Bearer " + token)
        .exchange()
        .expectStatus()
        .isOk()
        .expectBody(new ParameterizedTypeReference<Envelope>() {})
        .returnResult()
        .getResponseBody()
        .data();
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

  /** Later than every row seeded before it, so the backlog's order is the seeding order. */
  private OffsetDateTime nextTime() {
    return start.plusSeconds(seeded++);
  }

  private String seed(String recipient, byte[] recipientKey) {
    return seed(recipient, 1, recipientKey, nextTime());
  }

  private String seed(
      String recipient, int deviceNumber, byte[] recipientKey, OffsetDateTime createdAt) {
    UUID id = UUID.randomUUID();
    String sender = "sender-" + UUID.randomUUID();
    jdbc.update(
        """
        INSERT INTO encrypted_message
          (id, sender_sub, recipient_sub, conversation_id, sender_device_id, recipient_device_id,
           message_type, ciphertext, created_at, recipient_identity_key)
        VALUES (?, ?, ?, ?, 1, ?, 3, ?, ?, ?)
        """,
        id,
        sender,
        recipient,
        ConversationId.canonical(sender, recipient),
        deviceNumber,
        new byte[] {1, 2},
        createdAt,
        recipientKey);
    return id.toString();
  }
}
