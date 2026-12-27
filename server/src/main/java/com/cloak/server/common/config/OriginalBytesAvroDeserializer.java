package com.cloak.server.common.config;

import io.confluent.kafka.schemaregistry.avro.AvroSchema;
import io.confluent.kafka.schemaregistry.client.rest.exceptions.RestClientException;
import io.confluent.kafka.serializers.KafkaAvroDeserializer;
import java.io.IOException;
import java.nio.ByteBuffer;
import org.apache.avro.Schema;
import org.apache.kafka.common.errors.SerializationException;
import org.apache.kafka.common.header.Header;
import org.apache.kafka.common.header.Headers;

/**
 * Decodes Avro and keeps the bytes it read in a header of the record in memory, so that a record
 * can be set aside byte for byte. Encoding it again would lose the fields of an older schema.
 */
public class OriginalBytesAvroDeserializer extends KafkaAvroDeserializer {

  private static final String HEADER = "cloak.original.value";

  /** The magic byte and the schema's id. */
  private static final int SCHEMA_PREFIX_LENGTH = 1 + Integer.BYTES;

  @Override
  public Object deserialize(String topic, Headers headers, byte[] bytes) {
    if (headers != null) {
      headers.remove(HEADER).add(HEADER, bytes);
    }
    if (bytes != null && bytes.length >= SCHEMA_PREFIX_LENGTH && bytes[0] == MAGIC_BYTE) {
      Schema writer = lookUpSchema(topic, ByteBuffer.wrap(bytes, 1, Integer.BYTES).getInt());
      checkLengths(writer, bytes);
    }
    return super.deserialize(topic, headers, bytes);
  }

  /**
   * Makes the lookup that decoding would make, which then finds the schema in the client's cache.
   * Decoding itself drops the HTTP status of some refusals (a 401 or 429 whose error code is the
   * bare status), and {@link DeliveryOutages} needs it.
   */
  private Schema lookUpSchema(String topic, int schemaId) {
    try {
      String subject = getSubjectName(topic, isKey, null, null);
      return ((AvroSchema) schemaRegistry.getSchemaBySubjectAndId(subject, schemaId)).rawSchema();
    } catch (IOException | RestClientException e) {
      throw new SerializationException("Error retrieving Avro schema for id " + schemaId, e);
    }
  }

  private static void checkLengths(Schema writer, byte[] bytes) {
    try {
      AvroLengths.check(writer, bytes, SCHEMA_PREFIX_LENGTH);
    } catch (IOException e) {
      throw new SerializationException("Record is cut short or garbled", e);
    }
  }

  /** Removes the kept bytes from {@code headers} and returns them; null for an empty record. */
  static byte[] takeFrom(Headers headers) {
    Header kept = headers.lastHeader(HEADER);
    headers.remove(HEADER);
    return kept == null ? null : kept.value();
  }
}
