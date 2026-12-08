# ADR 0005: One build recipe, two permission wrappers

- **Status:** Accepted (revised 2026-12-08)
- **Date:** 2026-12-07

## Context

The most common cause of "it passed CI but failed release" is two build
recipes. A PR job builds its own way, the release job builds another way, and
the difference is invisible until production. The same argument applies to
smoke tests and scan configuration.

A second constraint is GitHub's static permission validation for reusable
workflows. If a called workflow contains an `id-token: write` job, GitHub
rejects the call at startup when the caller did not grant `id-token`, even if
that job would be skipped by `if:`. A single reusable workflow containing both a
validation job and an OIDC publish job therefore cannot be called from a pull
request. The original single-workflow version of this ADR failed exactly that
way with:

```text
The nested job 'publish' is requesting 'id-token: write', but is only allowed 'id-token: none'.
```

## Decision

Keep exactly one implementation of the build recipe:
`.github/actions/build-image/action.yml`, which contains the build, smoke test,
scan, digest resolution, file hashing, and optional publish steps.

Put two thin, permission-specific reusable wrappers around it:

- `build-image.yml` — validation only, no OIDC job, called by PRs, dispatch
  validation, and the reproducibility workflow.
- `publish-image.yml` — publication only, with `id-token: write`, called only by
  release jobs that grant the permission.

Both wrappers use the same composite action and the same Dockerfiles. The
recipe is still maintained once; only the permission envelope is duplicated.

## Consequences

- A pull request cannot be granted a cloud identity. There is no `id-token`
  anywhere in the workflow graph a PR can call.
- The release path still has exactly one build recipe and one scan/smoke path.
- Adding a service means adding a validation caller and a publish caller, not a
  second Dockerfile recipe.
- The tradeoff is two small wrapper files. GitHub's static permission check
  makes the alternative impossible without giving PRs an OIDC permission they
  do not need.

## Alternatives considered

- **One workflow with both jobs.** The original design; it fails at workflow
  startup for every pull request.
- **Grant `id-token: write` to PR callers.** Makes the call valid, but gives
  every pull request an OIDC permission. Rejected.
- **Two full workflows with duplicated steps.** This is the drift failure the
  ADR exists to prevent. The composite action keeps one recipe.
- **A dynamic matrix immediately.** Fewer caller jobs, but harder to review and
  it hides which job receives the publish permission.
