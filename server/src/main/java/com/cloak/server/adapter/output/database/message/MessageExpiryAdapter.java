package com.cloak.server.adapter.output.database.message;

import com.cloak.server.port.output.message.MessageExpiryPort;
import java.time.Duration;
import java.util.List;
import java.util.UUID;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Repository;
import org.springframework.transaction.annotation.Transactional;

/** JDBC adapter implementing {@link MessageExpiryPort}. */
@Repository
class MessageExpiryAdapter implements MessageExpiryPort {

  private final JdbcClient jdbc;

  MessageExpiryAdapter(JdbcClient jdbc) {
    this.jdbc = jdbc;
  }

  @Override
  @Transactional
  public int expireBatch(Duration retention, int limit) {
    double retentionSeconds = retention.toMillis() / 1000.0;
    List<UUID> ids =
        jdbc.sql(MessageExpiryQueries.PICK)
            .param("retentionSeconds", retentionSeconds)
            .param("limit", limit)
            .query(UUID.class)
            .list();
    if (ids.isEmpty()) {
      return 0;
    }
    List<UUID> deviceIds =
        jdbc.sql(MessageExpiryQueries.LOCK_DEVICES)
            .param("ids", array(ids))
            .query(UUID.class)
            .list();
    return jdbc.sql(MessageExpiryQueries.DELETE_AND_NOTE)
        .param("ids", array(ids))
        .param("deviceIds", array(deviceIds))
        .param("retentionSeconds", retentionSeconds)
        .query(Integer.class)
        .single();
  }

  /** A list would be expanded into ?, ?, ?, which ANY does not take. */
  private static UUID[] array(List<UUID> ids) {
    return ids.toArray(UUID[]::new);
  }
}
