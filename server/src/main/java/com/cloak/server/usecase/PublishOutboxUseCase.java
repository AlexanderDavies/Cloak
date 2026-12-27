package com.cloak.server.usecase;

import com.cloak.server.port.output.message.MessageOutboxPort;
import com.cloak.server.port.output.message.MessageOutboxPort.OutboxEntry;
import com.cloak.server.port.output.message.MessagePublisherPort;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.Gauge;
import io.micrometer.core.instrument.MeterRegistry;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ExecutionException;
import java.util.function.BooleanSupplier;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.core.NestedExceptionUtils;
import org.springframework.stereotype.Component;

/**
 * Publishes the stored messages Kafka has not confirmed yet. An entry is removed only once Kafka
 * has confirmed it, so one may be published twice, and none is lost. No transaction is open while
 * Kafka answers. Not {@code @Observed}: a span around the run would become the parent of every
 * send, which belongs to its own message's trace.
 */
@Component
public class PublishOutboxUseCase {

  private static final int BATCH_SIZE = 100;

  /**
   * Longer than a batch takes at worst: a send that blocks (13 s: 5 s for the cluster id, 5 s for
   * metadata, 3 s for the schema), then a delivery timeout (30 s). What a stopped server had
   * claimed waits this long.
   */
  private static final Duration LEASE = Duration.ofSeconds(60);

  private static final Duration RETRY_DELAY = Duration.ofSeconds(5);

  private static final Logger log = LoggerFactory.getLogger(PublishOutboxUseCase.class);

  private final MessageOutboxPort outbox;
  private final MessagePublisherPort publisher;
  private final Counter failures;

  /**
   * As last refreshed: the thread that exports the metrics must never wait for the database. Not a
   * number while unknown, before the first refresh and after a failed one.
   */
  private volatile double oldestAgeSeconds = Double.NaN;

  /**
   * Creates the use case.
   *
   * @param outbox the messages still to be published
   * @param publisher delivery-backbone port (Kafka)
   * @param registry meter registry for the failure counter and the age of the oldest entry
   */
  public PublishOutboxUseCase(
      MessageOutboxPort outbox, MessagePublisherPort publisher, MeterRegistry registry) {
    this.outbox = outbox;
    this.publisher = publisher;
    this.failures =
        Counter.builder("cloak.outbox.failures")
            .description("Count of failed attempts to publish a stored message.")
            .register(registry);
    Gauge.builder("cloak.outbox.oldest.age", () -> oldestAgeSeconds)
        .description("Age of the oldest stored message still to be published, NaN if unknown.")
        .baseUnit("seconds")
        .register(registry);
  }

  /**
   * Publishes everything that is due, a batch at a time, in the order it was stored. Ends early
   * after a batch with a failure, whose entries are due again a little later.
   *
   * @param stopping asked before each batch: once true, no more are claimed
   */
  public void publishPending(BooleanSupplier stopping) {
    boolean more = true;
    while (more && !stopping.getAsBoolean()) {
      List<OutboxEntry> batch = outbox.claim(BATCH_SIZE, LEASE);
      more = !batch.isEmpty() && publish(batch);
    }
  }

  /**
   * Brings the exported age of the oldest entry up to date. If that fails the age is unknown: the
   * last one could look healthy for as long as the database is down.
   */
  public void refreshOldestAge() {
    double age = Double.NaN;
    try {
      age = outbox.oldestAge().toMillis() / 1000.0;
    } finally {
      oldestAgeSeconds = age;
    }
  }

  /** Whether every entry was published. */
  private boolean publish(List<OutboxEntry> batch) {
    List<CompletableFuture<Void>> sends = send(batch);
    String failure = null;
    for (int i = 0; i < sends.size(); i++) {
      long id = batch.get(i).id();
      try {
        // Bounded by the producer's delivery timeout.
        sends.get(i).get();
        outbox.remove(id);
      } catch (ExecutionException e) {
        failure = NestedExceptionUtils.getMostSpecificCause(e).getClass().getName();
        failures.increment();
        outbox.retryAfter(id, RETRY_DELAY);
      } catch (InterruptedException e) {
        Thread.currentThread().interrupt();
        throw new IllegalStateException("interrupted while publishing");
      }
    }
    for (OutboxEntry unsent : batch.subList(sends.size(), batch.size())) {
      outbox.retryAfter(unsent.id(), RETRY_DELAY);
    }
    if (failure != null) {
      // The exception's class only: its message can name the record.
      log.warn("Publishing stored messages failed, trying again shortly: {}", failure);
    }
    return failure == null;
  }

  /**
   * Sends the batch in order, up to the first send that throws. That one has blocked for as long as
   * the producer allows, and each one after it would too.
   */
  private List<CompletableFuture<Void>> send(List<OutboxEntry> batch) {
    List<CompletableFuture<Void>> sends = new ArrayList<>();
    for (OutboxEntry entry : batch) {
      try {
        sends.add(publisher.publish(entry));
      } catch (RuntimeException e) {
        sends.add(CompletableFuture.failedFuture(e));
        break;
      }
    }
    return sends;
  }
}
