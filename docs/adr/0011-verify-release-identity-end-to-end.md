# ADR 0011: Verify release identity end to end

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

A host script that checks itself proves nothing if the check is wrong or the
host is compromised. A deploy summary assembled from "the host says it worked"
is an assertion, not evidence. Incident response needs to answer "which commit
is serving traffic?" without guessing.

## Decision

Bake the commit SHA into both images. Expose it in three independent places:

- `GET /api/version` (`build_sha`, `build_time`) with `Cache-Control: no-store`;
- the generated web `/config.js` (`buildSha`);
- `meta[name="app-build"]` in the built `index.html`.

The host verifies the OCI revision label before stopping services, then
health-checks, smoke-tests, and prints the stable `key=value` evidence. The
workflow independently parses that stdout and compares every value with the
manifest and release SHA. It also reads the deployment record and requires it
to equal the release.

## Consequences

- A stale image, wrong tag, or tampered manifest fails visibly.
- The summary contains only values the workflow verified.
- The host stdout protocol is a contract; changing a key is a coordinated
  change to the workflow, host script, and docs.
- The meta/config comparison catches a mismatched web layer even when the API
  is correct.

## Alternatives considered

- **Trust the host's self-report.** Fails the "evidence over assertion"
  principle.
- **Check only the API.** A correct API can be paired with a stale web image.
- **Check only the image labels.** Labels are metadata; the running process is
  the thing that matters.
