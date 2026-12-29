package com.cloak.server.common.config;

import java.util.concurrent.atomic.AtomicReference;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.transaction.PlatformTransactionManager;
import org.springframework.transaction.support.TransactionCallback;
import org.springframework.transaction.support.TransactionTemplate;

/**
 * Exposes a {@link TransactionTemplate} bean. Spring Boot auto-configures the {@link
 * PlatformTransactionManager} (via JPA auto-configuration) but does not register a {@code
 * TransactionTemplate} bean; we declare it here for injection into use cases that need explicit
 * transaction demarcation (e.g. persist-then-publish per keel-spring-boot:use-cases-and-adapters).
 */
@Configuration
public class PersistenceConfig {

  @Bean
  TransactionTemplate transactionTemplate(PlatformTransactionManager tm) {
    return new FailureKeepingTransactionTemplate(tm);
  }

  /**
   * When the rollback fails too, Spring throws the rollback's exception and only logs the one that
   * caused it. This adds that one as suppressed, as {@link DeliveryOutages} judges by it.
   */
  private static final class FailureKeepingTransactionTemplate extends TransactionTemplate {

    FailureKeepingTransactionTemplate(PlatformTransactionManager tm) {
      super(tm);
    }

    @Override
    public <T> T execute(TransactionCallback<T> action) {
      var first = new AtomicReference<RuntimeException>();
      try {
        return super.execute(
            status -> {
              try {
                return action.doInTransaction(status);
              } catch (RuntimeException e) {
                first.set(e);
                throw e;
              }
            });
      } catch (RuntimeException e) {
        if (first.get() != null && first.get() != e) {
          e.addSuppressed(first.get());
        }
        throw e;
      }
    }
  }
}
