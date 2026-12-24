package com.cloak.server.adapter.input.websocket;

import com.cloak.server.usecase.RouteOutcome;

/**
 * Outbound WebSocket frame telling a sender what became of one message (see {@code
 * docs/contracts/slice3-message-envelope.md}). Delivery frames have no {@code type}, which is how a
 * client tells the two apart. {@code messageId} is repeated exactly as received.
 */
public record ReceiptFrame(String type, String messageId, String outcome) {

  private static final String TYPE = "receipt";

  static ReceiptFrame of(String messageId, RouteOutcome outcome) {
    return new ReceiptFrame(TYPE, messageId, wireName(outcome));
  }

  static ReceiptFrame rejected(String messageId) {
    return new ReceiptFrame(TYPE, messageId, "rejected");
  }

  private static String wireName(RouteOutcome outcome) {
    return switch (outcome) {
      case ACCEPTED -> "accepted";
      case RECIPIENT_KEYS_CHANGED -> "recipientKeysChanged";
    };
  }
}
