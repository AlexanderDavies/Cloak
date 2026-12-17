package com.cloak.server.observability;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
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
import org.springframework.test.web.servlet.client.RestTestClient;

/**
 * Telemetry fails open (keel-otel:telemetry §8): with the OTLP endpoint hung (it accepts
 * connections and never answers), requests keep succeeding at their usual speed while trace batches
 * and metric pushes are stuck on it.
 */
class TelemetryFailsOpenIntegrationTest extends IntegrationTestBase {

  /** Accepts connections (the backlog does) and never answers: a hung Collector. */
  private static final ServerSocket HUNG = open();

  private static final String HUNG_URL = "http://127.0.0.1:" + HUNG.getLocalPort();

  @LocalServerPort int port;
  @Autowired SpanExporter spanExporter;

  /**
   * Every OTLP exporter points at the hung endpoint. Beans, because the base class's dynamic
   * properties win over a subclass's.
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
  void collectorHung_requestsOverSeveralExports_eachSucceedsWithinOneSecond() throws Exception {
    assertThat(spanExporter.toString()).as("traces go to the hung endpoint").contains(HUNG_URL);
    RestTestClient client =
        RestTestClient.bindToServer().baseUrl("http://localhost:" + port).build();
    String token = Tokens.accessToken(issuerUri(), "alice");

    // Past one 5 s trace batch and several 1 s metric pushes, all stuck on the hung endpoint.
    long until = System.nanoTime() + Duration.ofSeconds(7).toNanos();
    int requests = 0;
    while (System.nanoTime() < until) {
      long start = System.nanoTime();
      client
          .get()
          .uri("/v1/me")
          .header(HttpHeaders.AUTHORIZATION, "Bearer " + token)
          .exchange()
          .expectStatus()
          .isOk();
      assertThat(Duration.ofNanos(System.nanoTime() - start)).isLessThan(Duration.ofSeconds(1));
      requests++;
      Thread.sleep(250);
    }
    assertThat(requests).isGreaterThan(10);
  }

  private static ServerSocket open() {
    try {
      return new ServerSocket(0);
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
  }
}
