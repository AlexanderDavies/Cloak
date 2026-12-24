package com.cloak.server.adapter.output.database.device;

import com.cloak.server.port.output.device.DeviceIdentityQueryPort;
import java.util.Optional;
import org.springframework.jdbc.core.simple.JdbcClient;
import org.springframework.stereotype.Repository;
import org.springframework.transaction.annotation.Propagation;
import org.springframework.transaction.annotation.Transactional;

/** JDBC adapter implementing {@link DeviceIdentityQueryPort}. */
@Repository
class DeviceIdentityQueryAdapter implements DeviceIdentityQueryPort {

  private final JdbcClient jdbc;

  DeviceIdentityQueryAdapter(JdbcClient jdbc) {
    this.jdbc = jdbc;
  }

  // MANDATORY: in a transaction of its own the lock would be gone before the caller could use it.
  @Override
  @Transactional(propagation = Propagation.MANDATORY)
  public Optional<byte[]> lockIdentityKey(String ownerSub, int deviceNumber) {
    return jdbc.sql(DeviceKeyQueries.LOCK_IDENTITY_KEY)
        .param("ownerSub", ownerSub)
        .param("deviceNumber", deviceNumber)
        .query((rs, n) -> rs.getBytes("public_key"))
        .optional();
  }
}
