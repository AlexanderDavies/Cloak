package com.cloak.server.port.output.message;

import com.cloak.server.domain.message.MessageId;
import java.time.Duration;
import java.util.List;

/** Output port: the stored messages that Kafka has not confirmed yet. */
public interface MessageOutboxPort {

  /**
   * Records that a message is to be published, with the current trace context. Announced as {@link
   * EntryAdded}. Must be called in the transaction that stores the message.
   *
   * @param id the stored message
   */
  void add(MessageId id);

  /**
   * Takes the oldest entries that are free and keeps them from every other caller for {@code
   * lease}. An entry neither removed nor retried by then is free again.
   *
   * @param limit the most entries to take
   * @param lease how long they are kept
   * @return the entries, oldest first; empty when none is free
   */
  List<OutboxEntry> claim(int limit, Duration lease);

  /**
   * Removes a published entry. Does nothing if it is gone, as it is when its message was deleted.
   *
   * @param id the entry
   */
  void remove(long id);

  /**
   * Frees an entry again after {@code delay}. Does nothing if it is gone.
   *
   * @param id the entry
   * @param delay how long to leave it
   */
  void retryAfter(long id, Duration delay);

  /** Returns how long the oldest entry has been waiting, or zero when there is none. */
  Duration oldestAge();

  /**
   * A message to publish.
   *
   * @param id the entry's own id, in the order the entries were added
   * @param messageId the message
   * @param recipientSub the recipient's {@code sub}
   * @param recipientDeviceId the recipient's device number
   * @param traceparent the W3C trace context the message was stored under, or null
   */
  record OutboxEntry(
      long id,
      MessageId messageId,
      String recipientSub,
      int recipientDeviceId,
      String traceparent) {}

  /** Application event: an entry was added, and can be claimed once its transaction commits. */
  record EntryAdded() {}
}
