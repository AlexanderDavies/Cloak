package com.cloak.server.iam;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.support.IntegrationTestBase;
import com.cloak.server.support.Tokens;
import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse;
import java.util.List;
import java.util.UUID;
import org.junit.jupiter.api.Test;
import org.keycloak.admin.client.resource.RealmResource;
import org.keycloak.representations.idm.AdminEventRepresentation;
import org.keycloak.representations.idm.EventRepresentation;
import org.keycloak.representations.idm.RealmEventsConfigRepresentation;
import org.keycloak.representations.idm.UserRepresentation;

/**
 * Login and admin events (keel-keycloak:realm §9): recorded, kept for 7 days, admin events without
 * request bodies. Proved against the imported iam/realm files.
 */
class RealmEventsIntegrationTest extends IntegrationTestBase {

  // Seven days, in seconds: the retention iam/realm/cloak-realm.json sets for both kinds.
  private static final long SEVEN_DAYS = 604_800L;
  private static final String ALICE_ID = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa";

  @Test
  void login_isRecordedAsAnEvent() {
    Tokens.accessToken(issuerUri(), "alice");

    List<EventRepresentation> logins =
        realm().getEvents(List.of("LOGIN"), Tokens.CLIENT_ID, ALICE_ID, null, null, null, 0, 10);

    assertThat(logins).isNotEmpty();
  }

  @Test
  void adminAction_isRecordedWithoutItsRequestBody() {
    UserRepresentation user = new UserRepresentation();
    user.setUsername("audited-" + UUID.randomUUID());
    user.setEnabled(true);
    String id;
    try (var created = realm().users().create(user)) {
      assertThat(created.getStatus()).isEqualTo(201);
      String location = created.getLocation().getPath();
      id = location.substring(location.lastIndexOf('/') + 1);
    }

    List<AdminEventRepresentation> creates =
        realm().getAdminEvents().stream()
            .filter(e -> "CREATE".equals(e.getOperationType()))
            .filter(e -> ("users/" + id).equals(e.getResourcePath()))
            .toList();

    assertThat(creates).hasSize(1);
    assertThat(creates.getFirst().getRepresentation()).isNull();
  }

  @Test
  void events_expireAfterSevenDays() throws Exception {
    RealmEventsConfigRepresentation config = realm().getRealmEventsConfig();

    assertThat(config.isEventsEnabled()).isTrue();
    assertThat(config.getEventsExpiration()).isEqualTo(SEVEN_DAYS);
    assertThat(config.isAdminEventsEnabled()).isTrue();
    assertThat(config.isAdminEventsDetailsEnabled()).isFalse();
    assertThat(realmJson().path("attributes").path("adminEventsExpiration").asText())
        .isEqualTo(Long.toString(SEVEN_DAYS));
  }

  // Read as a tree: admin-client 26.0.13's RealmRepresentation rejects fields that
  // Keycloak 26.0.8 returns (bruteForceStrategy).
  private static JsonNode realmJson() throws Exception {
    String adminRealm = issuerUri().replace("/realms/cloak", "/admin/realms/cloak");
    HttpResponse<String> response =
        HttpClient.newHttpClient()
            .send(
                HttpRequest.newBuilder(URI.create(adminRealm))
                    .header(
                        "Authorization",
                        "Bearer " + keycloakAdmin().tokenManager().getAccessTokenString())
                    .GET()
                    .build(),
                HttpResponse.BodyHandlers.ofString());
    assertThat(response.statusCode()).isEqualTo(200);
    return new ObjectMapper().readTree(response.body());
  }

  private static RealmResource realm() {
    return keycloakAdmin().realm("cloak");
  }
}
