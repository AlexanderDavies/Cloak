package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.awaitility.Awaitility.await;
import static org.mockito.Mockito.clearInvocations;
import static org.mockito.Mockito.timeout;
import static org.mockito.Mockito.verify;

import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageOutboxPort;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.OutboundTopic;
import com.cloak.server.usecase.PublishOutboxUseCase;
import com.cloak.server.usecase.RouteMessageCommand;
import com.cloak.server.usecase.RouteMessageUseCase;
import com.cloak.server.usecase.RouteOutcome;
import io.micrometer.core.instrument.MeterRegistry;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.Nested;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.context.bean.override.mockito.MockitoSpyBean;
import org.springframework.transaction.IllegalTransactionStateException;
import org.springframework.transaction.support.TransactionTemplate;

/**
 * A stored message is published however long Kafka, or the server, was away. The producer gives up
 * fast here; other contexts share the database and may publish a row instead, with the real
 * timeouts, so waits are long and each test looks for its own message only.
 */
@TestPropertySource(
    properties = {
      "spring.kafka.producer.properties.max.block.ms=1000",
      "spring.kafka.producer.properties.request.timeout.ms=1000",
      "spring.kafka.producer.properties.delivery.timeout.ms=2000"
    })
class OutboxIntegrationTest extends IntegrationTestBase {

  /** Longer than another context's publisher can hold a row: a failed delivery, or its lease. */
  private static final Duration PATIENCE = Duration.ofSeconds(100);

  @Autowired RouteMessageUseCase routeMessage;
  @Autowired MessageOutboxPort outbox;
  @Autowired TransactionTemplate tx;
  @Autowired JdbcTemplate jdbc;
  @Autowired MeterRegistry meters;

  private final String id = UUID.randomUUID().toString();

  @Test
  @Tag("spec:messaging/kafka-outage-delays-live-delivery-only")
  void kafkaOutage_messageIsAccepted_andPublishedAfterwards() {
    route(routeMessage, UUID.randomUUID().toString()); // untimed: pays for the server's warm-up

    whileKafkaIsPaused(
        () -> {
          long start = System.nanoTime();
          assertThat(route(routeMessage, id)).containsExactly(RouteOutcome.ACCEPTED);
          assertThat(Duration.ofNanos(System.nanoTime() - start)).isLessThan(Duration.ofSeconds(1));
          await()
              .during(Duration.ofSeconds(4)) // past this producer's delivery timeout
              .atMost(Duration.ofSeconds(8))
              .until(() -> outboxRows() == 1);
        });

    assertThat(OutboundTopic.awaitRecord(id)).isNotNull();
    awaitRowGone();
  }

  @Test
  @Tag("spec:messaging/server-stop-before-publishing")
  void rowLeftBehindByStoppedServer_isPublished() {
    insertMessageAndRow("now()", "now()");

    assertThat(OutboundTopic.awaitRecord(id)).isNotNull();
    awaitRowGone();
  }

  @Test
  void expiredClaim_isTakenOver() {
    insertMessageAndRow("now() + interval '1 second'", "now()");

    assertThat(OutboundTopic.awaitRecord(id)).isNotNull();
    awaitRowGone();
  }

  @Test
  @Tag("spec:observability/stuck-publishing-shows-as-age")
  void oldestAge_growsWhileStuck_andReturnsToZero() {
    insertMessageAndRow("now() + interval '1 hour'", "now() - interval '10 minutes'");

    double age = oldestAge();
    assertThat(age).isGreaterThanOrEqualTo(600);
    await().atMost(Duration.ofSeconds(10)).until(() -> oldestAge() >= age + 1);

    jdbc.update("UPDATE message_outbox SET available_at = now() WHERE message_id = ?::uuid", id);

    await().atMost(PATIENCE).until(() -> oldestAge() == 0);
    assertThat(outboxRows()).isZero();
  }

  @Test
  void messageDeletedWhileClaimed_itsRowGoesToo_andNothingFails() {
    insertMessageAndRow("now() + interval '1 hour'", "now()");
    long row =
        jdbc.queryForObject(
            "SELECT id FROM message_outbox WHERE message_id = ?::uuid", Long.class, id);

    jdbc.update("DELETE FROM encrypted_message WHERE id = ?::uuid", id);

    assertThat(outboxRows()).isZero();
    assertThatCode(() -> outbox.retryAfter(row, Duration.ofSeconds(5))).doesNotThrowAnyException();
    assertThatCode(() -> outbox.remove(row)).doesNotThrowAnyException();
  }

  @Test
  void addOutsideTransaction_isRefused() {
    assertThatThrownBy(() -> outbox.add(new MessageId(id)))
        .isInstanceOf(IllegalTransactionStateException.class);
  }

  private void insertMessageAndRow(String availableAt, String createdAt) {
    tx.executeWithoutResult(
        status -> {
          jdbc.update(
              "INSERT INTO encrypted_message (id, sender_sub, recipient_sub, ciphertext,"
                  + " conversation_id, sender_device_id, recipient_device_id, message_type)"
                  + " VALUES (?::uuid, 'outbox-sender', 'outbox-recipient', ?, ?, 1, 1, 2)",
              id,
              new byte[] {1},
              ConversationId.canonical("outbox-sender", "outbox-recipient"));
          jdbc.update(
              "INSERT INTO message_outbox (message_id, available_at, created_at)"
                  + " VALUES (?::uuid, %s, %s)".formatted(availableAt, createdAt),
              id);
        });
  }

  private int outboxRows() {
    return jdbc.queryForObject(
        "SELECT count(*) FROM message_outbox WHERE message_id = ?::uuid", Integer.class, id);
  }

  private void awaitRowGone() {
    await().atMost(PATIENCE).until(() -> outboxRows() == 0);
  }

  private double oldestAge() {
    return meters.get("cloak.outbox.oldest.age").gauge().value();
  }

  private static List<RouteOutcome> route(RouteMessageUseCase useCase, String id) {
    var outcomes = new ArrayList<RouteOutcome>();
    useCase.route(
        new RouteMessageCommand(
            id,
            "outbox-sender",
            "outbox-recipient",
            ConversationId.canonical("outbox-sender", "outbox-recipient"),
            1,
            1,
            2,
            new byte[] {1, 2, 3},
            null),
        outcomes::add);
    return outcomes;
  }

  /** The poll is an hour away, so only the commit can start the publisher. */
  @Nested
  @TestPropertySource(properties = "cloak.outbox.poll-delay=1h")
  class WithoutThePoll {

    @Autowired RouteMessageUseCase routeMessage;
    @MockitoSpyBean PublishOutboxUseCase publishOutbox;

    @Test
    void liveMessage_isPublishedWithoutWaitingForThePoll() {
      verify(publishOutbox, timeout(10_000).atLeastOnce()).publishPending(); // the poll at start
      clearInvocations(publishOutbox);

      route(routeMessage, UUID.randomUUID().toString());

      verify(publishOutbox, timeout(5_000).atLeastOnce()).publishPending();
    }
  }
}
