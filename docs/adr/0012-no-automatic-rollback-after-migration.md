# ADR 0012: No automatic rollback after a migration

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

Automatic rollback sounds safe until a migration has changed data. Old code may
not understand a renamed column, a new constraint, or a backfill. Restarting old
images then turns a failed deploy into a confusing data incident. The
alternative is a visible outage that a human resolves deliberately.

## Decision

Split failure handling by phase:

- **Before migration completes:** restore the previous environment file and
  restart the previous services, then exit non-zero.
- **After migration succeeds:** do not roll images back automatically. Stop,
  write `/var/lib/<slug>-deploy/last-failure.txt`, log loudly, and require a
  human to choose fix-forward or a deliberately reviewed restore.

Rollback of a release is an explicit workflow dispatch with
`allow_previous_release=true` and a non-empty reason. The target must be an
ancestor of the deployed release.

## Consequences

- A failed deploy after migration can leave the app down. That is an accepted,
  documented tradeoff.
- Migration compatibility becomes a design concern, not an afterthought.
- The failure marker and docs make the manual path discoverable.
- The host must track the migration phase precisely; the script sets it
  explicitly around the one-shot migration container.

## Alternatives considered

- **Always roll back images.** Rejected: incompatible old code against new data.
- **Never roll forward automatically.** Fix-forward is the default; a human can
  still choose a reviewed rollback.
- **Expand/contract migrations and always rollback.** A stronger long-term
  answer, but it requires application-level discipline this demo does not
  enforce.
