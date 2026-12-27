package com.cloak.server.common.config;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.catchThrowable;

import com.cloak.server.adapter.output.kafka.message.OutboundEnvelope;
import com.sun.net.httpserver.HttpServer;
import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.Map;
import org.apache.avro.AvroRuntimeException;
import org.apache.avro.io.EncoderFactory;
import org.apache.kafka.common.header.internals.RecordHeaders;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.springframework.kafka.support.serializer.DeserializationException;
import org.springframework.kafka.support.serializer.ErrorHandlingDeserializer;
import tools.jackson.databind.json.JsonMapper;

/**
 * What a registry's refusal has become once it is a failure to decode. The registry client's own
 * deserializer drops the HTTP status of a 4xx whose error code is the status itself, so this asks
 * over real HTTP.
 */
class OriginalBytesAvroDeserializerTest {

  /** The serializer's format: a zero, then the schema's id. */
  private static final byte[] RECORD = {0, 0, 0, 0, 7, 1};

  private HttpServer registry;
  private volatile int status;
  private volatile String answer;

  @BeforeEach
  void startRegistry() throws IOException {
    registry = HttpServer.create(new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0);
    registry.createContext(
        "/",
        exchange -> {
          byte[] body = answer.getBytes(StandardCharsets.UTF_8);
          exchange.sendResponseHeaders(status, body.length);
          exchange.getResponseBody().write(body);
          exchange.close();
        });
    registry.start();
  }

  @AfterEach
  void stopRegistry() {
    registry.stop(0);
  }

  @ParameterizedTest
  @CsvSource({
    "401, 401, true",
    "401, 40101, true",
    "403, 403, true",
    "408, 408, true",
    "429, 429, true",
    "503, 503, true",
    "404, 404, false",
    "404, 40403, false",
    "422, 422, false"
  })
  void registryRefusal_isAnOutageByItsStatus(int httpStatus, int code, boolean outage) {
    status = httpStatus;
    answer = "{\"error_code\":%d,\"message\":\"no\"}".formatted(code);

    assertThat(DeliveryOutages.isOutage(failureToDecode(RECORD))).isEqualTo(outage);
  }

  /**
   * Avro would allocate the declared length before it looks for the bytes: with this one an
   * OutOfMemoryError, which stops the consumer. The message tells the two apart on any heap.
   */
  @Test
  void garbledLength_isFailureToDecode_beforeAnythingIsAllocated() throws IOException {
    status = 200;
    answer =
        JsonMapper.builder()
            .build()
            .writeValueAsString(Map.of("schema", OutboundEnvelope.getClassSchema().toString()));
    var record = new ByteArrayOutputStream();
    record.write(RECORD, 0, 5);
    var out = EncoderFactory.get().directBinaryEncoder(record, null);
    out.writeLong(Integer.MAX_VALUE - 8);

    var failures = new ArrayList<DeserializationException>();
    // Caught here, as JUnit reports a test that ends in an OutOfMemoryError as skipped.
    assertThat(catchThrowable(() -> failures.add(failureToDecode(record.toByteArray())))).isNull();

    DeserializationException failure = failures.getFirst();
    assertThat(failure).hasRootCauseInstanceOf(AvroRuntimeException.class);
    assertThat(failure).rootCause().hasMessageContaining("Declared length 2147483639");
    assertThat(DeliveryOutages.isOutage(failure)).isFalse();
  }

  private DeserializationException failureToDecode(byte[] record) {
    var failure = new DeserializationException[1];
    try (var deserializer = new ErrorHandlingDeserializer<>(new OriginalBytesAvroDeserializer())) {
      deserializer.setFailedDeserializationFunction(
          info -> {
            failure[0] =
                new DeserializationException(
                    "failed to deserialize", info.getData(), false, info.getException());
            return null;
          });
      String url = "http://localhost:" + registry.getAddress().getPort();
      deserializer.configure(Map.of("schema.registry.url", url), false);
      deserializer.deserialize("cloak.messages.outbound", new RecordHeaders(), record);
    }
    return failure[0];
  }
}
