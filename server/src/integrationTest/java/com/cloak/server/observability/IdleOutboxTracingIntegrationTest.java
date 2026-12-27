package com.cloak.server.observability;

import static org.assertj.core.api.Assertions.assertThat;
import static org.awaitility.Awaitility.await;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyInt;
import static org.mockito.Mockito.atLeast;
import static org.mockito.Mockito.timeout;
import static org.mockito.Mockito.verify;

import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.port.output.message.MessageOutboxPort;
import com.cloak.server.support.IngestTrace;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Telemetry;
import com.cloak.server.support.Tokens;
import io.micrometer.observation.ObservationRegistry;
import java.net.URI;
import java.time.Duration;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.context.bean.override.mockito.MockitoSpyBean;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketHttpHeaders;
import org.springframework.web.socket.client.standard.StandardWebSocketClient;
import org.springframework.web.socket.handler.TextWebSocketHandler;

/**
 * An idle outbox is polled every second, and none of that is exported as a trace: it would bury the
 * real ones. What does something for a message, a request or the expiry job is still traced whole.
 * Every test shares one Tempo, so this context marks its own spans with a resource attribute.
 */
@TestPropertySource(
    properties = {
      "management.opentelemetry.resource-attributes.cloak.test=idle-outbox",
      "cloak.outbox.poll-delay=200ms",
      "cloak.messages.expiry-initial-delay=1s",
      "spring.datasource.hikari.maximum-pool-size=4"
    })
class IdleOutboxTracingIntegrationTest extends IntegrationTestBase {

  private static final String OWN_SPANS = "resource.cloak.test=\"idle-outbox\"";

  @LocalServerPort int port;
  @Autowired ObservationRegistry observations;
  @MockitoSpyBean MessageOutboxPort outbox;

  @Test
  void idlePolls_exportNoTrace_andRealWorkStaysWhole() throws Exception {
    verify(outbox, timeout(20_000).atLeast(10)).claim(anyInt(), any());
    verify(outbox, atLeast(5)).oldestAge();

    // Sent after those polls. Spans are exported in the order they end, so once this message's
    // trace has arrived, any of the polls' would have too.
    String trace = routeMessage();

    assertThat(trace)
        .contains("\"query\"", "cloak.outbox.publish", "cloak.messages.outbound process");
    await()
        .atMost(Duration.ofSeconds(30))
        .pollInterval(Duration.ofSeconds(1))
        .untilAsserted(
            () ->
                assertThat(rootSpansOfOwnTraces())
                    .containsOnlyOnce("cloak.ws.ingest")
                    .contains("task expireMessagesJob.run"));
    assertThat(rootSpansOfOwnTraces())
        .doesNotContain("task outboxPublisherJob.poll", "connection", "query", "result-set");
    // The expiry job's database work is in its own trace.
    assertThat(
            Telemetry.traceExists(
                "{%s && name=\"task expireMessagesJob.run\"} >> {name=\"query\"}"
                    .formatted(OWN_SPANS)))
        .isTrue();
  }

  private static List<String> rootSpansOfOwnTraces() {
    return Telemetry.rootSpans("{" + OWN_SPANS + "}");
  }

  /** Routes one frame from alice to bob and returns its trace, once both Kafka ends are in it. */
  private String routeMessage() throws Exception {
    String token = Tokens.accessToken(issuerUri(), "alice");
    String recipient = Tokens.subject(Tokens.accessToken(issuerUri(), "bob"));
    var headers = new WebSocketHttpHeaders();
    headers.setBearerAuth(token);
    try (var alice =
        new StandardWebSocketClient()
            .execute(
                new TextWebSocketHandler() {},
                headers,
                URI.create("ws://localhost:" + port + "/ws"))
            .get()) {
      IngestTrace ownTrace = IngestTrace.ofNextFrame(observations);
      alice.sendMessage(
          new TextMessage(
              ("{\"messageId\":\"%s\",\"toSub\":\"%s\",\"toDeviceId\":1,\"fromDeviceId\":1,"
                      + "\"messageType\":2,\"conversationId\":\"%s\",\"ciphertext\":\"AQID\"}")
                  .formatted(
                      UUID.randomUUID(),
                      recipient,
                      ConversationId.canonical(Tokens.subject(token), recipient))));
      return ownTrace.awaitDelivered();
    }
  }
}
