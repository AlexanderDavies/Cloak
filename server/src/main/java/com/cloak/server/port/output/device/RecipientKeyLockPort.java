package com.cloak.server.port.output.device;

import java.util.Optional;

/** Output port: holds a recipient's identity key still while a message for it is stored. */
public interface RecipientKeyLockPort {

  /**
   * Locks the device row against a new registration until the caller's transaction ends.
   *
   * @param ownerSub the Keycloak subject of the device's owner
   * @param deviceNumber the libsignal device number
   * @return the device's public identity key, or empty if no such device is registered
   */
  Optional<byte[]> lockIdentityKey(String ownerSub, int deviceNumber);
}
