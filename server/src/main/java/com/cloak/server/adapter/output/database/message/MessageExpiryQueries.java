package com.cloak.server.adapter.output.database.message;

/**
 * SQL for {@link MessageExpiryAdapter}, run in this order in one transaction. {@code now()} is the
 * same instant in all three, and each sees what was committed before it began.
 */
final class MessageExpiryQueries {

  private MessageExpiryQueries() {}

  /** Locks nothing: which devices to lock first is only known from the messages. */
  static final String PICK =
      """
      SELECT id FROM encrypted_message
      WHERE created_at < now() - make_interval(secs => :retentionSeconds)
      ORDER BY created_at LIMIT :limit
      """;

  /**
   * The devices before their messages, as storing a message does: the other way round, the two
   * could wait for each other. In id order, so that two servers cannot either. A registration that
   * is replacing a key ends first, and none can begin until the time is noted.
   */
  static final String LOCK_DEVICES =
      """
      SELECT d.id FROM device d
      WHERE (d.owner_sub, d.device_number) IN (
        SELECT m.recipient_sub, m.recipient_device_id
        FROM encrypted_message m WHERE m.id = ANY (:ids))
      ORDER BY d.id
      FOR NO KEY UPDATE
      """;

  /**
   * The age is asked again: a picked id may meanwhile be a new copy. {@code SKIP LOCKED} leaves a
   * message that is just being confirmed or stored again. Outbox rows go with their message (ON
   * DELETE CASCADE). The time is noted on locked devices only, and only for a message made for the
   * key the device has now, or naming none. {@code GREATEST}, because another server's batch may
   * have begun later and ended sooner.
   */
  static final String DELETE_AND_NOTE =
      """
      WITH expired AS MATERIALIZED (
        SELECT id FROM encrypted_message
        WHERE id = ANY (:ids)
          AND created_at < now() - make_interval(secs => :retentionSeconds)
        FOR UPDATE SKIP LOCKED),
      deleted AS (
        DELETE FROM encrypted_message m USING expired WHERE m.id = expired.id
        RETURNING m.recipient_sub, m.recipient_device_id, m.recipient_identity_key),
      noted AS (
        UPDATE device d SET messages_expired_at = GREATEST(d.messages_expired_at, now())
        WHERE d.id = ANY (:deviceIds) AND EXISTS (
          SELECT 1 FROM deleted
          WHERE deleted.recipient_sub = d.owner_sub
            AND deleted.recipient_device_id = d.device_number
            AND (deleted.recipient_identity_key IS NULL
              OR deleted.recipient_identity_key = d.public_key)))
      SELECT count(*) FROM deleted
      """;
}
