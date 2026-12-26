package com.cloak.server.support;

import static org.awaitility.Awaitility.await;

import io.micrometer.observation.Observation;
import io.micrometer.observation.ObservationHandler;
import io.micrometer.observation.ObservationRegistry;
import io.micrometer.tracing.handler.TracingObservationHandler;
import java.time.Duration;
import java.util.concurrent.atomic.AtomicReference;

/**
 * The trace of one message this server ingests. Every test shares one Tempo, so "the first ingest
 * trace" may be another test's: this takes the id from the server's own ingest observation instead.
 */
public final class IngestTrace {

  private final AtomicReference<String> traceId = new AtomicReference<>();

  private IngestTrace() {}

  /**
   * Captures the next frame ingested: call it just before sending the only frame, as tests run one
   * at a time. The handler stays registered with the shared context, and does nothing once it has a
   * trace id.
   */
  public static IngestTrace ofNextFrame(ObservationRegistry observations) {
    var trace = new IngestTrace();
    observations
        .observationConfig()
        .observationHandler(
            new ObservationHandler<Observation.Context>() {
              @Override
              public void onStop(Observation.Context context) {
                TracingObservationHandler.TracingContext tracing =
                    context.getRequired(TracingObservationHandler.TracingContext.class);
                trace.traceId.compareAndSet(null, tracing.getSpan().context().traceId());
              }

              @Override
              public boolean supportsContext(Observation.Context context) {
                return "cloak.ws.ingest".equals(context.getName());
              }
            });
    return trace;
  }

  /** The trace id, once the frame has been handled. */
  public String id() {
    await().atMost(Duration.ofSeconds(15)).until(() -> traceId.get() != null);
    return traceId.get();
  }

  /**
   * The trace as Tempo holds it, once it has the ingest span and both ends of the Kafka hop. Spans
   * arrive in batches, and the consumer's ends last, after the delivery.
   */
  public String awaitDelivered() {
    String id = id();
    return await()
        .atMost(Duration.ofSeconds(30))
        .pollInterval(Duration.ofSeconds(1))
        .until(
            () -> String.valueOf(Telemetry.getTraceById(id)),
            trace ->
                trace.contains("cloak.ws.ingest")
                    && trace.contains("cloak.messages.outbound send")
                    && trace.contains("cloak.messages.outbound process"));
  }
}
