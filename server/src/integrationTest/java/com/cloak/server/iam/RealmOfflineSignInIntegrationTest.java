package com.cloak.server.iam;

import static org.assertj.core.api.Assertions.assertThat;
import static org.awaitility.Awaitility.await;

import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.io.InputStream;
import java.net.URI;
import java.net.URLDecoder;
import java.net.URLEncoder;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.nio.charset.StandardCharsets;
import java.security.MessageDigest;
import java.security.NoSuchAlgorithmException;
import java.time.Duration;
import java.util.Base64;
import java.util.List;
import java.util.Map;
import java.util.UUID;
import java.util.concurrent.atomic.AtomicReference;
import java.util.regex.Matcher;
import java.util.regex.Pattern;
import java.util.stream.Collectors;
import org.junit.jupiter.api.Tag;
import org.junit.jupiter.api.Test;

/**
 * The saved sign-in the iOS app relies on: {@code offline_access} for {@code cloak-ios}. Signs in
 * as the app does (authorization code with PKCE), since the realm gives it no other flow.
 */
class RealmOfflineSignInIntegrationTest extends IntegrationTestBase {

  // Thirty days, in seconds: how long iam/realm/cloak-realm.json keeps an unused saved sign-in.
  private static final long THIRTY_DAYS = 2_592_000L;
  private static final String CLIENT_ID = "cloak-ios";
  private static final String REDIRECT_URI = "com.cloak.app://oauth-callback";

  private static final Pattern LOGIN_ACTION =
      Pattern.compile("<form[^>]*id=\"kc-form-login\"[^>]*action=\"([^\"]+)\"");

  private static final ObjectMapper MAPPER = new ObjectMapper();
  private static final HttpClient HTTP =
      HttpClient.newBuilder()
          .followRedirects(HttpClient.Redirect.NEVER)
          .connectTimeout(Duration.ofSeconds(30))
          .build();

  @Test
  @Tag("spec:sign-in-session/realm-keeps-app-sign-ins-for-30-days")
  void iosSignIn_offlineAccess_isGrantedWithThirtyDayIdleLimit() throws Exception {
    JsonNode reply = signIn("alice", Tokens.PASSWORD);

    assertThat(reply.path("scope").asText().split(" ")).contains("offline_access");
    assertThat(Tokens.claim(reply.path("refresh_token").asText(), "typ").asText())
        .isEqualTo("Offline");
    assertThat(Tokens.claim(reply.path("access_token").asText(), "aud").asText())
        .isEqualTo("cloak-api");
    assertThirtyDayIdleLimit(realmFile());
    assertThirtyDayIdleLimit(runningRealm());
  }

  @Test
  void newUserSignIn_offlineAccess_isGranted() throws Exception {
    String username = "offline-" + UUID.randomUUID();
    String password = "offline-local-only";
    String id = createUser(username, password);
    try {
      JsonNode reply = signIn(username, password);

      assertThat(reply.path("scope").asText().split(" ")).contains("offline_access");
      assertThat(Tokens.claim(reply.path("refresh_token").asText(), "typ").asText())
          .isEqualTo("Offline");
    } finally {
      deleteUser(id);
    }
  }

  @Test
  void iosRefresh_usedTwice_endsTheSession() throws Exception {
    String first = signIn("alice", Tokens.PASSWORD).path("refresh_token").asText();

    HttpResponse<String> renewal = refresh(first);
    assertThat(renewal.statusCode()).isEqualTo(200);
    String newest = MAPPER.readTree(renewal.body()).path("refresh_token").asText();

    assertInvalidGrant(refresh(first));
    assertInvalidGrant(refresh(newest));
  }

  @Test
  void iosLogout_oneOfTwoSignIns_endsOnlyThatOne() throws Exception {
    String ended = signIn("alice", Tokens.PASSWORD).path("refresh_token").asText();
    String other = signIn("alice", Tokens.PASSWORD).path("refresh_token").asText();

    HttpResponse<String> logout =
        post(
            "/protocol/openid-connect/logout",
            Map.of("client_id", CLIENT_ID, "refresh_token", ended));

    assertThat(logout.statusCode()).isEqualTo(204);
    assertInvalidGrant(refresh(ended));
    assertThat(refresh(other).statusCode()).isEqualTo(200);
  }

  @Test
  void adminLogoutAllSessions_twoSavedSignIns_endsBoth() throws Exception {
    String username = "lost-phone-" + UUID.randomUUID();
    String password = "offline-local-only";
    String id = createUser(username, password);
    try {
      var first = new AtomicReference<>(signIn(username, password).path("refresh_token").asText());
      var second = new AtomicReference<>(signIn(username, password).path("refresh_token").asText());

      // Logout misses a token issued in its own second, so repeat it, a second apart, until both
      // are
      // refused; each renewal replaces the token, so the next attempt presents the newest one.
      await()
          .pollInterval(Duration.ofSeconds(1))
          .atMost(Duration.ofSeconds(30))
          .untilAsserted(
              () -> {
                assertThat(admin("POST", "/users/" + id + "/logout").statusCode()).isEqualTo(204);
                HttpResponse<String> firstRenewal = renew(first);
                HttpResponse<String> secondRenewal = renew(second);
                assertInvalidGrant(firstRenewal);
                assertInvalidGrant(secondRenewal);
              });
    } finally {
      deleteUser(id);
    }
  }

  @Test
  void adminConsentRemoval_twoSavedSignIns_endsBoth() throws Exception {
    String username = "lost-phone-" + UUID.randomUUID();
    String password = "offline-local-only";
    String id = createUser(username, password);
    try {
      String first = signIn(username, password).path("refresh_token").asText();
      String second = signIn(username, password).path("refresh_token").asText();

      HttpResponse<String> removal = admin("DELETE", "/users/" + id + "/consents/" + CLIENT_ID);

      assertThat(removal.statusCode()).isEqualTo(204);
      assertInvalidGrant(refresh(first));
      assertInvalidGrant(refresh(second));
    } finally {
      deleteUser(id);
    }
  }

  private static void assertThirtyDayIdleLimit(JsonNode realm) {
    assertThat(realm.path("offlineSessionIdleTimeout").asLong()).isEqualTo(THIRTY_DAYS);
    assertThat(realm.path("offlineSessionMaxLifespanEnabled").isBoolean()).isTrue();
    assertThat(realm.path("offlineSessionMaxLifespanEnabled").asBoolean()).isFalse();
  }

  private static void assertInvalidGrant(HttpResponse<String> response) throws Exception {
    assertThat(response.statusCode()).isEqualTo(400);
    assertThat(MAPPER.readTree(response.body()).path("error").asText()).isEqualTo("invalid_grant");
  }

  /** The token reply to a code + PKCE sign-in through Keycloak's login page. */
  private static JsonNode signIn(String username, String password) throws Exception {
    String verifier = UUID.randomUUID().toString() + UUID.randomUUID();
    String query =
        form(
            Map.of(
                "client_id",
                CLIENT_ID,
                "response_type",
                "code",
                "scope",
                "openid profile offline_access",
                "redirect_uri",
                REDIRECT_URI,
                "code_challenge",
                challenge(verifier),
                "code_challenge_method",
                "S256"));
    HttpResponse<String> page =
        HTTP.send(
            HttpRequest.newBuilder(
                    URI.create(issuerUri() + "/protocol/openid-connect/auth?" + query))
                .timeout(Duration.ofSeconds(30))
                .GET()
                .build(),
            HttpResponse.BodyHandlers.ofString());
    assertThat(page.statusCode()).isEqualTo(200);
    Matcher action = LOGIN_ACTION.matcher(page.body());
    assertThat(action.find()).as("login form on the page").isTrue();

    // Sent back by hand: java.net.CookieManager would withhold Secure cookies over plain HTTP.
    String cookies =
        page.headers().allValues("set-cookie").stream()
            .map(cookie -> cookie.split(";", 2)[0])
            .collect(Collectors.joining("; "));
    HttpResponse<String> submitted =
        HTTP.send(
            HttpRequest.newBuilder(URI.create(action.group(1).replace("&amp;", "&")))
                .header("Content-Type", "application/x-www-form-urlencoded")
                .header("Cookie", cookies)
                .timeout(Duration.ofSeconds(30))
                .POST(
                    HttpRequest.BodyPublishers.ofString(
                        form(Map.of("username", username, "password", password))))
                .build(),
            HttpResponse.BodyHandlers.ofString());
    assertThat(submitted.statusCode()).isEqualTo(302);

    HttpResponse<String> exchanged =
        post(
            "/protocol/openid-connect/token",
            Map.of(
                "grant_type", "authorization_code",
                "client_id", CLIENT_ID,
                "code", codeFrom(submitted.headers().firstValue("location").orElseThrow()),
                "redirect_uri", REDIRECT_URI,
                "code_verifier", verifier));
    assertThat(exchanged.statusCode()).isEqualTo(200);
    return MAPPER.readTree(exchanged.body());
  }

  private static String codeFrom(String redirect) {
    assertThat(redirect).startsWith(REDIRECT_URI + "?");
    return List.of(URI.create(redirect).getRawQuery().split("&")).stream()
        .filter(parameter -> parameter.startsWith("code="))
        .map(parameter -> URLDecoder.decode(parameter.substring(5), StandardCharsets.UTF_8))
        .findFirst()
        .orElseThrow();
  }

  private static String challenge(String verifier) throws NoSuchAlgorithmException {
    return Base64.getUrlEncoder()
        .withoutPadding()
        .encodeToString(
            MessageDigest.getInstance("SHA-256")
                .digest(verifier.getBytes(StandardCharsets.US_ASCII)));
  }

  private static HttpResponse<String> refresh(String refreshToken) throws Exception {
    return post(
        "/protocol/openid-connect/token",
        Map.of(
            "grant_type", "refresh_token",
            "client_id", CLIENT_ID,
            "refresh_token", refreshToken));
  }

  /** Renews with the token held, keeping its replacement when Keycloak issues one. */
  private static HttpResponse<String> renew(AtomicReference<String> token) throws Exception {
    HttpResponse<String> response = refresh(token.get());
    if (response.statusCode() == 200) {
      token.set(MAPPER.readTree(response.body()).path("refresh_token").asText());
    }
    return response;
  }

  /** An Admin API call on the {@code cloak} realm, as an operator's console makes it. */
  private static HttpResponse<String> admin(String method, String path) throws Exception {
    return HTTP.send(
        HttpRequest.newBuilder(URI.create(keycloakUrl() + "/admin/realms/cloak" + path))
            .header(
                "Authorization", "Bearer " + keycloakAdmin().tokenManager().getAccessTokenString())
            .timeout(Duration.ofSeconds(30))
            .method(method, HttpRequest.BodyPublishers.noBody())
            .build(),
        HttpResponse.BodyHandlers.ofString());
  }

  private static HttpResponse<String> post(String path, Map<String, String> fields)
      throws Exception {
    return HTTP.send(
        HttpRequest.newBuilder(URI.create(issuerUri() + path))
            .header("Content-Type", "application/x-www-form-urlencoded")
            .timeout(Duration.ofSeconds(30))
            .POST(HttpRequest.BodyPublishers.ofString(form(fields)))
            .build(),
        HttpResponse.BodyHandlers.ofString());
  }

  private static String form(Map<String, String> fields) {
    return fields.entrySet().stream()
        .map(
            field ->
                field.getKey() + "=" + URLEncoder.encode(field.getValue(), StandardCharsets.UTF_8))
        .collect(Collectors.joining("&"));
  }

  /** The build's copy of iam/realm/cloak-realm.json, which the test Keycloak imports. */
  private static JsonNode realmFile() throws Exception {
    try (InputStream file =
        RealmOfflineSignInIntegrationTest.class.getResourceAsStream("/realms/cloak-realm.json")) {
      return MAPPER.readTree(file);
    }
  }

  // Read as a tree, as RealmEventsIntegrationTest does: the admin client's RealmRepresentation
  // rejects fields that this Keycloak returns.
  private static JsonNode runningRealm() throws Exception {
    HttpResponse<String> response = admin("GET", "");
    assertThat(response.statusCode()).isEqualTo(200);
    return MAPPER.readTree(response.body());
  }
}
