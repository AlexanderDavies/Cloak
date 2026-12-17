package com.cloak.server.common.config;

import java.time.Duration;
import org.springframework.boot.context.properties.ConfigurationProperties;

/**
 * Typed auth config bound from {@code cloak.auth.*}: the OIDC issuer the token's {@code iss} must
 * equal, the realm's key URL (JWKS) the signature is checked against, the required audience, and
 * the clock skew allowed on {@code exp} and {@code nbf}. Issuer and key URL are separate so the
 * server makes no discovery call to Keycloak at start.
 */
@ConfigurationProperties(prefix = "cloak.auth")
public record AuthProperties(
    String issuerUri, String jwkSetUri, String audience, Duration clockSkew) {

  /** keel-keycloak:tokens-and-clients §3: a small skew, 60 s at most. */
  static final Duration MAX_CLOCK_SKEW = Duration.ofSeconds(60);

  /** Defaults the clock skew to 60 s and refuses one that is negative or over 60 s. */
  public AuthProperties {
    if (clockSkew == null) {
      clockSkew = MAX_CLOCK_SKEW;
    }
    if (clockSkew.isNegative() || clockSkew.compareTo(MAX_CLOCK_SKEW) > 0) {
      throw new IllegalArgumentException(
          "cloak.auth.clock-skew must be between 0 and 60s, was " + clockSkew);
    }
  }
}
