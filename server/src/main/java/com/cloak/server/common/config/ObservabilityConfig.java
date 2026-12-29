package com.cloak.server.common.config;

import ch.qos.logback.classic.Logger;
import ch.qos.logback.classic.LoggerContext;
import com.cloak.server.adapter.input.job.OutboxPublisherJob;
import io.micrometer.common.KeyValues;
import io.micrometer.observation.Observation;
import io.micrometer.observation.ObservationPredicate;
import io.micrometer.observation.ObservationRegistry;
import io.micrometer.observation.aop.ObservedAspect;
import io.opentelemetry.api.OpenTelemetry;
import io.opentelemetry.instrumentation.logback.appender.v1_0.OpenTelemetryAppender;
import net.ttddyy.observation.tracing.DataSourceBaseContext;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.InitializingBean;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.server.observation.DefaultServerRequestObservationConvention;
import org.springframework.http.server.observation.ServerRequestObservationContext;
import org.springframework.http.server.observation.ServerRequestObservationConvention;
import org.springframework.scheduling.support.ScheduledTaskObservationContext;

/**
 * Wires the cross-cutting observability beans (keel-spring-boot:observability). The {@link
 * ObservedAspect} makes Micrometer's {@code @Observed} annotation produce a timer metric plus a
 * span around the annotated method — used on use cases for latency + tracing without hand-rolled
 * instrumentation. Lives in the coverage-excluded {@code config} package.
 */
@Configuration
public class ObservabilityConfig {

  /** Enables {@code @Observed} method instrumentation (timer + span) via Spring AOP. */
  @Bean
  ObservedAspect observedAspect(ObservationRegistry registry) {
    return new ObservedAspect(registry);
  }

  /**
   * Leaves the outbox poll unobserved: once a second, it would bury the real traces. Its other half
   * is {@link #jdbcOnlyWithinAnObservation()}. Every other scheduled job is still observed.
   */
  @Bean
  ObservationPredicate outboxPollUnobserved() {
    return (name, context) ->
        !(context instanceof ScheduledTaskObservationContext task
            && task.getTargetClass() == OutboxPublisherJob.class);
  }

  /**
   * Observes a database call only as part of something that is observed itself, such as a request,
   * a frame, a Kafka record or a job. What is left out is the outbox's own housekeeping. Micrometer
   * sets the parent before it asks; within an observation that was left out, that is a no-op.
   */
  @Bean
  ObservationPredicate jdbcOnlyWithinAnObservation() {
    return (name, context) ->
        !(context instanceof DataSourceBaseContext)
            || (context.getParentObservation() instanceof Observation parent && !parent.isNoop());
  }

  /**
   * Leaves the raw path ({@code http.url}) out of a request's span, as it can hold a sub. The
   * {@code uri} attribute has the route's pattern.
   */
  @Bean
  ServerRequestObservationConvention requestSpanWithoutPath() {
    return new DefaultServerRequestObservationConvention() {
      @Override
      public KeyValues getHighCardinalityKeyValues(ServerRequestObservationContext context) {
        return KeyValues.empty();
      }
    };
  }

  /**
   * Attaches the OpenTelemetry Logback appender to the root logger so application logs ship over
   * OTLP to Loki, each carrying the active OTel trace id (from the OTel context) for trace
   * correlation (§10.2). Wiring it programmatically — rather than via {@code logback-spring.xml} —
   * leaves Boot's auto-configured structured (ECS) console intact.
   */
  @Bean
  InitializingBean openTelemetryLogbackAppender(OpenTelemetry openTelemetry) {
    return () -> {
      LoggerContext loggerContext = (LoggerContext) LoggerFactory.getILoggerFactory();
      OpenTelemetryAppender appender = new OpenTelemetryAppender();
      appender.setOpenTelemetry(openTelemetry);
      appender.setContext(loggerContext);
      appender.start();
      loggerContext.getLogger(Logger.ROOT_LOGGER_NAME).addAppender(appender);
    };
  }
}
