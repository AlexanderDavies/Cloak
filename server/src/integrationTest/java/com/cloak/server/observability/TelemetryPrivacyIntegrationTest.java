package com.cloak.server.observability;

import static org.assertj.core.api.Assertions.assertThat;
import static org.awaitility.Awaitility.await;

import com.cloak.server.domain.device.DeviceKeyBundle;
import com.cloak.server.domain.device.KyberPreKey;
import com.cloak.server.domain.device.OneTimePreKey;
import com.cloak.server.domain.device.SignedPreKey;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.port.output.device.DeviceKeyRepositoryPort;
import com.cloak.server.support.IngestTrace;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Telemetry;
import com.cloak.server.support.Tokens;
import io.micrometer.observation.ObservationRegistry;
import java.io.IOException;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpRequest.BodyPublishers;
import java.net.http.HttpResponse.BodyHandlers;
import java.nio.charset.StandardCharsets;
import java.security.SecureRandom;
import java.time.Duration;
import java.util.ArrayList;
import java.util.Base64;
import java.util.List;
import java.util.Locale;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.web.socket.TextMessage;
import org.springframework.web.socket.WebSocketHttpHeaders;
import org.springframework.web.socket.WebSocketSession;
import org.springframework.web.socket.client.standard.StandardWebSocketClient;
import org.springframework.web.socket.handler.TextWebSocketHandler;

/**
 * The privacy guard for telemetry (root CLAUDE.md §1/§2/§6, server/CLAUDE.md, Project notes): no
 * ciphertext, message body, key or PII may appear in any exported signal, and no {@code sub} is in
 * a message's trace or logs, or is a metric label. Routes a message carrying a recognisable
 * ciphertext sentinel and the recipient's current identity key, between users made for this test,
 * then looks at that message's own trace and at the logs. If this fails, an instrumentation point
 * is leaking: fix the leak, never the test.
 *
 * <p>It starts its own context. Each context that starts resets Logback and attaches its own OTLP
 * appender, so after another test's context only that one gets log lines: in the whole suite, the
 * hung one of {@code TelemetryFailsOpenIntegrationTest}, and then nothing logged here reaches Loki.
 */
@ExtendWith(OutputCaptureExtension.class)
@DirtiesContext(classMode = DirtiesContext.ClassMode.BEFORE_CLASS)
class TelemetryPrivacyIntegrationTest extends IntegrationTestBase {

  private static final String MARKED_TEXT = "CIPHERTEXT-SENTINEL-7Z9Q";

  // Base64 of a unique marker; this is exactly what travels in the WS frame as the "ciphertext".
  private static final String SENTINEL =
      Base64.getEncoder().encodeToString(MARKED_TEXT.getBytes(StandardCharsets.UTF_8));

  private static final String SERVER_LOGS = "{service_name=\"cloak-server\"}";

  private static final Logger log = LoggerFactory.getLogger(TelemetryPrivacyIntegrationTest.class);

  private final HttpClient http = HttpClient.newHttpClient();

  @LocalServerPort int port;
  @Autowired ObservationRegistry observations;
  @Autowired DeviceKeyRepositoryPort devices;

  private final List<String> userIds = new ArrayList<>();
  private final List<WebSocketSession> sockets = new ArrayList<>();

  @AfterEach
  void disconnectAndDeleteUsers() throws IOException {
    for (WebSocketSession socket : sockets) {
      socket.close();
    }
    userIds.forEach(IntegrationTestBase::deleteUser);
  }

  @Test
  @Tag("spec:observability/no-ciphertext-or-subject-leaks")
  void noCiphertextOrSub_leaksIntoMetricsTracesOrLogs() throws Exception {
    CompletableFuture<String> received = new CompletableFuture<>();
    String bobToken = newUserToken("bob");
    String aliceToken = newUserToken("alice");
    String bobSub = Tokens.subject(bobToken);
    String aliceSub = Tokens.subject(aliceToken);
    // The recipient's real current key, so the message that names it is accepted.
    String identityKey = register(bobSub);
    connect(
        bobToken,
        new TextWebSocketHandler() {
          @Override
          protected void handleTextMessage(WebSocketSession s, TextMessage m) {
            received.complete(m.getPayload());
          }
        });
    WebSocketSession alice = connect(aliceToken, new TextWebSocketHandler() {});

    final IngestTrace ownTrace = IngestTrace.ofNextFrame(observations);
    String frame =
        "{\"messageId\":\"%s\",\"toSub\":\"%s\",\"toDeviceId\":1,\"fromDeviceId\":1,"
            + "\"messageType\":2,\"conversationId\":\"%s\",\"ciphertext\":\"%s\","
            + "\"toIdentityKey\":\"%s\"}";
    alice.sendMessage(
        new TextMessage(
            frame.formatted(
                UUID.randomUUID(),
                bobSub,
                ConversationId.canonical(aliceSub, bobSub),
                SENTINEL,
                identityKey)));
    received.get(15, TimeUnit.SECONDS); // full path ran (persist → publish → consume → deliver)
    String trace = ownTrace.awaitDelivered();
    awaitLogsWrittenSoFar();

    List<String> secrets = List.of(SENTINEL, MARKED_TEXT, identityKey, aliceSub, bobSub);
    assertThat(trace).doesNotContain(secrets);
    // This message's lines, with their attributes; then every line's text, since a line written
    // outside the trace would not be among them, and these values are this test's own.
    assertThat(Telemetry.logsContaining(SERVER_LOGS + " | trace_id=\"" + ownTrace.id() + "\""))
        .doesNotContain(secrets);
    for (String secret : secrets) {
      assertThat(Telemetry.logsContaining(SERVER_LOGS + " |= \"" + secret + "\"")).isEmpty();
    }

    // No app metric may carry a PII / high-cardinality identity label (e.g. a recipient sub).
    // Inspect the label names on the app's own cloak_* series and assert none look like PII.
    // Catches any future PII label whatever its name — not just a couple of fixed names.
    List<String> cloakMetricLabels = new ArrayList<>();
    Telemetry.promLabelNames("{__name__=~\"cloak_.*\"}")
        .forEach(n -> cloakMetricLabels.add(n.asString()));
    assertThat(cloakMetricLabels).as("inspected real cloak_* metric labels").contains("__name__");
    assertThat(cloakMetricLabels)
        .as("no PII/identity label on app metrics")
        .noneMatch(
            name ->
                name.toLowerCase(Locale.ROOT)
                    .matches(".*(sub|user|email|recipient|sender|ciphertext|device|phone).*"));
  }

  /** The path of a key fetch holds the contact's sub, also where no route takes it. */
  @Test
  void failedKeyRequests_leaveNoSubInTracesOrLogs(CapturedOutput output) throws Exception {
    String token = newUserToken("alice");
    String sub = UUID.randomUUID().toString();

    for (String request : List.of("GET %s 404", "GET %s/more 404", "DELETE %s 405")) {
      String[] parts = request.split(" ");
      var response =
          http.send(
              HttpRequest.newBuilder(
                      URI.create(
                          "http://localhost:" + port + parts[1].formatted("/v1/keys/" + sub)))
                  .method(parts[0], BodyPublishers.noBody())
                  .header("Authorization", "Bearer " + token)
                  .timeout(Duration.ofSeconds(10))
                  .build(),
              BodyHandlers.ofString());
      assertThat(response.statusCode()).isEqualTo(Integer.parseInt(parts[2]));

      String traceId = response.headers().firstValue("X-Trace-Id").orElseThrow();
      assertThat(awaitTraceOfRequest(traceId)).doesNotContain(sub);
      assertThat(output.getAll().lines().filter(line -> line.contains(traceId)))
          .isNotEmpty()
          .noneMatch(line -> line.contains(sub));
    }
  }

  /** The request's own span ends last, so the others are there too, or in the same batch. */
  private static String awaitTraceOfRequest(String traceId) {
    return await()
        .atMost(Duration.ofSeconds(30))
        .pollInterval(Duration.ofSeconds(1))
        .until(
            () -> String.valueOf(Telemetry.getTraceById(traceId)),
            trace -> trace.contains("SPAN_KIND_SERVER"));
  }

  /**
   * Waits until a line written now is in Loki. Log records are exported in the order written, so
   * every line about a message already handled is then there too, and an absent value means "not
   * logged" rather than "not exported yet".
   */
  private void awaitLogsWrittenSoFar() {
    String marker = "privacy-marker-" + UUID.randomUUID();
    log.info(marker);
    await()
        .atMost(Duration.ofSeconds(30))
        .pollInterval(Duration.ofSeconds(1))
        .until(() -> !Telemetry.logsContaining(SERVER_LOGS + " |= \"" + marker + "\"").isEmpty());
  }

  private String newUserToken(String name) {
    String username = "privacy-" + name + "-" + UUID.randomUUID();
    userIds.add(createUser(username, Tokens.PASSWORD));
    return Tokens.accessToken(issuerUri(), username);
  }

  /** Registers device 1 of {@code sub} and returns its identity key in base64. */
  private String register(String sub) {
    byte[] identityKey = new byte[33];
    new SecureRandom().nextBytes(identityKey);
    identityKey[0] = 0x05;
    devices.upsert(
        sub,
        DeviceKeyBundle.of(
            1,
            1,
            identityKey,
            new SignedPreKey(1, identityKey, new byte[64]),
            new KyberPreKey(1, new byte[1569], new byte[64]),
            List.of(new OneTimePreKey(1, identityKey))));
    return Base64.getEncoder().encodeToString(identityKey);
  }

  private WebSocketSession connect(String token, TextWebSocketHandler handler) throws Exception {
    var headers = new WebSocketHttpHeaders();
    headers.setBearerAuth(token);
    WebSocketSession socket =
        new StandardWebSocketClient()
            .execute(handler, headers, URI.create("ws://localhost:" + port + "/ws"))
            .get();
    sockets.add(socket);
    return socket;
  }
}
