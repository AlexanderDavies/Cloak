package com.cloak.server.port.output.message;

import java.time.Duration;

/** Output port: deletes the messages that nobody saved in time. */
public interface MessageExpiryPort {

  /**
   * Deletes the oldest messages stored for longer than {@code retention}, on the database's clock.
   * In the same transaction, notes the time on each device that could still have opened one of
   * them. Several servers may do this at once.
   *
   * @param retention how long a message is kept
   * @param limit the most messages to delete
   * @return how many were deleted; fewer than {@code limit} when no more were due
   */
  int expireBatch(Duration retention, int limit);
}
