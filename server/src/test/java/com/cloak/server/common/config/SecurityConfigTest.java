package com.cloak.server.common.config;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;
import static org.junit.jupiter.api.Assertions.assertTimeoutPreemptively;

import java.io.IOException;
import java.net.ServerSocket;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.Base64;
import org.junit.jupiter.api.Test;
import org.springframework.security.oauth2.jwt.JwtDecoder;
import org.springframework.security.oauth2.jwt.JwtException;

/** The JWT decoder (keel-keycloak:tokens-and-clients §3, §6: start lazily). */
class SecurityConfigTest {

  @Test
  void jwtDecoder_buildsWithKeycloakDown_noDiscoveryCallAtStart() throws IOException {
    String keycloak = "http://127.0.0.1:" + closedPort();
    AuthProperties props =
        new AuthProperties(
            keycloak + "/realms/cloak",
            keycloak + "/realms/cloak/protocol/openid-connect/certs",
            "cloak-api",
            null);

    assertThat(new SecurityConfig().jwtDecoder(props)).isNotNull();
  }

  @Test
  void jwtDecoder_keycloakHangs_keyFetchTimesOut() throws IOException {
    // Accepts the connection (the backlog does) but never answers: a hung Keycloak. Spring
    // Security's key fetcher has Nimbus's 500 ms connect and read timeouts; this guards them.
    try (ServerSocket hung = new ServerSocket(0)) {
      String keycloak = "http://127.0.0.1:" + hung.getLocalPort();
      JwtDecoder decoder =
          new SecurityConfig()
              .jwtDecoder(
                  new AuthProperties(
                      keycloak + "/realms/cloak",
                      keycloak + "/realms/cloak/protocol/openid-connect/certs",
                      "cloak-api",
                      null));

      assertTimeoutPreemptively(
          Duration.ofSeconds(5),
          () ->
              assertThatThrownBy(() -> decoder.decode(tokenNeedingKeys()))
                  .isInstanceOf(JwtException.class)
                  .hasMessageContaining("/protocol/openid-connect/certs")
                  .hasMessageContaining("timed out"));
    }
  }

  /** A well-formed RS256 token whose check needs the realm's keys; its signature is junk. */
  private static String tokenNeedingKeys() {
    Base64.Encoder b64 = Base64.getUrlEncoder().withoutPadding();
    String header = "{\"alg\":\"RS256\",\"kid\":\"k1\"}";
    String claims = "{\"sub\":\"s\",\"exp\":4102444800}";
    return b64.encodeToString(header.getBytes(StandardCharsets.UTF_8))
        + "."
        + b64.encodeToString(claims.getBytes(StandardCharsets.UTF_8))
        + "."
        + b64.encodeToString(new byte[256]);
  }

  /** A port nothing listens on, so any call to it is refused at once. */
  private static int closedPort() throws IOException {
    try (ServerSocket socket = new ServerSocket(0)) {
      return socket.getLocalPort();
    }
  }
}
