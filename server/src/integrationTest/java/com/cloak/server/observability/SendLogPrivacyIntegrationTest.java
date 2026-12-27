package com.cloak.server.observability;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.catchThrowable;

import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessageOutboxPort.OutboxEntry;
import com.cloak.server.port.output.message.MessagePublisherPort;
import com.cloak.server.support.IntegrationTestBase;
import java.util.UUID;
import org.apache.kafka.common.errors.RecordTooLargeException;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.logging.LogLevel;
import org.springframework.boot.logging.LoggingSystem;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;
import org.springframework.kafka.KafkaException;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.context.TestPropertySource;

/**
 * Sends are logged without the record. A send Kafka refuses is logged by its failure only: never
 * the record's key (the recipient {@code sub}) or the envelope (root invariant 3; server privacy
 * guardrails). This context's producer takes no record of any size, so Kafka fails each at once
 * instead of after the delivery timeout. Spring Kafka runs at DEBUG here, so its "Failed to send"
 * line is held to the same rule. (Its producer factory's TRACE lines print records whatever the
 * formatter: never TRACE that package.)
 *
 * <p>Such a producer must not claim other tests' outbox rows: the poll is an hour away, and the
 * context is closed after the class.
 */
@ExtendWith(OutputCaptureExtension.class)
@DirtiesContext
@TestPropertySource(
    properties = {
      "spring.kafka.producer.properties.max.request.size=1",
      "cloak.outbox.poll-delay=1h"
    })
class SendLogPrivacyIntegrationTest extends IntegrationTestBase {

  private static final String SPRING_KAFKA = "org.springframework.kafka";

  @Autowired MessagePublisherPort publisher;

  @Test
  void oversizedRecord_sendFails_logNamesNoSubOrContent(CapturedOutput output) {
    String recipient = "recipient-" + UUID.randomUUID();
    String messageId = UUID.randomUUID().toString();

    LoggingSystem logging = LoggingSystem.get(getClass().getClassLoader());
    logging.setLogLevel(SPRING_KAFKA, LogLevel.DEBUG);
    try {
      // Kafka refuses an oversized record before sending, and the template rethrows that at once.
      Throwable thrown =
          catchThrowable(
              () ->
                  publisher.publish(
                      new OutboxEntry(1, new MessageId(messageId), recipient, 1, null)));

      assertThat(thrown)
          .isInstanceOf(KafkaException.class)
          .hasRootCauseInstanceOf(RecordTooLargeException.class);
      // Positive controls: the listener and Spring Kafka's DEBUG line both logged the failure,
      // so an absent id means "not logged".
      assertThat(output.getAll()).contains("RecordTooLargeException").contains("Failed to send: ");
      // The key is the recipient; the envelope's text is the message id, then the recipient.
      assertThat(output.getAll()).doesNotContain(recipient).doesNotContain(messageId);
    } finally {
      logging.setLogLevel(SPRING_KAFKA, null);
    }
  }
}
