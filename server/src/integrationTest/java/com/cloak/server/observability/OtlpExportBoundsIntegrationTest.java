package com.cloak.server.observability;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.support.IntegrationTestBase;
import io.micrometer.registry.otlp.OtlpConfig;
import io.opentelemetry.sdk.logs.export.LogRecordExporter;
import io.opentelemetry.sdk.trace.SdkTracerProvider;
import io.opentelemetry.sdk.trace.export.SpanExporter;
import java.time.Duration;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

/**
 * Every OTLP export is bounded (keel-otel:telemetry §8): 10 s at most per export and a short
 * connect timeout, read from the beans the SDK was built with rather than from the configuration.
 */
class OtlpExportBoundsIntegrationTest extends IntegrationTestBase {

  @Autowired SpanExporter spanExporter;
  @Autowired LogRecordExporter logExporter;
  @Autowired SdkTracerProvider tracerProvider;
  @Autowired OtlpConfig metricsConfig;

  @Test
  void otlpExporters_exportAndConnect_areBounded() {
    assertThat(spanExporter.toString())
        .contains("timeoutNanos=" + Duration.ofSeconds(10).toNanos())
        .contains("connectTimeoutNanos=" + Duration.ofSeconds(2).toNanos());
    assertThat(logExporter.toString())
        .contains("timeoutNanos=" + Duration.ofSeconds(10).toNanos())
        .contains("connectTimeoutNanos=" + Duration.ofSeconds(2).toNanos());
    assertThat(tracerProvider.toString())
        .contains("exporterTimeoutNanos=" + Duration.ofSeconds(10).toNanos());
    assertThat(metricsConfig.connectTimeout()).isEqualTo(Duration.ofSeconds(1));
    assertThat(metricsConfig.readTimeout()).isEqualTo(Duration.ofSeconds(10));
  }
}
