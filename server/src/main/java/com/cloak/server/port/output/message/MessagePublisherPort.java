package com.cloak.server.port.output.message;

import com.cloak.server.port.output.message.MessageOutboxPort.OutboxEntry;
import java.util.concurrent.CompletableFuture;

/** Output port: publishes a stored message onto the delivery backbone (Kafka). */
public interface MessagePublisherPort {
  /**
   * Publishes a record that names the message, for delivery to its recipient. It may block for a
   * few seconds while the backbone is unreachable, and throws if it cannot send at all.
   *
   * @param entry the message to publish
   * @return completes once the backbone has confirmed the record, or exceptionally if it has not
   */
  CompletableFuture<Void> publish(OutboxEntry entry);
}
