package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.support.IntegrationTestBase;
import java.util.concurrent.Executor;
import java.util.concurrent.TimeUnit;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.context.ApplicationContext;
import org.springframework.core.task.AsyncTaskExecutor;
import org.springframework.scheduling.annotation.AsyncConfigurer;
import org.springframework.scheduling.concurrent.ThreadPoolTaskScheduler;
import org.springframework.scheduling.config.ScheduledTaskHolder;

/** The scheduler the jobs share, and the executor that must not disappear because of it. */
class SchedulingIntegrationTest extends IntegrationTestBase {

  @Autowired ApplicationContext context;
  @Autowired ThreadPoolTaskScheduler scheduler;
  @Autowired ScheduledTaskHolder scheduledTasks;

  /** With fewer, a long run of one job holds up another: raise {@code SchedulingConfig.JOBS}. */
  @Test
  void scheduler_hasOneThreadPerJob() {
    assertThat(scheduledTasks.getScheduledTasks()).isNotEmpty();
    assertThat(scheduler.getScheduledThreadPoolExecutor().getCorePoolSize())
        .isGreaterThanOrEqualTo(scheduledTasks.getScheduledTasks().size());
  }

  @Test
  void asyncWork_runsOnBootsVirtualThreads_notOnTheScheduler() throws Exception {
    assertThat(context.containsBean("applicationTaskExecutor")).isTrue();
    var executor = context.getBean("applicationTaskExecutor", AsyncTaskExecutor.class);

    Executor forAsync = context.getBean(AsyncConfigurer.class).getAsyncExecutor();

    assertThat(forAsync).isSameAs(executor);
    assertThat(executor.submit(() -> Thread.currentThread().isVirtual()).get(5, TimeUnit.SECONDS))
        .isTrue();
  }
}
