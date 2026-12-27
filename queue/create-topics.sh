#!/usr/bin/env bash
# Creates Cloak's Kafka topics and sets their retention. Idempotent — safe to re-run.
# The server also creates the outbound and dead-letter topics (KafkaTopicsConfig).
# Topics are keyed by the recipient's Keycloak `sub`, which keeps one recipient's
# records in order. Runs commands inside the broker container so no host-side
# Kafka CLI is required.
set -euo pipefail

CONTAINER="${KAFKA_CONTAINER:-cloak-kafka}"
BOOTSTRAP="${KAFKA_BOOTSTRAP:-localhost:9092}"
PARTITIONS="${KAFKA_PARTITIONS:-12}"
RF="${KAFKA_REPLICATION_FACTOR:-1}"

topics_cli() {
  docker exec "$CONTAINER" /opt/kafka/bin/kafka-topics.sh --bootstrap-server "$BOOTSTRAP" "$@"
}

# Wait for the broker to accept requests.
echo "waiting for kafka ($CONTAINER)..."
ready=
for _ in $(seq 1 30); do
  if topics_cli --list >/dev/null 2>&1; then ready=1; break; fi
  sleep 2
done
[ "$ready" = 1 ] || { echo "kafka not ready" >&2; exit 1; }

configs_cli() {
  docker exec "$CONTAINER" /opt/kafka/bin/kafka-configs.sh --bootstrap-server "$BOOTSTRAP" "$@"
}

# create <topic> <partitions> [<config>=<value> ...]
# --create ignores a topic that exists, so its configs are then set in any case.
create() {
  local topic="$1" partitions="$2" config
  shift 2
  local create_configs=()
  for config in "$@"; do create_configs+=(--config "$config"); done
  topics_cli --create --if-not-exists --topic "$topic" \
    --partitions "$partitions" --replication-factor "$RF" ${create_configs[@]+"${create_configs[@]}"}
  for config in "$@"; do
    configs_cli --alter --entity-type topics --entity-name "$topic" --add-config "$config" >/dev/null
  done
  echo "  ok: $topic ($partitions partitions, rf $RF${*:+, $*})"
}

# Keep the settings below in step with the server's KafkaTopicsConfig.
# Primary delivery stream: names stored messages to deliver live. Kept for 1 hour, as records say who
# received a message and when; Kafka deletes whole segments only, hence one every 10 minutes.
create cloak.messages.outbound "$PARTITIONS" retention.ms=3600000 segment.ms=600000
# Delivery / read receipts flowing back toward senders.
create cloak.messages.receipts "$PARTITIONS"
# Records that could not be decoded or delivered. Kept for 7 days, in daily segments.
create cloak.messages.dlq 1 retention.ms=604800000 segment.ms=86400000

echo "topics:"
topics_cli --list | sed 's/^/  /'
