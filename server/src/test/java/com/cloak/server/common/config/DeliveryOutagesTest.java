package com.cloak.server.common.config;

import static org.assertj.core.api.Assertions.assertThat;

import io.confluent.kafka.schemaregistry.client.rest.exceptions.RestClientException;
import java.io.EOFException;
import java.io.IOException;
import java.net.SocketTimeoutException;
import java.util.stream.Stream;
import org.apache.avro.AvroTypeException;
import org.apache.avro.InvalidNumberEncodingException;
import org.apache.kafka.common.errors.SerializationException;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.MethodSource;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.dao.QueryTimeoutException;
import org.springframework.dao.TransientDataAccessResourceException;
import org.springframework.kafka.listener.ListenerExecutionFailedException;
import org.springframework.kafka.support.serializer.DeserializationException;
import org.springframework.transaction.CannotCreateTransactionException;

class DeliveryOutagesTest {

  static Stream<Throwable> outages() {
    return Stream.of(
        new DataAccessResourceFailureException("down"),
        new TransientDataAccessResourceException("down"),
        new QueryTimeoutException("slow"),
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
        undecoded(new RestClientException("Schema not found", 404, 40403)),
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
