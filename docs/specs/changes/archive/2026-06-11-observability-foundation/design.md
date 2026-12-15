# Observability foundation — Design

- **Status:** Archived 2026-12-15 (approved 2026-06-11; built before Keel, converted at adoption)
- **Version:** 1.0
- **Date:** 2026-06-11
- **Branch:** `feature/observability-foundation`
- **Roadmap feature:** 0.5 (docs/specs/roadmap.md)
- **Builds on:** `changes/archive/2026-06-10-walking-skeleton`
- **Capabilities:** new `observability`
- **Contracts:** — (the envelope `traceId` is unchanged in shape)

## Why
The walking skeleton is the cheapest place to establish correlation, structured logs and the message trace;
retrofitting after the feature slices is far more expensive, and every later slice inherits the instrumentation.

## What changes
- Metrics, traces and logs exported over OTLP, one trace id from the envelope to the logs, nothing sensitive in any signal — see [`specs/observability/spec.md`](specs/observability/spec.md)
- A new `obs/` component running `grafana/otel-lgtm` (embedded Collector, Prometheus, Loki, Tempo, Grafana on 3000), wired into `dev.sh`
- A server overview dashboard (`obs/dashboards/cloak-server-overview.json`)

## Goals / Non-goals / Anti-goals
- **Goals:** three signals app-level, OTLP push to one endpoint, so a backend swap is a Collector change and no app change.
- **Non-goals:** a standalone production Collector, alerting and SLOs (roadmap), client (iOS) telemetry.
- **Anti-goals:** a ciphertext, token, message body or `sub` metric label in any signal.

## Locked decisions

| Decision | Choice | Alternatives considered | Why |
|----------|--------|-------------------------|-----|
| Transport | OTLP push for all three signals | Prometheus scrape for metrics | one protocol, one export path, one seam |
| Local backend | `grafana/otel-lgtm` single container | separate Collector, Prometheus, Loki, Tempo, Grafana | one container locally; the seam stays OTLP |
| Correlation id | The OTel trace id is the envelope `traceId` and `X-Trace-Id` | a separate request id | one id across envelope, logs and traces |

## Component map
- **server** — Micrometer → OTLP, Micrometer Tracing with the OTel bridge, Boot structured logs → OTLP; `CorrelationFilter`.
- **obs** — new: `docker-compose.yml`, dashboard.

## Testing
- **Automated:** integration tests read back from a real otel-lgtm container (Prometheus, Tempo, Loki); a privacy test inspects all three signals.
- **Manual acceptance:** follow one message from the envelope's `traceId` to its trace and logs in Grafana.

## Builder's discretion
Metric names beyond the routed counter; dashboard layout.

## Amendments

| Date | Version | Change |
|------|---------|--------|
| 2026-12-15 | 1.0 | Converted to Keel at adoption. The pre-Keel design is `pre-keel-design.md`. |
