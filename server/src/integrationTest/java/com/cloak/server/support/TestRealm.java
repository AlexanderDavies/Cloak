package com.cloak.server.support;

import jakarta.ws.rs.core.Response;
import java.util.List;
import java.util.Map;
import org.keycloak.admin.client.Keycloak;
import org.keycloak.admin.client.resource.RealmResource;
import org.keycloak.representations.idm.ClientRepresentation;
import org.keycloak.representations.idm.ProtocolMapperRepresentation;

/**
 * Adds the test-only password-grant clients to the imported {@code cloak} realm. The realm file is
 * what every environment imports, so it holds no password-grant client (keel-keycloak:realm §5);
 * the tests create theirs, as {@code iam}'s {@code setup} creates {@code dev-cli} locally.
 */
final class TestRealm {

  static final String CLIENT_ID = "cloak-test";

  /** Like {@link #CLIENT_ID} but without the cloak-api audience: its tokens are for no server. */
  static final String NO_AUDIENCE_CLIENT_ID = "cloak-test-no-audience";

  /** Like {@link #CLIENT_ID} but its access tokens last {@link #SHORT_LIFESPAN_SECONDS}. */
  static final String SHORT_LIVED_CLIENT_ID = "cloak-test-short-lived";

  static final int SHORT_LIFESPAN_SECONDS = 5;

  private TestRealm() {}

  /**
   * Creates the test clients unless they exist: {@link #CLIENT_ID}, {@link #NO_AUDIENCE_CLIENT_ID}
   * and {@link #SHORT_LIVED_CLIENT_ID}.
   */
  static void addTestClients(Keycloak admin) {
    RealmResource realm = admin.realm("cloak");
    addClient(realm, CLIENT_ID, true, null);
    addClient(realm, NO_AUDIENCE_CLIENT_ID, false, null);
    addClient(realm, SHORT_LIVED_CLIENT_ID, true, SHORT_LIFESPAN_SECONDS);
  }

  /**
   * Public, password grant only, {@code fullScopeAllowed: false}; with the cloak-api audience
   * mapper when {@code withAudience}, and its own access token lifespan when one is given.
   */
  private static void addClient(
      RealmResource realm, String clientId, boolean withAudience, Integer lifespanSeconds) {
    if (!realm.clients().findByClientId(clientId).isEmpty()) {
      return;
    }
    ClientRepresentation client = new ClientRepresentation();
    client.setClientId(clientId);
    client.setName("Cloak integration tests (test only, never in the realm file)");
    client.setEnabled(true);
    client.setProtocol("openid-connect");
    client.setPublicClient(true);
    client.setStandardFlowEnabled(false);
    client.setDirectAccessGrantsEnabled(true);
    client.setFullScopeAllowed(false);
    if (withAudience) {
      client.setProtocolMappers(List.of(audienceMapper()));
    }
    if (lifespanSeconds != null) {
      client.setAttributes(Map.of("access.token.lifespan", lifespanSeconds.toString()));
    }
    try (Response created = realm.clients().create(client)) {
      if (created.getStatus() != 201) {
        throw new IllegalStateException("creating " + clientId + ": HTTP " + created.getStatus());
      }
    }
  }

  private static ProtocolMapperRepresentation audienceMapper() {
    ProtocolMapperRepresentation audience = new ProtocolMapperRepresentation();
    audience.setName("audience-cloak-api");
    audience.setProtocol("openid-connect");
    audience.setProtocolMapper("oidc-audience-mapper");
    audience.setConfig(
        Map.of(
            "included.client.audience", "cloak-api",
            "id.token.claim", "false",
            "access.token.claim", "true"));
    return audience;
  }
}
