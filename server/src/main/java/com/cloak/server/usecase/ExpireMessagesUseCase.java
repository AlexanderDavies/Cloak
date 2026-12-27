package com.cloak.server.usecase;

import com.cloak.server.port.output.message.MessageExpiryPort;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.observation.annotation.Observed;
import java.time.Duration;
import java.util.function.BooleanSupplier;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Component;

/** Deletes the messages whose device has not saved them within the retention time. */
@Component
public class ExpireMessagesUseCase {

  /** Less is taken for a mistake, such as a number without its unit, which means milliseconds. */
  private static final Duration SHORTEST_RETENTION = Duration.ofDays(1);

  private final MessageExpiryPort expiry;
  private final Counter expired;
  private final Duration retention;
  private final int batchSize;

  /**
   * Creates the use case.
   *
   * @param expiry deletes the messages that are due
   * @param registry meter registry for the counter of deleted messages
   * @param retention how long a message is kept, at least a day
   * @param batchSize the most messages deleted in one transaction, at least one
   * @throws IllegalArgumentException if either is too small: what this deletes is gone for good
   */
  public ExpireMessagesUseCase(
      MessageExpiryPort expiry,
      MeterRegistry registry,
      @Value("${cloak.messages.retention:30d}") Duration retention,
      @Value("${cloak.messages.expiry-batch-size:500}") int batchSize) {
    if (retention.compareTo(SHORTEST_RETENTION) < 0) {
      throw new IllegalArgumentException(
          "cloak.messages.retention must be at least 1 day, with its unit (30d), but is "
              + retention);
    }
    if (batchSize < 1) {
      throw new IllegalArgumentException(
          "cloak.messages.expiry-batch-size must be at least 1, but is " + batchSize);
    }
    this.expiry = expiry;
    this.retention = retention;
    this.batchSize = batchSize;
    this.expired =
        Counter.builder("cloak.messages.expired")
            .description("Count of messages deleted because their device never saved them.")
            .register(registry);
  }

  /**
   * Deletes everything that is due, a batch at a time, until a batch deletes nothing. A batch that
   * is only short proves nothing: some of its messages may just have been confirmed, or taken by
   * another server. Each batch stands by itself: after a failure or a stop the next run goes on
   * from there.
   *
   * @param stopping asked before each batch: once true, no more are deleted
   * @return how many messages were deleted
   */
  @Observed(name = "cloak.messages.expire")
  public int expireAll(BooleanSupplier stopping) {
    int total = 0;
    boolean more = true;
    while (more && !stopping.getAsBoolean()) {
      int deleted = expiry.expireBatch(retention, batchSize);
      expired.increment(deleted);
      total += deleted;
      more = deleted > 0;
    }
    return total;
  }
}
