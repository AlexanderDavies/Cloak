# observability Specification

- **Last changed by:** changes/archive/2026-12-26-reliable-delivery

## Purpose
The server's metrics, traces and logs: exported over OTLP to the `obs` component, correlated by one trace id from the response envelope to the logs, and free of message content, ciphertext, tokens and personal data.

## Requirements
### Requirement: One correlation id
The server SHALL use the request's OpenTelemetry trace id as the envelope `traceId` and the `X-Trace-Id` response header, and SHALL fall back to a safe inbound or generated id when no span exists.

#### Scenario: Response trace id is the trace id
- **WHEN** a request is served
- **THEN** the envelope `traceId` and the `X-Trace-Id` header equal the OpenTelemetry trace id

#### Scenario: Safe inbound id is honoured without a span
- **WHEN** no span is active and the request carries a well-formed `X-Trace-Id`
- **THEN** that id is used and echoed

#### Scenario: Unsafe inbound id is replaced
- **WHEN** the inbound `X-Trace-Id` holds illegal characters
- **THEN** it is ignored and a new id is generated

### Requirement: Metrics over OTLP
The server SHALL export its metrics over OTLP, including request latency as a histogram and a routed-messages counter.

#### Scenario: Routed messages are counted
- **WHEN** a message is routed
- **THEN** the routed counter reaches Prometheus through OTLP

#### Scenario: Request latency is a histogram
- **WHEN** HTTP requests are served
- **THEN** the server timer is exported with distribution buckets

### Requirement: Connected traces
The server SHALL produce one connected trace for a message's path from WebSocket ingest through Kafka to delivery.

#### Scenario: Message round trip is one trace
- **WHEN** a message is sent and delivered
- **THEN** the WebSocket ingest and Kafka spans share one trace

### Requirement: Correlated logs
The server SHALL ship structured logs over OTLP, each carrying its trace id.

#### Scenario: Request log carries its trace id
- **WHEN** a request is logged
- **THEN** the log reaches Loki with the request's trace id

#### Scenario: Error log with an exception ships
- **WHEN** an error is logged with a throwable
- **THEN** it reaches Loki without failing the request

### Requirement: No content in telemetry
No metric, trace or log SHALL contain ciphertext, message content or a user's `sub` as a metric label.

#### Scenario: No ciphertext or subject leaks
- **WHEN** a message round trip has been observed
- **THEN** no metric, span or log contains its ciphertext, and no metric label contains a `sub`

### Requirement: Delivery health metrics
The server SHALL export the age of the oldest message still to be published, and counts of failed publishes, dead-lettered records, confirmed messages and expired messages, none of them labelled with a user or message.

#### Scenario: Stuck publishing shows as age
- **WHEN** messages cannot be published
- **THEN** the age of the oldest one grows, and returns to zero once all are published

#### Scenario: Dead-lettered record is counted
- **WHEN** a record is moved to `cloak.messages.dlq`
- **THEN** the dead-letter count goes up
