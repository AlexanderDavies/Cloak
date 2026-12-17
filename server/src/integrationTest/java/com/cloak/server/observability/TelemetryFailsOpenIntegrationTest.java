package com.cloak.server.observability;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import io.micrometer.registry.otlp.OtlpConfig;
import io.opentelemetry.sdk.logs.export.LogRecordExporter;
import io.opentelemetry.sdk.trace.export.SpanExporter;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.net.ServerSocket;
import java.time.Duration;
import org.junit.jupiter.api.AfterAll;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.micrometer.metrics.autoconfigure.export.otlp.OtlpMetricsConnectionDetails;
import org.springframework.boot.micrometer.tracing.opentelemetry.autoconfigure.otlp.OtlpTracingConnectionDetails;
import org.springframework.boot.opentelemetry.autoconfigure.logging.otlp.OtlpLoggingConnectionDetails;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;
import org.springframework.http.HttpHeaders;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.web.servlet.client.RestTestClient;

/**
 * Telemetry fails open (keel-otel:telemetry §8): the server starts with the OTLP endpoint hung (it
 * accepts connections and never answers), and requests keep succeeding at their usual speed while
 * span batches and metric pushes wait on it. A guard: OTLP exporters never block the caller, so a
 * request could only slow down if something new put telemetry on the request path. Its own context,
 * closed after the class, so the hung exporters and its Kafka consumer don't outlive it.
 */
@DirtiesContext
class TelemetryFailsOpenIntegrationTest extends IntegrationTestBase {

  /** Accepts connections (the backlog does) and never answers: a hung Collector. */
  private static final ServerSocket HUNG = open();

  private static final String HUNG_URL = "http://127.0.0.1:" + HUNG.getLocalPort();

  @LocalServerPort int port;
  @Autowired SpanExporter spanExporter;
  @Autowired LogRecordExporter logExporter;
  @Autowired OtlpConfig metricsConfig;

  /**
   * Every OTLP exporter points at the hung endpoint. Beans, because the base class's dynamic
   * properties win over a subclass's; {@code @Primary} is belt and braces (Boot's own are
   * conditional on no such bean).
   */
  @TestConfiguration
  static class HungCollector {
    @Bean
    @Primary
    OtlpTracingConnectionDetails hungTraces() {
      return transport -> HUNG_URL + "/v1/traces";
    }

    @Bean
    @Primary
    OtlpLoggingConnectionDetails hungLogs() {
      return transport -> HUNG_URL + "/v1/logs";
    }

    @Bean
    @Primary
    OtlpMetricsConnectionDetails hungMetrics() {
      return () -> HUNG_URL + "/v1/metrics";
    }
  }

  @AfterAll
  static void closeHung() throws IOException {
    HUNG.close();
  }

  @Test
  void collectorHung_requestsWhileExportsWait_eachSucceedsWithinOneSecond() throws Exception {
    assertThat(spanExporter.toString()).as("spans go to the hung endpoint").contains(HUNG_URL);
    assertThat(logExporter.toString()).as("logs go to the hung endpoint").contains(HUNG_URL);
    assertThat(metricsConfig.url()).as("metrics go to the hung endpoint").startsWith(HUNG_URL);
    RestTestClient client =
        RestTestClient.bindToServer().baseUrl("http://localhost:" + port).build();
    String token = Tokens.accessToken(issuerUri(), "alice");
    // Untimed: the first request also pays for the server's own warm-up (dispatcher, keys, JIT).
    me(client, token);

    // Past the first 5 s span batch and the first 1 s metric push, both waiting on the endpoint.
    long until = System.nanoTime() + Duration.ofSeconds(7).toNanos();
    int requests = 0;
    while (System.nanoTime() < until) {
      long start = System.nanoTime();
      me(client, token);
      assertThat(Duration.ofNanos(System.nanoTime() - start)).isLessThan(Duration.ofSeconds(1));
      requests++;
      Thread.sleep(250);
    }
    assertThat(requests).isGreaterThan(10);
  }

  private static void me(RestTestClient client, String token) {
    client
        .get()
        .uri("/v1/me")
        .header(HttpHeaders.AUTHORIZATION, "Bearer " + token)
        .exchange()
        .expectStatus()
        .isOk();
  }

  private static ServerSocket open() {
    try {
      return new ServerSocket(0);
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
  }
}
