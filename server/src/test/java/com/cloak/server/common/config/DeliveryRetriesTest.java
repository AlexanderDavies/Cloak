package com.cloak.server.common.config;

import static org.assertj.core.api.Assertions.assertThat;
import static org.springframework.util.backoff.BackOffExecution.STOP;

import java.io.IOException;
import java.time.Duration;
import org.apache.kafka.clients.consumer.ConsumerRecord;
import org.junit.jupiter.api.Test;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.kafka.support.serializer.DeserializationException;
import org.springframework.util.backoff.BackOffExecution;

class DeliveryRetriesTest {

  private static final Exception FAULT = new IllegalStateException("bug");
  private static final Exception DATABASE_DOWN = new DataAccessResourceFailureException("down");
  private static final Exception REGISTRY_DOWN = undecoded(new IOException("refused"));
  private static final Exception UNDECODABLE = undecoded(new IllegalArgumentException("garbage"));

  private final DeliveryRetries retries = new DeliveryRetries(Duration.ofSeconds(5));
  private final BackOffExecution record = retries.start();

  @Test
  void fault_isTriedThreeTimes_oneThenTwoSecondsApart() {
    assertThat(delayAfter(FAULT)).isEqualTo(1000);
    assertThat(delayAfter(FAULT)).isEqualTo(2000);
    assertThat(delayAfter(FAULT)).isEqualTo(STOP);
  }

  @Test
  void faultsOfDifferentKinds_countTogether() {
    assertThat(delayAfter(FAULT)).isEqualTo(1000);
    assertThat(delayAfter(new NullPointerException())).isEqualTo(2000);
    assertThat(delayAfter(FAULT)).isEqualTo(STOP);
  }

  @Test
  void outage_isWaitedOutWithoutLimit_andUsesUpNoTry() {
    assertThat(delayAfter(FAULT)).isEqualTo(1000);
    for (int i = 0; i < 1000; i++) {
      assertThat(delayAfter(DATABASE_DOWN)).isEqualTo(5000);
    }
    assertThat(delayAfter(FAULT)).isEqualTo(2000);
  }

  @Test
  void undecodableRecord_isNotTriedAgain() {
    assertThat(delayAfter(UNDECODABLE)).isEqualTo(STOP);
  }

  /** Both failures have the same class. */
  @Test
  void undecodableRecordAfterRegistryOutage_isNotTriedAgain() {
    assertThat(delayAfter(REGISTRY_DOWN)).isEqualTo(5000);
    assertThat(delayAfter(UNDECODABLE)).isEqualTo(STOP);
  }

  @Test
  void recordThatCouldNotBeSetAside_waitsBeforeTheNextAttempt() {
    assertThat(delayAfter(UNDECODABLE)).isEqualTo(STOP);
    assertThat(delayAfter(UNDECODABLE)).isEqualTo(5000);
    assertThat(delayAfter(UNDECODABLE)).isEqualTo(STOP);
  }

  /** It can hold the record's bytes, and the next failure may be hours away. */
  @Test
  void failure_isForgottenOnceTheDelayIsKnown() {
    assertThat(delayAfter(DATABASE_DOWN)).isEqualTo(5000);
    assertThat(record.nextBackOff()).as("no failure reported").isEqualTo(1000);
  }

  private long delayAfter(Exception failure) {
    retries.failedDelivery(new ConsumerRecord<>("topic", 0, 0, null, null), failure, 1);
    return record.nextBackOff();
  }

  private static Exception undecoded(Exception cause) {
    return new DeserializationException("failed to deserialize", new byte[] {1}, false, cause);
  }
}
