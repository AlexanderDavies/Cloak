package com.cloak.server.usecase;

/** Tells the sender what became of one message. */
@FunctionalInterface
public interface RouteReceipt {
  /**
   * Sends the outcome. A failure is logged and does not undo or stop the routing.
   *
   * @param outcome what became of the message
   */
  void send(RouteOutcome outcome);
}
