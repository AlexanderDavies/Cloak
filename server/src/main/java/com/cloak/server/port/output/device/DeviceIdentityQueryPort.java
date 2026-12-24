package com.cloak.server.port.output.device;

import java.util.Optional;

/** Output port: reads the identity key a device currently has. */
public interface DeviceIdentityQueryPort {

  /**
   * Locks the device row against a new registration until the caller's transaction ends.
   *
   * @param ownerSub the Keycloak subject of the device's owner
   * @param deviceNumber the libsignal device number
   * @return the device's public identity key, or empty if no such device is registered
   */
  Optional<byte[]> lockIdentityKey(String ownerSub, int deviceNumber);
}
