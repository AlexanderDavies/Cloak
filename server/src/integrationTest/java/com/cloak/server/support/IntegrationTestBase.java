package com.cloak.server.support;

import static org.awaitility.Awaitility.await;

import dasniko.testcontainers.keycloak.KeycloakContainer;
import jakarta.ws.rs.core.Response;
import java.net.URI;
import java.net.http.HttpClient;
import java.net.http.HttpRequest;
import java.net.http.HttpResponse.BodyHandlers;
import java.time.Duration;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import org.apache.kafka.clients.admin.Admin;
import org.apache.kafka.clients.admin.AdminClientConfig;
import org.keycloak.admin.client.Keycloak;
import org.keycloak.representations.idm.CredentialRepresentation;
import org.keycloak.representations.idm.UserRepresentation;
import org.springframework.boot.test.context.SpringBootTest;
import org.springframework.test.context.ActiveProfiles;
import org.springframework.test.context.DynamicPropertyRegistry;
import org.springframework.test.context.DynamicPropertySource;
import org.testcontainers.DockerClientFactory;
import org.testcontainers.containers.GenericContainer;
import org.testcontainers.containers.Network;
import org.testcontainers.containers.PostgreSQLContainer;
import org.testcontainers.grafana.LgtmStackContainer;
import org.testcontainers.kafka.ConfluentKafkaContainer;
import org.testcontainers.lifecycle.Startables;
import org.testcontainers.utility.DockerImageName;
import org.testcontainers.utility.MountableFile;

/**
 * Base class for {@code @SpringBootTest} integration tests. Boots a single shared set of
 * Testcontainers (Postgres, Kafka, Schema Registry, Keycloak) once per JVM and wires their
 * connection details into the Spring context, so every concrete test runs against real
 * infrastructure. Kafka and Schema Registry share a Docker {@link Network}: the registry reaches
 * the broker over the in-network listener {@code kafka:19092}, while tests reach the broker over
 * the mapped host listener.
 */
// The contexts of a run share one database, and each has its own expiry job: it stays off, so that
// messages expire only when a test says so. A @TestPropertySource can turn it on.
@SpringBootTest(
    webEnvironment = SpringBootTest.WebEnvironment.RANDOM_PORT,
    properties = "cloak.messages.expiry-initial-delay=1d")
@ActiveProfiles("integration-test")
public abstract class IntegrationTestBase {

  static final PostgreSQLContainer<?> POSTGRES = newPostgres();

  // Shared Docker network so Schema Registry can reach the Kafka broker by hostname.
  static final Network NET = Network.newNetwork();

  static final ConfluentKafkaContainer KAFKA =
      new ConfluentKafkaContainer(DockerImageName.parse("confluentinc/cp-kafka:7.6.0"))
          .withNetwork(NET)
          .withListener("kafka:19092"); // in-network listener consumed by Schema Registry

  // Confluent Schema Registry backs the Avro serdes; it reads/writes schemas through the broker.
  static final GenericContainer<?> SCHEMA_REGISTRY =
      new GenericContainer<>(DockerImageName.parse("confluentinc/cp-schema-registry:7.6.0"))
          .withNetwork(NET)
          .withExposedPorts(8081)
          .dependsOn(KAFKA)
          .withEnv("SCHEMA_REGISTRY_HOST_NAME", "schema-registry")
          .withEnv("SCHEMA_REGISTRY_KAFKASTORE_BOOTSTRAP_SERVERS", "PLAINTEXT://kafka:19092")
          .withEnv("SCHEMA_REGISTRY_LISTENERS", "http://0.0.0.0:8081");

  // Imports iam/realm (the realm and its test users, alice and bob), copied onto the
  // integrationTest classpath under realms/ by processIntegrationTestResources; TestRealm then
  // adds the password-grant client the tests mint tokens with.
  // The cloak login theme is copied into the container so LoginThemeIntegrationTest can assert it.
  // The cloak-server-admin secret the realm's ${CLOAK_SERVER_ADMIN_SECRET} placeholder takes.
  static final String ADMIN_SECRET = "cloak-server-admin-local-only";

  static final KeycloakContainer KEYCLOAK =
      new KeycloakContainer("quay.io/keycloak/keycloak:26.0.8")
          .withRealmImportFiles("/realms/cloak-realm.json", "/realms/cloak-users-0.json")
          .withEnv("CLOAK_SERVER_ADMIN_SECRET", ADMIN_SECRET)
          .withCopyFileToContainer(
              MountableFile.forHostPath("../iam/themes/cloak"), "/opt/keycloak/themes/cloak");

  // All-in-one OTel Collector + Prometheus + Loki + Tempo + Grafana. The app exports OTLP here;
  // tests
  // assert metrics/traces/logs landed by querying the embedded Prometheus/Tempo/Loki HTTP APIs.
  static final LgtmStackContainer LGTM = new LgtmStackContainer("grafana/otel-lgtm:0.28.0");

  static {
    Startables.deepStart(POSTGRES, KAFKA, SCHEMA_REGISTRY, KEYCLOAK, LGTM).join();
    TestRealm.addTestClients(KEYCLOAK.getKeycloakAdminClient());
  }

  /**
   * Postgres as db/ runs it: the bootstrap superuser applies db/initdb (cloak_owner, cloak_app,
   * cloak_monitor) once; Flyway then migrates as cloak_owner and the server connects as cloak_app.
   */
  protected static PostgreSQLContainer<?> newPostgres() {
    return new PostgreSQLContainer<>("postgres:18.7")
        .withDatabaseName("cloak")
        .withUsername("postgres")
        .withPassword("local-only-postgres")
        .withCopyFileToContainer(
            MountableFile.forHostPath("../db/initdb"), "/docker-entrypoint-initdb.d");
  }

  /** Admin API client for the test Keycloak (master realm), for tests that add users. */
  protected static Keycloak keycloakAdmin() {
    return KEYCLOAK.getKeycloakAdminClient();
  }

  /** Base URL of the test Keycloak (no realm), for Admin API calls the admin client cannot make. */
  protected static String keycloakUrl() {
    return KEYCLOAK.getAuthServerUrl();
  }

  /**
   * Creates an enabled user in the {@code cloak} realm with a complete profile, so the password
   * grant needs no required action, and returns its id. Pair with {@link #deleteUser(String)}.
   */
  protected static String createUser(String username, String password) {
    CredentialRepresentation credential = new CredentialRepresentation();
    credential.setType(CredentialRepresentation.PASSWORD);
    credential.setValue(password);
    credential.setTemporary(false);
    UserRepresentation user = new UserRepresentation();
    user.setUsername(username);
    user.setEmail(username + "@example.com");
    user.setEmailVerified(true);
    user.setFirstName("Test");
    user.setLastName("User");
    user.setEnabled(true);
    user.setCredentials(List.of(credential));
    try (Response created = keycloakAdmin().realm("cloak").users().create(user)) {
      if (created.getStatus() != 201) {
        throw new IllegalStateException("creating a test user: HTTP " + created.getStatus());
      }
      String path = created.getLocation().getPath();
      return path.substring(path.lastIndexOf('/') + 1);
    }
  }

  /** Deletes a user {@link #createUser(String, String)} made, so the shared realm stays clean. */
  protected static void deleteUser(String id) {
    try (Response deleted = keycloakAdmin().realm("cloak").users().delete(id)) {
      if (deleted.getStatus() != 204) {
        throw new IllegalStateException("deleting a test user: HTTP " + deleted.getStatus());
      }
    }
  }

  /** Base URL of the stack's embedded Prometheus (metrics query API). */
  protected static String prometheusUrl() {
    return LGTM.getPrometheusHttpUrl();
  }

  /** Base URL of the stack's embedded Tempo (trace search API). */
  protected static String tempoUrl() {
    return LGTM.getTempoUrl();
  }

  /** Base URL of the stack's embedded Loki (log query API). */
  protected static String lokiUrl() {
    return LGTM.getLokiUrl();
  }

  /** Issuer URI of the imported {@code cloak} realm on the test Keycloak. */
  protected static String issuerUri() {
    return KEYCLOAK.getAuthServerUrl() + "/realms/cloak";
  }

  /** Host-reachable URL of the Confluent Schema Registry container. */
  protected static String schemaRegistryUrl() {
    return "http://" + SCHEMA_REGISTRY.getHost() + ":" + SCHEMA_REGISTRY.getMappedPort(8081);
  }

  /** Host-reachable Kafka bootstrap servers, for tests that consume directly off the broker. */
  protected static String kafkaBootstrapServers() {
    return KAFKA.getBootstrapServers();
  }

  /**
   * Runs {@code test} with the shared broker frozen: connections stay open and nothing answers.
   * Every context uses this broker, so it always runs on afterwards, and has answered again before
   * this returns.
   */
  protected static void whileKafkaIsPaused(Runnable test) {
    var docker = DockerClientFactory.instance().client();
    docker.pauseContainerCmd(KAFKA.getContainerId()).exec();
    try {
      test.run();
    } finally {
      docker.unpauseContainerCmd(KAFKA.getContainerId()).exec();
      awaitKafkaAnswers();
    }
  }

  /**
   * Runs {@code test} with the shared Schema Registry frozen: it takes connections and never
   * answers. It has answered again before this returns.
   */
  protected static void whileSchemaRegistryIsPaused(Runnable test) {
    var docker = DockerClientFactory.instance().client();
    docker.pauseContainerCmd(SCHEMA_REGISTRY.getContainerId()).exec();
    try {
      test.run();
    } finally {
      docker.unpauseContainerCmd(SCHEMA_REGISTRY.getContainerId()).exec();
      awaitSchemaRegistryAnswers();
    }
  }

  private static void awaitSchemaRegistryAnswers() {
    var request =
        HttpRequest.newBuilder(URI.create(schemaRegistryUrl() + "/subjects"))
            .timeout(Duration.ofSeconds(2))
            .build();
    try (var http = HttpClient.newHttpClient()) {
      await()
          .atMost(Duration.ofSeconds(60))
          .ignoreExceptions()
          .until(() -> http.send(request, BodyHandlers.discarding()).statusCode() == 200);
    }
  }

  private static void awaitKafkaAnswers() {
    try (var admin =
        Admin.create(
            Map.<String, Object>of(
                AdminClientConfig.BOOTSTRAP_SERVERS_CONFIG, kafkaBootstrapServers()))) {
      await()
          .atMost(Duration.ofSeconds(60))
          .ignoreExceptions()
          .until(() -> !admin.describeCluster().nodes().get(5, TimeUnit.SECONDS).isEmpty());
    }
  }

  @DynamicPropertySource
  static void props(DynamicPropertyRegistry r) {
    r.add("spring.datasource.url", POSTGRES::getJdbcUrl);
    // Tests seed rows and read them back immediately, some with JVM-clock timestamps; a negative
    // lag tolerates JVM↔container clock skew so those rows count as settled.
    r.add("cloak.messages.backlog-settle-lag", () -> "-60s");
    r.add("spring.datasource.username", () -> "cloak_app");
    r.add("spring.datasource.password", () -> "local-only-app");
    // Flyway migrates the classpath copy of db/migrations as the owner; the app role has DML only.
    r.add("spring.flyway.user", () -> "cloak_owner");
    r.add("spring.flyway.password", () -> "local-only-owner");
    r.add("spring.kafka.bootstrap-servers", KAFKA::getBootstrapServers);
    r.add("spring.kafka.properties.schema.registry.url", IntegrationTestBase::schemaRegistryUrl);
    r.add("spring.threads.virtual.enabled", () -> "true");
    // Resource server: the issuer tokens must name, and the realm's key URL.
    r.add("cloak.auth.issuer-uri", IntegrationTestBase::issuerUri);
    r.add("cloak.auth.jwk-set-uri", () -> issuerUri() + "/protocol/openid-connect/certs");
    // Keycloak Admin API: point the service-account client at the test Keycloak container.
    r.add(
        "cloak.keycloak-admin.token-uri",
        () -> KEYCLOAK.getAuthServerUrl() + "/realms/cloak/protocol/openid-connect/token");
    r.add(
        "cloak.keycloak-admin.users-uri",
        () -> KEYCLOAK.getAuthServerUrl() + "/admin/realms/cloak/users");
    r.add("cloak.keycloak-admin.client-id", () -> "cloak-server-admin");
    r.add("cloak.keycloak-admin.client-secret", () -> ADMIN_SECRET);
    // Point the OTLP exporters at the LGTM container; push metrics every second so assertions
    // don't wait on the default step.
    r.add("management.otlp.metrics.export.url", () -> LGTM.getOtlpHttpUrl() + "/v1/metrics");
    r.add(
        "management.opentelemetry.tracing.export.otlp.endpoint",
        () -> LGTM.getOtlpHttpUrl() + "/v1/traces");
    r.add(
        "management.opentelemetry.logging.export.otlp.endpoint",
        () -> LGTM.getOtlpHttpUrl() + "/v1/logs");
    r.add("management.otlp.metrics.export.step", () -> "1s");
  }
}
