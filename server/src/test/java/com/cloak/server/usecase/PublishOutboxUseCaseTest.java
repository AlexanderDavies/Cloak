package com.cloak.server.usecase;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageOutboxPort;
import com.cloak.server.port.output.message.MessagePublisherPort;
import io.micrometer.core.instrument.simple.SimpleMeterRegistry;
import java.time.Duration;
import java.util.ArrayList;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.ConcurrentHashMap;
import java.util.concurrent.ConcurrentSkipListMap;
import java.util.concurrent.CountDownLatch;
import java.util.concurrent.TimeUnit;
import java.util.stream.LongStream;
import org.junit.jupiter.api.Test;

class PublishOutboxUseCaseTest {

  private static final Duration RETRY_DELAY = Duration.ofSeconds(5);

  private final FakeOutbox outbox = new FakeOutbox();
  private final SimpleMeterRegistry meters = new SimpleMeterRegistry();
  private final List<Long> published = new ArrayList<>();

  @Test
  void published_rowIsRemoved_onlyAfterTheAcknowledgement() throws Exception {
    outbox.hold(1);
    var acknowledgement = new CompletableFuture<Void>();
    var sent = new CountDownLatch(1);

    var publishing =
        CompletableFuture.runAsync(
            () ->
                publishPendingWith(
                    entry -> {
                      sent.countDown();
                      return acknowledgement;
                    }));

    assertThat(sent.await(5, TimeUnit.SECONDS)).isTrue();
    assertThat(outbox.rows).containsOnlyKeys(1L);
    assertThat(publishing).isNotDone();

    acknowledgement.complete(null);
    publishing.get(5, TimeUnit.SECONDS);

    assertThat(outbox.rows).isEmpty();
    assertThat(failures()).isZero();
  }

  @Test
  void failedPublish_rowIsKept_andTriedAgainAfter5Seconds() {
    outbox.hold(2);

    publishPendingWith(
        entry ->
            entry.id() == 1
                ? CompletableFuture.failedFuture(new IllegalStateException("no broker"))
                : CompletableFuture.completedFuture(null));

    assertThat(outbox.rows).containsOnlyKeys(1L);
    assertThat(outbox.retries).containsOnly(Map.entry(1L, RETRY_DELAY));
    assertThat(failures()).isEqualTo(1);
  }

  @Test
  void sendThatThrows_stopsTheBatch() {
    outbox.hold(3);

    publishPendingWith(
        entry -> {
          published.add(entry.id());
          throw new IllegalStateException("no metadata");
        });

    assertThat(published).containsExactly(1L);
    assertThat(outbox.rows).containsOnlyKeys(1L, 2L, 3L);
    assertThat(outbox.retries)
        .containsOnly(
            Map.entry(1L, RETRY_DELAY), Map.entry(2L, RETRY_DELAY), Map.entry(3L, RETRY_DELAY));
    assertThat(failures()).isEqualTo(1); // the other two were never tried
  }

  @Test
  void failedPublish_endsTheRun_leavingLaterBatchesForTheNext() {
    outbox.hold(150);

    publishPendingWith(
        entry -> {
          published.add(entry.id());
          return CompletableFuture.failedFuture(new IllegalStateException("no broker"));
        });

    assertThat(published).hasSize(100);
    assertThat(outbox.rows).hasSize(150);
  }

  @Test
  void moreThanOneBatch_isPublishedInOrder() {
    outbox.hold(150);

    publishPendingWith(
        entry -> {
          published.add(entry.id());
          return CompletableFuture.completedFuture(null);
        });

    assertThat(published).isEqualTo(LongStream.rangeClosed(1, 150).boxed().toList());
    assertThat(outbox.rows).isEmpty();
    assertThat(outbox.leases).containsOnly(Duration.ofSeconds(60));
  }

  @Test
  void interruptedWhileWaiting_stops_keepingTheRowAndTheInterrupt() {
    outbox.hold(1);
    Thread.currentThread().interrupt();

    assertThatThrownBy(() -> publishPendingWith(entry -> new CompletableFuture<>()))
        .isInstanceOf(IllegalStateException.class);

    assertThat(Thread.interrupted()).isTrue();
    assertThat(outbox.rows).containsOnlyKeys(1L);
  }

  private void publishPendingWith(MessagePublisherPort publisher) {
    new PublishOutboxUseCase(outbox, publisher, meters).publishPending();
  }

  private double failures() {
    return meters.get("cloak.outbox.failures").counter().count();
  }

  /** Hands every row out once, as a lease longer than the test does. */
  private static final class FakeOutbox implements MessageOutboxPort {

    final ConcurrentSkipListMap<Long, OutboxEntry> rows = new ConcurrentSkipListMap<>();
    final Map<Long, Duration> retries = new ConcurrentHashMap<>();
    final List<Duration> leases = new ArrayList<>();
    private long claimedUpTo;

    void hold(int count) {
      for (long id = 1; id <= count; id++) {
        rows.put(
            id, new OutboxEntry(id, new MessageId(UUID.randomUUID().toString()), "bob", 1, null));
      }
    }

    @Override
    public void add(MessageId id) {
      throw new UnsupportedOperationException();
    }

    @Override
    public List<OutboxEntry> claim(int limit, Duration lease) {
      leases.add(lease);
      var claimed = rows.tailMap(claimedUpTo, false).values().stream().limit(limit).toList();
      if (!claimed.isEmpty()) {
        claimedUpTo = claimed.getLast().id();
      }
      return claimed;
    }

    @Override
    public void remove(long id) {
      rows.remove(id);
    }

    @Override
    public void retryAfter(long id, Duration delay) {
      retries.put(id, delay);
    }

    @Override
    public Duration oldestAge() {
      return Duration.ZERO;
    }
  }
}
