package com.cloak.server.adapter.output.database.message;

/** SQL for the writes of {@link MessageRepositoryAdapter}. */
final class MessageWriteQueries {

  private MessageWriteQueries() {}

  /**
   * Inserts nothing when the id is stored; waits for a concurrent insert of it to end first. The
   * time is that of the insert, not the column's default, the transaction's start: the transaction
   * may have waited for locks since, for longer than the backlog's settle lag allows ({@link
   * MessageHistoryQueries}).
   */
  static final String INSERT_IF_NEW =
      """
      INSERT INTO encrypted_message
        (id, sender_sub, recipient_sub, conversation_id, sender_device_id, recipient_device_id,
         message_type, ciphertext, recipient_identity_key, created_at)
      VALUES (:id, :senderSub, :recipientSub, :conversationId, :senderDeviceId, :recipientDeviceId,
              :messageType, :ciphertext, :recipientIdentityKey, clock_timestamp())
      ON CONFLICT (id) DO NOTHING
      """;

  /**
   * The stored copy, locked, and whether it was made for a key its device no longer has. A copy
   * that names no key never counts as such: there is nothing to compare.
   */
  static final String LOCK_STORED =
      """
      SELECT m.sender_sub, m.recipient_sub, m.recipient_device_id,
             m.recipient_identity_key IS NOT NULL AND NOT EXISTS (
               SELECT 1 FROM device d
               WHERE d.owner_sub = m.recipient_sub AND d.device_number = m.recipient_device_id
                 AND d.public_key = m.recipient_identity_key) AS for_replaced_key
      FROM encrypted_message m
      WHERE m.id = :id
      FOR UPDATE OF m
      """;

  static final String DELETE = "DELETE FROM encrypted_message WHERE id = :id";

  /**
   * Locks in id order before deleting, so that overlapping confirmations cannot deadlock. Its
   * outbox rows go with each message (ON DELETE CASCADE).
   */
  static final String DELETE_SAVED =
      """
      WITH saved AS MATERIALIZED (
        SELECT id FROM encrypted_message
        WHERE recipient_sub = :recipientSub AND recipient_device_id = :deviceId AND id = ANY (:ids)
        ORDER BY id
        FOR UPDATE)
      DELETE FROM encrypted_message m USING saved WHERE m.id = saved.id
      """;
}
