package com.cloak.server.usecase;

/**
 * Another registration of the same device was stored while this one was in progress, so nothing of
 * this one is. Maps to HTTP 409 via {@code GlobalExceptionHandler}; the client may publish again.
 * It has no cause: a database error can name the owner sub or a key.
 */
public class ConcurrentRegistrationException extends RuntimeException {

  /** Constructs with a safe, static message. */
  public ConcurrentRegistrationException() {
    super("Another registration of this device was in progress.");
  }
}
