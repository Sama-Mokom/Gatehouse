# ADR 0003: Immutable SHA tags plus digest verification

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

Tags are for humans; digests are for machines. ECR can enforce tag immutability,
but CI must still prove that the digest in a manifest matches the digest ECR
reports for that tag. A manifest is plain SSM text and can be edited.

## Decision

- Use the full commit SHA as the ECR tag.
- Enable `ImageTagMutability: IMMUTABLE` in `infra/ecr.yaml`.
- Before a deploy is accepted, compare every manifest digest with
  `aws ecr describe-images --image-ids imageTag=<sha>`.
- The host pulls by digest and verifies `org.opencontainers.image.revision`.

## Consequences

- A re-run of a release job reuses an existing tag and digest instead of
  failing on immutability; the smoke test still runs against that digest.
- A digest edit in SSM is caught before the host is contacted.
- The tag cannot be reused for a different build, so rollback targets remain
  stable.

## Alternatives considered

- **Mutable tags with digest checks only.** A tag could be overwritten between
  the check and the pull; immutability removes that window.
- **Tags only.** A tag does not identify bytes and is not acceptable as a
  deploy input.
