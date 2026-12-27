package com.cloak.server.common.config;

import java.time.Duration;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.kafka.listener.RetryListener;
import org.springframework.kafka.support.KafkaUtils;
import org.springframework.kafka.support.serializer.DeserializationException;
import org.springframework.util.backoff.BackOff;
import org.springframework.util.backoff.BackOffExecution;

/**
 * When a failed record is tried again: during an outage, at a steady pace for as long as it lasts;
 * if it cannot be decoded, never; otherwise after 1 s and then 2 s, three tries in all.
 *
 * <p>Kafka ends a longer outage's tries: it keeps a record for about 1 hour ({@link
 * KafkaTopicsConfig}). Its message is still in the database, and the backlog brings it.
 *
 * <p>Each failure is judged by itself, which is why this is also a listener. Spring asks a back-off
 * function once and keeps its answer for as long as the exception's class stays the same, and both
 * a registry outage and an undecodable record are a {@link DeserializationException}: a record
 * would be waited for without end if the registry came back and did not know its schema.
 */
final class DeliveryRetries implements BackOff, RetryListener {

  private static final int TRIES = 3;
  private static final long FIRST_DELAY_MILLIS = 1000;

  private static final Logger log = LoggerFactory.getLogger(DeliveryRetries.class);

  private final long outageDelayMillis;

  /** The failure being handled on this consumer thread: reported just before the delay is asked. */
  private final ThreadLocal<Exception> current = new ThreadLocal<>();

  DeliveryRetries(Duration outageDelay) {
    this.outageDelayMillis = outageDelay.toMillis();
  }

  @Override
  public void failedDelivery(ConsumerRecord<?, ?> record, Exception failure, int deliveryAttempt) {
    current.set(failure);
    log.warn(
        "Delivery of {} failed, try {}{}: {}",
        KafkaUtils.format(record),
        deliveryAttempt,
        DeliveryOutages.isOutage(failure) ? ", waiting for the outage to end" : "",
        DeliveryFailure.classOf(failure));
  }

  @Override
  public BackOffExecution start() {
    return new RecordRetries();
  }

  private static boolean isUndecodable(Throwable failure) {
    for (Throwable each = failure; each != null; each = each.getCause()) {
      if (each instanceof DeserializationException) {
        return true;
      }
    }
    return false;
  }

  /** The tries of one record. */
  private final class RecordRetries implements BackOffExecution {

    private int faults;
    private boolean givenUp;

    @Override
    public long nextBackOff() {
      Exception failure = current.get();
      current.remove(); // it can hold the record's bytes, and the next one may be hours away
      if (DeliveryOutages.isOutage(failure)) {
        return outageDelayMillis;
      }
      if (givenUp) { // and here again, so it could not be set aside: Kafka is in trouble
        givenUp = false;
        return outageDelayMillis;
      }
      faults++;
      if (faults < TRIES && !isUndecodable(failure)) {
        return FIRST_DELAY_MILLIS * faults;
      }
      givenUp = true;
      return STOP;
    }
  }
}
