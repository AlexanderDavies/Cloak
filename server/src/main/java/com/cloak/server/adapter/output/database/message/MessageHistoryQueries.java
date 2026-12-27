package com.cloak.server.adapter.output.database.message;

/**
 * SQL for {@link MessageHistoryQueryAdapter}, grouped here so the adapter stays mapping logic.
 *
 * <p>Both page queries leave out messages made for an identity key the recipient's device no longer
 * has: nobody can open them. The filter is in the SQL, ahead of the {@code LIMIT}, so a short page
 * still means there is nothing more.
 *
 * <p>Both page queries serve only <em>settled</em> rows: {@code created_at <= now() - settle lag}.
 * {@code created_at} is the time of the insert rather than of the commit, so a row can commit
 * stamped behind a cursor the client already holds; a keyset pull would then skip it forever.
 * Waiting out the settle window means no earlier-stamped row can still be committing: from its time
 * on, an insert waits at most once, for another one of the same id, and lock_timeout (2 s) ends
 * that. Measured on the database clock, so app/DB clock skew cannot defeat it.
 */
final class MessageHistoryQueries {

  private MessageHistoryQueries() {}

  /**
   * Whether the device {@code m} was addressed to still has the key {@code m} was made for. The
   * devices are picked by {@code :me}, not by {@code m.recipient_sub}: the planner may run this
   * once and hash it, which without a constant reads every device there is.
   */
  private static final String DEVICE_HAS_KEY =
      """
      EXISTS (SELECT 1 FROM device d
              WHERE d.owner_sub = :me AND d.device_number = m.recipient_device_id
                AND d.public_key = m.recipient_identity_key)
      """;

  /** A message that names no key is served as before: there is nothing to compare. */
  private static final String SELECT_READABLE =
      """
      SELECT m.id, m.sender_sub, m.recipient_sub, m.conversation_id, m.sender_device_id,
             m.recipient_device_id, m.message_type, m.ciphertext, m.created_at
      FROM encrypted_message m
      WHERE m.recipient_sub = :me
        AND (m.recipient_identity_key IS NULL OR %s)
      """
          .formatted(DEVICE_HAS_KEY);

  private static final String SETTLED_IN_ORDER =
      """
        AND m.created_at <= now() - make_interval(secs => :settleLagSeconds)
      ORDER BY m.created_at, m.id LIMIT :limit
      """;

  static final String FROM_START = SELECT_READABLE + SETTLED_IN_ORDER;

  /**
   * {@code (created_at, id) > (:ts, :id)} is a true row comparison, not two separate predicates —
   * it stays correct when two rows share the same {@code created_at} (stable under timestamp
   * collisions, unlike a naive {@code created_at > :ts}).
   */
  static final String AFTER_CURSOR =
      SELECT_READABLE + "  AND (m.created_at, m.id) > (:ts, :id)\n" + SETTLED_IN_ORDER;

  /** Settled or not, and wherever the caller's cursor is: the answer is about the whole backlog. */
  static final String ANY_FOR_EARLIER_KEYS =
      """
      SELECT EXISTS (
        SELECT 1 FROM encrypted_message m
        WHERE m.recipient_sub = :me
          AND m.recipient_identity_key IS NOT NULL
          AND NOT %s)
      """
          .formatted(DEVICE_HAS_KEY);

  /** One row, null when nothing expired. A caller has one device; the latest time if ever more. */
  static final String LAST_EXPIRY =
      "SELECT max(messages_expired_at) AS last_expiry FROM device WHERE owner_sub = :me";
}
