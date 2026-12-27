package com.cloak.server.port.output.message;

/** What saving a message found under its id. */
public enum SaveOutcome {
  /** The message is now the stored copy. */
  STORED,
  /** It was stored before and that copy is kept. */
  ALREADY_STORED,
  /** The id belongs to another sender's, recipient's or recipient device's message. */
  ID_TAKEN
}
