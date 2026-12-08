# Verification and negative tests

Positive paths are necessary but not sufficient. This page records the
negative scenarios, the procedure, and the observable result. Automated rows
run on every pull request or on the scheduled scan; AWS rows are manual because
they require a real account and a deployed host. Run them in a disposable
development account.

## Automated on every pull request

| # | Scenario | How to run | Expected result |
|---|---|---|---|
| 1 | Base image with a CRITICAL/HIGH finding | Temporarily change a `FROM` digest in a PR to a known-vulnerable base | `Enforce the scan gate` fails with `image scan did not pass; a missing or failed scan is never a pass`; no manifest job runs |
| 2 | Invalid release SHA format | `Deploy staging` with a short/uppercase SHA | `commit_sha must be a 40- or 64-character lowercase hex commit SHA` before any AWS call |
| 16 | Two cold builds of the same commit | Run **Verify reproducibility** | `diff` reports identical file hashes and the summary says `identical` |
| 20 | Secret or real account ID committed | Open a PR that adds a fake `AKIA...` value outside the allowlisted test file | `secret scan` fails with the gitleaks finding |

Local equivalents:

```bash
python3 -m unittest discover -s .github/scripts/tests -p "test_*.py"
python3 -m unittest discover -s .github/scripts/security_scan/tests -p "test_*.py"
npm --prefix apps/api test
npm --prefix apps/web test
docker compose --env-file deploy/env/.env.staging.example \
  -f deploy/compose.staging.yaml config --quiet
```

The config validator tests include the injected-bad-file case (unknown key,
duplicate key, missing key, secret-looking value, account ID, bad compose
service, staging build). The scan helper tests include issue creation,
no-op, context rewrite, delta comment, clean close, reopen, and dry-run.

## Manual deployment negative tests

| # | Scenario | Expected result |
|---|---|---|
| 3 | Deploy a SHA that is in history but was never published | `release manifest not found. Wait for the publish job on the release branch to finish.` |
| 4 | Tamper with a digest in `/gatehouse/releases/<sha>` | `ECR digest for <name> is ..., manifest says ...` |
| 5 | Set manifest `scan.status` to `failed` | `release scan status is failed; the release is not acceptable` |
| 6 | Rollback without the flag | `not the release-branch tip, not the latest published release, and not the deployed release` |
| 7 | Rollback with the flag and an empty reason | `allow_previous_release requires a non-empty reason` |
| 8 | Rollback target newer than the deployed release | `rollback targets must be ancestors of the deployed release` |
| 9 | Deploy the currently deployed release | Selection `idempotent`; host action `noop`; full health, smoke, and identity checks; no migrations |
| 10 | Image label revision differs from the release SHA | Host fails before stopping services: `image for <service> declares revision ..., expected ...` |
| 11 | API fails its health check after recreate | `api did not reach state healthy`; because the migration completed, the host does not roll images back automatically. It records the failure for manual recovery or a fix-forward release. |
| 12 | Migration command fails | Host restores the previous environment and old images, exits non-zero; if restoration cannot complete, the services are reported stopped for manual recovery |
| 13 | SSM command exceeds its timeout | Workflow: `SSM command did not finish within the deadline; it may still be running on the host` |
| 14 | Scheduled scan finds a vulnerability | Run succeeds; one issue per subject is created or updated |
| 15 | Scheduled scan cannot reach Trivy or ECR | Run fails; report step does not run, so no issue is closed |
| 17 | Instance role attempts to push an image | `AccessDenied` from ECR |
| 18 | Deploy role attempts `SendCommand` with another document | `AccessDenied` |
| 19 | Publish role attempts to change `last-deployed-sha` | `AccessDenied` |

### Procedures

**3 — ancestor-only.** Pick a commit in main history that has no
`/gatehouse/releases/<sha>` parameter and dispatch it. Do not let CI publish it
first.

**4 — digest tamper.**

```bash
aws ssm get-parameter --name /gatehouse/releases/<sha> \
  --query Parameter.Value --output text > /tmp/manifest.json
jq '.images.api.digest = "sha256:'"$(printf 'a%.0s' {1..64})"'"' /tmp/manifest.json \
  > /tmp/manifest-tampered.json
aws ssm put-parameter --name /gatehouse/releases/<sha> --type String \
  --overwrite --value file:///tmp/manifest-tampered.json
```

Dispatch the deploy; restore the real manifest afterwards.

**5 — scan status.**

```bash
jq '.scan.status = "failed"' /tmp/manifest.json > /tmp/manifest-failed.json
aws ssm put-parameter --name /gatehouse/releases/<sha> --type String \
  --overwrite --value file:///tmp/manifest-failed.json
```

**9 — idempotent.** Dispatch the SHA reported by
`/gatehouse/staging/last-deployed-sha` without the rollback flag. It must select
`idempotent` even though it is not the latest/tip case.

**10 — label mismatch.** In a disposable account, retag a build with an
unrelated `APP_BUILD_SHA` (or build with the wrong SHA), push it, and point a
test manifest at it. The host must abort before `compose stop`.

**11 and 12 — failure injection.** On the host, make the API health endpoint
fail (for example, point `DATABASE_URL` at an unreachable port in the candidate
env) or make a migration fail in a branch build. Re-deploy and read the host
stdout and `last-failure.txt`.

**17–19 — IAM negative tests.** Use `aws sts assume-role` with the relevant role
in a disposable account:

```bash
aws ecr get-login-password | docker login --username AWS --password-stdin <registry>
docker push <registry>/gatehouse/api:test   # must be denied for the runtime role
aws ssm send-command --document-name AWS-RunShellScript \
  --instance-ids <id> --parameters 'commands=["id"]'   # must be denied for the deployer
aws ssm put-parameter --name /gatehouse/staging/last-deployed-sha \
  --value deadbeef --type String --overwrite           # must be denied for the publisher
```

## Structural checks

Run these on every change:

```bash
# Compose accepts the example env and staging never builds.
docker compose --env-file deploy/env/.env.staging.example \
  -f deploy/compose.staging.yaml config --quiet
! docker compose --env-file deploy/env/.env.staging.example \
  -f deploy/compose.staging.yaml config | grep -q 'build:'

# The manifest contains no account ID or registry host (jq test in CI).
jq -e 'all(.images[]; (.repository | test("amazonaws|dkr\\.ecr") | not))' release.json

# The host record contains digests only.
jq -e 'all(.images[]; startswith("sha256:"))' release.json

# Every workflow job has a timeout.
python3 - <<'PY'
import glob, yaml
for path in glob.glob(".github/workflows/*.yml"):
    doc = yaml.safe_load(open(path))
    for name, job in (doc.get("jobs") or {}).items():
        if "uses" in job:
            # A job that calls a reusable workflow cannot set timeout-minutes;
            # the called workflow's jobs carry their own timeouts.
            continue
        assert "timeout-minutes" in job, f"{path}:{name} has no timeout-minutes"
print("all non-reusable jobs have timeout-minutes")
PY

# Every third-party uses is pinned to a 40-hex SHA.
grep -RhoE 'uses: [^ ]+@[^ ]+' .github/workflows .github/actions | \
  grep -vE '@[0-9a-f]{40}' && exit 1 || echo "actions pinned"

# A pull request cannot enter a workflow graph that requests an OIDC token.
! grep -q 'id-token' .github/workflows/build-image.yml
! grep -q 'id-token' .github/workflows/config.yml
grep -q 'id-token' .github/workflows/publish-image.yml
```

The wrapper split is deliberate: GitHub validates a called workflow's
permission requests statically, even for a job that `if:` would skip. A
reusable workflow containing an `id-token: write` job cannot be called from a
pull request. See ADR 0005.

The CI `secret scan` job runs gitleaks over files and all history with a pinned
binary checksum.

## What this repository does not verify automatically

- Real AWS IAM enforcement, CloudFormation deployment, OIDC exchange, and SSM
  command execution need an account. Those are manual tests with the exact
  messages above.
- The recovery restore has a scripted drill, but the cloud alarms require a
  deployed stack and an injected failure to observe.
- Image reproducibility covers application files, not the byte-for-byte image
  digest. Base packages and metadata can differ while the application files are
  identical; the release path pins the resulting digest instead.
