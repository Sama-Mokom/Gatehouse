# ADR 0004: The release manifest is the deploy contract

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

The deploy workflow needs more than a SHA: it needs the exact images, their
repositories, the scan result, and the run that produced them. Reconstructing
that from ECR tags is possible but turns "what was released" into a search.

## Decision

Build writes one manifest to `/<slug>/releases/<sha>` in SSM Parameter Store
after publication and scanning. It contains `schema`, `project`, `sha`, `ref`,
`run_id`, `run_attempt`, `created_at`, an `images` map of relative repository,
tag, and digest, and a `scan` object. It contains no account ID, registry host,
or secret. Deploy validates the schema, the SHA, every digest, and every ECR
digest match before it does anything else.

## Consequences

- The deploy job has one input contract and does not guess.
- A release that was never published cannot be deployed, even if the commit is
  an ancestor of main.
- The manifest is small and reviewable; its artifact copy is retained for 90
  days.
- Any schema change is a coordinated change to build, deploy, and docs.

## Alternatives considered

- **A releases branch or Git tag.** Mixes source and artifact state, and is
  harder to verify against ECR.
- **An OCI artifact registry.** A reasonable alternative; SSM is simpler for
  this single-account reference and is already the host-state store.
- **Reconstructing state from ECR labels.** Too much inference at deploy time.
