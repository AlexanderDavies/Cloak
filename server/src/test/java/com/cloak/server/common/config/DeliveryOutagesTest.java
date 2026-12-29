package com.cloak.server.common.config;

import static org.assertj.core.api.Assertions.assertThat;

import io.confluent.kafka.schemaregistry.client.rest.exceptions.RestClientException;
import java.io.EOFException;
import java.io.IOException;
import java.net.SocketTimeoutException;
import java.sql.SQLException;
import java.util.stream.Stream;
import org.apache.avro.AvroTypeException;
import org.apache.avro.InvalidNumberEncodingException;
import org.apache.kafka.common.errors.SerializationException;
import org.hibernate.TransactionException;
import org.hibernate.dialect.PostgreSQLDialect;
import org.hibernate.exception.internal.SQLStateConversionDelegate;
import org.hibernate.exception.internal.StandardSQLExceptionConverter;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.junit.jupiter.params.provider.MethodSource;
import org.junit.jupiter.params.provider.ValueSource;
import org.springframework.dao.DataAccessException;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.dao.QueryTimeoutException;
import org.springframework.dao.RecoverableDataAccessException;
import org.springframework.dao.TransientDataAccessResourceException;
import org.springframework.jdbc.UncategorizedSQLException;
import org.springframework.jdbc.core.JdbcTemplate;
import org.springframework.jdbc.datasource.SimpleDriverDataSource;
import org.springframework.kafka.listener.ListenerExecutionFailedException;
import org.springframework.kafka.support.serializer.DeserializationException;
import org.springframework.orm.jpa.JpaSystemException;
import org.springframework.orm.jpa.vendor.HibernateJpaDialect;
import org.springframework.transaction.CannotCreateTransactionException;

class DeliveryOutagesTest {

  static Stream<Throwable> outages() {
    return Stream.of(
        new DataAccessResourceFailureException("down"),
        new TransientDataAccessResourceException("down"),
        new QueryTimeoutException("slow"),
        new RecoverableDataAccessException("try again"),
        new CannotCreateTransactionException("no connection"),
        undecoded(new IOException("refused")),
        undecoded(
            new org.apache.kafka.common.errors.TimeoutException(
                "lookup", new SocketTimeoutException("Read timed out"))),
        undecoded(new RestClientException("unavailable", 503, 50301)),
        undecoded(new RestClientException("broken", 500, 50001)));
  }

  static Stream<Throwable> faults() {
    return Stream.of(
        new IllegalStateException("bug"),
        new IllegalStateException("bug", new IOException("not the registry's")),
        new DataIntegrityViolationException("constraint"),
        undecoded(null),
        undecoded(new SerializationException("Unknown magic byte!")),
        undecoded(new AvroTypeException("Found string")),
        // How Avro reports a record cut short or garbled: IOExceptions that no wait can cure.
        undecoded(new EOFException()),
        undecoded(new InvalidNumberEncodingException("Invalid int encoding")));
  }

  @ParameterizedTest
  @MethodSource("outages")
  void outage_isRecognised_howeverDeep(Throwable outage) {
    assertThat(DeliveryOutages.isOutage(outage)).isTrue();
    assertThat(DeliveryOutages.isOutage(nested(outage))).isTrue();
  }

  @ParameterizedTest
  @MethodSource("faults")
  void anythingElse_isNoOutage(Throwable fault) {
    assertThat(DeliveryOutages.isOutage(fault)).isFalse();
    assertThat(DeliveryOutages.isOutage(nested(fault))).isFalse();
  }

  /** These answers are about the caller or the load, not about the record. */
  @ParameterizedTest
  @ValueSource(ints = {401, 403, 408, 429, 500, 502, 503, 504})
  void registryAnswerThatSaysNothingOfTheRecord_isAnOutage(int status) {
    assertThat(DeliveryOutages.isOutage(undecoded(new RestClientException("no", status, status))))
        .isTrue();
  }

  @ParameterizedTest
  @ValueSource(ints = {400, 404, 405, 406, 409, 410, 422})
  void anyOtherRegistryRefusal_isNoOutage(int status) {
    assertThat(DeliveryOutages.isOutage(undecoded(new RestClientException("no", status, status))))
        .isFalse();
  }

  /** Too busy, shutting down, starting up, unreachable, or too slow (57014, statement_timeout). */
  @ParameterizedTest
  @ValueSource(
      strings = {
        "08000", "08001", "08003", "08004", "08006", "53000", "53100", "53200", "53300", "53400",
        "57014", "57P01", "57P02", "57P03", "57P05"
      })
  void databaseThatCannotAnswerNow_isAnOutage(String sqlState) {
    assertThat(DeliveryOutages.isOutage(translated(sqlState))).isTrue();
    assertThat(DeliveryOutages.isOutage(new IllegalStateException(sqlFailure(sqlState)))).isTrue();
  }

  @ParameterizedTest
  @ValueSource(strings = {"22001", "23502", "23505", "42501", "42601", "42P01", "57P04", "XX000"})
  void statementTheDatabaseRefuses_isNoOutage(String sqlState) {
    assertThat(DeliveryOutages.isOutage(translated(sqlState))).isFalse();
  }

  /** A lock not free in time, a deadlock, a serialization failure, a transaction idle too long. */
  @ParameterizedTest
  @ValueSource(strings = {"55P03", "40P01", "40001", "25P03", "08006", "53300", "57014", "57P01"})
  void statementOrCommitThatMayWorkNextTime_isAnOutage(String sqlState) {
    assertThat(DeliveryOutages.isOutage(translated(sqlState))).isTrue();
    assertThat(DeliveryOutages.isOutage(translatedByJdbc(sqlState))).isTrue();
    assertThat(DeliveryOutages.isOutage(new JpaSystemException(commitFailure(sqlState)))).isTrue();
  }

  /** Spring's JDBC calls some of these a resource failure: a limit no wait raises (54000). */
  @ParameterizedTest
  @ValueSource(
      strings = {"22001", "23502", "23505", "42501", "42601", "54000", "57P04", "58030", "XX000"})
  void statementTheDatabaseRefuses_isNoOutage_throughJdbcEither(String sqlState) {
    assertThat(DeliveryOutages.isOutage(translatedByJdbc(sqlState))).isFalse();
  }

  /** The pool answers for a connection it found broken, and gives no state. */
  @Test
  void rollbackOnLostConnection_isAnOutage() {
    assertThat(DeliveryOutages.isOutage(failedRollback())).isTrue();
  }

  /** The pool drops a connection for some states that no wait cures, such as 0A000. */
  @ParameterizedTest
  @CsvSource({"08006, true", "57P01, true", "0A000, false"})
  void rollbackOnLostConnection_isJudgedByTheFailureBeforeIt(String sqlState, boolean outage) {
    var rollback = failedRollback();
    rollback.addSuppressed(translatedByJdbc(sqlState));

    assertThat(DeliveryOutages.isOutage(rollback)).isEqualTo(outage);
    assertThat(DeliveryOutages.isOutage(nested(rollback))).isEqualTo(outage);
  }

  @Test
  void databaseFailureWithoutState_isNoOutage() {
    assertThat(DeliveryOutages.isOutage(new IllegalStateException(new SQLException("no state"))))
        .isFalse();
  }

  /** What a repository throws: Hibernate's translation for Postgres, then Spring's. */
  private static RuntimeException translated(String sqlState) {
    var hibernate =
        new StandardSQLExceptionConverter(
            new PostgreSQLDialect().buildSQLExceptionConversionDelegate(),
            new SQLStateConversionDelegate(() -> failure -> "constraint"));
    return new HibernateJpaDialect()
        .translateExceptionIfPossible(
            hibernate.convert(sqlFailure(sqlState), "could not execute query", "SELECT 1"));
  }

  /** What {@code JdbcClient} throws. */
  private static RuntimeException translatedByJdbc(String sqlState) {
    return new JdbcTemplate(new SimpleDriverDataSource())
                .getExceptionTranslator()
                .translate("statement", "INSERT", sqlFailure(sqlState))
            instanceof DataAccessException known
        ? known
        : new UncategorizedSQLException("statement", "INSERT", sqlFailure(sqlState));
  }

  private static JpaSystemException failedRollback() {
    return new JpaSystemException(
        new TransactionException(
            "Unable to rollback against JDBC Connection",
            new SQLException("Connection is closed")));
  }

  private static TransactionException commitFailure(String sqlState) {
    return new TransactionException(
        "Unable to commit against JDBC Connection", sqlFailure(sqlState));
  }

  private static SQLException sqlFailure(String sqlState) {
    return new SQLException("failed", sqlState);
  }

  private static Throwable nested(Throwable cause) {
    return new ListenerExecutionFailedException("failed", new RuntimeException(cause));
  }

  private static DeserializationException undecoded(Exception cause) {
    return new DeserializationException(
        "failed to deserialize",
        new byte[] {1},
        false,
        cause == null ? null : new SerializationException("Error deserializing", cause));
  }
}
