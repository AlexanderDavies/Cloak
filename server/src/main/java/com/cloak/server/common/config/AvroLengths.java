package com.cloak.server.common.config;

import java.io.IOException;
import org.apache.avro.AvroRuntimeException;
import org.apache.avro.Schema;
import org.apache.avro.io.BinaryDecoder;
import org.apache.avro.io.DecoderFactory;

/**
 * Refuses a record that declares a text, byte string or collection longer than the record itself.
 * Avro allocates a declared length before it looks for the bytes, so a garbled one ends in an
 * OutOfMemoryError, which stops the consumer. Avro's own limits (system properties) are read once
 * for the whole JVM, when the first class that needs them loads: too easily missed to rely on.
 */
final class AvroLengths {

  private final BinaryDecoder in;
  private final int size;

  /** Of all collections together, as items can take no space at all. */
  private long items;

  private AvroLengths(BinaryDecoder in, int size) {
    this.in = in;
    this.size = size;
  }

  /**
   * Reads through a record without keeping anything.
   *
   * @param writer the schema it was written with
   * @param bytes holds the record
   * @param start where the record begins; it goes on to the end
   * @throws AvroRuntimeException if a declared length cannot be true
   * @throws IOException if the record is cut short or garbled in another way
   */
  static void check(Schema writer, byte[] bytes, int start) throws IOException {
    int size = bytes.length - start;
    var in = DecoderFactory.get().binaryDecoder(bytes, start, size, null);
    new AvroLengths(in, size).skip(writer);
  }

  private void skip(Schema schema) throws IOException {
    switch (schema.getType()) {
      case RECORD -> {
        for (Schema.Field field : schema.getFields()) {
          skip(field.schema());
        }
      }
      case UNION -> skip(schema.getTypes().get(in.readIndex()));
      case ARRAY -> {
        for (long n = counted(in.readArrayStart()); n > 0; n = counted(in.arrayNext())) {
          for (long i = 0; i < n; i++) {
            skip(schema.getElementType());
          }
        }
      }
      case MAP -> {
        for (long n = counted(in.readMapStart()); n > 0; n = counted(in.mapNext())) {
          for (long i = 0; i < n; i++) {
            skipDeclaredLength(); // the key
            skip(schema.getValueType());
          }
        }
      }
      case STRING, BYTES -> skipDeclaredLength();
      case FIXED -> in.skipFixed(schema.getFixedSize());
      case ENUM -> in.readEnum();
      case INT -> in.readInt();
      case LONG -> in.readLong();
      case FLOAT -> in.readFloat();
      case DOUBLE -> in.readDouble();
      case BOOLEAN -> in.readBoolean();
      case NULL -> in.readNull();
      default -> throw new AvroRuntimeException("Unknown type " + schema.getType());
    }
  }

  private void skipDeclaredLength() throws IOException {
    long length = in.readLong();
    if (length < 0 || length > in.inputStream().available()) {
      throw impossible(length);
    }
    in.skipFixed((int) length);
  }

  private long counted(long block) {
    items += block;
    if (items > size) {
      throw impossible(block);
    }
    return block;
  }

  private AvroRuntimeException impossible(long length) {
    return new AvroRuntimeException(
        "Declared length " + length + " in a record of " + size + " bytes");
  }
}
