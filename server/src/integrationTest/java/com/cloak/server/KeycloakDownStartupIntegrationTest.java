package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.common.config.AuthProperties;
import com.cloak.server.support.IntegrationTestBase;
import java.io.IOException;
import java.io.UncheckedIOException;
import java.net.ServerSocket;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.web.servlet.client.RestTestClient;

/**
 * The server starts and reports healthy while the JWT decoder's Keycloak is unreachable: it makes
 * no call to Keycloak at start, and readiness does not include it (keel-keycloak:tokens-and-clients
 * §6). The Admin API client calls nothing at start either.
 */
@DirtiesContext
class KeycloakDownStartupIntegrationTest extends IntegrationTestBase {

  @LocalServerPort int port;
  @Autowired AuthProperties auth;

  /**
   * The auth config the decoder is built from, pointed at a port that refuses every connection. A
   * bean, because the base class's dynamic properties win over a subclass's.
   */
  @TestConfiguration
  static class KeycloakDown {
    @Bean
    @Primary
    AuthProperties unreachableKeycloak() {
      String realm = "http://127.0.0.1:" + closedPort() + "/realms/cloak";
      return new AuthProperties(realm, realm + "/protocol/openid-connect/certs", "cloak-api", null);
    }
  }

  @Test
  void decoderKeycloakUnreachable_serverStarts_healthIsUp() {
    assertThat(auth.issuerUri())
        .as("the decoder's Keycloak is the unreachable one")
        .isNotEqualTo(issuerUri());
    RestTestClient.bindToServer()
        .baseUrl("http://localhost:" + port)
        .build()
        .get()
        .uri("/actuator/health")
        .exchange()
        .expectStatus()
        .isOk()
        .expectBody()
        .jsonPath("$.status")
        .isEqualTo("UP");
  }

  private static int closedPort() {
    try (ServerSocket socket = new ServerSocket(0)) {
      return socket.getLocalPort();
    } catch (IOException e) {
      throw new UncheckedIOException(e);
    }
  }
}
