package com.cloak.server.adapter.input.job;

import com.cloak.server.usecase.ExpireMessagesUseCase;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.context.SmartLifecycle;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

/**
 * Runs {@link ExpireMessagesUseCase}. Several servers may run it at once. When the server stops, a
 * run ends after its batch. That is why the phase is the default one, the first to stop: the
 * scheduler stops later, and waits for the run.
 */
@Component
class ExpireMessagesJob implements SmartLifecycle {

  private static final Logger log = LoggerFactory.getLogger(ExpireMessagesJob.class);

  private final ExpireMessagesUseCase expireMessagesUseCase;

  /** Once false, the running batch is the last. */
  private volatile boolean running;

  ExpireMessagesJob(ExpireMessagesUseCase expireMessagesUseCase) {
    this.expireMessagesUseCase = expireMessagesUseCase;
  }

  @Scheduled(
      initialDelayString = "${cloak.messages.expiry-initial-delay:1m}",
      fixedDelayString = "${cloak.messages.expiry-delay:1h}")
  void run() {
    try {
      int count = expireMessagesUseCase.expireAll(() -> !running);
      log.info("Finished expiring messages [count:{}]", count);
    } catch (RuntimeException e) {
      // The class only: a message can quote the statement or a row.
      log.error("Expiring messages stopped, going on at the next run: {}", e.getClass().getName());
    }
  }

  @Override
  public void start() {
    running = true;
  }

  @Override
  public void stop() {
    running = false;
  }

  @Override
  public boolean isRunning() {
    return running;
  }
}
