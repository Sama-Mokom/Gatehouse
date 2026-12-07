# ADR 0005: One reusable image-build workflow

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

The most common cause of "it passed CI but failed release" is two build
recipes. A PR job builds its own way, the release job builds another way, and
the difference is invisible until production. The same argument applies to
smoke tests and scan configuration.

## Decision

There is exactly one reusable workflow (`build-image.yml`) and exactly one
implementation of the recipe (`.github/actions/build-image/action.yml`). PR
validation and release publication call the same workflow and the same
Dockerfiles.

The workflow has two jobs for permission separation:

- `validate` runs with `contents: read` only, and
- `publish` is the only job that can request `id-token: write`.

A pull request cannot be granted a cloud identity even if `push: false` is
passed. Adding a third service means adding a caller job and a config entry, not
a second recipe.

## Consequences

- The tested and published artifact comes from the same build logic.
- Action pinning, smoke tests, and scan inputs are maintained once.
- The permission split costs one extra job and makes the workflow longer than a
  naive single job. That cost is the security boundary.
- A dynamic matrix would reduce caller boilerplate but obscure the explicit
  permission grant. We chose explicit jobs first.

## Alternatives considered

- **Two workflows (one PR, one release).** Easy, and exactly the drift failure
  this design prevents.
- **One job with `id-token: write` always.** Gives PR jobs a cloud identity they
  do not need.
- **A dynamic matrix immediately.** Fewer files but harder to review, and it
  hides which job receives the publish permission.
