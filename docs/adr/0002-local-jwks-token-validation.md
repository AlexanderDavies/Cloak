# 0002 — Local JWKS token validation, not introspection

- **Status:** accepted
- **Date:** 2026-06-08
- **Related spec(s):** docs/specs/changes/archive/2026-06-10-walking-skeleton

## Context
The server is a high-volume WebSocket hub; Keycloak owns identity. Every request and WebSocket handshake needs an
authenticated user.

## Options considered
1. Validate JWTs locally against the realm JWKS (signature, issuer, `aud: cloak-api`, expiry): no network call per
   request; a revoked token stays valid until it expires.
2. Token introspection per request: instant revocation, but a Keycloak round-trip on the hot path and a single point
   of failure.

## Decision
Local JWKS validation, with short-lived access tokens and refresh tokens. WebSockets validate at the handshake.

## Consequences
Revocation waits for expiry (minutes). If instant revocation is ever required, add a small denylist or selective
introspection, never introspection on every request.
