package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.time.Duration;
import java.util.Base64;
import javax.crypto.Mac;
import javax.crypto.spec.SecretKeySpec;
import org.junit.jupiter.api.Test;
import org.springframework.boot.test.web.server.LocalServerPort;
import org.springframework.http.HttpHeaders;
import org.springframework.http.HttpStatus;
import org.springframework.test.web.servlet.client.RestTestClient;

/**
 * Tokens the server must refuse with 401 and the {@code UNAUTHORIZED} envelope, each otherwise a
 * real token from the test Keycloak (keel-keycloak:tokens-and-clients §3, §7, §8): the header says
 * only that the token is invalid, never which check failed. Each test first checks that its token
 * differs from a good one in the one way it names, so a pass means that check refused it. The
 * expired token is in {@link ExpiredTokenIntegrationTest}.
 */
class TokenRejectionIntegrationTest extends IntegrationTestBase {

  private static final ObjectMapper MAPPER = new ObjectMapper();

  @LocalServerPort int port;

  @Test
  void tokenForAnotherServer_isUnauthorized() {
    String token = Tokens.accessToken(issuerUri(), "alice", Tokens.OTHER_AUDIENCE_CLIENT_ID);
    assertThat(Tokens.claim(token, "aud").toString())
        .as("the token names another server's audience, not cloak-api")
        .contains("other-api")
        .doesNotContain("cloak-api");
    assertThat(Tokens.claim(token, "iss").asText()).isEqualTo(issuerUri());

    expectUnauthorized(token);
  }

  @Test
  void tokenWithNoAudience_isUnauthorized() {
    String token = Tokens.accessToken(issuerUri(), "alice", Tokens.NO_AUDIENCE_CLIENT_ID);
    assertThat(Tokens.claim(token, "aud").isMissingNode()).as("the token has no aud").isTrue();
    assertThat(Tokens.claim(token, "iss").asText()).isEqualTo(issuerUri());

    expectUnauthorized(token);
  }

  @Test
  void tokenFromAnotherIssuer_isUnauthorized() {
    // The same realm and keys reached through another host name: Keycloak names the host the
    // token was asked through in iss, so the signature holds and only iss is wrong.
    String otherIssuer = issuerUri().replace("://localhost:", "://127.0.0.1:");
    assertThat(otherIssuer)
        .as("the test Keycloak is reached as localhost (not a remote Docker host)")
        .isNotEqualTo(issuerUri());
    String token = Tokens.accessToken(otherIssuer, "alice");
    assertThat(Tokens.claim(token, "iss").asText()).isEqualTo(otherIssuer);
    assertThat(Tokens.claim(token, "aud").toString()).contains("cloak-api");

    expectUnauthorized(token);
  }

  @Test
  void tokenWithAlteredSignature_isUnauthorized() {
    String[] parts = Tokens.accessToken(issuerUri(), "alice").split("\\.");
    byte[] signature = Base64.getUrlDecoder().decode(parts[2]);
    signature[signature.length / 2] ^= 0x01;
    String token =
        parts[0]
            + "."
            + parts[1]
            + "."
            + Base64.getUrlEncoder().withoutPadding().encodeToString(signature);

    expectUnauthorized(token);
  }

  @Test
  void tokenWithAlgNone_isUnauthorized() {
    String[] parts = Tokens.accessToken(issuerUri(), "alice").split("\\.");
    String header =
        Base64.getUrlEncoder()
            .withoutPadding()
            .encodeToString("{\"alg\":\"none\",\"typ\":\"JWT\"}".getBytes(StandardCharsets.UTF_8));

    expectUnauthorized(header + "." + parts[1] + ".");
  }

  @Test
  void tokenSignedWithHmacOverThePublicKey_isUnauthorized() throws Exception {
    // HS256 keyed with public material (the realm's RSA modulus), as an algorithm-confusion attack
    // would: the decoder takes RS256 only, so any HMAC token is refused.
    JsonNode keys =
        MAPPER.readTree(get(issuerUri() + "/protocol/openid-connect/certs")).get("keys");
    byte[] publicKey = null;
    for (JsonNode k : keys) {
      if ("sig".equals(k.path("use").asText()) && "RSA".equals(k.path("kty").asText())) {
        publicKey = Base64.getUrlDecoder().decode(k.get("n").asText());
      }
    }
    assertThat(publicKey).as("the realm publishes an RSA signing key").isNotNull();
    String header = b64("{\"alg\":\"HS256\",\"typ\":\"JWT\"}".getBytes(StandardCharsets.UTF_8));
    Mac mac = Mac.getInstance("HmacSHA256");
    mac.init(new SecretKeySpec(publicKey, "HmacSHA256"));
    String claims = Tokens.accessToken(issuerUri(), "alice").split("\\.")[1];
    String signingInput = header + "." + claims;
    String token =
        signingInput + "." + b64(mac.doFinal(signingInput.getBytes(StandardCharsets.US_ASCII)));

    expectUnauthorized(token);
  }

  private static String b64(byte[] bytes) {
    return Base64.getUrlEncoder().withoutPadding().encodeToString(bytes);
  }

  private static String get(String url) throws Exception {
    return HttpClient.newBuilder()
        .connectTimeout(Duration.ofSeconds(30))
        .build()
        .send(
            HttpRequest.newBuilder(URI.create(url)).timeout(Duration.ofSeconds(30)).build(),
            HttpResponse.BodyHandlers.ofString())
        .body();
  }

  private void expectUnauthorized(String token) {
    RestTestClient.bindToServer()
        .baseUrl("http://localhost:" + port)
        .build()
        .get()
        .uri("/v1/me")
        .header(HttpHeaders.AUTHORIZATION, "Bearer " + token)
        .exchange()
        .expectStatus()
        .isEqualTo(HttpStatus.UNAUTHORIZED)
        .expectHeader()
        .value(
            HttpHeaders.WWW_AUTHENTICATE,
            header ->
                assertThat(header)
                    .as("a token was refused, without saying which check failed")
                    .contains("error=\"invalid_token\"")
                    .contains("error_description=\"Invalid token\""))
        .expectBody()
        .jsonPath("$.data")
        .doesNotExist()
        .jsonPath("$.errors[0].code")
        .isEqualTo("UNAUTHORIZED");
  }
}
