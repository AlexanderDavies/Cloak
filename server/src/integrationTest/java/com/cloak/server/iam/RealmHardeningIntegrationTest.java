package com.cloak.server.iam;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.keycloak.representations.idm.CredentialRepresentation;
import org.keycloak.representations.idm.UserRepresentation;

/**
 * The realm's login and token hardening (keel-keycloak:realm §5, §7, §8), proved against the
 * imported iam/realm files rather than read back from configuration.
 */
class RealmHardeningIntegrationTest extends IntegrationTestBase {

  // failureFactor in iam/realm/cloak-realm.json: failed logins before the account locks.
  private static final int FAILURE_FACTOR = 30;

  private static final ObjectMapper MAPPER = new ObjectMapper();
  private static final HttpClient HTTP =
      HttpClient.newBuilder().followRedirects(HttpClient.Redirect.NEVER).build();

  @Test
  void refreshToken_usedTwice_secondUseIsRejected() throws Exception {
    String refresh = Tokens.grant(issuerUri(), "alice").get("refresh_token").asText();

    HttpResponse<String> first = refresh(refresh);
    HttpResponse<String> replay = refresh(refresh);

    assertThat(first.statusCode()).isEqualTo(200);
    assertThat(replay.statusCode()).isEqualTo(400);
    assertThat(MAPPER.readTree(replay.body()).get("error").asText()).isEqualTo("invalid_grant");
  }

  @Test
  void iosAuthorization_exactRedirect_showsLogin() throws Exception {
    assertThat(authorize("com.cloak.app://oauth-callback").statusCode()).isEqualTo(200);
  }

  @Test
  void iosAuthorization_otherRedirectPath_isRejected() throws Exception {
    HttpResponse<String> response = authorize("com.cloak.app://oauth-callback/attacker");

    assertThat(response.statusCode()).isEqualTo(400);
    assertThat(response.body()).contains("Invalid parameter: redirect_uri");
  }

  @Test
  void repeatedFailedLogins_lockTheAccount_evenForTheRightPassword() throws Exception {
    String username = "lockout-" + UUID.randomUUID();
    String password = "right-local-only";
    createUser(username, password);
    assertThat(Tokens.tryGrant(issuerUri(), username, password).has("access_token")).isTrue();

    for (int attempt = 0; attempt < FAILURE_FACTOR; attempt++) {
      Tokens.tryGrant(issuerUri(), username, "wrong-local-only");
    }

    JsonNode answer = Tokens.tryGrant(issuerUri(), username, password);
    assertThat(answer.has("access_token")).isFalse();
    assertThat(answer.get("error").asText()).isEqualTo("invalid_grant");
  }

  private static HttpResponse<String> refresh(String refreshToken) throws Exception {
    String body =
        "grant_type=refresh_token&client_id=" + Tokens.CLIENT_ID + "&refresh_token=" + refreshToken;
    return HTTP.send(
        HttpRequest.newBuilder(URI.create(issuerUri() + "/protocol/openid-connect/token"))
            .header("Content-Type", "application/x-www-form-urlencoded")
            .POST(HttpRequest.BodyPublishers.ofString(body))
            .build(),
        HttpResponse.BodyHandlers.ofString());
  }

  private static HttpResponse<String> authorize(String redirectUri) throws Exception {
    String query =
        "client_id=cloak-ios&response_type=code&scope=openid"
            + "&code_challenge=E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM"
            + "&code_challenge_method=S256&redirect_uri="
            + URLEncoder.encode(redirectUri, StandardCharsets.UTF_8);
    return HTTP.send(
        HttpRequest.newBuilder(URI.create(issuerUri() + "/protocol/openid-connect/auth?" + query))
            .GET()
            .build(),
        HttpResponse.BodyHandlers.ofString());
  }

  private static void createUser(String username, String password) {
    CredentialRepresentation credential = new CredentialRepresentation();
    credential.setType(CredentialRepresentation.PASSWORD);
    credential.setValue(password);
    credential.setTemporary(false);
    UserRepresentation user = new UserRepresentation();
    user.setUsername(username);
    user.setEmail(username + "@example.com");
    user.setEmailVerified(true);
    user.setFirstName("Lock");
    user.setLastName("Out");
    user.setEnabled(true);
    user.setCredentials(List.of(credential));
    try (var created = keycloakAdmin().realm("cloak").users().create(user)) {
      assertThat(created.getStatus()).isEqualTo(201);
    }
  }
}
