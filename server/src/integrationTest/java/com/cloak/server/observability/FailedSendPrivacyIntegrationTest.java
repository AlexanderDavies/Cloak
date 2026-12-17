package com.cloak.server.observability;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.catchThrowable;
import static org.awaitility.Awaitility.await;

import com.cloak.server.domain.message.Ciphertext;
import com.cloak.server.domain.message.ConversationId;
import com.cloak.server.domain.message.Message;
import com.cloak.server.domain.message.MessageId;
import com.cloak.server.port.output.message.MessagePublisherPort;
import com.cloak.server.support.IntegrationTestBase;
import java.time.Duration;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.junit.jupiter.api.extension.ExtendWith;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.system.CapturedOutput;
import org.springframework.boot.test.system.OutputCaptureExtension;

/**
 * A send Kafka refuses is logged by its failure only: never the record's key (the recipient {@code
 * sub}) or the envelope, which carries who messaged whom and the ciphertext (root invariant 3;
 * server privacy guardrails). The record is made larger than the producer's 1 MiB request limit, so
 * Kafka fails it at once instead of after the delivery timeout.
 */
@ExtendWith(OutputCaptureExtension.class)
class FailedSendPrivacyIntegrationTest extends IntegrationTestBase {

  private static final int OVER_REQUEST_LIMIT = 2 * 1024 * 1024;

  @Autowired MessagePublisherPort publisher;

  @Test
  void oversizedRecord_sendFails_logNamesNoSubOrContent(CapturedOutput output) {
    String sender = "sender-" + UUID.randomUUID();
    String recipient = "recipient-" + UUID.randomUUID();
    String messageId = UUID.randomUUID().toString();

    // Kafka refuses an oversized record before sending; today the publisher lets that propagate.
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
                    new Ciphertext(new byte[OVER_REQUEST_LIMIT]))));

    // Positive control: the failure itself is logged, so an absent sub means "not logged".
    await()
        .atMost(Duration.ofSeconds(30))
        .untilAsserted(() -> assertThat(output.getAll()).contains("RecordTooLargeException"));
    assertThat(output.getAll()).doesNotContain(sender).doesNotContain(recipient);
  }
}
