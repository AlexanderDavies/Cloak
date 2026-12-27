package com.cloak.server.usecase;

import com.cloak.server.port.output.message.MessageExpiryPort;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.observation.annotation.Observed;
import java.time.Duration;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

/** Deletes the messages whose device has not saved them within the retention time. */
@Component
public class ExpireMessagesUseCase {

  private final MessageExpiryPort expiry;
  private final Counter expired;
  private final Duration retention;
  private final int batchSize;

  /**
   * Creates the use case.
   *
   * @param expiry deletes the messages that are due
   * @param registry meter registry for the counter of deleted messages
   * @param retention how long a message is kept
   * @param batchSize the most messages deleted in one transaction
   */
  public ExpireMessagesUseCase(
      MessageExpiryPort expiry,
      MeterRegistry registry,
      @Value("${cloak.messages.retention:30d}") Duration retention,
      @Value("${cloak.messages.expiry-batch-size:500}") int batchSize) {
    this.expiry = expiry;
    this.retention = retention;
    this.batchSize = batchSize;
    this.expired =
        Counter.builder("cloak.messages.expired")
            .description("Count of messages deleted because their device never saved them.")
            .register(registry);
  }

  /**
   * Deletes everything that is due, a batch at a time. Each batch stands by itself: after a failure
   * the next run goes on from there.
   *
   * @return how many messages were deleted
   */
  @Observed(name = "cloak.messages.expire")
  public int expireAll() {
    int total = 0;
    int deleted;
    do {
      deleted = expiry.expireBatch(retention, batchSize);
      expired.increment(deleted);
      total += deleted;
    } while (deleted == batchSize);
    return total;
  }
}
