# ADR 0013: Reproducibility verified by a double build

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

"Builds are reproducible" is a claim. It is easy to make and hard to check. A
full bit-for-bit image reproduction claim is also too strong for this project:
base image metadata, timestamps, and build tooling can vary across runners.

## Decision

Add a manual `verify-reproducibility.yml` workflow that runs two independent
cold builds of the same commit with `push: false` and different
`file_hash_label` values. Each build hashes a stable set of application files
(the API's `dist`, migrations, lockfile; the web's static output, Nginx config,
and entrypoints). A compare job downloads both artifacts and runs `diff -u`.

Build-time identity (`APP_BUILD_TIME`) is the commit time, not wall-clock time,
so the web `index.html` meta tag is stable. The OCI `created` label may still
differ; it is not part of the hashed file set.

## Consequences

- The claim is measured for application files, and the scope is stated.
- `--no-cache` is forced when `file_hash_label` is set, so the two builds are
  genuinely cold.
- A diff points at the exact file that became nondeterministic.
- Full image digest reproducibility is explicitly not claimed; the release path
  pins the digest that was actually produced.

## Alternatives considered

- **Claim full reproducibility without a test.** Not credible.
- **SOURCEMAP/date pinning to force bit-identical images.** A larger project
  with a different cost/benefit; not needed for the file-level claim.
- **A third-party reproducibility tool.** Adds a dependency for a property that
  a double build and `diff` already demonstrate.
