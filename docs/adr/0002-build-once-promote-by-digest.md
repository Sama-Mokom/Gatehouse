# ADR 0002: Build once, promote by digest

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

If the deploy path rebuilds from source, the bytes that were tested are not the
bytes that run. Tags can move; a rebuild can pick a different base package or
dependency resolution. The result is a deployment that cannot prove what it is.

## Decision

Build each image once per release. Publish it by commit SHA to immutable ECR
tags. Record the resulting digest in the release manifest. Deploy only by
digest. A re-run may reuse an existing immutable tag and its digest, but it must
not rebuild that tag.

## Consequences

- The smoke test, the scan, and the host pull operate on the same content.
- The manifest is a pair or set of digests, not a Git ref.
- Rollback means selecting an earlier digest set, not rebuilding an old commit.
- If ECR loses the digest, the release is not deployable even though the commit
  still exists. That is the correct failure.

## Alternatives considered

- **Deploy a tag and hope it is immutable.** ECR can enforce immutability, but a
  tag is still not the artifact identity.
- **Rebuild on deploy for "freshness".** Directly violates the tested-artifact
  property; also reintroduces supply-chain variability.
- **Deploy a Git ref.** A ref is not a build and may never have been scanned.
