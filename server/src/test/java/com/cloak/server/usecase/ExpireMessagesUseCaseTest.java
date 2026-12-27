package com.cloak.server.usecase;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.cloak.server.port.output.message.MessageExpiryPort;
import io.micrometer.core.instrument.simple.SimpleMeterRegistry;
import java.time.Duration;
import java.util.ArrayDeque;
import java.util.List;
import java.util.Queue;
import org.junit.jupiter.api.Test;

class ExpireMessagesUseCaseTest {

  private static final Duration RETENTION = Duration.ofDays(30);

  private final SimpleMeterRegistry meters = new SimpleMeterRegistry();

  /** What each batch deletes. A run that asks for more than these fails. */
  private final Queue<Integer> batches = new ArrayDeque<>();

  private final MessageExpiryPort expiry = (retention, limit) -> batches.remove();

  @Test
  void shortBatch_isFollowedByAnother_untilOneDeletesNothing() {
    batches.addAll(List.of(2, 1, 2, 0));

    int total = useCase(RETENTION, 2).expireAll(() -> false);

    assertThat(total).isEqualTo(5);
    assertThat(batches).isEmpty();
    assertThat(meters.get("cloak.messages.expired").counter().count()).isEqualTo(5);
  }

  @Test
  void stop_endsTheRunAfterTheBatch() {
    batches.addAll(List.of(2, 2, 2));

    int total = useCase(RETENTION, 2).expireAll(() -> batches.size() == 1);

    assertThat(total).isEqualTo(4);
    assertThat(batches).hasSize(1);
  }

  @Test
  void batchSizeBelowOne_isRefused() {
    assertThatThrownBy(() -> useCase(RETENTION, 0))
        .isInstanceOf(IllegalArgumentException.class)
        .hasMessageContaining("cloak.messages.expiry-batch-size");
    assertThatCode(() -> useCase(RETENTION, 1)).doesNotThrowAnyException();
  }

  /** A retention of 30 with no unit is 30 ms, which would delete every message. */
  @Test
  void retentionBelowOneDay_isRefused() {
    for (Duration tooShort : List.of(Duration.ofMillis(30), Duration.ofDays(1).minusMillis(1))) {
      assertThatThrownBy(() -> useCase(tooShort, 500))
          .isInstanceOf(IllegalArgumentException.class)
          .hasMessageContaining("cloak.messages.retention");
    }
    assertThatCode(() -> useCase(Duration.ofDays(1), 500)).doesNotThrowAnyException();
  }

  private ExpireMessagesUseCase useCase(Duration retention, int batchSize) {
    return new ExpireMessagesUseCase(expiry, meters, retention, batchSize);
  }
}
