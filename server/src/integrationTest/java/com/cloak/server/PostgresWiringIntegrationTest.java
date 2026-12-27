package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;
import static org.assertj.core.api.Assertions.assertThatThrownBy;

import com.cloak.server.support.IntegrationTestBase;
import com.zaxxer.hikari.HikariDataSource;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.sql.SQLException;
import java.util.Arrays;
import java.util.List;
import java.util.stream.Stream;
import javax.sql.DataSource;
import org.flywaydb.core.Flyway;
import org.flywaydb.core.api.MigrationInfo;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.jdbc.core.JdbcTemplate;

/**
 * The server connects as {@code cloak_app} (DML only, with the recorded timeouts) while Flyway runs
 * as {@code cloak_owner}, who owns the schema (keel-postgres:schema-and-data; ADR 0006). Uses the
 * {@code JdbcTemplate} the other integration tests use.
 */
class PostgresWiringIntegrationTest extends IntegrationTestBase {

  @Autowired JdbcTemplate jdbc;
  @Autowired Flyway flyway;
  @Autowired DataSource dataSource;

  @Test
  void migrationsComeFromTheClasspath_andAreEveryFileInDbMigrations() throws IOException {
    // The build copies ../db/migrations into the jar, so java -jar and the image migrate too.
    assertThat(Arrays.stream(flyway.getConfiguration().getLocations()).map(Object::toString))
        .containsExactly("classpath:db/migration");

    List<String> onDisk;
    try (Stream<Path> files = Files.list(Path.of("../db/migrations"))) {
      onDisk =
          files
              .map(f -> f.getFileName().toString())
              .filter(n -> n.endsWith(".sql"))
              .sorted()
              .toList();
    }
    List<String> applied =
        Arrays.stream(flyway.info().applied()).map(MigrationInfo::getScript).sorted().toList();
    assertThat(applied).isNotEmpty().isEqualTo(onDisk);
  }

  @Test
  void flywayRanAsOwner_andOwnsTheSchema() {
    String historyOwner =
        jdbc.queryForObject(
            "select tableowner from pg_tables"
                + " where schemaname = 'public' and tablename = 'flyway_schema_history'",
            String.class);
    String deviceOwner =
        jdbc.queryForObject(
            "select tableowner from pg_tables where schemaname = 'public' and tablename = 'device'",
            String.class);

    assertThat(historyOwner).isEqualTo("cloak_owner");
    assertThat(deviceOwner).isEqualTo("cloak_owner");
  }

  @Test
  void serverConnectsAsApp_withTheRecordedTimeouts() {
    assertThat(jdbc.queryForObject("select current_user", String.class)).isEqualTo("cloak_app");
    assertThat(jdbc.queryForObject("show statement_timeout", String.class)).isEqualTo("5s");
    assertThat(jdbc.queryForObject("show lock_timeout", String.class)).isEqualTo("2s");
    assertThat(jdbc.queryForObject("show idle_in_transaction_session_timeout", String.class))
        .isEqualTo("10s");
  }

  /** Building an index can take a migration longer than any statement of the server's. */
  @Test
  void serverStopsWaitingForSilentDatabase_flywayDoesNot() throws SQLException {
    assertThat(dataSource.unwrap(HikariDataSource.class).getDataSourceProperties())
        .containsEntry("tcpKeepAlive", "true");
    try (var server = dataSource.getConnection();
        var migration = flyway.getConfiguration().getDataSource().getConnection()) {
      assertThat(server.getNetworkTimeout()).isEqualTo(10_000);
      assertThat(migration.getNetworkTimeout()).isZero();
    }
  }

  @Test
  void appRole_cannotCreateTables() {
    assertThatThrownBy(() -> jdbc.execute("create table wiring_probe (id int)"))
        .rootCause()
        .hasMessageContaining("permission denied for schema public");
  }

  @Test
  void appRole_cannotReadTheMigrationHistory() {
    assertThatThrownBy(
            () -> jdbc.queryForObject("select count(*) from flyway_schema_history", Integer.class))
        .rootCause()
        .hasMessageContaining("permission denied for table flyway_schema_history");
  }
}
