package com.cloak.server.observability;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.support.IntegrationTestBase;
import io.opentelemetry.sdk.logs.export.LogRecordExporter;
import io.opentelemetry.sdk.trace.SdkTracerProvider;
import io.opentelemetry.sdk.trace.export.SpanExporter;
import java.time.Duration;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;

/**
 * Every span and log export is bounded (keel-otel:telemetry §8): 10 s per export, 2 s to connect,
 * and the span processor waits 10 s at most, read from the objects the SDK was built with rather
 * than from the configuration. Not read here: the span queue size (the processor does not print it)
 * and the metrics sender's bounds (fixed by Micrometer at 1 s and 10 s, not configurable).
 */
class OtlpExportBoundsIntegrationTest extends IntegrationTestBase {

  @Autowired SpanExporter spanExporter;
  @Autowired LogRecordExporter logExporter;
  @Autowired SdkTracerProvider tracerProvider;

  @Test
  void otlpExporters_exportAndConnect_areBounded() {
    assertThat(spanExporter.toString())
        .as("span exporter: 10 s per export, 2 s to connect")
        .contains("timeoutNanos=" + Duration.ofSeconds(10).toNanos())
        .contains("connectTimeoutNanos=" + Duration.ofSeconds(2).toNanos());
    assertThat(logExporter.toString())
        .as("log exporter: 10 s per export, 2 s to connect")
        .contains("timeoutNanos=" + Duration.ofSeconds(10).toNanos())
        .contains("connectTimeoutNanos=" + Duration.ofSeconds(2).toNanos());
    assertThat(tracerProvider.toString())
        .as("span processor: waits 10 s at most per export")
        .contains("exporterTimeoutNanos=" + Duration.ofSeconds(10).toNanos());
  }
}
