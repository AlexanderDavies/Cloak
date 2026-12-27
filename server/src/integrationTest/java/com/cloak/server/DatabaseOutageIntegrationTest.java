package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.catchThrowable;
import static org.awaitility.Awaitility.await;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.when;

import com.cloak.server.adapter.input.websocket.WebSocketSessionRegistry;
import com.cloak.server.common.config.DeliveryOutages;
import com.cloak.server.domain.message.Ciphertext;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageOutboxPort.OutboxEntry;
import com.cloak.server.port.output.message.MessagePublisherPort;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import com.cloak.server.support.DeadLetterTopic;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.OutboundTopic;
import com.github.dockerjava.api.DockerClient;
import io.micrometer.core.instrument.MeterRegistry;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.net.ServerSocket;
import java.time.Duration;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.CopyOnWriteArrayList;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.jdbc.autoconfigure.JdbcConnectionDetails;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.context.TestPropertySource;
import org.springframework.transaction.support.TransactionTemplate;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketSession;
import org.testcontainers.DockerClientFactory;
import org.testcontainers.containers.PostgreSQLContainer;

/**
 * The database really goes away: it is stopped, or stops answering. This context has a Postgres of
 * its own, so no other context notices, and a consumer group of its own, so it reads every record.
 */
@ExtendWith(OutputCaptureExtension.class)
@DirtiesContext
@TestPropertySource(
    properties = {
      "spring.kafka.consumer.group-id=" + DatabaseOutageIntegrationTest.GROUP,
      "cloak.delivery.outage-retry-delay=200ms",
      "spring.datasource.hikari.connection-timeout=1000"
    })
class DatabaseOutageIntegrationTest extends IntegrationTestBase {

  static final String GROUP = "database-outage-test";

  private static final Duration PATIENCE = Duration.ofSeconds(60);
  private static final PostgreSQLContainer<?> DATABASE = newPostgres();

  static {
    // A port of our choosing: Docker would pick another one when the container starts again.
    DATABASE.setPortBindings(List.of("127.0.0.1:" + freePort() + ":5432"));
    DATABASE.start();
  }

  @Autowired MessageRepositoryPort messages;
  @Autowired MessagePublisherPort publisher;
  @Autowired WebSocketSessionRegistry sessions;
  @Autowired TransactionTemplate tx;
  @Autowired JdbcTemplate jdbc;
  @Autowired MeterRegistry meters;

  private final DockerClient docker = DockerClientFactory.instance().client();
  private final String sender = "sender-" + UUID.randomUUID();
  private final String recipient = "recipient-" + UUID.randomUUID();
  private final MessageId before = new MessageId(UUID.randomUUID().toString());
  private final MessageId during = new MessageId(UUID.randomUUID().toString());
  private final List<String> frames = new CopyOnWriteArrayList<>();
  private final WebSocketSession session = mock(WebSocketSession.class);

  /** A bean, as the base class's properties win over ours. Flyway follows it. */
  @TestConfiguration
  static class OwnDatabase {
    @Bean
    @Primary
    JdbcConnectionDetails ownDatabase() {
      return new JdbcConnectionDetails() {
        @Override
        public String getJdbcUrl() {
          return DATABASE.getJdbcUrl();
        }

        @Override
        public String getUsername() {
          return "cloak_app";
        }

        @Override
        public String getPassword() {
          return "local-only-app";
        }
      };
    }
  }

  @BeforeEach
  void recipientIsConnected() throws Exception {
    when(session.getId()).thenReturn("session");
    when(session.isOpen()).thenReturn(true);
    doAnswer(call -> frames.add(call.<TextMessage>getArgument(0).getPayload()))
        .when(session)
        .sendMessage(any());
    sessions.add(recipient, session);
  }

  @AfterEach
  void recipientDisconnects() {
    sessions.remove(recipient, session);
  }

  @Test
  @Tag("spec:messaging/outage-delays-delivery")
  void databaseOutage_recordIsDeliveredAfterwards_notSetAside(CapturedOutput output)
      throws Exception {
    store(before);
    store(during);
    publish(before);
    awaitDelivered(before); // so the consumer is reading, over a connection that works

    docker.stopContainerCmd(DATABASE.getContainerId()).exec();
    try {
      publish(during);
      var record = OutboundTopic.awaitRecord(during.value());
      String failed =
          "Delivery of %s-%d@%d failed"
              .formatted(record.topic(), record.partition(), record.offset());
      await()
          .atMost(PATIENCE)
          .until(() -> output.getAll().lines().filter(line -> line.contains(failed)).count() > 4);
      assertThat(output.getAll().lines().filter(line -> line.contains(failed)))
          .allMatch(line -> line.contains("waiting for the outage to end"));
      // Nobody can tell the age now, and the last one known would look healthy.
      await().atMost(PATIENCE).until(() -> Double.isNaN(oldestAge()));
    } finally {
      docker.startContainerCmd(DATABASE.getContainerId()).exec();
      awaitDatabaseAnswers();
    }

    awaitDelivered(during);
    assertThat(DeadLetterTopic.records(GROUP, recipient)).isEmpty();
    await().atMost(PATIENCE).until(() -> oldestAge() >= 0);
  }

  /**
   * Frozen, the database keeps its connections open and says nothing: no timeout of its own runs.
   */
  @Test
  void databaseThatStopsAnswering_isGivenUpOn_asAnOutage() throws Exception {
    var failure = new CompletableFuture<Throwable>();

    try {
      CompletableFuture.runAsync(
              () ->
                  tx.executeWithoutResult(
                      status -> {
                        jdbc.queryForObject("SELECT 1", Integer.class); // holds a connection now
                        docker.pauseContainerCmd(DATABASE.getContainerId()).exec();
                        failure.complete(catchThrowable(() -> messages.findDeliverable(before)));
                      }))
          .whenComplete((done, e) -> failure.completeExceptionally(e)); // failed before the query

      assertThat(failure.get(20, TimeUnit.SECONDS)).isNotNull().matches(DeliveryOutages::isOutage);
    } finally {
      if (isPaused()) {
        docker.unpauseContainerCmd(DATABASE.getContainerId()).exec();
      }
      awaitDatabaseAnswers();
    }
  }

  private boolean isPaused() {
    var state = docker.inspectContainerCmd(DATABASE.getContainerId()).exec().getState();
    return Boolean.TRUE.equals(state.getPaused());
  }

  private void awaitDatabaseAnswers() {
    await()
        .atMost(PATIENCE)
        .ignoreExceptions()
        .until(() -> jdbc.queryForObject("SELECT 1", Integer.class) == 1);
  }

  private void store(MessageId messageId) {
    messages.save(
        Message.create(
            messageId,
            sender,
            recipient,
            ConversationId.canonical(sender, recipient),
            1,
            1,
            2,
            new Ciphertext(new byte[] {1, 2, 3}),
            null));
  }

  private void publish(MessageId messageId) throws Exception {
    publisher.publish(new OutboxEntry(1, messageId, recipient, 1, null)).get(30, TimeUnit.SECONDS);
  }

  private void awaitDelivered(MessageId messageId) {
    await()
        .atMost(PATIENCE)
        .until(() -> frames.stream().anyMatch(frame -> frame.contains(messageId.value())));
  }

  private double oldestAge() {
    return meters.get("cloak.outbox.oldest.age").gauge().value();
  }

  private static int freePort() {
    try (var socket = new ServerSocket(0)) {
      return socket.getLocalPort();
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
  }
}
