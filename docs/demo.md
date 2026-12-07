# 90-second demo script

For a hiring reviewer or a conference hallway. Open four browser tabs in
advance: the repository README, the latest `CI` run on `main`, the latest
successful `Deploy staging` run, and a local stack at http://127.0.0.1:8080.

## 0:00–0:15 — Frame the claim

**Say:** "This is Gatehouse. The claim is one sentence: the image tested is the
image deployed, and the deployment can prove which commit is running. The demo
app is deliberately small; the pipeline and the boundaries are the point."

**Show:** README architecture diagram.

## 0:15–0:35 — The pull-request path

**Show:** the latest PR run, `validate image (api)` job.

**Say:** "Same Dockerfile, same reusable build as release. It builds locally,
runs a container smoke test against the exact artifact, and runs a blocking
Trivy scan. No AWS credentials exist on this path: the job has `contents: read`
only and the publish job is a separate job with a separate OIDC permission."

**Point at:** `permissions` block and the Trivy gate step.

## 0:35–0:55 — The release path

**Show:** `CI` on `main`, publish + `scan-release` + `release-manifest` jobs.

**Say:** "On main, the same build pushes by commit SHA to immutable ECR tags
with provenance and an SBOM. CI pulls the published digests back and scans those
exact digests. Then it writes a release manifest to SSM: digests, scan status,
run identity. No account ID and no registry host in the manifest. `latest` only
moves if this SHA is the branch tip fetched at that moment."

**Click:** the run summary. Point at the digest and the manifest JSON.

## 0:55–1:20 — The deployment

**Show:** the deploy run. Point at the approval, selection mode, command ID,
host evidence, and the record check.

**Say:** "Deploy is a manual dispatch into a protected environment. The role
trust policy names the environment, not a branch, so approval is the security
boundary. The workflow resolves the manifest, checks every digest against ECR,
applies strict selection rules, then sends one SSM command with a pinned
document version. The host pulls by digest, verifies the OCI revision label,
migrates once, recreates, and prints the SHA it actually observed. The workflow
re-parses that evidence and checks the deployment record itself. It does not
trust the host's self-report."

## 1:20–1:30 — The proof and the limits

**Show:** the local page's build identity panel or `GET /api/version`.

**Say:** "Three independent places agree on the SHA: the API, the runtime web
config, and the HTML meta tag. The honest limits are in
`docs/review/tradeoffs.md`: single host, no automatic rollback after a
migration, demonstration-grade recovery. Questions are welcome, especially the
open ones."

## If you have only 30 seconds

Show the deploy summary and say: "Approval-gated deploy, digest-pinned, verified
by the workflow, with the running SHA proven in three places. The repository
documents the failure modes it prevents and the ones it does not."

## What not to do

- Do not demo the UI as a product. It is a payload.
- Do not claim zero downtime, multi-AZ, or a certified DR plan.
- Do not show a real account ID or registry host. Use a run where values are
  masked or the local stack.
- Do not skip the tradeoffs. The point is judgment, not a pile of YAML.
