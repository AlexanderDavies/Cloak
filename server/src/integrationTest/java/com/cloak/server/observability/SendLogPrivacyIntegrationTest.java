package com.cloak.server.observability;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.catchThrowable;

import com.cloak.server.domain.message.Ciphertext;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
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

/**
 * Sends are logged without the record. A send Kafka refuses is logged by its failure only: never
 * the record's key (the recipient {@code sub}) or the envelope, which carries who messaged whom and
 * the ciphertext (root invariant 3; server privacy guardrails). The record is made larger than the
 * producer's 1 MiB request limit, so Kafka fails it at once instead of after the delivery timeout.
 * Spring Kafka runs at DEBUG here, so its "Failed to send" line is held to the same rule. (Its
 * producer factory's TRACE lines print records whatever the formatter: never TRACE that package.)
 */
@ExtendWith(OutputCaptureExtension.class)
class SendLogPrivacyIntegrationTest extends IntegrationTestBase {

  private static final int OVER_REQUEST_LIMIT = 2 * 1024 * 1024;

  private static final String SPRING_KAFKA = "org.springframework.kafka";

  @Autowired MessagePublisherPort publisher;

  @Test
  void oversizedRecord_sendFails_logNamesNoSubOrContent(CapturedOutput output) {
    String sender = "sender-" + UUID.randomUUID();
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
                      Message.create(
                          new MessageId(messageId),
                          sender,
                          recipient,
                          ConversationId.canonical(sender, recipient),
                          1,
                          1,
                          3,
                          new Ciphertext(new byte[OVER_REQUEST_LIMIT]),
                          null)));

      assertThat(thrown)
          .isInstanceOf(KafkaException.class)
          .hasRootCauseInstanceOf(RecordTooLargeException.class);
      // Positive controls: the listener and Spring Kafka's DEBUG line both logged the failure,
      // so an absent id means "not logged".
      assertThat(output.getAll()).contains("RecordTooLargeException").contains("Failed to send: ");
      // The key is the recipient; the envelope's text starts with the message id, then both subs.
      assertThat(output.getAll())
          .doesNotContain(recipient)
          .doesNotContain(sender)
          .doesNotContain(messageId);
    } finally {
      logging.setLogLevel(SPRING_KAFKA, null);
    }
  }
}
