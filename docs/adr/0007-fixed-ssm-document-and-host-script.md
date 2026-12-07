# ADR 0007: A fixed SSM document and host script, not arbitrary shell

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

The fastest way to let CI deploy is to call `AWS-RunShellScript` with a command
string. That makes the CI role a remote shell on the host: any workflow edit,
compromised token, or injection becomes root. It also makes the deploy
unreviewable, because the actual behavior lives in a workflow string.

## Decision

CI may invoke exactly one SSM document, `Gatehouse-DeployStaging`. The document:

- accepts one `ReleaseSha` with `^(?:[0-9a-f]{40}|[0-9a-f]{64})$` (SHA-1 or
  SHA-256 repository);
- accepts one image parameter per service, with an `allowedPattern` that fixes
  the account, region, repository, and digest format;
- uses `interpolationType: ENV_VAR`;
- runs one `aws:runShellScript` step that verifies
  `/usr/local/sbin/gatehouse-deploy` is executable and `exec`s it with only the
  validated values;
- has a Linux precondition.

The host script is root-owned, mode `0750`, and installed only by a reviewed
host update. It renders the service allowlist at install time.

## Consequences

- The deployer role's `SendCommand` resource is scoped to one document and one
  instance.
- A workflow change cannot change host behavior; a host script change is a
  separate review.
- The SSM document version must be registered and pinned together.
- Adding a service requires editing the document template and the host script,
  not just a workflow input.

## Alternatives considered

- **`AWS-RunShellScript` with a generated command.** Rejected outright.
- **SSH from CI.** Requires an inbound port or a bastion and key material.
- **A pull-based agent.** More moving parts; the fixed push channel is easier
  to reason about for one host.
