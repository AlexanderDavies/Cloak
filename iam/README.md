# Cloak — IAM (Keycloak)

Keycloak, run as a Docker container in dev mode. Identity & access management for Cloak: owns user accounts/credentials and issues OIDC (OAuth 2.0) tokens. The iOS app authenticates here; the server validates the resulting JWTs. Keycloak handles identity only — it never sees message content.

## Prerequisites

- Docker

## Run locally

From the repo root (starts the infra stack):

```bash
./dev.sh up
```

Or IAM-only, from this folder:

```bash
cp -n .env.example .env   # once: the local-only admin login; every compose command needs it (../dev.sh does it)
# An older .env lacks CLOAK_SERVER_ADMIN_SECRET: add that line from .env.example, or compose refuses to run.
docker compose up -d --wait   # starts Keycloak on 127.0.0.1:8081, imports the cloak realm, waits until healthy
docker compose down     # stop
```

- Admin console: `http://localhost:8081`, with the login in `.env` (local dev only). Every port binds `127.0.0.1`, so
  nothing on the network can reach the console or the login page: the app signs in from the simulator, not
  from a physical device.
- OIDC discovery: `http://localhost:8081/realms/cloak/.well-known/openid-configuration`
- A token for a test user (lasts about 5 minutes):

  ```bash
  curl -s http://localhost:8081/realms/cloak/protocol/openid-connect/token \
    -d grant_type=password -d client_id=dev-cli -d username=alice -d password=dev-local-only
  ```

## Realm

The `cloak` realm is auto-imported from [`realm/cloak-realm.json`](realm/cloak-realm.json) (the single source of truth,
what every environment imports), with the local test users from [`realm/cloak-users-0.json`](realm/cloak-users-0.json).
After editing either, run `python3 lib/realm-check.py realm cloak` (CI runs it too).

| Client | Type | Purpose |
|--------|------|---------|
| `cloak-ios` | Public, PKCE (S256) | The iOS app — redirect exactly `com.cloak.app://oauth-callback`, for login and logout; asks for `offline_access` to stay signed in (see [Saved sign-ins](#saved-sign-ins)) |
| `cloak-api` | Bearer-only | The server as resource server; tokens carry `aud: cloak-api` |
| `cloak-server-admin` | Confidential, service account (client credentials) | **Slice 2 — server-side user lookup.** The server calls Keycloak's Admin REST API to resolve a handle to a `sub`. Holds `realm-management`'s `view-users`, mapped to its scope (full scope is off). Its secret is the `${CLOAK_SERVER_ADMIN_SECRET}` placeholder, from `.env`. Configured via `cloak.keycloak-admin.*` in `application.yml`. **Never used by clients.** |

Every client with a flow has full scope off; no client in the file has the password grant. Locally, `setup` creates
`dev-cli` (public, password grant only, `aud: cloak-api`) on every `../dev.sh up`; the integration tests create their
own `cloak-test`. Neither is ever in the realm file. Accounts lock after repeated failed logins, and each refresh
token works once.

Login and admin events are recorded and kept 7 days, since they hold IP addresses and usernames; admin events
leave out request bodies. See them in the admin console under **Events** (User events and Admin events tabs) or
through the Admin API (`/admin/realms/cloak/events`, `/admin-events`); they are configured under **Realm settings →
Events**, from the realm file.

### Saved sign-ins

`cloak-ios` asks for the `offline_access` scope, so its refresh token is an offline token: it lasts 30 days after its
last renewal (`offlineSessionIdleTimeout`), with no overall limit (`offlineSessionMaxLifespanEnabled: false`). The
SSO session limits (30 minutes idle, 10 hours at most) do not end it. Each token still works once.

To end a lost phone's sign-in, open the admin console, pick the `cloak` realm, then **Users**, the user, the
**Consents** tab, and revoke the offline token listed for `cloak-ios`. This ends that user's saved sign-ins on every
device, and so does **Logout all sessions** on the **Sessions** tab. Changing the user's password does not end a saved
sign-in, so do one of these as well. The phone's access token keeps working until it expires (about 5 minutes), and a
chat that is already open stays connected until its connection drops (roadmap H7).

### Seeded users (local dev only)

`realm/cloak-users-0.json` seeds two users — used both by the server integration tests and to **sign into the app
locally**:

| Username | Password | `sub` (stable, = Keycloak user id) |
|----------|----------|------------------------------------|
| `alice` | `dev-local-only` | `aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa` |
| `bob` | `dev-local-only` | `bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb` |

The `sub`s are **fixed in the realm import** so they're stable across re-imports and usable as message
recipients (the server routes by `sub`). These users exist for local dev and automated testing only —
**never in production**. (The admin console login in `.env` is local-dev only too.)

Edit `cloak-realm.json` to change realm config (config-as-code). Changing the realm name, client ids, redirect scheme, or audience is a contract change — coordinate with the app and server.

## Login theme

The `cloak` realm uses the **Cloak branded login theme** (`themes/cloak/login/`), which extends the stock Keycloak `keycloak` theme with an overridden page shell plus OneUI brand CSS (purple primary `#6D28D9`, green accents `#22C55E`, 10 px radius inputs/buttons, light + dark via `prefers-color-scheme`). The theme consists of:

| File | Purpose |
|------|---------|
| `themes/cloak/login/theme.properties` | Declares parent = `keycloak`, injects `cloak.css` |
| `themes/cloak/login/template.ftl` | Page shell forked from Keycloak's base login template; renders the Cloak logo `<img>` in the header (the stock shell shows the realm name as text). Keep in sync with the base template on Keycloak upgrades. |
| `themes/cloak/login/resources/css/cloak.css` | OneUI brand CSS (light + dark) |
| `themes/cloak/login/resources/img/logo.svg` | Cloak wordmark SVG (purple + green) |

The theme is mounted into the local Keycloak container via the volume in `docker-compose.yml` (`./themes/cloak:/opt/keycloak/themes/cloak:ro`).

### Dev iteration tip

`KC_SPI_THEME_CACHE_THEMES=false` (set in `docker-compose.yml`) disables Keycloak's theme cache so CSS/template edits are reflected on the next page load without restarting the container. Also set `KC_SPI_THEME_STATIC_MAX_AGE=-1` to prevent browser caching during development (both are already set in `docker-compose.yml`).

## Architecture & conventions

See [`CLAUDE.md`](CLAUDE.md) for the auth contract the server depends on, dev-vs-prod differences, and operating principles.
