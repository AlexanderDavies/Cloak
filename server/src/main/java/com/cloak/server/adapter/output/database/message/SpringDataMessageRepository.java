package com.cloak.server.adapter.output.database.message;

import java.util.Optional;
import java.util.UUID;
import org.springframework.data.jpa.repository.JpaRepository;
import org.springframework.data.jpa.repository.Query;
import org.springframework.data.repository.query.Param;

interface SpringDataMessageRepository extends JpaRepository<EncryptedMessageEntity, UUID> {

  /** A message that names no key is deliverable: there is nothing to compare. */
  @Query(
      nativeQuery = true,
      value =
          """
          SELECT m.id, m.sender_sub, m.recipient_sub, m.conversation_id, m.sender_device_id,
                 m.recipient_device_id, m.message_type, m.ciphertext, m.recipient_identity_key
          FROM encrypted_message m
          WHERE m.id = :id
            AND (m.recipient_identity_key IS NULL OR EXISTS (
              SELECT 1 FROM device d
              WHERE d.owner_sub = m.recipient_sub AND d.device_number = m.recipient_device_id
                AND d.public_key = m.recipient_identity_key))
          """)
  Optional<EncryptedMessageEntity> findDeliverable(@Param("id") UUID id);
}
