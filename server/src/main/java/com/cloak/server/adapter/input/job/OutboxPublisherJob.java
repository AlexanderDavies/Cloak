package com.cloak.server.adapter.input.job;

import com.cloak.server.port.output.message.MessageOutboxPort.EntryAdded;
import com.cloak.server.usecase.PublishOutboxUseCase;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.RejectedExecutionException;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicBoolean;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.context.SmartLifecycle;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;
import org.springframework.transaction.event.TransactionPhase;
import org.springframework.transaction.event.TransactionalEventListener;

/**
 * Runs {@link PublishOutboxUseCase} on one thread of its own, woken by each commit that adds an
 * entry and by a poll for what that missed. Several servers may run it at once: each claims its own
 * entries.
 */
@Component
public class OutboxPublisherJob implements SmartLifecycle {

  /** Enough for a batch whose send blocks (13 s) and whose deliveries time out (30 s). */
  private static final long STOP_TIMEOUT_SECONDS = 45;

  private static final Logger log = LoggerFactory.getLogger(OutboxPublisherJob.class);

  private final PublishOutboxUseCase publishOutboxUseCase;

  /** Whether a run is queued that has not begun. One is enough: it finds every entry there is. */
  private final AtomicBoolean queued = new AtomicBoolean();

  /** Tells the running batch to be the last. */
  private volatile boolean stopping;

  /** Null while stopped. */
  private volatile ExecutorService publisher;

  OutboxPublisherJob(PublishOutboxUseCase publishOutboxUseCase) {
    this.publishOutboxUseCase = publishOutboxUseCase;
  }

  // Runs on the thread that committed, which has a sender waiting: it only wakes the publisher.
  @TransactionalEventListener(classes = EntryAdded.class, phase = TransactionPhase.AFTER_COMMIT)
  void onEntryAdded() {
    wake();
  }

  /**
   * Wakes the publisher, then refreshes the exported age here, not on the publisher's thread: a
   * publisher that is stuck is what the age has to show.
   */
  @Scheduled(
      initialDelayString = "${cloak.outbox.poll-delay:1s}",
      fixedDelayString = "${cloak.outbox.poll-delay:1s}")
  void poll() {
    wake();
    try {
      publishOutboxUseCase.refreshOldestAge();
    } catch (RuntimeException e) {
      log.warn("Age of the oldest stored message not refreshed: {}", e.getClass().getName());
    }
  }

  private void wake() {
    ExecutorService current = publisher;
    if (current == null || !queued.compareAndSet(false, true)) {
      return;
    }
    try {
      current.execute(this::run);
    } catch (RejectedExecutionException e) {
      queued.set(false); // stopping: the entries are found after the restart
    }
  }

  private void run() {
    queued.set(false); // before the run: an entry added from here on needs another
    try {
      publishOutboxUseCase.publishPending(() -> stopping);
    } catch (RuntimeException e) {
      // The class only: a message can quote the statement or the record. The next poll tries again.
      log.error("Publishing stored messages stopped: {}", e.getClass().getName());
    }
  }

  @Override
  public synchronized void start() {
    if (publisher == null) {
      stopping = false;
      queued.set(false);
      publisher =
          Executors.newSingleThreadExecutor(Thread.ofVirtual().name("outbox-publisher").factory());
    }
  }

  /** Waits for the running batch, so that what Kafka confirms is not published again. */
  @Override
  public synchronized void stop() {
    if (publisher == null) {
      return;
    }
    stopping = true;
    publisher.shutdown();
    try {
      if (!publisher.awaitTermination(STOP_TIMEOUT_SECONDS, TimeUnit.SECONDS)) {
        publisher.shutdownNow();
      }
    } catch (InterruptedException e) {
      publisher.shutdownNow();
      Thread.currentThread().interrupt();
    }
    publisher = null;
  }

  @Override
  public boolean isRunning() {
    return publisher != null;
  }

  /** Stops after the web server, whose last messages it still publishes, and before Kafka's. */
  @Override
  public int getPhase() {
    return 0;
  }
}
