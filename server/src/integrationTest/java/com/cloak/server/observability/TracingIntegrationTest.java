package com.cloak.server.observability;

import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.support.IngestTrace;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import io.micrometer.observation.ObservationRegistry;
import java.net.URI;
import java.util.Base64;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketHttpHeaders;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.client.standard.StandardWebSocketClient;
import org.springframework.web.socket.handler.TextWebSocketHandler;

/**
 * Asserts the message round-trip produces one connected distributed trace exported over OTLP and
 * visible in Tempo: the manual {@code cloak.ws.ingest} WebSocket-ingest span, with the Kafka
 * producer/consumer hop on the same trace (context propagated through the delivery backbone). This
 * is the end-to-end "follow one message" capability from keel-spring-boot:observability.
 */
class TracingIntegrationTest extends IntegrationTestBase {

  @LocalServerPort int port;
  @Autowired ObservationRegistry observations;

  @Test
  @Tag("spec:observability/message-round-trip-is-one-trace")
  void messageRoundTrip_producesConnectedTrace_withWsIngestAndKafkaSpans() throws Exception {
    CompletableFuture<String> received = new CompletableFuture<>();
    String bobToken = Tokens.accessToken(issuerUri(), "bob");
    WebSocketHttpHeaders bobHeaders = new WebSocketHttpHeaders();
    bobHeaders.setBearerAuth(bobToken);
    final WebSocketSession bob =
        new StandardWebSocketClient()
            .execute(
                new TextWebSocketHandler() {
                  @Override
                  protected void handleTextMessage(WebSocketSession s, TextMessage m) {
                    received.complete(m.getPayload());
                  }
                },
                bobHeaders,
                URI.create("ws://localhost:" + port + "/ws"))
            .get();
    String bobSub = Tokens.subject(bobToken);

    String aliceToken = Tokens.accessToken(issuerUri(), "alice");
    WebSocketHttpHeaders aliceHeaders = new WebSocketHttpHeaders();
    aliceHeaders.setBearerAuth(aliceToken);
    WebSocketSession alice =
        new StandardWebSocketClient()
            .execute(
                new TextWebSocketHandler() {},
                aliceHeaders,
                URI.create("ws://localhost:" + port + "/ws"))
            .get();

    String b64 = Base64.getEncoder().encodeToString(new byte[] {4, 2, 4, 2});
    String conversationId = ConversationId.canonical(Tokens.subject(aliceToken), bobSub);
    final IngestTrace ownTrace = IngestTrace.ofNextFrame(observations);
    String frame =
        "{\"messageId\":\"%s\","
            + "\"toSub\":\"%s\",\"toDeviceId\":1,\"fromDeviceId\":1,"
            + "\"messageType\":2,\"conversationId\":\"%s\",\"ciphertext\":\"%s\"}";
    alice.sendMessage(
        new TextMessage(frame.formatted(UUID.randomUUID(), bobSub, conversationId, b64)));
    received.get(15, TimeUnit.SECONDS); // ensure the full path ran before asserting on the trace

    // One trace must carry the WS-ingest span and, over the outbound topic, the producer and
    // consumer spans.
    ownTrace.awaitDelivered();

    alice.close();
    bob.close();
  }
}
