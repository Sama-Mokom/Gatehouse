# Deployment

Deployment is a manual dispatch of `deploy-staging.yml`, gated by the GitHub
`staging` environment. There is no automatic deploy on merge. That is a
deliberate tradeoff: the release path produces a verified artifact, and a human
decides when staging moves.

## Inputs

| Input | Required | Meaning |
|---|---|---|
| `commit_sha` | yes | The release commit SHA: 40 characters (SHA-1) or 64 characters (SHA-256). It must have a published manifest. |
| `allow_previous_release` | no | Permit a rollback to an ancestor of the deployed release. |
| `reason` | when rolling back | Non-empty human explanation. Stored in the run log and required by the selection rules. |

Dispatch from the release branch. A dispatch from any other ref fails before
AWS is contacted.

## GitHub environment settings

Create an environment named exactly `staging`, then configure:

| Setting | Value |
|---|---|
| Required reviewers | At least one. With a single maintainer, self-review is the documented exception. |
| Prevent self-review | Enabled when there are two or more maintainers. |
| Wait timer | None. The reference design uses approval, not a timer. |
| Deployment branches and tags | `main` only (the release branch). |
| Administrator bypass | Disabled. |
| Environment variables | `AWS_DEPLOY_ROLE_ARN`, `AWS_REGION`, `STAGING_INSTANCE_ID`, `SSM_DOCUMENT_NAME` |
| Environment secrets | None |

The `environment: staging` key must be on the deploy job itself, not only at the
workflow level, and that job must be the one that assumes the role. The OIDC
token only carries the environment claim when the job runs in that environment.

The deployer role trust policy is:

```text
repo:OWNER/REPO:environment:staging
```

That exact string is the security boundary. A branch ref there would let any
push to main deploy without approval.

## What the job does

1. Verifies the workflow ref equals `refs/heads/main`.
2. Checks out full history.
3. Validates the input SHA: 40 or 64 lowercase hex characters, the commit
   exists, and it is an
   ancestor of `HEAD`.
4. Assumes the deployer role, asserts the caller account with STS, and checks
   the target instance ID and document name.
5. Reads `/<slug>/releases/<sha>`. Missing → "wait for the publish job to
   finish". It validates `schema == 1`, `sha == input`, every digest format, and
   every manifest digest against ECR's digest for the release tag. It accepts
   scan status `passed` or `not-recorded`; `failed` is rejected.
6. Reads `/<slug>/staging/latest` and `/<slug>/staging/last-deployed-sha`.
7. Applies the selection rules below.
8. Builds the SSM parameters with `jq` and sends one command with the exact
   document name, the pinned document version, and the exact instance.
9. Polls the invocation every 5 seconds up to about 1,300 seconds.
10. Parses the host's stable stdout keys and asserts every identity value
    against the release. The host is not trusted to have checked itself.
11. Reads `last-deployed-sha` and requires it to equal the release.
12. Writes a summary using only values it verified.

## Selection rules

```text
tip      = current release-branch tip (fetched explicitly)
latest   = /<slug>/staging/latest
deployed = /<slug>/staging/last-deployed-sha or "unknown"

if sha == tip and sha == latest:
    if deployed != unknown and not ancestor(deployed, sha):
        fail "the deployed release is not an ancestor; use rollback"
    mode = normal

elif sha == deployed:
    mode = idempotent

elif allow_previous_release:
    require a reason with non-whitespace characters
    if deployed != unknown and not ancestor(sha, deployed):
        fail "rollback targets must be ancestors of the deployed release"
    mode = rollback

else:
    fail "not the release-branch tip, not the latest published release,
          and not the deployed release"
```

A normal deploy can only move forward. Re-deploying the running release is a
no-op that still runs health checks, smoke tests, and identity verification. A
rollback needs both the flag and a human reason.

## What each failure looks like

| Message or symptom | Cause | Correct response |
|---|---|---|
| `deployments must be dispatched from refs/heads/main` | Dispatch from another branch/tag | Re-dispatch from `main` |
| `commit_sha must be a 40- or 64-character lowercase hex commit SHA` | Typo, short SHA, URL | Use the full lowercase SHA |
| `commit ... is not an ancestor of the release branch` | SHA from another branch | Pick a commit in main history |
| `release manifest not found. Wait for the publish job...` | CI has not finished or the SHA was never published | Wait for the main run; check `/<slug>/releases/<sha>` |
| `ECR digest for ... is ..., manifest says ...` | Tampered/stale manifest or wrong account | Investigate; do not retry blindly |
| `release scan status is failed` | The blocking scan rejected the release | Fix the vulnerability, publish a new release |
| `not the release-branch tip...` | Older SHA without the rollback flag | Roll forward, or use the rollback procedure |
| `allow_previous_release requires a non-empty reason` | Empty reason | Write one sentence |
| `rollback targets must be ancestors of the deployed release` | Target is newer/divergent | Choose an ancestor |
| `SSM command ended with status Failed` | Host script failed | Read the printed host stdout/stderr and `docs/rollback.md` |
| `SSM command did not finish within the deadline` | Migration or health check hung | The command may still be running; inspect the host |
| `host evidence is missing ...` / `... != ...` | The host ran something else | Treat as a failed deployment; inspect the record |
| `the host deployment record was not updated` | Host script version without the record step | Install the reviewed host update |

## Verifying a deployment

The run summary is the primary evidence. It contains:

- release SHA, workflow ref, selection mode, latest, previously deployed;
- every image digest;
- manifest scan status and artifact name;
- SSM command ID and status;
- host `action`, build time, API SHA, web config SHA, web meta SHA, scan status,
  migration completion;
- deployment record status and path.

Independently:

```bash
aws ssm get-parameter --name /gatehouse/staging/last-deployed-sha \
  --query Parameter.Value --output text
aws ssm get-parameter --name /gatehouse/releases/<sha> \
  --query Parameter.Value --output text | jq .
```

On the host:

```bash
sudo cat /opt/gatehouse/release.json
sudo cat /var/lib/gatehouse-deploy/current-release.env
sudo /usr/local/sbin/gatehouse-deploy --help
```

`release.json` contains digests and identity, not full registry references, so it
can be world-readable without exposing the account ID.

## Host updates are separate

The deploy workflow never synchronizes host files and never runs `git pull` on
the host. To update `ops/deploy.sh`, the compose file, or the systemd units:

1. Open a pull request that changes the repository copy.
2. Review the diff, including its effect on the failure semantics.
3. On the host, fetch the reviewed commit (for example through a reviewed
   checkout), then re-run `sudo ./infra/bootstrap-host.sh`.
4. Confirm the installed checksum and the printed modes.
5. Deploy the currently running release again as an idempotent check.

This prevents a repository change from silently changing production behavior.

## Updating the SSM document

`infra/ssm/register.sh` creates or updates the document, sets the new version as
default, and prints the required pin change:

```yaml
aws:
  ssm_document_version: <new version>
```

Registering the document and bumping the pin must be one reviewed change. The
workflow passes the pinned version explicitly; an old pin keeps invoking the old
document.
