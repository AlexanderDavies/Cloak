package com.cloak.server.adapter.output.database.message;

import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageOutboxPort;
import io.micrometer.tracing.Span;
import io.micrometer.tracing.Tracer;
import io.micrometer.tracing.propagation.Propagator;
import java.time.Duration;
import java.util.Comparator;
import java.util.HashMap;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import org.springframework.context.ApplicationEventPublisher;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Repository;
import org.springframework.transaction.annotation.Propagation;
import org.springframework.transaction.annotation.Transactional;

/** JDBC adapter implementing {@link MessageOutboxPort} on {@code message_outbox}. */
@Repository
class MessageOutboxAdapter implements MessageOutboxPort {

  private final JdbcClient jdbc;
  private final ApplicationEventPublisher events;
  private final Tracer tracer;
  private final Propagator propagator;

  MessageOutboxAdapter(
      JdbcClient jdbc, ApplicationEventPublisher events, Tracer tracer, Propagator propagator) {
    this.jdbc = jdbc;
    this.events = events;
    this.tracer = tracer;
    this.propagator = propagator;
  }

  // MANDATORY: in a transaction of its own the row could outlive a message that is rolled back.
  @Override
  @Transactional(propagation = Propagation.MANDATORY)
  public void add(MessageId id) {
    jdbc.sql(MessageOutboxQueries.ADD)
        .param("messageId", UUID.fromString(id.value()))
        .param("traceparent", currentTraceparent())
        .update();
    events.publishEvent(new EntryAdded());
  }

  @Override
  public List<OutboxEntry> claim(int limit, Duration lease) {
    return jdbc
        .sql(MessageOutboxQueries.CLAIM)
        .param("limit", limit)
        .param("leaseSeconds", seconds(lease))
        .query(
            (rs, n) ->
                new OutboxEntry(
                    rs.getLong("id"),
                    new MessageId(rs.getString("message_id")),
                    rs.getString("recipient_sub"),
                    rs.getInt("recipient_device_id"),
                    rs.getString("traceparent")))
        .list()
        .stream()
        .sorted(Comparator.comparingLong(OutboxEntry::id)) // RETURNING promises no order
        .toList();
  }

  @Override
  public void remove(long id) {
    jdbc.sql(MessageOutboxQueries.REMOVE).param("id", id).update();
  }

  @Override
  public void retryAfter(long id, Duration delay) {
    jdbc.sql(MessageOutboxQueries.RETRY_AFTER)
        .param("id", id)
        .param("delaySeconds", seconds(delay))
        .update();
  }

  @Override
  public Duration oldestAge() {
    double age = jdbc.sql(MessageOutboxQueries.OLDEST_AGE_SECONDS).query(Double.class).single();
    return Duration.ofMillis(Math.round(age * 1000));
  }

  private String currentTraceparent() {
    Span span = tracer.currentSpan();
    if (span == null) {
      return null;
    }
    Map<String, String> headers = new HashMap<>();
    propagator.inject(span.context(), headers, Map::put);
    return headers.get("traceparent");
  }

  private static double seconds(Duration duration) {
    return duration.toMillis() / 1000.0;
  }
}
