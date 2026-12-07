# Rollback and recovery

There are two different operations that people call "rollback":

1. **Roll forward** — publish a new release that fixes the problem. This is the
   normal path and the only one that keeps the deployment graph strictly
   forward.
2. **Deploy an earlier release** — re-deploy a release whose manifest already
   exists and which is an ancestor of the deployed release. This requires an
   explicit flag and a reason.

A third operation, restoring a backup, is in `docs/recovery.md` and is not a
release rollback.

## Why rollback is deliberately awkward

The platform cannot know whether a migration has changed data in a way that old
code cannot read. Silently running old images against a new schema is worse than
a visible, alerting outage. The design therefore:

- requires `allow_previous_release=true` on the dispatch;
- requires a non-empty `reason`;
- requires the target to be an ancestor of the deployed release;
- never auto-rolls back across a completed migration.

## Roll forward

Publish a new commit on `main` through the normal pipeline, then dispatch
`Deploy staging` with the new SHA. This is preferred whenever possible.

## Roll back to an earlier release

1. Identify the target SHA. It must be a published release (a manifest exists)
   and an ancestor of the currently deployed SHA:

   ```bash
   git merge-base --is-ancestor <target> <deployed> && echo ancestor
   aws ssm get-parameter --name /gatehouse/releases/<target> \
     --query Parameter.Value --output text >/dev/null && echo published
   ```

2. Dispatch **Deploy staging** from `main` with:

   ```text
   commit_sha:                <target>
   allow_previous_release:    true
   reason:                    "revert 1.4.2; API 500s after the cache change"
   ```

3. Approve the environment.
4. Expect selection mode `rollback` and host action `recreate`. The host still
   runs migrations (`migrate` is idempotent), health-checks, and proves the
   target build SHA.
5. Verify `/staging/last-deployed-sha` now equals the target.

If the target is not an ancestor of the deployed release, the workflow fails
with `rollback targets must be ancestors of the deployed release`. If the flag
is missing, it fails with `not the release-branch tip...`. If the reason is
blank, it fails with `allow_previous_release requires a non-empty reason`.

## Migrations and rollback

The host runs migrations exactly once per recreate, after the old services stop
and before the new ones start. The migration command's success is recorded; it
does not assert that migrations were pending.

- **Failure before the migration completes:** the host restores the previous
  environment file and restarts the previous services. It exits non-zero and the
  workflow fails. See `On failure before migration` below.
- **Failure after the migration completes:** the host does **not** restart the
  old images. It writes `/var/lib/gatehouse-deploy/last-failure.txt`, logs
  loudly, and exits non-zero. The workflow says the deployment failed; a human
  must decide whether to fix forward or restore.

This is the honest tradeoff: migrations are forward-only in the reference
design.

## On failure before migration

The host attempts an automatic restoration:

```bash
sudo docker compose --env-file /opt/gatehouse/.env.staging \
  -f /opt/gatehouse/compose.staging.yaml ps
sudo docker compose --env-file /opt/gatehouse/.env.staging \
  -f /opt/gatehouse/compose.staging.yaml logs --tail=100 api web worker
```

If the container state is unhealthy after the automatic restoration, the
host prints that the previous environment was restored and exits. The workflow
does not attempt a second deploy.

## On failure after migration

The application services may be stopped or partially updated. The failure marker
records the phase, release, and time. This is a manual recovery:

```bash
# What is running?
sudo docker compose --env-file /opt/gatehouse/.env.staging \
  -f /opt/gatehouse/compose.staging.yaml ps

# Why did it fail?
sudo cat /var/lib/gatehouse-deploy/last-failure.txt
sudo docker compose --env-file /opt/gatehouse/.env.staging \
  -f /opt/gatehouse/compose.staging.yaml logs --tail=200 api web worker

# Option A: roll forward by deploying a fixed release (preferred).
# Option B: restore the previous environment and images deliberately, after
# checking that the new schema is compatible with the old code.
sudo cp /var/lib/gatehouse-deploy/.env.staging.previous \
  /opt/gatehouse/.env.staging
sudo chmod 0600 /opt/gatehouse/.env.staging
sudo docker compose --env-file /opt/gatehouse/.env.staging \
  -f /opt/gatehouse/compose.staging.yaml up -d --force-recreate \
  --no-deps api worker scheduler web
```

Option B may be unsafe if the migration was destructive. Record the decision in
the incident notes. Do not add an automatic rollback after migration without a
human.

## Re-deploying the running release

Dispatching the currently deployed SHA (and only that SHA, when it is not the
tip/latest) selects `idempotent`. The host checks the recorded images and every
running container; when they match, it runs health checks, smoke tests, and
identity verification, writes the record, and exits without stopping anything or
running migrations.

This is the safe way to prove a host is healthy after a manual intervention.

## Restoring from backup

A backup restore is not a release rollback. See `docs/recovery.md` for capture,
off-site verification, isolated restore test, RPO/RTO, and alarms.
