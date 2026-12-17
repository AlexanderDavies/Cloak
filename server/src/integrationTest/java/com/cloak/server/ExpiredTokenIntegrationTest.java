package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.awaitility.Awaitility.await;

import com.cloak.server.common.config.AuthProperties;
import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.time.Duration;
import java.time.Instant;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.test.annotation.DirtiesContext;
import org.springframework.test.context.TestPropertySource;
import org.springframework.test.web.servlet.client.RestTestClient;
import org.springframework.test.web.servlet.client.RestTestClient.ResponseSpec;

/**
 * An expired token is refused with 401 (keel-keycloak:tokens-and-clients §3, §8). The server is
 * given no clock skew through {@code cloak.auth.clock-skew}, so a token lasting {@link
 * Tokens#SHORT_LIFESPAN_SECONDS} expires within seconds instead of a minute later; the same token
 * is first accepted, so expiry is what refuses it.
 */
@DirtiesContext
@TestPropertySource(properties = "cloak.auth.clock-skew=0s")
class ExpiredTokenIntegrationTest extends IntegrationTestBase {

  @LocalServerPort int port;
  @Autowired AuthProperties auth;

  @Test
  void tokenPastItsExpiry_isUnauthorized() {
    assertThat(auth.clockSkew()).as("cloak.auth.clock-skew binds").isZero();
    // Fetch the realm's keys first, so the short-lived token's first use is quick.
    me(Tokens.accessToken(issuerUri(), "alice")).expectStatus().isOk();

    String token = Tokens.accessToken(issuerUri(), "alice", Tokens.SHORT_LIVED_CLIENT_ID);
    me(token).expectStatus().isOk();

    // Refused once exp passes: polled, so a slow request or clock drift cannot pass it early.
    // Status only, through a plain client: a failed RestTestClient assertion logs the token.
    await()
        .atMost(Duration.ofSeconds(Tokens.SHORT_LIFESPAN_SECONDS + 30))
        .pollInterval(Duration.ofMillis(250))
        .until(() -> status(token) == HttpStatus.UNAUTHORIZED.value());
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
    assertThat(Instant.now())
        .as("refused only after the token's exp")
        .isAfterOrEqualTo(Instant.ofEpochSecond(Tokens.claim(token, "exp").asLong()));
  }

  private int status(String token) throws Exception {
    return HttpClient.newBuilder()
        .connectTimeout(Duration.ofSeconds(30))
        .build()
        .send(
            HttpRequest.newBuilder(URI.create("http://localhost:" + port + "/v1/me"))
                .header(HttpHeaders.AUTHORIZATION, "Bearer " + token)
                .timeout(Duration.ofSeconds(30))
                .build(),
            HttpResponse.BodyHandlers.discarding())
        .statusCode();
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
