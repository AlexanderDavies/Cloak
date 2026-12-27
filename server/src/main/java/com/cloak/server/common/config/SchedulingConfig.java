package com.cloak.server.common.config;

import org.springframework.boot.task.ThreadPoolTaskSchedulerBuilder;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.scheduling.annotation.EnableScheduling;
import org.springframework.scheduling.concurrent.ThreadPoolTaskScheduler;

/** Turns on {@code @Scheduled}, for the jobs in {@code adapter.input.job}. */
@Configuration
@EnableScheduling
public class SchedulingConfig {

  /** One for each job, so that a long run of one never holds up another. */
  private static final int JOBS = 2;

  /**
   * Replaces Boot's scheduler: with virtual threads on, that one runs all {@code fixedDelay} jobs
   * on a single thread, and a long expiry would stop the outbox poll. This bean is an {@code
   * Executor} too, for which Boot would leave out its {@code applicationTaskExecutor}: {@code
   * spring.task.execution.mode} keeps that.
   */
  @Bean
  ThreadPoolTaskScheduler taskScheduler(ThreadPoolTaskSchedulerBuilder builder) {
    return builder.poolSize(JOBS).build();
  }
}
