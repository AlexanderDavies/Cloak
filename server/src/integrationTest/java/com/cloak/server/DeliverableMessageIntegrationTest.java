package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.domain.message.Ciphertext;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import com.cloak.server.support.IntegrationTestBase;
import java.security.SecureRandom;
import java.util.UUID;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.jdbc.core.JdbcTemplate;

/** Only a stored message its recipient's device can still open is delivered. */
class DeliverableMessageIntegrationTest extends IntegrationTestBase {

  private static final SecureRandom RANDOM = new SecureRandom();

  @Autowired MessageRepositoryPort repository;
  @Autowired JdbcTemplate jdbc;

  private final String sender = "sender-" + UUID.randomUUID();
  private final String recipient = "recipient-" + UUID.randomUUID();
  private final MessageId id = new MessageId(UUID.randomUUID().toString());

  @Test
  @Tag("spec:messaging/message-for-replaced-keys-is-not-delivered")
  void messageForReplacedKeys_isNotDeliverable() {
    byte[] key = randomKey();
    addDevice(key);
    store(key);
    assertThat(repository.findDeliverable(id)).isPresent();

    jdbc.update("UPDATE device SET public_key = ? WHERE owner_sub = ?", randomKey(), recipient);

    assertThat(repository.findDeliverable(id)).isEmpty();
    assertThat(repository.find(id)).isPresent();
  }

  @Test
  void messageNamingNoKey_isDeliverable() {
    store(null);

    var message = repository.findDeliverable(id).orElseThrow();

    assertThat(message.id()).isEqualTo(id);
    assertThat(message.senderSub()).isEqualTo(sender);
    assertThat(message.recipientSub()).isEqualTo(recipient);
    assertThat(message.conversationId()).isEqualTo(ConversationId.canonical(sender, recipient));
    assertThat(message.senderDeviceId()).isEqualTo(2);
    assertThat(message.recipientDeviceId()).isEqualTo(1);
    assertThat(message.messageType()).isEqualTo(3);
    assertThat(message.ciphertext().value()).containsExactly(1, 2, 3);
  }

  @Test
  void unknownMessage_isNotDeliverable() {
    assertThat(repository.findDeliverable(id)).isEmpty();
  }

  private void store(byte[] recipientKey) {
    repository.save(
        Message.create(
            id,
            sender,
            recipient,
            ConversationId.canonical(sender, recipient),
            2,
            1,
            3,
            new Ciphertext(new byte[] {1, 2, 3}),
            recipientKey));
  }

  private void addDevice(byte[] identityKey) {
    jdbc.update(
        "INSERT INTO device (id, owner_sub, public_key, algorithm, registration_id, device_number)"
            + " VALUES (?, ?, ?, 'CURVE25519', 1, 1)",
        UUID.randomUUID(),
        recipient,
        identityKey);
  }

  private static byte[] randomKey() {
    byte[] key = new byte[33];
    RANDOM.nextBytes(key);
    key[0] = 0x05;
    return key;
  }
}
