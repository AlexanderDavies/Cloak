package com.cloak.server;

import static org.assertj.core.api.Assertions.assertThat;

import com.cloak.server.support.IntegrationTestBase;
import java.util.List;
import java.util.Map;
import java.util.concurrent.TimeUnit;
import org.apache.kafka.clients.admin.Admin;
import org.apache.kafka.clients.admin.AdminClientConfig;
import org.apache.kafka.clients.admin.AlterConfigOp;
import org.apache.kafka.clients.admin.Config;
import org.apache.kafka.clients.admin.ConfigEntry;
import org.apache.kafka.common.config.ConfigResource;
import org.junit.jupiter.api.AfterEach;
import org.junit.jupiter.api.BeforeEach;
import org.junit.jupiter.api.Test;
import org.springframework.beans.factory.annotation.Autowired;
import org.springframework.kafka.core.KafkaAdmin;

/** Records that say who received a message are kept for a short time only. */
class KafkaTopicSettingsIntegrationTest extends IntegrationTestBase {

  private static final String OUTBOUND = "cloak.messages.outbound";
  private static final String DEAD_LETTERS = "cloak.messages.dlq";

  @Autowired KafkaAdmin kafkaAdmin;

  private Admin admin;

  @BeforeEach
  void connect() {
    admin =
        Admin.create(
            Map.<String, Object>of(
                AdminClientConfig.BOOTSTRAP_SERVERS_CONFIG, kafkaBootstrapServers()));
  }

  @AfterEach
  void disconnect() {
    admin.close();
  }

  @Test
  void outbound_isKeptForOneHour() throws Exception {
    Config config = config(OUTBOUND);
    assertThat(config.get("retention.ms").value()).isEqualTo("3600000");
    assertThat(config.get("segment.ms").value()).isEqualTo("600000");
  }

  @Test
  void deadLetters_haveOnePartition_andAreKeptForSevenDays() throws Exception {
    var topics = admin.describeTopics(List.of(DEAD_LETTERS)).allTopicNames();
    assertThat(topics.get(10, TimeUnit.SECONDS).get(DEAD_LETTERS).partitions()).hasSize(1);
    ConfigEntry retention = config(DEAD_LETTERS).get("retention.ms");
    assertThat(retention.value()).isEqualTo("604800000");
    // Set on the topic, not only the broker's default of the same length.
    assertThat(retention.source()).isEqualTo(ConfigEntry.ConfigSource.DYNAMIC_TOPIC_CONFIG);
    assertThat(config(DEAD_LETTERS).get("segment.ms").value()).isEqualTo("86400000");
  }

  @Test
  void topicThatAlreadyExists_isAltered() throws Exception {
    var topic = new ConfigResource(ConfigResource.Type.TOPIC, OUTBOUND);
    var older = new ConfigEntry("retention.ms", "7200000");
    admin
        .incrementalAlterConfigs(
            Map.of(topic, List.of(new AlterConfigOp(older, AlterConfigOp.OpType.SET))))
        .all()
        .get(10, TimeUnit.SECONDS);

    kafkaAdmin.initialize(); // what a start of the server does

    assertThat(config(OUTBOUND).get("retention.ms").value()).isEqualTo("3600000");
  }

  private Config config(String name) throws Exception {
    var topic = new ConfigResource(ConfigResource.Type.TOPIC, name);
    return admin.describeConfigs(List.of(topic)).all().get(10, TimeUnit.SECONDS).get(topic);
  }
}
