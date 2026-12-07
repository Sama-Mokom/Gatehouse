# ADR 0006: Four identities, OIDC only

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

A single CI role with broad permissions is the easiest thing to build and the
hardest thing to bound. Long-lived access keys are worse: they are copyable,
rotatable only by process, and often end up in a developer's shell history.

## Decision

Use four AWS principals with separate jobs:

- `<DisplayName>Publisher` for build and manifest writes,
- `<DisplayName>Scanner` for read-only scanning,
- `<DisplayName>Deployer` for resolving a release and sending one command,
- `<DisplayName>Runtime` for the EC2 instance.

CI roles use GitHub OIDC. The publisher and scanner trust the release branch
ref; the deployer trusts the `staging` environment; the runtime role trusts
`ec2.amazonaws.com`. No access key is created.

## Consequences

- A compromised build cannot send SSM commands or alter the deployed record.
- The deployer's authority is only reachable through an approved environment.
- Role ARNs are account-specific and live in GitHub variables, not the repo.
- A misconfigured OIDC subject produces an opaque `AccessDenied`; the common
  mistakes are documented in `docs/security.md`.

## Alternatives considered

- **One role for all jobs.** Simpler, and a much larger blast radius.
- **Long-lived keys in GitHub secrets.** Rejected by the do-not list and by
  basic hygiene.
- **A per-environment role for every workflow.** More roles than the reference
  needs; the scanner is already read-only.
