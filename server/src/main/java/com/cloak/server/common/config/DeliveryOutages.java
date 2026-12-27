package com.cloak.server.common.config;

import io.confluent.kafka.schemaregistry.client.rest.exceptions.RestClientException;
import java.io.EOFException;
import java.io.IOException;
import java.util.Set;
import org.apache.avro.InvalidNumberEncodingException;
import org.springframework.dao.DataAccessResourceFailureException;
import org.springframework.dao.TransientDataAccessException;
import org.springframework.kafka.support.serializer.DeserializationException;
import org.springframework.transaction.CannotCreateTransactionException;

/** Tells an outage of the database or the Schema Registry from a fault in a record. */
public final class DeliveryOutages {

  /** Not signed in, not allowed, too slow, too many: about the caller or the load. */
  private static final Set<Integer> REFUSED_WHATEVER_THE_RECORD = Set.of(401, 403, 408, 429);

  private DeliveryOutages() {}

  /**
   * Whether a delivery failed only because something it needs is down, so that waiting cures it.
   *
   * @param failure the failure; its causes are searched too
   * @return true for an outage, false for anything else
   */
  public static boolean isOutage(Throwable failure) {
    boolean decoding = false;
    for (Throwable each = failure; each != null; each = each.getCause()) {
      if (each instanceof DeliveryFailure known) {
        return known.isOutage();
      }
      if (each instanceof DataAccessResourceFailureException
          || each instanceof TransientDataAccessException
          || each instanceof CannotCreateTransactionException
          || (decoding && isRegistryOutage(each))) {
        return true;
      }
      decoding |= each instanceof DeserializationException;
    }
    return false;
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
