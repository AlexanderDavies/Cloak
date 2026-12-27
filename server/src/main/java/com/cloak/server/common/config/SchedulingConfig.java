package com.cloak.server.common.config;

import org.springframework.context.annotation.Configuration;
import org.springframework.scheduling.annotation.EnableScheduling;

/** Turns on {@code @Scheduled}, for the jobs in {@code adapter.input.job}. */
@Configuration
@EnableScheduling
public class SchedulingConfig {}
