package com.cloak.server.common.config;

import java.sql.SQLException;

/** Says what went wrong as far as a log may: a failure's message can hold SQL, keys or a sub. */
public final class LoggableFailure {

  private LoggableFailure() {}

  /**
   * Names a failure by its class and, if the database or its driver gave one, the SQLState: 08001
   * is a database that cannot be reached, 57014 a slow statement, 55P03 a lock.
   *
   * @param failure the failure; its causes are searched for the state
   * @return the class's name, followed by the first state found
   */
  public static String describe(Throwable failure) {
    String name = failure.getClass().getName();
    for (Throwable each = failure; each != null; each = each.getCause()) {
      if (each instanceof SQLException answer && answer.getSQLState() != null) {
        return name + ", SQLState " + answer.getSQLState();
      }
    }
    return name;
  }
}
