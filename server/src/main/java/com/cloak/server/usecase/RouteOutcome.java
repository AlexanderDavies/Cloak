package com.cloak.server.usecase;

/** What became of a routed message, as the sender is to be told. */
public enum RouteOutcome {
  /** Stored; delivery follows. */
  ACCEPTED,
  /** Not stored: the message was encrypted for a key the recipient no longer has. */
  RECIPIENT_KEYS_CHANGED
}
