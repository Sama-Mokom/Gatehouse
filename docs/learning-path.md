# Learning path

This is the guided tour for someone new to CI/CD or new to this repository.
Read these six files in this order. Each one builds on the previous.

## The six files, in order

1. **`README.md`** — what the project claims and what it does not. Stop after
   "What this demonstrates" and write down the thing you want to verify.
2. **`docs/architecture.md`** — the components, the trust boundaries, and the
   release state machine. The diagrams are the map for everything else.
3. **`platform.config.yaml`** — the one file a fork edits. Everything downstream
   is derived from it: image names, smoke paths, repositories, SSM parameters,
   compose files, and lockfiles.
4. **`.github/actions/build-image/action.yml`** plus the two thin wrappers,
   **`build-image.yml`** (validation, no OIDC) and **`publish-image.yml`**
   (publication, OIDC). Read the input table and the build/smoke/scan/publish
   steps. The recipe is one composite action; the wrappers exist because GitHub
   statically rejects a called workflow that contains an `id-token` job when the
   caller is a pull request.
5. **`deploy-staging.yml`** — the deploy job. Read the selection rules and the
   identity verification. Compare them with `ops/deploy.sh`, which produces the
   evidence.
6. **`docs/review/threat-model.md`** and **`docs/review/tradeoffs.md`** — the
   honest limits. A reviewer should be able to disagree in specifics.

Terms used above:

- **CI/CD** — continuous integration and continuous delivery.
- **OIDC** — OpenID Connect; GitHub issues a short-lived token that AWS
  exchanges for temporary credentials.
- **ECR** — Amazon Elastic Container Registry, the private image registry.
- **SSM** — AWS Systems Manager; here, Parameter Store for release state and
  Send Command for the host channel.
- **SBOM** — software bill of materials; a machine-readable list of what is in
  the image.
- **SARIF** — a JSON format for static-analysis findings.
- **Digest** — the content hash of an image (`sha256:...`), unlike a tag, which
  can move.

## Six exercises

### 1. Prove the local build identity

```bash
make up
curl -s http://127.0.0.1:8080/config.js
grep -o 'name="app-build" content="[0-9a-f]*"' <(curl -s http://127.0.0.1:8080/)
docker compose -f deploy/compose.local.yaml exec api node -e \
  "fetch('http://127.0.0.1:8000/api/version').then(r=>r.json()).then(console.log)"
```

**Expected observation:** all three values are the same commit SHA (40
characters in a SHA-1 repository, 64 in a SHA-256 repository), and
`config.js` is served with `Cache-Control: no-store`. If the SHA is
`0000…`, the image was built without the build arguments.

### 2. Show that runtime configuration is not baked in

Edit only the web service environment in `deploy/compose.local.yaml`:

```yaml
APP_PUBLIC_FLAG: "false"
```

Run `make up` again and reload the page.

**Expected observation:** the build SHA is unchanged, the public feature flag
changes, and `/config.js` reflects the new value. The image was not rebuilt with
different application code; only its start-time environment changed.

### 3. Watch the worker process a job

Add a note in the UI, then:

```bash
docker compose -f deploy/compose.local.yaml logs --tail=20 worker
```

**Expected observation:** a `rendered note ... (N words)` line appears, and the
word badge in the UI changes from `pending render` to `N words`.

### 4. Break the config on purpose

```bash
cp platform.config.yaml /tmp/platform.config.yaml
sed -i 's/slug: gatehouse/slug: Gatehouse/' platform.config.yaml
python3 .github/scripts/platform_config.py validate
```

**Expected observation:** a non-zero exit and a message that `project.slug` must
match `^[a-z][a-z0-9]*$`, followed by a precise count of problems. Restore the
file with `cp /tmp/platform.config.yaml platform.config.yaml`.

### 5. Trace one release

In the Actions tab, open the latest successful `CI` run on `main`. Click
`publish image (api)` and find the digest in its summary. Then open
`scan-release` and `release-manifest`.

**Expected observation:** the same digest appears in all three places; the
manifest artifact contains no account ID or registry host; `/staging/latest`
was updated only if the release SHA equals the tip fetched by the job.

### 6. Break a deploy selection rule

Dispatch **Deploy staging** from `main` with the previous release SHA, leaving
`allow_previous_release` false:

**Expected observation:** the job fails before sending an SSM command with
`not the release-branch tip, not the latest published release, and not the
deployed release`. Repeat with the flag and an empty reason; it fails with
`allow_previous_release requires a non-empty reason`. Repeat with a reason and
an ancestor target; the mode is `rollback`.

## What to read next

- **Want to adopt it?** `docs/reuse-checklist.md`.
- **Want to review it?** `docs/review/open-questions.md` lists the real
  questions the author would ask a reviewer.
- **Want the operational story?** `docs/deployment.md`,
  `docs/rollback.md`, and `docs/recovery.md`.
