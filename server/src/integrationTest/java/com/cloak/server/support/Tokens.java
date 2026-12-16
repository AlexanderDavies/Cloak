package com.cloak.server.support;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.net.URI;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;

/**
 * Mints Keycloak access tokens for the seeded test users through {@link TestRealm#CLIENT_ID}, the
 * password-grant client the tests add to the realm (never in the realm file).
 */
public final class Tokens {

  /** The password-grant client {@link TestRealm} creates. */
  public static final String CLIENT_ID = TestRealm.CLIENT_ID;

  /** The seeded test users' password (iam/realm/cloak-users-0.json). */
  public static final String PASSWORD = "dev-local-only";

  private static final ObjectMapper MAPPER = new ObjectMapper();

  private Tokens() {}

  /**
   * Reads the {@code sub} claim out of an access token by base64url-decoding the JWT payload. Used
   * by tests that must address a recipient by their Keycloak subject without a directory lookup.
   */
  public static String subject(String accessToken) {
    try {
      String payload =
          new String(java.util.Base64.getUrlDecoder().decode(accessToken.split("\\.")[1]));
      return MAPPER.readTree(payload).get("sub").asText();
    } catch (Exception e) {
      throw new IllegalStateException("decode sub failed", e);
    }
  }

  /** Mints an access token for a seeded user via the test client (password grant). */
  public static String accessToken(String issuerUri, String username) {
    return grant(issuerUri, username).get("access_token").asText();
  }

  /** The whole token response for a seeded user; fails when Keycloak issues no access token. */
  public static JsonNode grant(String issuerUri, String username) {
    JsonNode json = tryGrant(issuerUri, username, PASSWORD);
    if (!json.has("access_token")) {
      throw new IllegalStateException("no access_token in response: " + json);
    }
    return json;
  }

  /** Keycloak's answer to a password grant, successful or not. */
  public static JsonNode tryGrant(String issuerUri, String username, String password) {
    try {
      String body =
          "grant_type=password&client_id="
              + CLIENT_ID
              + "&username="
              + URLEncoder.encode(username, StandardCharsets.UTF_8)
              + "&password="
              + URLEncoder.encode(password, StandardCharsets.UTF_8)
              + "&scope=openid";
      HttpResponse<String> resp =
          HttpClient.newHttpClient()
              .send(
                  HttpRequest.newBuilder(URI.create(issuerUri + "/protocol/openid-connect/token"))
                      .header("Content-Type", "application/x-www-form-urlencoded")
                      .POST(HttpRequest.BodyPublishers.ofString(body))
                      .build(),
                  HttpResponse.BodyHandlers.ofString());
      return MAPPER.readTree(resp.body());
    } catch (Exception e) {
      throw new IllegalStateException("token request failed", e);
    }
  }
}
