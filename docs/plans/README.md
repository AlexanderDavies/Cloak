# Plans

One plan per change: `docs/plans/YYYY-MM-DD-<change>.md`, written by `superpowers:writing-plans` from the
approved change spec, starting from keel-core's plan header template (used by `/keel-core:plan-inputs`).

## What a plan must contain

- **Full Superpowers detail** — file map, exact names and signatures, test names with their assertions, commands
  with expected output, commit points. Intent must be visible to the implementer and to automated review.
- **`**Change:**`** — the change folder it implements.
- **Pinned inputs** — path · Version · commit SHA for the design, every delta, every touched capability spec, and
  every contract. Fill after the spec is approved and committed (`git rev-parse HEAD`). A capability this change
  creates is pinned as `new`: `pins` then checks it does not exist yet.
- **Scenario coverage** — every ADDED/MODIFIED scenario mapped to a task, a test, and its
  `spec:<capability>/<scenario-slug>` tag.
- **Living-plan log** — deviations, verified API facts, and deferred findings, appended as you execute.

## While executing

- Start each task with `keel-specs pins docs/plans/<plan>.md`. A failing pin means an input changed
  under you (often another change merged first): amend the spec and refresh the pins before continuing.
- Finish with `keel-specs coverage <change>` and `keel-specs archive <change>` in the same PR. After archiving, `pins`
  reports the plan as historical and stops checking it.

## Index

| Plan | Change | Status |
|------|--------|--------|
| [`2026-06-10-phase-0-server-foundation`](2026-06-10-phase-0-server-foundation.md) | `changes/archive/2026-06-10-walking-skeleton` | ✅ (pre-Keel, converted at adoption) |
| [`2026-06-10-phase-0-server-skeleton`](2026-06-10-phase-0-server-skeleton.md) | `changes/archive/2026-06-10-walking-skeleton` | ✅ (pre-Keel, converted at adoption) |
| [`2026-06-10-phase-0-ios-skeleton`](2026-06-10-phase-0-ios-skeleton.md) | `changes/archive/2026-06-10-walking-skeleton` | ✅ (pre-Keel, converted at adoption) |
| [`2026-06-11-observability-foundation`](2026-06-11-observability-foundation.md) | `changes/archive/2026-06-11-observability-foundation` | ✅ (pre-Keel, converted at adoption) |
| [`2026-06-20-slice-1-onboarding-keys`](2026-06-20-slice-1-onboarding-keys.md) | `changes/archive/2026-06-20-slice-1-onboarding-keys` | ✅ (pre-Keel, converted at adoption) |
| [`2026-06-27-slice-2-x3dh`](2026-06-27-slice-2-x3dh.md) | `changes/archive/2026-06-27-slice-2-x3dh` | ✅ (pre-Keel, converted at adoption) |
| [`2026-07-29-slice-3-double-ratchet-history`](2026-07-29-slice-3-double-ratchet-history.md) | `changes/archive/2026-07-29-slice-3-double-ratchet-history` | ✅ (pre-Keel, converted at adoption) |
| [`2026-12-21-sign-in-failure-text`](2026-12-21-sign-in-failure-text.md) | `changes/archive/2026-12-21-sign-in-failure-text` | ✅ |
| [`2026-12-24-app-lock`](2026-12-24-app-lock.md) | `changes/archive/2026-12-24-app-lock` | ✅ |
| [`2026-12-24-contact-key-change`](2026-12-24-contact-key-change.md) | `changes/archive/2026-12-24-contact-key-change` | ✅ |
| [`2026-12-26-sign-out`](2026-12-26-sign-out.md) | `changes/archive/2026-12-26-sign-out` | ✅ |
| [`2026-12-26-reliable-delivery`](2026-12-26-reliable-delivery.md) | `changes/archive/2026-12-26-reliable-delivery` | ✅ |
| [`2026-12-29-offline-delivery-app`](2026-12-29-offline-delivery-app.md) | `changes/archive/2026-12-29-offline-delivery-app` | ✅ |

Status: ⬜ not started · 🟨 in progress · ✅ done (definition of done passed)
