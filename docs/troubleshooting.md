# Troubleshooting

Symptom → likely cause → fix. Start with the run summary and the exact error
message; the workflow is designed to fail early with a specific sentence.

## Authentication and OIDC

| Symptom | Cause | Fix |
|---|---|---|
| `Not authorized to perform sts:AssumeRoleWithWebIdentity` or an opaque `AccessDenied` | The token subject does not match the role trust policy. Common: the default branch is not `main`, the environment name differs, or the repository name has the wrong case. | Compare `aws iam get-role --role-name GatehousePublisher --query Role.AssumeRolePolicyDocument` with `repo:OWNER/REPO:ref:refs/heads/main`. Scheduled workflows use the default branch; make `main` the default or use an environment subject for the scanner. |
| Deploy fails before any AWS call with `deployments must be dispatched from refs/heads/main` | The workflow was dispatched from a feature branch or tag. | Re-dispatch from `main`. |
| `configure-aws-credentials` fails with "not authorized to perform sts:AssumeRole" | The role ARN variable points at another account or role. | Check `AWS_PUBLISH_ROLE_ARN` / `AWS_SCAN_ROLE_ARN` / `AWS_DEPLOY_ROLE_ARN`; the workflow also asserts `aws sts get-caller-identity` against `AWS_ACCOUNT_ID`. |
| `Credentials could not be loaded` in a PR run | A step used AWS on the PR path. | PR jobs must not configure credentials. The reusable build separates its validation and publish jobs; check that no new step added `configure-aws-credentials` outside a publish/deploy job. |

## ECR and digests

| Symptom | Cause | Fix |
|---|---|---|
| `no basic auth credentials` or `denied: User ... is not authorized` | ECR login was skipped or the role lacks pull/push on that repository. | Check the login action ran and the repository ARN in the role policy matches `platform.config.yaml`. |
| `ECR digest for api is ..., manifest says ...` | The manifest was tampered with, or the tag moved (it must be immutable). | Do not retry blindly. List the image: `aws ecr describe-images --repository-name gatehouse/api --image-ids imageTag=<sha>`. Re-publish the release. |
| Deploy says "release manifest not found" immediately after push | The CI run has not reached `release-manifest`, or the scan failed before it. | Wait for the run; check the `scan-release` job. A failed scan writes no manifest by design. |
| Re-running CI publishes a different digest for the same SHA | The ECR tag already existed and was reused, or the build was not reproducible. | The build reuses an existing immutable tag; inspect the build summary. Reproducibility covers application file hashes, not the full image digest. |
| `the digest ECR reports differs from the digest the build produced` | A race or a misconfigured registry. | Stop; inspect ECR and the run. This is a fail-closed condition. |

## Deploy selection

| Symptom | Cause | Fix |
|---|---|---|
| `not the release-branch tip, not the latest published release, and not the deployed release` | The SHA is older and the rollback flag was not set. | Roll forward, or use `allow_previous_release` with a reason. |
| `allow_previous_release requires a non-empty reason` | Whitespace-only reason. | Write a sentence. |
| `rollback targets must be ancestors of the deployed release` | The target is newer or on another branch. | Choose an ancestor of `last-deployed-sha`. |
| `the deployed release is not an ancestor; use rollback` | A normal deploy would move the recorded state backwards inconsistently. | Use the rollback procedure. |
| Idempotent deploy runs migrations | The host did not take the no-op path. | Check the recorded images and every running container image. If any container was recreated outside the script, the no-op check fails safely. |

## Host, SSH, and SSM

| Symptom | Cause | Fix |
|---|---|---|
| `InvalidInstanceId` or the instance is absent from Fleet Manager | SSM agent is not running, the instance profile is missing, or there is no outbound 443. | Check `systemctl status amazon-ssm-agent`; attach `GatehouseRuntimeProfile`; check the security group egress. |
| `SSM command ended with status Failed` | The fixed host script failed. The invocation prints host stdout and stderr. | Read the error; the common causes are below. |
| `SSM command did not finish within the deadline` | Migration or health check hung. | The command may still be running. Check `docker compose ps` and the API logs on the host; do not send a second command until you know. |
| `the host deployment record was not updated` | The installed deploy script predates the record step, or the runtime role cannot write `last-deployed-sha`. | Install the reviewed host update; check the runtime role policy. |
| `environment file must have mode 0600` | The env file permissions were changed. | `sudo chmod 0600 /opt/gatehouse/.env.staging; sudo chown root:root ...`. |
| `image for api must come from ...` | The SSM document or a caller passed an unexpected registry/repository. | Check `AWS_ACCOUNT_ID`, the document registration, and `platform.config.yaml`. |
| `image for api declares revision ..., expected ...` | The image label does not match the release. | Stop; the artifact is not the release. Re-publish. |

## Host deploy script failures

| Symptom | Cause | Fix |
|---|---|---|
| `application did not become healthy` | The API cannot reach PostgreSQL, a migration failed, or a port is wrong. | `docker compose logs api db`; check `DATABASE_URL` and `POSTGRES_*` in the env file. |
| `migration failed` | Invalid SQL or the database is not ready. | Read the migration container output. If the failure is after a migration, do not auto-rollback; see `docs/rollback.md`. |
| `web /config.js is not served with Cache-Control: no-store` | The Nginx config or entrypoint was changed incorrectly. | Reinstall the reviewed compose/host files; check the web image entrypoint. |
| `web does not contain meta[app-build]` | The image was built without `APP_BUILD_SHA` or the index was replaced. | Rebuild through the workflow; do not hand-edit `index.html`. |
| `the application services remain stopped` | A failure after migration. | Follow the manual recovery path in `docs/rollback.md`. |
| `another deployment is already running` | `flock` held by a previous or concurrent run. | Find the process; wait or stop it deliberately. Do not delete the lock file while a deploy is running. |

## Local stack

| Symptom | Cause | Fix |
|---|---|---|
| `make: command not found` | GNU Make is not installed on Windows by default. | Use the commands in `docs/local-development.md`, or install Make in WSL/Git Bash. |
| `docker compose config` fails on `${API_IMAGE}` | The staging file was used without an env file. | `docker compose --env-file deploy/env/.env.staging.example -f deploy/compose.staging.yaml config`. |
| Worker never renders a note | Worker stopped or `WORKER_POLL_INTERVAL_MS` very high. | `docker compose ps worker`; `docker compose logs worker`. |
| `port is already allocated` | Another process owns 8080. | Stop it or change the published port locally. |
| The web page reports `0000…` | `APP_BUILD_SHA` was not passed at build time. | Use `make up` or pass the build args explicitly. |

## CI quality gates

| Symptom | Cause | Fix |
|---|---|---|
| `platform.config.yaml ... unknown key` | A typo or a new key without a schema change. | Fix the key or extend `platform_config.py` and its tests. |
| `staging compose must consume immutable images; building is forbidden` | A `build:` key appeared in `deploy/compose.staging.yaml`. | Remove it; staging consumes digests. |
| `npm audit` fails | A production dependency has a high/critical advisory. | Update the lockfile; document any temporary pin. |
| Reproducibility diff | Build output depends on time, path, or an unpinned input. | Inspect the diff file; the common cause is a changed header or a build-time value in a hashed file. |
| `actionlint`/`shellcheck` failure in CI | An unpinned action, missing `timeout-minutes`, or a shell warning. | Fix locally with the pinned binaries or the CI job output. |
