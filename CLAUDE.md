# Cloak

A privacy-first, end-to-end encrypted 1:1 messaging app: an iOS client, a Spring Boot server, Keycloak identity,
Postgres, Kafka and a local observability stack. Messages are encrypted and decrypted only on the device (Signal
PQXDH + Double Ratchet via libsignal), so the server never holds plaintext. AI assistance, when it comes, runs on the
device (Gemma 3N or similar), never on a hosted model.

## 1. Product invariants

These sit above every other instruction. When a request would break one, say so before doing anything else.

1. **E2EE is non-negotiable.** Encryption and decryption happen on the client only. The server, database, queue,
   identity provider and telemetry are untrusted with message content: they hold ciphertext, never plaintext.
2. **Private keys never leave the device.** Public key material is distributed through the server; private keys and
   session state stay on the device, encrypted at rest (SQLCipher, passphrase in the Keychain).
3. **Minimal cleartext metadata.** Only the metadata strictly required to route and deliver a message may travel or
   be stored outside the encryption envelope. Anything else (send time, content type, …) is encrypted with the body.
   Every cleartext field is justified in its change's Privacy & security gate; when in doubt, encrypt it or ask.
4. **On-device AI only.** Inference that touches message content or user data runs on the device. No SDK call to a
   hosted AI provider for anything that touches message content, ever.
5. **No custom crypto.** Audited libraries only (libsignal on iOS; standard JCA / Bouncy Castle on the server).
6. **Never silently drop a message.** Transport and delivery failures surface to the user; a message that cannot be
   decrypted is skipped and reported, never allowed to block the rest.
7. **Graceful degradation.** WebSocket is primary; a long-poll fallback (roadmap) must be transparent and keep the
   same delivery semantics.
8. **Minimal footprint.** Prefer lightweight dependencies; the app must stay lean enough to bundle a local model.

## 2. Project notes

- **Components:** `app/` (iOS, Swift 6 / SwiftUI, iOS 17), `server/` (Java 25, Spring Boot 4), `db/` (Postgres 18 +
  Flyway), `queue/` (Kafka + Schema Registry), `iam/` (Keycloak, realm `cloak`, branded login theme), `obs/`
  (`grafana/otel-lgtm`). `./dev.sh up` starts the infrastructure; the server runs with `./gradlew bootRun`; the app
  from `app/Cloak.xcworkspace` after `xcodegen generate && pod install`.
- **Testing split:** the server tests against real infrastructure (Testcontainers: Postgres, Kafka, Keycloak,
  otel-lgtm; no mocked sockets). The app mocks its dependencies (protocol seams, in-memory fakes) so its suite needs no
  backend. Contract fixtures in `docs/contracts/fixtures/` keep the two aligned.
- **Identity:** Keycloak owns accounts and credentials; the server validates JWTs locally (JWKS) for audience
  `cloak-api` and never sees passwords. A user is their token `sub`.
- **Cryptography:** [`docs/ENCRYPTION.md`](docs/ENCRYPTION.md) explains the whole scheme from first principles.
- **Terms:** *bundle* — a device's public prekey bundle; *OTP* — a one-time prekey; *envelope* — the routing
  wrapper around a ciphertext; *backlog* — messages fetched over REST after the thread was closed.
- **Adoption audit:** Cloak moved onto Keel on 2026-12-15; the findings it left are in `docs/specs/product.md`
  ("Adoption audit").

<!-- keel:begin workflow -->
## 3. Workflow — Keel on top of Superpowers

Keel's skills and Superpowers' skills split the work as below. If any skill might apply, invoke it before acting.
Specs live in `docs/specs/` (capabilities = current behaviour, changes = proposals), plans in `docs/plans/`,
contracts in `docs/contracts/`. This project overrides Superpowers' default locations: brainstorming write-ups go
through `/keel-core:change-spec`, plans through `/keel-core:plan-inputs`.

This section outranks Superpowers' own instructions:

1. Steps run in lane order by default. Never skip, reorder or shortcut one, including when a Superpowers skill points elsewhere. Leaving the path needs the user to ask, say what instead, and record the override.
2. Superpowers exits and their replacements (subagent-driven-development's and executing-plans' exits are under **Superpowers exits** in the routing below):
   - brainstorming's "write the design to `docs/superpowers/specs`" and "invoke writing-plans and no other skill" → `/keel-core:change-spec` first, then `superpowers:writing-plans`;
   - the implementer template's `general-purpose` agent type → the component's stack implementer (folder → stack in `.keel/project.json`), named in the task.
3. Propose the lane (`feature`, `small-change` or `no-behaviour-change`) at the start and get it confirmed. Moving up is automatic; moving down is the user's `! keel lane set <lower lane>`, never Claude's.
4. Lanes: `feature` (needs a written design; a new feature, meaning a requirement the capability spec does not have yet, always goes in this lane), `small-change` (small, clear change to an existing requirement with nothing to decide) and `no-behaviour-change` (refactor or fix to the spec as written). `keel gate` checks the steps each lane requires; CI runs it. The local hook is a heuristic backstop: it denies Claude recording overrides, lowering a lane, and gated pushes, merges and PR creation without a passing `keel gate`. Only the user records overrides (`! keel override <step> "<reason>"`) or lowers a lane (`! keel lane set <lower lane>`).
5. Protect the default branch on GitHub and require the `keel` check (a merged PR's push relies on it).

| Situation | Skill / agent | From |
|-----------|---------------|------|
| New product, or the product's shape changes | `/keel-core:product-design` (runs `superpowers:brainstorming`) | Keel → Superpowers |
| An existing repository (code, no `.keel/project.json`) moves to Keel | `/keel-core:adopt` | Keel |
| The product design adds a component | `/keel-core:add-component` | Keel |
| Starting a feature | `superpowers:brainstorming`, then the write-up via `/keel-core:change-spec` | Superpowers → Keel |
| Feature spec approved | `superpowers:writing-plans` plus `/keel-core:plan-inputs` | Superpowers + Keel |
| Implementing a plan | The project's isolation choice (`superpowers:using-git-worktrees` only when it is `worktree`), `superpowers:subagent-driven-development`, `superpowers:test-driven-development` | Superpowers |
| Small behaviour change | `/keel-core:small-change` | Keel |
| No behaviour change (refactor, fix back to spec) | `/keel-core:no-behaviour-change` (runs `superpowers:test-driven-development`, then review) | Keel → Superpowers |
| Bug or unexpected behaviour | `superpowers:systematic-debugging` | Superpowers |
| Review | `superpowers:requesting-code-review` (code quality) plus the `keel-core:spec-reviewer` agent and the stack's reviewer agent — each a fresh subagent given only change, plan, base and head | Superpowers + Keel |
| Finishing a feature or small change | `/keel-core:definition-of-done`, then `superpowers:finishing-a-development-branch` | Keel → Superpowers |
| A workflow step completes, or "checkpoint" | `/keel-core:checkpoint` | Keel |
| Keel blocks reported out of date | `/keel-core:upgrade` | Keel |
| Where am I / what next? | `/keel-core:help` | Keel |

- **Lane:** size work the way `superpowers:brainstorming` does, after checking the capability specs and contracts: if they state the behaviour or text you would change (even a misspelled message), it is not `no-behaviour-change`. Load the lane's skill before proposing the lane, and load the new lane's skill whenever you switch: its first step proposes and confirms the lane. A small, clear behaviour change goes to `/keel-core:small-change`; no behaviour change goes to `/keel-core:no-behaviour-change`; anything needing a written design is a feature. A new feature (a requirement the capability spec does not have yet) goes in the feature lane, however small it looks; small-change only changes an existing requirement in a way that needs no design decisions. Time pressure never lowers the lane or skips a step: load the lane's skill, name the step by its id from that skill's Steps (skipping the feature's spec is the `spec` step), and ask the user to type `! keel override <step> "<reason>"`, e.g. `! keel override spec "<reason>"`; never run it yourself.
- **Superpowers exits:** when `superpowers:subagent-driven-development` or `superpowers:executing-plans` has no tasks left, skip its final whole-branch review and fix wave. Copy every `Ruling:` and `minor (deferred)` line from its ledger into the plan's living-plan log and commit that before its workspace is deleted, then run `/keel-core:definition-of-done` (its review loop is the whole-branch review) and only then `superpowers:finishing-a-development-branch`.
- **Isolation:** at the start of every new change, run `keel preference get isolation`. If it prints `unset`, ask the user with `AskUserQuestion` (worktrees or branches) and save the answer with `keel preference set isolation <worktree|branch>`. Once set, use it without asking again; it changes only when the user says so. With `branch`, work on a plain branch and skip worktree creation, even where a Superpowers skill defaults to one.
- **Models:** choose by capability tier using Model Selection in `superpowers:subagent-driven-development`, and set the model explicitly on every dispatch, because an omitted model inherits the session's. The whole-branch review in `/keel-core:definition-of-done` uses the most capable model available. Keel names no specific model, so it works with whatever models the tool offers.
- **Agents:** plans run with `superpowers:subagent-driven-development` by default (recommend Subagent-driven when asked how to build; Native only if the user picks it), and tasks that touch a component folder are dispatched to the component's stack implementer (folder → stack in `.keel/project.json`); the task brief names the stack skills to load.
- **Memory:** every step change is checkpointed with `keel checkpoint`; a new session restores the branch's snapshot from `.keel/memory/current/`.
<!-- keel:end workflow -->

<!-- keel:begin definition-of-done -->
## 4. Definition of Done

- [ ] Behaviour driven by a failing test first; failure paths tested; tests that prove a scenario carry `spec:<capability>/<scenario-slug>`.
- [ ] Full gate green for each touched component (e.g. `./gradlew check`), not just the test you iterated on.
- [ ] Assumptions re-verified against the running system.
- [ ] `keel-specs check` passes; `keel-specs coverage <change>` (feature) or `keel-specs coverage --since <base>` (small change) passes.
- [ ] Features: `keel-specs archive <change>` ran in this PR; plan reflects what was built (living-plan log).
- [ ] Contracts and fixtures updated for any cross-boundary change; READMEs updated.
- [ ] Spec review applied (`keel-core:spec-reviewer`) and code review findings fixed or deferred with a reason; human review approved.
- [ ] No secrets, tokens, PII, or user content in logs, metrics, traces, errors, or memory.
- [ ] Memory checkpointed: the branch's snapshot dropped and the next step handed to the default branch.
<!-- keel:end definition-of-done -->

<!-- keel:begin quality-gates -->
## 5. Quality gates and branch flow

- Work on `feature/<name>`, using a worktree or a plain branch per the project's isolation preference (`keel preference get isolation`). Don't squash or rewrite reviewed commits before the PR: `keel gate` in CI checks the commits the reviewers saw. Squash when merging, with GitHub's squash merge.
- `keel gate` requires the lane's reviewers (code, stack and, outside `no-behaviour-change`, spec) to approve. Also run `/code-review` (and `/security-review` for auth, input, secrets, crypto, sensitive data) and get a human review; those are process, not enforced.
- A component's own build (`./gradlew check`) fails on coverage < 90% on meaningful code, lint (Checkstyle/Spotless), and architecture boundary tests. Keel's CI template runs `keel gate` and the spec gates (`keel-specs check`, `pins`, `coverage`); it does not run dependency or secret checks.
<!-- keel:end quality-gates -->

<!-- keel:begin principles -->
## 6. Principles

**Operating principles — every cycle**
1. **Ask, never assume — while designing.** During design and spec work, an ambiguous requirement, contract or ownership → ask with `AskUserQuestion`, offering the options. While a plan executes, decide instead and record it as a `Ruling:` in the ledger (Superpowers' "rulings, not stalls"); stop only for what that skill says stops you.
2. **Validate every assumption** before writing (read the code, run the query) and after (run the test, hit the endpoint, trigger the failure path). Memory is a starting point, not truth.
3. **Every change updates the README** of each affected component, in the same change.
4. **DRY · KISS · SOLID · YAGNI.** One source of truth; simplest design that works; rule of three before abstracting; constructor injection only; add behaviour by adding types.
5. **Runnable and testable locally** with one documented command, never shared cloud.

**Reliability.** Never silently drop work. Persist, then publish. At-least-once with idempotency keys. Every outbound call has a timeout; remote dependencies get declarative retries (idempotent, transient only, backoff + jitter) and a circuit breaker. Classify failures as transient, permanent, or back-pressure. Isolate blast radius. Survive slow dependencies at startup. Telemetry fails open.

**Observability.** OTLP metrics, traces, and logs; every response carries a `traceId` equal to the OTel trace id; business metrics and latency by outcome; no secrets, PII, or user content in any signal; alerts on user-visible symptoms with runbooks.

**Security & privacy.** Most restrictive default. Identity delegated to the IdP; the stable user key is the token `sub`. Trust the token, not the payload. Audited libraries only. Secrets in a secret manager or the Keychain.

**Code clarity.** Clear names and small functions; comments only for the *why*, invariants, or external contracts. Test names follow `state_action_outcome`.
<!-- keel:end principles -->

<!-- keel:begin contracts -->
## 7. Contracts & API evolution

`docs/contracts/` is the single source of truth for REST shapes, real-time frames, and Kafka records; the server is the authority and app fakes use the same fixtures. Contract files for a feature are drafted with its spec and approved with it; a contract change updates file, fixtures, server, and app in one PR. Within `/v1`, changes are additive only; clients tolerate unknown fields and enum values; the server supports every app version at or above the minimum supported version.
<!-- keel:end contracts -->

<!-- keel:begin memory -->
## 8. Session memory

`.keel/memory/current/<branch-slug>.md` is each branch's snapshot (phase, active change, step, next step, open questions, decisions), and `<default-branch>@<branch-slug>.md` is a finished branch's hand-off to the default branch; `.keel/memory/YYYY-MM-DD.md` is the append-only daily log. Both are committed. Write them only with `keel checkpoint` (Keel skills do this at every step; run `/keel-core:checkpoint` otherwise). Memory holds workflow state and decisions only — never secrets, tokens, PII, or user data.
<!-- keel:end memory -->

<!-- keel:begin failure-modes -->
## 9. Known AI failure modes — check your output

1. Constructing collaborators inline instead of injecting them.
2. Treating resilience and security as afterthoughts.
3. Hand-rolling what the framework does declaratively, instead of proving compatibility with a test.
4. The wrong mechanism (e.g. a `TimeLimiter` for blocking calls; use per-attempt timeouts × attempts).
5. Trusting docs or README examples over the real API — spike it.
6. "It can be inferred, remove it" without checking the reference implementation.
7. Silencing the compiler or linter instead of fixing the design.
8. Over-complexity; claiming done without the full gate.
<!-- keel:end failure-modes -->
