package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.awaitility.Awaitility.await;

import com.cloak.server.domain.device.DeviceKeyBundle;
import com.cloak.server.domain.device.KyberPreKey;
import com.cloak.server.domain.device.OneTimePreKey;
import com.cloak.server.domain.device.SignedPreKey;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.device.DeviceKeyRepositoryPort;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import java.io.IOException;
import java.net.URI;
import java.nio.file.Files;
import java.nio.file.Path;
import java.security.SecureRandom;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CopyOnWriteArrayList;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketHttpHeaders;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.client.standard.StandardWebSocketClient;
import org.springframework.web.socket.handler.TextWebSocketHandler;
import tools.jackson.databind.JsonNode;
import tools.jackson.databind.json.JsonMapper;
import tools.jackson.databind.node.ObjectNode;

/** The receipt frame of {@code docs/contracts/slice3-message-envelope.md}, over real sockets. */
@ExtendWith(OutputCaptureExtension.class)
class MessageReceiptIntegrationTest extends IntegrationTestBase {

  private static final Path RECEIPT_FIXTURE =
      Path.of("../docs/contracts/fixtures/slice3-message-receipt.json");
  private static final SecureRandom RANDOM = new SecureRandom();

  @LocalServerPort int port;
  @Autowired JdbcTemplate jdbc;
  @Autowired MessageRepositoryPort repository;
  @Autowired DeviceKeyRepositoryPort devices;
  @Autowired JsonMapper json;

  private final List<WebSocketSession> sockets = new ArrayList<>();
  private Client alice;
  private Client bob;

  @BeforeEach
  void connectBoth() throws Exception {
    alice = connect("alice");
    bob = connect("bob");
  }

  @AfterEach
  void disconnect() throws IOException {
    for (WebSocketSession socket : sockets) {
      socket.close();
    }
  }

  @Test
  @Tag("spec:messaging/stored-message-is-accepted")
  void storedMessage_isAccepted() throws Exception {
    var id = UUID.randomUUID().toString();

    alice.send(id, bob.sub(), conversation(bob.sub()), null);

    JsonNode receipt = alice.awaitFrame(id);
    assertThat(repository.find(new MessageId(id))).isPresent();
    assertThat(receipt).isEqualTo(expectedReceipt(id, "accepted"));
  }

  @Test
  @Tag("spec:messaging/invalid-frame-is-rejected")
  void invalidFrame_isRejected() throws Exception {
    var id = UUID.randomUUID().toString();

    alice.send(id, bob.sub(), "0".repeat(64), null);

    assertThat(alice.awaitFrame(id)).isEqualTo(expectedReceipt(id, "rejected"));
    assertThat(repository.find(new MessageId(id))).isEmpty();
  }

  @Test
  @Tag("spec:messaging/message-for-replaced-keys-is-refused")
  void replacedKey_isAnsweredRecipientKeysChanged() throws Exception {
    var recipient = UUID.randomUUID().toString();
    byte[] earlier = register(recipient);
    register(recipient);
    var id = UUID.randomUUID().toString();

    alice.send(id, recipient, conversation(recipient), earlier);

    assertThat(alice.awaitFrame(id)).isEqualTo(expectedReceipt(id, "recipientKeysChanged"));
    assertThat(repository.find(new MessageId(id))).isEmpty();
  }

  @Test
  @Tag("spec:messaging/receipt-goes-only-to-the-sender")
  void acceptedMessage_recipientGetsNoReceipt() throws Exception {
    var id = UUID.randomUUID().toString();

    alice.send(id, bob.sub(), conversation(bob.sub()), null);

    assertThat(alice.awaitFrame(id)).isEqualTo(expectedReceipt(id, "accepted"));
    bob.awaitFrame(id);
    await()
        .during(Duration.ofSeconds(2))
        .atMost(Duration.ofSeconds(5))
        .untilAsserted(
            () -> {
              assertThat(bob.framesFor(id)).singleElement().matches(frame -> !frame.has("type"));
              assertThat(bob.frames).noneMatch(frame -> frame.has("type"));
            });
  }

  // A client that does not wait matches receipts to its messages by their order (envelope 1.6).
  // Bob writes to Alice meanwhile, so deliveries share the session the receipts are sent on.
  @Test
  void framesSentWithoutWaiting_areAnsweredInTheirOrder() throws Exception {
    var replaced = UUID.randomUUID().toString();
    final byte[] earlier = register(replaced);
    register(replaced);
    var sent = new ArrayList<Receipt>();
    var deliveries = new ArrayList<String>();
    var deliveriesToBob = new ArrayList<String>();

    for (int round = 0; round < 25; round++) {
      var accepted = UUID.randomUUID().toString();
      alice.send(accepted, bob.sub(), conversation(bob.sub()), null);
      sent.add(new Receipt(accepted, "accepted"));
      deliveriesToBob.add(accepted);
      var invalid = UUID.randomUUID().toString();
      alice.send(invalid, bob.sub(), "0".repeat(64), null);
      sent.add(new Receipt(invalid, "rejected"));
      var delivery = UUID.randomUUID().toString();
      bob.send(delivery, alice.sub(), ConversationId.canonical(bob.sub(), alice.sub()), null);
      deliveries.add(delivery);
      var outdated = UUID.randomUUID().toString();
      alice.send(outdated, replaced, conversation(replaced), earlier);
      sent.add(new Receipt(outdated, "recipientKeysChanged"));
      alice.send(accepted, bob.sub(), conversation(bob.sub()), null);
      sent.add(new Receipt(accepted, "accepted"));
    }

    await().atMost(Duration.ofSeconds(30)).until(() -> alice.receipts().size() >= sent.size());
    assertThat(alice.receipts()).containsExactlyElementsOf(sent);
    for (String delivery : deliveries) {
      alice.awaitFrame(delivery);
    }
    for (String delivery : deliveriesToBob) { // so that none reaches a later test
      bob.awaitFrame(delivery);
    }
  }

  // The id passes validation, so it is found bad only when parsed, and Spring logs what is thrown.
  @Test
  void idThatIsNoUuid_closesTheConnection_andIsNotLogged(CapturedOutput output) throws Exception {
    final long storedBefore = storedFrom(alice.sub());

    alice.send("x\\nforged-line", bob.sub(), conversation(bob.sub()), null);

    await().atMost(Duration.ofSeconds(15)).until(() -> !alice.socket().isOpen());
    // Positive control: the failure was logged, so an absent id means "not logged".
    await()
        .atMost(Duration.ofSeconds(5))
        .until(() -> output.getAll().contains("Closing session due to exception"));
    assertThat(output.getAll()).doesNotContain("forged-line");
    assertThat(alice.frames()).isEmpty();
    assertThat(storedFrom(alice.sub())).isEqualTo(storedBefore);
  }

  // Jackson's exceptions quote the client's text, and Spring logs what the handler throws.
  @ParameterizedTest
  @ValueSource(strings = {"\"marker-whole-frame\"", "{\"toDeviceId\":\"marker-int-field\"}"})
  void unreadableFrame_closesTheConnection_andIsNotLogged(String frame, CapturedOutput output)
      throws Exception {
    final long storedBefore = storedFrom(alice.sub());

    alice.socket().sendMessage(new TextMessage(frame));

    await().atMost(Duration.ofSeconds(15)).until(() -> !alice.socket().isOpen());
    // Positive control: the failure was logged, so an absent marker means "not logged".
    await()
        .atMost(Duration.ofSeconds(5))
        .until(() -> output.getAll().contains("Closing session due to exception"));
    assertThat(output.getAll()).doesNotContain("marker-");
    assertThat(alice.frames()).isEmpty();
    assertThat(storedFrom(alice.sub())).isEqualTo(storedBefore);
  }

  private long storedFrom(String sender) {
    return jdbc.queryForObject(
        "SELECT count(*) FROM encrypted_message WHERE sender_sub = ?", Long.class, sender);
  }

  private JsonNode expectedReceipt(String id, String outcome) throws IOException {
    ObjectNode expected = (ObjectNode) json.readTree(Files.readString(RECEIPT_FIXTURE));
    return expected.put("messageId", id).put("outcome", outcome);
  }

  private String conversation(String recipient) {
    return ConversationId.canonical(alice.sub(), recipient);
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

  private record Receipt(String messageId, String outcome) {}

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
    sockets.add(socket);
    return new Client(Tokens.subject(token), socket, frames);
  }

  private record Client(String sub, WebSocketSession socket, List<JsonNode> frames) {

    void send(String id, String toSub, String conversationId, byte[] toIdentityKey)
        throws IOException {
      String key =
          toIdentityKey == null
              ? ""
              : ",\"toIdentityKey\":\"%s\""
                  .formatted(Base64.getEncoder().encodeToString(toIdentityKey));
      socket.sendMessage(
          new TextMessage(
              ("{\"messageId\":\"%s\",\"toSub\":\"%s\",\"toDeviceId\":1,\"fromDeviceId\":1,"
                      + "\"messageType\":3,\"conversationId\":\"%s\",\"ciphertext\":\"AQID\"%s}")
                  .formatted(id, toSub, conversationId, key)));
    }

    /** The receipts got on this connection, in the order they came; a delivery has no type. */
    List<Receipt> receipts() {
      return frames.stream()
          .filter(f -> f.has("type"))
          .map(f -> new Receipt(f.path("messageId").asString(""), f.path("outcome").asString("")))
          .toList();
    }

    /** Frames about {@code id}: earlier tests' deliveries may still be arriving. */
    List<JsonNode> framesFor(String id) {
      return frames.stream().filter(f -> f.path("messageId").asString("").equals(id)).toList();
    }

    JsonNode awaitFrame(String id) {
      await().atMost(Duration.ofSeconds(15)).until(() -> !framesFor(id).isEmpty());
      return framesFor(id).getFirst();
    }
  }
}
