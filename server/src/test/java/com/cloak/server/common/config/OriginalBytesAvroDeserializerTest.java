package com.cloak.server.common.config;

import static org.assertj.core.api.Assertions.assertThat;

import com.sun.net.httpserver.HttpServer;
import java.io.IOException;
import java.net.InetAddress;
import java.net.InetSocketAddress;
import java.nio.charset.StandardCharsets;
import java.util.Map;
import org.apache.kafka.common.header.internals.RecordHeaders;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.CsvSource;
import org.springframework.kafka.support.serializer.DeserializationException;
import org.springframework.kafka.support.serializer.ErrorHandlingDeserializer;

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
  private volatile int errorCode;

  @BeforeEach
  void startRegistry() throws IOException {
    registry = HttpServer.create(new InetSocketAddress(InetAddress.getLoopbackAddress(), 0), 0);
    registry.createContext(
        "/",
        exchange -> {
          byte[] body =
              "{\"error_code\":%d,\"message\":\"no\"}"
                  .formatted(errorCode)
                  .getBytes(StandardCharsets.UTF_8);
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
  void registryRefusal_isAnOutageByItsStatus(int answer, int code, boolean outage) {
    status = answer;
    errorCode = code;

    assertThat(DeliveryOutages.isOutage(failureToDecode())).isEqualTo(outage);
  }

  private DeserializationException failureToDecode() {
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
      deserializer.deserialize("cloak.messages.outbound", new RecordHeaders(), RECORD);
    }
    return failure[0];
  }
}
