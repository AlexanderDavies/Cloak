package com.cloak.server.common.config;

import io.confluent.kafka.serializers.KafkaAvroDeserializer;
import org.apache.kafka.common.header.Header;
import org.apache.kafka.common.header.Headers;

/**
 * Decodes Avro and keeps the bytes it read in a header of the record in memory, so that a record
 * can be set aside byte for byte. Encoding it again would lose the fields of an older schema.
 */
public class OriginalBytesAvroDeserializer extends KafkaAvroDeserializer {

  private static final String HEADER = "cloak.original.value";

  @Override
  public Object deserialize(String topic, Headers headers, byte[] bytes) {
    if (headers != null) {
      headers.remove(HEADER).add(HEADER, bytes);
    }
    return super.deserialize(topic, headers, bytes);
  }

  /** Removes the kept bytes from {@code headers} and returns them; null for an empty record. */
  static byte[] takeFrom(Headers headers) {
    Header kept = headers.lastHeader(HEADER);
    headers.remove(HEADER);
    return kept == null ? null : kept.value();
  }
}
