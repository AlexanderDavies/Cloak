package com.cloak.server.usecase;

import com.cloak.server.port.output.message.MessageRepositoryPort;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.observation.annotation.Observed;
import java.util.List;
import java.util.UUID;
import org.springframework.stereotype.Component;

/**
 * Deletes the server's copies of the messages a device says it has saved. Saying so again, or
 * naming a message that is not the caller's, changes nothing and is not an error.
 */
@Component
public class ConfirmSavedMessagesUseCase {

  private final MessageRepositoryPort repository;
  private final Counter confirmed;

  /**
   * Creates the use case.
   *
   * @param repository the stored messages
   * @param registry meter registry for the counter of deleted messages
   */
  public ConfirmSavedMessagesUseCase(MessageRepositoryPort repository, MeterRegistry registry) {
    this.repository = repository;
    this.confirmed =
        Counter.builder("cloak.messages.confirmed")
            .description("Count of messages deleted because their device saved them.")
            .register(registry);
  }

  /**
   * Deletes those of the listed messages that are addressed to this user's device.
   *
   * @param recipientSub the caller's {@code sub}, from the authenticated principal
   * @param deviceId the caller's device number
   * @param ids the messages the device has saved
   */
  @Observed(name = "cloak.messages.confirm")
  public void confirm(String recipientSub, int deviceId, List<UUID> ids) {
    confirmed.increment(repository.deleteSaved(recipientSub, deviceId, ids));
  }
}
