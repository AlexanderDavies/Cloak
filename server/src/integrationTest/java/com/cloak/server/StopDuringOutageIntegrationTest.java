package com.cloak.server;

import static org.awaitility.Awaitility.await;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.timeout;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;

import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageOutboxPort.OutboxEntry;
import com.cloak.server.port.output.message.MessagePublisherPort;
import com.cloak.server.port.output.message.MessageRepositoryPort;
import com.cloak.server.support.IntegrationTestBase;
import java.time.Duration;
import java.util.UUID;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.kafka.config.KafkaListenerEndpointRegistry;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.context.bean.override.mockito.MockitoSpyBean;

/** The consumer is waiting for an outage to end, its next try an hour away, when it is stopped. */
@DirtiesContext
@TestPropertySource(
    properties = {
      "spring.kafka.consumer.group-id=stop-during-outage-test",
      "cloak.delivery.outage-retry-delay=1h"
    })
class StopDuringOutageIntegrationTest extends IntegrationTestBase {

  @MockitoSpyBean MessageRepositoryPort messages;
  @Autowired MessagePublisherPort publisher;
  @Autowired KafkaListenerEndpointRegistry listeners;

  @Test
  void stop_isNotHeldUpByTheWait() throws Exception {
    var id = new MessageId(UUID.randomUUID().toString()); // not stored: others skip its record
    doThrow(new DataAccessResourceFailureException("database is down"))
        .when(messages)
        .findDeliverable(id);
    publisher
        .publish(new OutboxEntry(1, id, "recipient-" + UUID.randomUUID(), 1, null))
        .get(30, TimeUnit.SECONDS);
    verify(messages, timeout(60_000)).findDeliverable(id);
    var container = listeners.getListenerContainers().iterator().next();

    container.stop(() -> {}); // returns at once; stop() gives up waiting after 10 s

    await().atMost(Duration.ofSeconds(3)).until(() -> !container.isChildRunning());
    verify(messages, times(1)).findDeliverable(id);
  }
}
