package com.cloak.server.common.config;

import org.springframework.core.NestedExceptionUtils;

/**
 * A failed delivery without the original exception, whose message can name people (a constraint
 * violation quotes the row, for one). Spring records what a listener throws on its trace span,
 * message and all, and may log it, so the listener throws this instead: it has the cause's class,
 * where that was thrown, and whether it was an outage.
 */
public final class DeliveryFailure extends RuntimeException {

  private static final long serialVersionUID = 1L;

  private final String failureClass;
  private final boolean outage;

  /**
   * Describes a failure.
   *
   * @param failure what went wrong; not kept
   */
  public DeliveryFailure(RuntimeException failure) {
    super(classOf(failure));
    this.failureClass = getMessage();
    this.outage = DeliveryOutages.isOutage(failure);
    setStackTrace(NestedExceptionUtils.getMostSpecificCause(failure).getStackTrace());
  }

  boolean isOutage() {
    return outage;
  }

  /** The class of the innermost cause: all that a log line or a header may say of a failure. */
  static String classOf(Throwable failure) {
    Throwable cause = NestedExceptionUtils.getMostSpecificCause(failure);
    return cause instanceof DeliveryFailure known ? known.failureClass : cause.getClass().getName();
  }
}
