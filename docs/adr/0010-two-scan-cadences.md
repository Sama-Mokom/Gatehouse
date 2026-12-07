# ADR 0010: Two scan cadences: gate and watch

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

A vulnerability that appears after release does not mean the pipeline is broken.
If the scheduled scan fails the build, the team spends the next morning
re-running a red job instead of reading findings. If the release path never
scans, vulnerable artifacts ship. These are different questions with different
urgency.

## Decision

- **Gate:** the release path scans the published digests and blocks the manifest
  on CRITICAL/HIGH (unfixed ignored), with a table result, SARIF artifact, and
  an explicit "missing scan is not a pass" gate.
- **Watch:** a daily scheduled scan inspects deployed digests, upstream base
  tags, and lockfiles. Findings never fail the run. A red run means the scan
  could not run. Results reconcile into one issue per subject with a stable
  title, label, hidden fingerprint/context marker, and a bounded issue
  lifecycle.

## Consequences

- A new CVE after release produces an issue, not a failed deployment.
- A broken scan (no Trivy, no ECR access) is visible as a red run and closes
  nothing.
- The release gate cannot be softened by a transient scan failure.
- Two scan configurations exist; both use the same Trivy severity policy and
  both ignore unfixed findings by default.

## Alternatives considered

- **One scan that both gates and files issues.** Conflates "cannot ship" with
  "should look at this".
- **Only a release scan.** Misses vulnerabilities disclosed after release.
- **Only a scheduled scan.** Ships vulnerable artifacts for up to a day.
