package com.cloak.server.adapter.input.rest.messages;

import java.util.List;
import java.util.UUID;

/**
 * Wire DTO for POST /v1/messages/saved ({@code docs/contracts/feature4-saved-messages.md}). The ids
 * arrive as text and are parsed here: an error must not repeat what the client sent.
 */
record SavedMessagesRequest(Integer deviceId, List<String> messageIds) {

  private static final int MAX_IDS = 200;

  /**
   * Returns the device number.
   *
   * @throws IllegalArgumentException if it is missing or below 1
   */
  int device() {
    if (deviceId == null || deviceId < 1) {
      throw new IllegalArgumentException("deviceId must be 1 or more");
    }
    return deviceId;
  }

  /**
   * Returns the message ids.
   *
   * @throws IllegalArgumentException if there are none or more than 200, or one is not a UUID
   */
  List<UUID> ids() {
    if (messageIds == null || messageIds.isEmpty() || messageIds.size() > MAX_IDS) {
      throw new IllegalArgumentException("messageIds must list 1 to " + MAX_IDS + " ids");
    }
    return messageIds.stream().map(SavedMessagesRequest::parse).toList();
  }

  /**
   * Only the 36-character form, in either case: {@link UUID#fromString} also takes short groups and
   * cuts off long ones, which would name another message than the one written.
   */
  private static UUID parse(String id) {
    if (id != null) {
      try {
        UUID uuid = UUID.fromString(id);
        if (uuid.toString().equalsIgnoreCase(id)) {
          return uuid;
        }
      } catch (IllegalArgumentException e) {
        // Not passed on as the cause: its message quotes the id.
      }
    }
    throw new IllegalArgumentException("messageIds must be UUIDs");
  }

  /** Spring logs a request body it has read, at DEBUG: the ids are not yet known to be UUIDs. */
  @Override
  public String toString() {
    return "SavedMessagesRequest[deviceId=" + deviceId + "]";
  }
}
