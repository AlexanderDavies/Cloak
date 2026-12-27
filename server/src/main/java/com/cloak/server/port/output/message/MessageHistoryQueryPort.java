package com.cloak.server.port.output.message;

import com.cloak.server.domain.message.MessageCursor;
import java.time.Instant;
import java.util.List;

/** Output port: stateless keyset-paginated read of a recipient's routed message backlog. */
public interface MessageHistoryQueryPort {

  /**
   * Returns up to {@code limit} messages addressed to {@code recipientSub}, ordered by {@code
   * (created_at, id)} ascending, strictly after {@code cursor}. Messages made for an identity key
   * the recipient's device has since replaced are never among them.
   *
   * @param recipientSub the recipient's Keycloak {@code sub} (from the authenticated JWT)
   * @param cursor the keyset cursor to resume after, or {@code null} to start from the beginning
   * @param limit the page size (already capped by the caller)
   * @return the page of rows, in {@code (created_at, id)} order
   */
  List<HistoryRow> page(String recipientSub, MessageCursor cursor, int limit);

  /**
   * Whether any message stored for {@code recipientSub} was made for an identity key its device has
   * since replaced, or names a key for a device the recipient does not have.
   *
   * @param recipientSub the recipient's Keycloak {@code sub} (from the authenticated JWT)
   * @return true while any such message is stored, however far the caller has paged
   */
  boolean hasMessagesForEarlierKeys(String recipientSub);

  /**
   * When a message for {@code recipientSub} last expired that their device could still have opened.
   *
   * @param recipientSub the recipient's Keycloak {@code sub} (from the authenticated JWT)
   * @return the time, or null when there was none since the device registered its identity key
   */
  Instant messagesExpiredAt(String recipientSub);

  /** One routed message: routing metadata, opaque ciphertext, and its resumable cursor. */
  record HistoryRow(
      String messageId,
      String fromSub,
      int fromDeviceId,
      int toDeviceId,
      int messageType,
      String conversationId,
      byte[] ciphertext,
      MessageCursor cursor) {}
}
