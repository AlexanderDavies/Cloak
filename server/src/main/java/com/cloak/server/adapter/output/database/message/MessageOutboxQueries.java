package com.cloak.server.adapter.output.database.message;

/** SQL for {@link MessageOutboxAdapter}. Every time is the database's own. */
final class MessageOutboxQueries {

  private MessageOutboxQueries() {}

  static final String ADD =
      "INSERT INTO message_outbox (message_id, traceparent) VALUES (:messageId, :traceparent)";

  /**
   * One statement, so nothing stays locked while Kafka answers: moving {@code available_at} ahead
   * is what keeps the rows. {@code SKIP LOCKED} lets another publisher take the next rows instead
   * of waiting. {@code MATERIALIZED}, so that the {@code LIMIT} is applied once whatever the join
   * order.
   */
  static final String CLAIM =
      """
      WITH free AS MATERIALIZED (
        SELECT id FROM message_outbox
        WHERE available_at <= now()
        ORDER BY id LIMIT :limit
        FOR UPDATE SKIP LOCKED)
      UPDATE message_outbox o
      SET available_at = now() + make_interval(secs => :leaseSeconds)
      FROM encrypted_message m
      WHERE o.id IN (SELECT id FROM free) AND m.id = o.message_id
      RETURNING o.id, o.message_id, m.recipient_sub, m.recipient_device_id, o.traceparent
      """;

  static final String REMOVE = "DELETE FROM message_outbox WHERE id = :id";

  static final String RETRY_AFTER =
      """
      UPDATE message_outbox
      SET available_at = now() + make_interval(secs => :delaySeconds)
      WHERE id = :id
      """;

  static final String OLDEST_AGE_SECONDS =
      """
      SELECT greatest(coalesce(extract(epoch FROM now() - min(created_at)), 0), 0)::float8
      FROM message_outbox
      """;
}
