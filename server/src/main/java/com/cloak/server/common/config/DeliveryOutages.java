package com.cloak.server.common.config;

import io.confluent.kafka.schemaregistry.client.rest.exceptions.RestClientException;
import java.io.EOFException;
import java.io.IOException;
import java.sql.SQLException;
import java.util.Set;
import org.apache.avro.InvalidNumberEncodingException;
import org.hibernate.TransactionException;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.dao.RecoverableDataAccessException;
import org.springframework.dao.TransientDataAccessException;
import org.springframework.kafka.support.serializer.DeserializationException;
import org.springframework.transaction.CannotCreateTransactionException;

/**
 * Tells an outage of the database or the Schema Registry from a fault in a record or a message. A
 * failure it does not know is a fault: waiting for one that never passes holds up what is behind.
 */
public final class DeliveryOutages {

  /** Not signed in, not allowed, too slow, too many: about the caller or the load. */
  private static final Set<Integer> REFUSED_WHATEVER_THE_RECORD = Set.of(401, 403, 408, 429);

  /**
   * Postgres is ending an idle transaction or session, undoing a transaction that collided with
   * another one, giving up on a lock, cancelling a slow statement, shutting down or starting up.
   * Classes 08 (no connection) and 53 (out of resources) count as a whole.
   */
  private static final Set<String> DATABASE_NOT_NOW =
      Set.of("25P03", "40001", "40P01", "55P03", "57014", "57P01", "57P02", "57P03", "57P05");

  private DeliveryOutages() {}

  /**
   * Whether a delivery or a save failed only because something it needs is down, so that waiting
   * cures it.
   *
   * @param failure the failure; its causes are searched too
   * @return true for an outage, false for anything else
   */
  public static boolean isOutage(Throwable failure) {
    boolean decoding = false;
    Throwable beforeRollback = null;
    for (Throwable each = failure; each != null; each = each.getCause()) {
      if (each instanceof DeliveryFailure known) {
        return known.isOutage();
      }
      if (each.getSuppressed().length > 0) {
        beforeRollback = each.getSuppressed()[0];
      }
      if (isRollbackOnLostConnection(each)) {
        return beforeRollback == null || isOutage(beforeRollback);
      }
      if ((each instanceof DataAccessResourceFailureException && !hasSqlState(each.getCause()))
          || each instanceof TransientDataAccessException
          || each instanceof RecoverableDataAccessException
          || each instanceof CannotCreateTransactionException
          || (each instanceof SQLException answer && isDatabaseOutage(answer.getSQLState()))
          || (decoding && isRegistryOutage(each))) {
        return true;
      }
      decoding |= each instanceof DeserializationException;
    }
    return false;
  }

  /**
   * The state says more than Spring's type: its JDBC also calls a program limit (54000) or a
   * dropped database (57P04) a resource failure.
   */
  private static boolean hasSqlState(Throwable cause) {
    return cause instanceof SQLException answer && answer.getSQLState() != null;
  }

  /**
   * When a statement loses its connection, the rollback fails too, and Spring throws the rollback's
   * exception instead of the statement's. It comes from the pool, which gives no state. The pool
   * also drops a connection for a few states that no wait cures, such as 0A000 (not supported), so
   * the statement's own failure decides where {@link PersistenceConfig} kept it.
   */
  private static boolean isRollbackOnLostConnection(Throwable failure) {
    return failure instanceof TransactionException
        && failure.getCause() instanceof SQLException refusal
        && refusal.getSQLState() == null;
  }

  /** Spring has no type of its own for most of these: they arrive as a JpaSystemException. */
  private static boolean isDatabaseOutage(String sqlState) {
    return sqlState != null
        && (sqlState.startsWith("08")
            || sqlState.startsWith("53")
            || DATABASE_NOT_NOW.contains(sqlState));
  }

  private static boolean isRegistryOutage(Throwable cause) {
    if (cause instanceof RestClientException answer) {
      return answer.getStatus() >= 500 || REFUSED_WHATEVER_THE_RECORD.contains(answer.getStatus());
    }
    // Avro reports a record that is cut short or garbled as one of these two IOExceptions. No wait
    // cures that, and the record would hold up its partition for ever.
    return cause instanceof IOException
        && !(cause instanceof EOFException)
        && !(cause instanceof InvalidNumberEncodingException);
  }
}
