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

/**
 * Login and admin events (keel-keycloak:realm §9): recorded, kept for 7 days, admin events without
 * request bodies. Proved against the imported iam/realm files.
 */
class RealmEventsIntegrationTest extends IntegrationTestBase {

  // Seven days, in seconds: the retention iam/realm/cloak-realm.json sets for both kinds.
  private static final long SEVEN_DAYS = 604_800L;
  private static final String PASSWORD = "events-local-only";

  private static final ObjectMapper MAPPER = new ObjectMapper();
  private static final HttpClient HTTP = HttpClient.newHttpClient();

  @Test
  void freshUser_logsIn_loginEventIsRecorded() {
    String username = "events-" + UUID.randomUUID();
    String id = createUser(username, PASSWORD);
    try {
      assertThat(Tokens.tryGrant(issuerUri(), username, PASSWORD).has("access_token")).isTrue();

      List<EventRepresentation> logins =
          realm().getEvents(List.of("LOGIN"), Tokens.CLIENT_ID, id, null, null, null, 0, 10);

      assertThat(logins).hasSize(1);
    } finally {
      deleteUser(id);
    }
  }

  @Test
  void adminCreatesUser_adminEventIsRecordedWithoutItsRequestBody() {
    String id = createUser("audited-" + UUID.randomUUID(), PASSWORD);
    try {
      List<AdminEventRepresentation> creates =
          realm()
              .getAdminEvents(
                  List.of("CREATE"), null, null, null, null, "users/" + id, null, null, 0, 10);

      assertThat(creates).hasSize(1);
      assertThat(creates.getFirst().getRepresentation()).isNull();
    } finally {
      deleteUser(id);
    }
  }

  @Test
  void eventsConfig_keepsBothKindsSevenDays_withoutAdminDetails() throws Exception {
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
    HttpResponse<String> response =
        HTTP.send(
            HttpRequest.newBuilder(URI.create(keycloakUrl() + "/admin/realms/cloak"))
                .header(
                    "Authorization",
                    "Bearer " + keycloakAdmin().tokenManager().getAccessTokenString())
                .GET()
                .build(),
            HttpResponse.BodyHandlers.ofString());
    assertThat(response.statusCode()).isEqualTo(200);
    return MAPPER.readTree(response.body());
  }

  private static RealmResource realm() {
    return keycloakAdmin().realm("cloak");
  }
}
