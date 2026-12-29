package com.cloak.server.common.config;

import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.springframework.beans.factory.ObjectProvider;
import org.springframework.boot.transaction.autoconfigure.TransactionManagerCustomizers;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.orm.jpa.JpaTransactionManager;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.DefaultTransactionStatus;
import org.springframework.transaction.support.TransactionTemplate;

/**
 * Exposes a {@link TransactionTemplate} bean, which Spring Boot does not register, for use cases
 * that need explicit transaction demarcation (e.g. persist-then-publish per
 * keel-spring-boot:use-cases-and-adapters), and the {@link PlatformTransactionManager} behind it
 * and behind {@code @Transactional}.
 */
@Configuration
public class PersistenceConfig {

  /** Made as Spring Boot makes its own, which this replaces. */
  @Bean
  PlatformTransactionManager transactionManager(
      ObjectProvider<TransactionManagerCustomizers> customizers) {
    var manager = new FailureKeepingTransactionManager();
    customizers.ifAvailable(all -> all.customize(manager));
    return manager;
  }

  @Bean
  TransactionTemplate transactionTemplate(PlatformTransactionManager tm) {
    return new TransactionTemplate(tm);
  }

  /**
   * When a statement loses its connection, the rollback fails too. Spring would then throw the
   * rollback's exception, and only log the statement's, with its SQL and a stack trace. The
   * statement's says what happened, and {@link DeliveryOutages} judges by it. Nothing is lost by
   * going on: Postgres rolls back what was not committed when a connection ends.
   */
  private static final class FailureKeepingTransactionManager extends JpaTransactionManager {

    private static final Logger log = LoggerFactory.getLogger(PersistenceConfig.class);

    @Override
    protected void doRollback(DefaultTransactionStatus status) {
      try {
        super.doRollback(status);
      } catch (RuntimeException e) {
        log.warn("Rollback failed, its connection is given up: {}", LoggableFailure.describe(e));
      }
    }
  }
}
