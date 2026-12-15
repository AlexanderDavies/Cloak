# Cloak — product design

<!-- Living document, owned by /keel-core:product-design. Edit it in the same PR as the change that alters it. -->

## Summary

<!-- What the product is, who it serves, what makes it different. -->

## Invariants

The authoritative list is root `CLAUDE.md` §1.

## Architecture

<!-- How the components fit together: data flow, trust boundaries, sync vs async. -->

## Components

<!-- keel:begin component-map -->
| Component | Stack | Plugin |
|-----------|-------|--------|
| db | Postgres 18 | keel-postgres |
| server | Spring Boot 4 / Java 25 | keel-spring-boot |
| obs | OpenTelemetry (Collector + Grafana LGTM) | keel-otel |
| queue | Kafka (broker + Schema Registry) | keel-kafka |
| iam | Keycloak (identity) | keel-keycloak |
| app | iOS app | keel-ios |
<!-- keel:end component-map -->

## Capabilities

<!-- One line per capability in docs/specs/capabilities/, with its purpose. -->
