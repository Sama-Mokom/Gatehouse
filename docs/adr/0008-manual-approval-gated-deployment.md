# ADR 0008: Manual, approval-gated deployment

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

Automatic deploys on merge are fast and erase the moment where a human decides
that a verified release should become the running one. The exercise is a
staging environment with an approval story and strict ordering, not a
continuous-deployment race.

## Decision

Deployment is a `workflow_dispatch` of `deploy-staging.yml`. The job runs in the
GitHub `staging` environment with required reviewers and a branch restriction.
The deployer role trusts the environment subject. Selection is strict: normal,
idempotent, or explicit rollback. The workflow never builds.

## Consequences

- Approval is a real security boundary because it changes which AWS role the
  job can assume.
- The release SHA is an explicit input, so a human can deploy an older verified
  release or re-deploy the current one.
- A merge alone does not change staging. A reviewer must act.
- Automated end-to-end deploys would need a different environment design; the
  reference intentionally does not add one.

## Alternatives considered

- **Auto-deploy on main.** Removes the approval point and makes rollback the
  only brake.
- **Auto-deploy after a manual "promote" label.** Still action-at-a-distance;
  the dispatch makes the SHA explicit.
- **No environment, branch protection only.** Branch protection does not gate
  the AWS identity.
