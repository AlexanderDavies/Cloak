# Identity (Keycloak)

<!-- keel:begin keycloak -->
The project's Keycloak: one realm, `cloak`, run locally in Docker for development only. This folder owns the
realm as code and the local test users; servers wire to it and check its tokens. Root `CLAUDE.md` owns invariants,
workflow and principles. How a Spring Boot server checks tokens lives in `keel-spring-boot:security-and-config`.

## What lives here

| Path | Purpose |
|------|---------|
| `docker-compose.yml` | `keycloak` (pinned image, `start-dev --import-realm`, data on tmpfs), the one-shot `setup` (creates the local `dev-cli` client) and `ready`, which `../dev.sh up` waits on |
| `realm/cloak-realm.json` | **The realm, as code**: settings, clients, client scopes, roles; project-owned, the only copy, imported on every start |
| `realm/cloak-users-0.json` | **Local test users only**, with local-only passwords; project-owned |
| `.env.example` | Local-only admin login and the value of each `${NAME}` placeholder in `realm/`; copied to `.env` (git-ignored) |
| `lib/realm-check.py` | Keel-owned (`keel upgrade` replaces it): the realm check CI runs |
| `lib/export-realm.sh` | Keel-owned: writes a realm changed in the admin console back to `realm/` (without test users or secrets) |
| `runbooks/` | Failed logins and lockouts, linked by the `obs` alerts |
| `README.md` | Ports (loopback only), getting a token, changing the realm, what production needs |

## Guardrails

1. The realm file is the only copy; nothing survives a restart. Console changes are exported back or lost.
2. One realm, `cloak`; never `master` for app users. Admin console and login are local only.
3. Test users only in the users file; the realm file's `users` are only clients' service accounts (no password,
   no email).
4. No literal client secrets: `${NAME}` placeholders, passed by `docker-compose.yml` as `${NAME:?}`.
5. PKCE (`S256`) for apps on the user's device; no implicit or password grant; exact redirect URIs and web origins;
   `fullScopeAllowed: false` on every client with a flow.
6. Short access tokens, single-use refresh tokens, brute-force lockout on. Host ports bind 127.0.0.1 only; image pinned.

## Rules: loaded as skills

| Need | Skill |
|------|-------|
| The realm, its settings, roles, client scopes and test users | `keel-keycloak:realm` |
| Clients, flows, tokens, audiences and checking tokens in a server | `keel-keycloak:tokens-and-clients` |

## Commands

| Task | Command |
|------|---------|
| Run with the app (imports the realm, creates `dev-cli`) | `../dev.sh up` |
| Check the realm files | `python3 lib/realm-check.py realm cloak` |
| Export console changes back to `realm/` | `bash lib/export-realm.sh $(docker compose ps -q keycloak)` |
| Load an edited realm file | `../dev.sh down`, then `../dev.sh up` |
<!-- keel:end keycloak -->

## Clients

Keep this table current as servers and apps join the realm.

| Client | Kind (server, app, service) | Flow | Audience it receives or requests |
|--------|-----------------------------|------|----------------------------------|
| `cloak-ios` | app | Authorization code + PKCE (S256), public, with `offline_access` | adds `cloak-api` via an audience mapper |
| `cloak-api` | server (resource server) | bearer-only | `cloak-api` (what the server validates) |
| `cloak-server-admin` | service (server → Admin API, user lookup) | client credentials | Keycloak Admin API (`view-users`, scope-mapped; secret `${CLOAK_SERVER_ADMIN_SECRET}`) |
| `dev-cli` | local only, created by `setup` (never in the realm file) | password grant | `cloak-api` via an audience mapper |
| `cloak-test` | integration tests only, created by the tests (never in the realm file) | password grant | `cloak-api` via an audience mapper |

## Project notes

- **Adopted, not scaffolded.** Keycloak 26.0.8 (pinned; the server's integration tests use the same image) runs in
  dev mode on host port **8081**, `127.0.0.1` only, with the realm imported from
  `realm/cloak-realm.json` and a branded login theme in `themes/cloak/` (`loginTheme: cloak`, self-registration on).
  Issuer: `http://localhost:8081/realms/cloak`.
- `lib/realm-check.py` passes and CI runs it, then starts Keycloak with the realm and mints a `dev-cli` token.
  The server's `RealmHardeningIntegrationTest` proves lockout, single-use refresh tokens and the exact iOS redirect.
  Login and admin events are kept 7 days (they hold IP addresses and usernames), admin events without request
  bodies; `RealmEventsIntegrationTest` proves both are recorded.
- **Where Keel's block above does not hold yet:** Keycloak's data is not on tmpfs, so a `restart` keeps console
  changes and `dev-cli` (only `../dev.sh down` drops them); there is no `lib/export-realm.sh` or `runbooks/`; the
  realm has no `clientScopes` (each client carries its own `cloak-api` audience mapper instead of a `cloak-api`
  scope), so `setup` gives `dev-cli` that mapper; roadmap R5 covers the rest.
  Keycloak listens on 8081 with no published management port; its health check reads port 9000 inside the
  container. Export realm changes by hand from the admin console until `export-realm.sh` lands.
- **Saved sign-ins last 30 days since their last renewal, with no maximum** (`offlineSessionIdleTimeout`,
  `offlineSessionMaxLifespanEnabled: false`). On purpose, though Keel's rule asks for a maximum: a messenger that signs
  people out on a fixed date stops them reading new messages for no security gain, the app is behind Face ID or the
  passcode, each renewal token works once, and a lost phone's sign-in can be revoked (see `README.md`).
- **Not yet in the realm (roadmap H6):** a password policy, email verification and OTP / WebAuthn required actions.
  Turning them on changes self-registration (the onboarding spec), and email verification needs a local mail catcher.
- The admin console login comes from `.env` (copied from `.env.example` by `../dev.sh up`); `docker-compose.yml`
  refuses to run without it.
- Loopback only means the app signs in from the simulator (`localhost:8081`) but not from a physical device against
  this Mac's Keycloak.
- **Identity only:** Keycloak never sees message content. `sub` is the stable user key everywhere downstream; never
  key off email or username. Changing the realm name, client ids, the redirect scheme or the audience mapper is a
  contract change for the app and server.
- The server validates tokens locally through JWKS (issuer, signature, `aud: cloak-api`, expiry), never through
  introspection. Access tokens are short-lived; revocation waits for expiry.
