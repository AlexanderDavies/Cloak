package com.cloak.server.common.config;

import static org.assertj.core.api.Assertions.assertThatCode;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.io.ByteArrayOutputStream;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.util.List;
import java.util.Map;
import org.apache.avro.AvroRuntimeException;
import org.apache.avro.Schema;
import org.apache.avro.generic.GenericData;
import org.apache.avro.generic.GenericDatumWriter;
import org.apache.avro.io.BinaryEncoder;
import org.apache.avro.io.EncoderFactory;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.params.ParameterizedTest;
import org.junit.jupiter.params.provider.ValueSource;

class AvroLengthsTest {

  /** The longest Avro itself lets through, and one just past the end of the record. */
  private static final long[] TOO_LONG = {Integer.MAX_VALUE - 8, 100};

  @ParameterizedTest
  @ValueSource(
      strings = {
        "\"string\"",
        "\"bytes\"",
        "{\"type\":\"array\",\"items\":\"string\"}",
        "{\"type\":\"array\",\"items\":\"null\"}",
        "{\"type\":\"map\",\"values\":\"string\"}"
      })
  void declaredLengthBeyondTheRecord_isRefused(String type) throws IOException {
    for (long length : TOO_LONG) {
      byte[] record = encoded(out -> out.writeLong(length));

      assertThatThrownBy(() -> AvroLengths.check(schema(type), record, 0))
          .isInstanceOf(AvroRuntimeException.class)
          .hasMessageContaining("Declared length " + length);
    }
  }

  @Test
  void negativeLength_isRefused() throws IOException {
    byte[] record = encoded(out -> out.writeLong(-5));

    assertThatThrownBy(() -> AvroLengths.check(schema("\"string\""), record, 0))
        .isInstanceOf(AvroRuntimeException.class)
        .hasMessageContaining("Declared length -5");
  }

  /** Items of no size: each block is short enough, all of them together are not. */
  @Test
  void manyBlocksOfItems_areCountedTogether() throws IOException {
    byte[] record =
        encoded(
            out -> {
              for (int block = 0; block < 20; block++) {
                out.writeLong(10);
              }
            });

    assertThatThrownBy(
            () -> AvroLengths.check(schema("{\"type\":\"array\",\"items\":\"null\"}"), record, 0))
        .isInstanceOf(AvroRuntimeException.class);
  }

  @Test
  void soundRecordOfEveryType_isAccepted() throws IOException {
    Schema schema =
        new Schema.Parser()
            .parse(
                """
                {"type":"record","name":"Everything","fields":[
                  {"name":"text","type":"string"},
                  {"name":"raw","type":"bytes"},
                  {"name":"maybe","type":["null","string"]},
                  {"name":"kind","type":{"type":"enum","name":"Kind","symbols":["A","B"]}},
                  {"name":"hash","type":{"type":"fixed","name":"Hash","size":4}},
                  {"name":"list","type":{"type":"array","items":"string"}},
                  {"name":"map","type":{"type":"map","values":"int"}},
                  {"name":"i","type":"int"},
                  {"name":"l","type":"long"},
                  {"name":"f","type":"float"},
                  {"name":"d","type":"double"},
                  {"name":"b","type":"boolean"},
                  {"name":"nothing","type":"null"},
                  {"name":"last","type":"string"}]}
                """);
    var value = new GenericData.Record(schema);
    value.put("text", "hello");
    value.put("raw", ByteBuffer.wrap(new byte[] {1, 2}));
    value.put("maybe", "there");
    value.put("kind", new GenericData.EnumSymbol(schema.getField("kind").schema(), "B"));
    value.put("hash", new GenericData.Fixed(schema.getField("hash").schema(), new byte[4]));
    value.put("list", List.of("one", "", "three"));
    value.put("map", Map.of("key", 1));
    value.put("i", 1);
    value.put("l", 1L << 40);
    value.put("f", 1f);
    value.put("d", 1d);
    value.put("b", true);
    value.put("last", "to the very end");
    byte[] record =
        encoded(
            out -> {
              out.writeFixed(new byte[5]); // what comes before the start is not looked at
              new GenericDatumWriter<>(schema).write(value, out);
            });

    assertThatCode(() -> AvroLengths.check(schema, record, 5)).doesNotThrowAnyException();
  }

  private static Schema schema(String type) {
    return new Schema.Parser()
        .parse(
            "{\"type\":\"record\",\"name\":\"R\",\"fields\":[{\"name\":\"f\",\"type\":%s}]}"
                .formatted(type));
  }

  private static byte[] encoded(Writing writing) throws IOException {
    var bytes = new ByteArrayOutputStream();
    BinaryEncoder out = EncoderFactory.get().directBinaryEncoder(bytes, null);
    writing.to(out);
    return bytes.toByteArray();
  }

  private interface Writing {
    void to(BinaryEncoder out) throws IOException;
  }
}
