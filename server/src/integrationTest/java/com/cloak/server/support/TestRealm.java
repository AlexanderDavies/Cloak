package com.cloak.server.support;

import jakarta.ws.rs.core.Response;
import java.util.List;
import java.util.Map;
import org.keycloak.admin.client.Keycloak;
import org.keycloak.admin.client.resource.RealmResource;
import org.keycloak.representations.idm.ClientRepresentation;
import org.keycloak.representations.idm.ProtocolMapperRepresentation;

/**
 * Adds the test-only password-grant client to the imported {@code cloak} realm. The realm file is
 * what every environment imports, so it holds no password-grant client (keel-keycloak:realm §5);
 * the tests create one, as {@code iam}'s {@code setup} creates {@code dev-cli} locally.
 */
final class TestRealm {

  static final String CLIENT_ID = "cloak-test";

  private TestRealm() {}

  /**
   * Creates {@link #CLIENT_ID} unless it exists: public, password grant only, audience cloak-api.
   */
  static void addTestClient(Keycloak admin) {
    RealmResource realm = admin.realm("cloak");
    if (!realm.clients().findByClientId(CLIENT_ID).isEmpty()) {
      return;
    }
    ProtocolMapperRepresentation audience = new ProtocolMapperRepresentation();
    audience.setName("audience-cloak-api");
    audience.setProtocol("openid-connect");
    audience.setProtocolMapper("oidc-audience-mapper");
    audience.setConfig(
        Map.of(
            "included.client.audience", "cloak-api",
            "id.token.claim", "false",
            "access.token.claim", "true"));
    ClientRepresentation client = new ClientRepresentation();
    client.setClientId(CLIENT_ID);
    client.setName("Cloak integration tests (test only, never in the realm file)");
    client.setEnabled(true);
    client.setProtocol("openid-connect");
    client.setPublicClient(true);
    client.setStandardFlowEnabled(false);
    client.setDirectAccessGrantsEnabled(true);
    client.setFullScopeAllowed(false);
    client.setProtocolMappers(List.of(audience));
    try (Response created = realm.clients().create(client)) {
      if (created.getStatus() != 201) {
        throw new IllegalStateException("creating " + CLIENT_ID + ": HTTP " + created.getStatus());
      }
    }
  }
}
