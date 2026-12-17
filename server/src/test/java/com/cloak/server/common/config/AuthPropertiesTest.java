package com.cloak.server.common.config;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import java.time.Duration;
import org.junit.jupiter.api.Test;

/** The token clock skew: 60 s unless set, never more (keel-keycloak:tokens-and-clients §3). */
class AuthPropertiesTest {

  private static final String ISSUER = "http://localhost:8081/realms/cloak";
  private static final String KEYS = ISSUER + "/protocol/openid-connect/certs";

  @Test
  void clockSkewUnset_isSixtySeconds() {
    assertThat(new AuthProperties(ISSUER, KEYS, "cloak-api", null).clockSkew())
        .isEqualTo(Duration.ofSeconds(60));
  }

  @Test
  void clockSkewOverSixtySeconds_isRefused() {
    assertThatThrownBy(() -> new AuthProperties(ISSUER, KEYS, "cloak-api", Duration.ofSeconds(61)))
        .isInstanceOf(IllegalArgumentException.class)
        .hasMessageContaining("clock-skew");
  }

  @Test
  void negativeClockSkew_isRefused() {
    assertThatThrownBy(() -> new AuthProperties(ISSUER, KEYS, "cloak-api", Duration.ofSeconds(-1)))
        .isInstanceOf(IllegalArgumentException.class)
        .hasMessageContaining("clock-skew");
  }
}
