package com.cloak.server.adapter.output.database.message;

import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import com.cloak.server.port.output.message.SaveOutcome;
import java.sql.Types;
import java.util.List;
import java.util.Optional;
import java.util.UUID;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Repository;
import org.springframework.transaction.annotation.Transactional;

/**
 * Writes with {@link JdbcClient}, for the {@code ON CONFLICT} and row lock that make a repeated
 * message safe; reads one message with JPA.
 */
@Repository
class MessageRepositoryAdapter implements MessageRepositoryPort {

  /** How often a save starts over because the copy it collided with was deleted meanwhile. */
  private static final int MAX_RETRIES = 3;

  private final SpringDataMessageRepository jpa;
  private final MessageRowMapper mapper;
  private final JdbcClient jdbc;

  MessageRepositoryAdapter(
      SpringDataMessageRepository jpa, MessageRowMapper mapper, JdbcClient jdbc) {
    this.jpa = jpa;
    this.mapper = mapper;
    this.jdbc = jdbc;
  }

  @Override
  @Transactional
  public SaveOutcome save(Message message) {
    UUID id = UUID.fromString(message.id().value());
    for (int attempt = 0; attempt <= MAX_RETRIES; attempt++) {
      if (insertIfNew(id, message)) {
        return SaveOutcome.STORED;
      }
      Optional<StoredCopy> stored = lockStored(id);
      if (stored.isPresent()) {
        return repeatOf(stored.get(), id, message);
      }
    }
    throw new IllegalStateException("message could neither be stored nor read");
  }

  @Override
  public Optional<Message> find(MessageId id) {
    return jpa.findById(UUID.fromString(id.value())).map(mapper::toDomain);
  }

  @Override
  public Optional<Message> findDeliverable(MessageId id) {
    return jpa.findDeliverable(UUID.fromString(id.value())).map(mapper::toDomain);
  }

  @Override
  public int deleteSaved(String recipientSub, int deviceId, List<UUID> ids) {
    return jdbc.sql(MessageWriteQueries.DELETE_SAVED)
        .param("recipientSub", recipientSub)
        .param("deviceId", deviceId)
        .param("ids", ids.toArray(UUID[]::new)) // an array: a list would be expanded into ?, ?, ?
        .update();
  }

  private SaveOutcome repeatOf(StoredCopy stored, UUID id, Message message) {
    if (!stored.isSameMessageAs(message)) {
      return SaveOutcome.ID_TAKEN;
    }
    // A named key has been checked to be the current one. A repeat naming none may be as old as the
    // copy it would replace.
    if (message.recipientIdentityKey() == null || !stored.forReplacedKey()) {
      return SaveOutcome.ALREADY_STORED;
    }
    // Delete and insert, not update: the new copy gets its own created_at, so it is paged as new.
    jdbc.sql(MessageWriteQueries.DELETE).param("id", id).update();
    if (!insertIfNew(id, message)) {
      // Thrown so that the delete is rolled back with it.
      throw new IllegalStateException("replacement message was not stored");
    }
    return SaveOutcome.STORED;
  }

  private boolean insertIfNew(UUID id, Message message) {
    return jdbc.sql(MessageWriteQueries.INSERT_IF_NEW)
            .param("id", id)
            .param("senderSub", message.senderSub())
            .param("recipientSub", message.recipientSub())
            .param("conversationId", message.conversationId())
            .param("senderDeviceId", message.senderDeviceId())
            .param("recipientDeviceId", message.recipientDeviceId())
            .param("messageType", message.messageType())
            .param("ciphertext", message.ciphertext().value())
            .param("recipientIdentityKey", message.recipientIdentityKey(), Types.BINARY)
            .update()
        == 1;
  }

  private Optional<StoredCopy> lockStored(UUID id) {
    return jdbc.sql(MessageWriteQueries.LOCK_STORED)
        .param("id", id)
        .query(
            (rs, n) ->
                new StoredCopy(
                    rs.getString("sender_sub"),
                    rs.getString("recipient_sub"),
                    rs.getInt("recipient_device_id"),
                    rs.getBoolean("for_replaced_key")))
        .optional();
  }

  private record StoredCopy(
      String senderSub, String recipientSub, int recipientDeviceId, boolean forReplacedKey) {

    boolean isSameMessageAs(Message message) {
      return senderSub.equals(message.senderSub())
          && recipientSub.equals(message.recipientSub())
          && recipientDeviceId == message.recipientDeviceId();
    }
  }
}
