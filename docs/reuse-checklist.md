# Reuse checklist

Use this to adopt Gatehouse for your own two-service application, or to extend
it with a third service.

## A. Fork and configure

1. **Fork the repository** and clone it. Do not work on `main` of the upstream.
2. **Install local tooling**:

   ```bash
   npm ci --prefix apps/api
   npm ci --prefix apps/web
   python3 -m pip install -r requirements-dev.txt
   ./scripts/verify-local.sh
   ```

   Expected: `Local verification passed.`

3. **Run the initializer**:

   ```bash
   ./scripts/init.sh \
     --project <slug> --display-name <Name> \
     --owner <OWNER> --repo <REPO> \
     --region <REGION> --account-id <ACCOUNT_ID>
   ```

   Expected: it prints the GitHub variables and environment variables. No secret
   or account ID is written to disk.

4. **Review the diff**:

   ```bash
   git diff -- platform.config.yaml deploy/ infra/
   python3 .github/scripts/platform_config.py validate
   ```

   Expected: the validator prints `platform.config.yaml: OK` with two images and
   two lockfiles.

5. **Change the app directories** (`apps/api`, `apps/web`) and their
   Dockerfiles. Keep the behavior contract in `platform.config.yaml`:
   `/healthz`, `/readyz`, `/api/version`, `/api/notes`, the worker, the
   scheduler, `/config.js`, and the `app-build` meta tag. If you remove a
   surface, remove its config entry and update the host smoke checks.

6. **Run local tests**:

   ```bash
   ./scripts/verify-local.sh
   make up
   ```

   Expected: the local stack starts and the web page shows the build SHA.

7. **Create the AWS stacks** in order: ECR, runtime role, EC2 instance, OIDC
   roles, host bootstrap, SSM registration. `docs/getting-started.md` has every
   command.

8. **Configure the GitHub `staging` environment** exactly as in
   `docs/deployment.md`.

9. **Push to `main`**, wait for the publish + scan + manifest run, then deploy.

## B. Add a third image service

The reference implementation is deliberately explicit rather than a dynamic
matrix. Adding a service means changing these places, all in one reviewed
change:

1. `platform.config.yaml`: add an entry under `images` with `context`,
   `dockerfile`, `repository`, `ssm_parameter`, `smoke`, and optional `version`
   or `runtime_config`.
2. `.github/workflows/ci.yml`: add `validate-images-<name>` and
   `publish-images-<name>` caller jobs. The validation job calls
   `build-image.yml`; the release job calls `publish-image.yml`. Add the
   publish job's digest to `scan-release`, `release-manifest`, and the
   `DIGESTS` object in the manifest step.
3. `deploy/compose.local.yaml` and `deploy/compose.staging.yaml`: add the
   service. Local may build; staging must reference `${<NAME>_IMAGE}` and never
   build.
4. `infra/ecr.yaml`: add the repository resource and outputs.
5. `infra/github-oidc.yaml`: add the repository ARN to the publisher, scanner,
   and deployer policies.
6. `infra/ssm/deploy.template.json`: add one parameter with an `allowedPattern`
   for the new repository, and one `--image` argument to the fixed script.
7. `ops/deploy.sh`: the service allowlist is rendered at install time, but
   `render_env`, `write_state`, and `write_record` name `api` and `web`
   explicitly. Generalize those three functions or add the new service
   explicitly. Then re-run `infra/bootstrap-host.sh` as a reviewed host update.
8. `.github/workflows/security-scan.yml`: add the new digest to
   `resolve-release`/`published-images` if you kept the explicit version.
9. `docs/` and the ADR list: record the tradeoff. This is the point where a
   dynamic matrix starts to be tempting; do the explicit version first.

Expected after the change: `platform_config.py validate` passes, the new image
is built and smoke-tested on a PR, published on main, scanned, and included in
the manifest; the deploy job passes the new digest to SSM.

## C. Remove the demo

1. Delete `apps/api` and `apps/web`, or replace them with your own services while
   keeping the Dockerfile contract (multi-stage, digest pins, non-root, OCI
   labels, `APP_BUILD_SHA`, `APP_BUILD_TIME`, health check).
2. Replace the smoke paths in `platform.config.yaml`.
3. Replace the routes, worker, and scheduler with your own; keep the
   `/healthz` and `/readyz` distinction.
4. If you do not need a database, remove the `db`, `migrate`, and `DATABASE_URL`
   pieces from compose, the host script, the backup module, and the migrations.
   That is a larger change; keep the `db_service` health key consistent with the
   validator or extend it.
5. Remove or replace the demo screenshots and copy in `README.md` and
   `docs/demo.md`.
6. Keep the `docs/review/` documents. A fork that deletes the tradeoffs loses
   the most valuable part of the reference.

## D. Post-fork checks

- [ ] `python3 .github/scripts/platform_config.py validate` passes.
- [ ] `docker compose --env-file deploy/env/.env.staging.example -f deploy/compose.staging.yaml config --quiet` passes.
- [ ] The staging compose file contains no `build:` key.
- [ ] No real account ID, ARN, instance ID, hostname, email, or secret is in the
      diff (`git grep -nE 'AKIA|ASIA|[0-9]{12}|arn:aws|@' -- ':!docs'` and review
      the hits).
- [ ] The local stack starts and the page shows the commit SHA.
- [ ] `scripts/verify-local.sh` passes.
- [ ] The GitHub `staging` environment has required reviewers and a branch
      restriction.
- [ ] The OIDC role trust policies name your repository and environment exactly.
- [ ] The SSM document pin in `platform.config.yaml` matches the registered
      version.
- [ ] `infra/bootstrap-host.sh` has been run on the host and the deploy script
      mode is `0750`.
- [ ] The first main run publishes a manifest; the first deploy verifies the
      host evidence and the record.

## E. What not to change casually

- Do not add a build step to `deploy-staging.yml`.
- Do not pass `latest` or a tag to the host.
- Do not put an account ID, registry host, or secret in `platform.config.yaml`.
- Do not remove the scan gate from the release path, and do not make the
  scheduled scan fail on findings.
- Do not enable administrator bypass on the environment.
- Do not auto-rollback after a migration.
- Do not add a second image-build recipe to make a PR path faster. Fix the one
  recipe instead.
