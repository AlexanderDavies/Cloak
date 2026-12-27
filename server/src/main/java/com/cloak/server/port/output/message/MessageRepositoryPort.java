package com.cloak.server.port.output.message;

import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import java.util.List;
import java.util.Optional;
import java.util.UUID;

/** Output port: persists and retrieves encrypted messages (ciphertext stored byte-for-byte). */
public interface MessageRepositoryPort {
  /**
   * Persists a message, storing its ciphertext byte-for-byte. A repeat of a stored message (same
   * id, sender, recipient and recipient device) changes nothing, unless it names an identity key
   * and the stored copy was made for one the recipient has since replaced: then this one takes its
   * place. The caller has checked that a named key is the current one.
   *
   * @param message the message to persist
   * @return what was found under the message's id
   */
  SaveOutcome save(Message message);

  /**
   * Looks up a persisted message by its identity.
   *
   * @param id the message identity
   * @return the message if present, otherwise empty
   */
  Optional<Message> find(MessageId id);

  /**
   * Looks up a message to deliver.
   *
   * @param id the message identity
   * @return the message; empty when it is not stored, or names an identity key its device no longer
   *     has, so that nobody could open it
   */
  Optional<Message> findDeliverable(MessageId id);

  /**
   * Deletes those of the listed messages that are addressed to this user's device, along with
   * whatever still waits to publish them. Every other id is ignored.
   *
   * @param recipientSub the recipient's {@code sub}
   * @param deviceId the recipient's device number
   * @param ids the messages the device has saved
   * @return how many were deleted
   */
  int deleteSaved(String recipientSub, int deviceId, List<UUID> ids);
}
