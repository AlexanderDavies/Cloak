package com.cloak.server.adapter.input.job;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatCode;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.mock;

import com.cloak.server.usecase.PublishOutboxUseCase;
import java.util.concurrent.CompletableFuture;
import java.util.concurrent.Semaphore;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;

@ExtendWith(OutputCaptureExtension.class)
class OutboxPublisherJobTest {

  private final PublishOutboxUseCase useCase = mock(PublishOutboxUseCase.class);
  private final OutboxPublisherJob job = new OutboxPublisherJob(useCase);
  private final Semaphore started = new Semaphore(0);
  private final Semaphore finish = new Semaphore(0);
  private final AtomicInteger finished = new AtomicInteger();

  @BeforeEach
  void holdEachRunOpen() {
    doAnswer(
            run -> {
              started.release();
              finish.acquire();
              finished.incrementAndGet();
              return null;
            })
        .when(useCase)
        .publishPending();
    job.start();
  }

  @AfterEach
  void stop() {
    finish.release(100);
    job.stop();
  }

  @Test
  void wakeUpsWhileRunning_makeItRunOnceMore() throws Exception {
    job.poll();
    awaitStart();

    job.poll();
    job.onEntryAdded();
    job.poll();
    finish.release(100);

    awaitStart();
    job.stop();
    assertThat(finished).hasValue(2);
  }

  @Test
  void exception_isLoggedByClass_andTheNextWakeUpRuns(CapturedOutput output) throws Exception {
    doAnswer(
            run -> {
              started.release();
              throw new IllegalStateException("names bob-sub");
            })
        .when(useCase)
        .publishPending();

    job.poll();
    awaitStart();
    job.poll();
    awaitStart();
    job.stop();

    assertThat(output.getAll())
        .contains(IllegalStateException.class.getName())
        .doesNotContain("bob-sub");
  }

  @Test
  void stop_waitsForTheRunningBatch_andLaterWakeUpsAreIgnored() throws Exception {
    job.poll();
    awaitStart();

    var stopping = CompletableFuture.runAsync(job::stop);
    assertThat(stopping).failsWithin(200, TimeUnit.MILLISECONDS);
    finish.release(100);
    stopping.get(5, TimeUnit.SECONDS);

    assertThat(finished).hasValue(1);
    assertThat(job.isRunning()).isFalse();
    assertThatCode(job::poll).doesNotThrowAnyException();
    assertThat(started.tryAcquire(200, TimeUnit.MILLISECONDS)).isFalse();
  }

  // Spring stops and starts the beans of a paused context.
  @Test
  void startedAgain_runsAgain() throws Exception {
    job.stop();
    job.poll();
    job.start();

    job.poll();

    awaitStart();
  }

  private void awaitStart() throws InterruptedException {
    assertThat(started.tryAcquire(5, TimeUnit.SECONDS)).isTrue();
  }
}
