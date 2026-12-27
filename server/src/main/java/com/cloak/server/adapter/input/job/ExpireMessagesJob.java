package com.cloak.server.adapter.input.job;

import com.cloak.server.usecase.ExpireMessagesUseCase;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.scheduling.annotation.Scheduled;
import org.springframework.stereotype.Component;

/** Runs {@link ExpireMessagesUseCase}. Several servers may run it at once. */
@Component
class ExpireMessagesJob {

  private static final Logger log = LoggerFactory.getLogger(ExpireMessagesJob.class);

  private final ExpireMessagesUseCase expireMessagesUseCase;

  ExpireMessagesJob(ExpireMessagesUseCase expireMessagesUseCase) {
    this.expireMessagesUseCase = expireMessagesUseCase;
  }

  @Scheduled(
      initialDelayString = "${cloak.messages.expiry-initial-delay:1m}",
      fixedDelayString = "${cloak.messages.expiry-delay:1h}")
  void run() {
    try {
      log.info("Finished expiring messages [count:{}]", expireMessagesUseCase.expireAll());
    } catch (RuntimeException e) {
      // The class only: a message can quote the statement or a row.
      log.error("Expiring messages stopped, going on at the next run: {}", e.getClass().getName());
    }
  }
}
