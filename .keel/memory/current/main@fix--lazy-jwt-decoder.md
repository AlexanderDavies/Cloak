# Current state

- **Updated:** 2026-12-17T18:06
- **Phase:** fix now
- **Current step:** H2 first part (lazy JwtDecoder start) reviewed; PR open
- **Next step:** After the PR merges: fix now 7 (OTLP export timeout + test the server serves with telemetry down), then 8-13; rest of H2 (503, key cache, kid rate limit, wrong iss/aud tests) is a behaviour change: confirm its lane
