package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.common.config.AuthProperties;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import java.time.Duration;
import java.time.Instant;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.context.TestConfiguration;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Primary;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.web.servlet.client.RestTestClient;
import org.springframework.test.web.servlet.client.RestTestClient.ResponseSpec;

/**
 * An expired token is refused with 401 (keel-keycloak:tokens-and-clients §3, §8). The server is
 * given no clock skew, so a token lasting {@link Tokens#SHORT_LIFESPAN_SECONDS} expires within
 * seconds instead of a minute later; the same token is first accepted, so expiry is what refuses
 * it.
 */
@DirtiesContext
class ExpiredTokenIntegrationTest extends IntegrationTestBase {

  @LocalServerPort int port;
  @Autowired AuthProperties auth;

  /** The auth config with no clock skew. A bean, because the base class's properties win. */
  @TestConfiguration
  static class NoClockSkew {
    @Bean
    @Primary
    AuthProperties noClockSkew() {
      return new AuthProperties(
          issuerUri(), issuerUri() + "/protocol/openid-connect/certs", "cloak-api", Duration.ZERO);
    }
  }

  @Test
  void tokenPastItsExpiry_isUnauthorized() throws InterruptedException {
    assertThat(auth.clockSkew()).as("the server allows no clock skew").isZero();
    // Fetch the realm's keys first, so the short-lived token's first use is quick.
    me(Tokens.accessToken(issuerUri(), "alice")).expectStatus().isOk();

    String token = Tokens.accessToken(issuerUri(), "alice", Tokens.SHORT_LIVED_CLIENT_ID);
    Instant expiry = Instant.ofEpochSecond(Tokens.claim(token, "exp").asLong());
    me(token).expectStatus().isOk();

    Thread.sleep(Math.max(0, Duration.between(Instant.now(), expiry).toMillis()) + 1_500);

    me(token)
        .expectStatus()
        .isEqualTo(HttpStatus.UNAUTHORIZED)
        .expectHeader()
        .value(
            HttpHeaders.WWW_AUTHENTICATE,
            header -> assertThat(header).contains("error_description=\"Invalid token\""))
        .expectBody()
        .jsonPath("$.errors[0].code")
        .isEqualTo("UNAUTHORIZED");
  }

  private ResponseSpec me(String token) {
    return RestTestClient.bindToServer()
        .baseUrl("http://localhost:" + port)
        .build()
        .get()
        .uri("/v1/me")
        .header(HttpHeaders.AUTHORIZATION, "Bearer " + token)
        .exchange();
  }
}
