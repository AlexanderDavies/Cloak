package com.cloak.server.common.config;

import static org.assertj.core.api.Assertions.assertThat;

import java.sql.SQLException;
import org.junit.jupiter.api.Test;
import org.springframework.transaction.CannotCreateTransactionException;

class LoggableFailureTest {

  @Test
  void failureOfTheDatabase_isNamedWithItsState_andWithoutAnyMessage() {
    var answer = new SQLException("INSERT INTO secrets", "55P03");
    var failure =
        new CannotCreateTransactionException(
            "secret", new IllegalStateException(new SQLException("no state", answer)));

    assertThat(LoggableFailure.describe(failure))
        .isEqualTo(CannotCreateTransactionException.class.getName() + ", SQLState 55P03");
  }

  @Test
  void failureWithoutState_isNamedAlone() {
    assertThat(LoggableFailure.describe(new IllegalStateException("secret", new SQLException("x"))))
        .isEqualTo(IllegalStateException.class.getName());
  }
}
