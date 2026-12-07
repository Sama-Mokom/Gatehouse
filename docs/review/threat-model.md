# Threat model

This is a reference staging platform, not a product. The model below is the one
the design actually enforces; anything not listed as a control should be
assumed to be out of scope.

## Assets

| Asset | Why it matters |
|---|---|
| Release artifacts (image digests) | The thing that runs; a substituted artifact defeats every other control |
| Release state (manifest, latest, deployed SHA) | Determines what may deploy and what is believed to run |
| AWS roles and trust policies | Determine who can publish, scan, and deploy |
| Application secrets (DB password) | Compromise gives direct data access |
| Host root | Can read secrets, alter running code, and use the instance role |
| The repository and its workflow definitions | Can change build and deploy behavior on the next review |
| Backup data and KMS key | Recovery capability and data confidentiality |
| Audit evidence (run summaries, records) | Incident response and review |

## Adversaries

1. **A malicious or compromised pull request.** Can execute code in CI and run
   tests. Must not reach AWS, the host, or release state.
2. **A compromised dependency.** Executes during build or at runtime, possibly
   with network access.
3. **A stolen long-lived credential.** Assumed not to exist; the design removes
   that class.
4. **A malicious or careless maintainer.** Can merge and approve. The design
   cannot stop a colluding administrator; it can make actions visible.
5. **An attacker on the host or network.** Can read the host env file if root,
   call the instance role, and alter containers.
6. **A misconfiguration.** Wrong OIDC subject, wrong repository ARN, an
   over-broad wildcard, or a missing scan step. The most likely cause of a real
   failure.

## Trust boundaries and controls

| Boundary | Control | Residual risk |
|---|---|---|
| PR code → CI runner | PR jobs have `contents: read`, no OIDC token, ephemeral runners | A compromised runner can read the PR code and the token; it cannot assume a role |
| CI → AWS | OIDC subject is branch/environment-specific; credentials action asserts account; roles are separate | A misconfigured subject yields `AccessDenied`, or worse, a broader trust policy than intended |
| CI → host | One SSM document, one instance, validated digest patterns, one fixed script | A compromised deployer role could trigger the fixed script; it cannot run arbitrary shell |
| Host → registry | Pull-only role; digest reference; OCI revision label checked before stopping services | A write to the tag would be caught by immutability and digest verification |
| Release state → deploy | Manifest schema and digest validation; ECR digest comparison; ordering rules | SSM parameter write access is powerful; publisher and deployer are separate |
| GitHub environment → deployer role | Environment subject, required reviewers, branch restriction, no bypass | Self-review with a single maintainer; a colluding reviewer |
| Host filesystem → secrets | Root-owned `0600` env files; no secrets in images or Git | Root compromise reads them |
| Backup bucket → data | Private, versioned, SSE-KMS, bucket policy enforcing the exact key, least-privilege role | A compromised runtime role can read/write the backup prefix |

## Failure modes this model explicitly prevents

- **Ancestor-only deployment.** A commit in `main` history that was never built,
  scanned, or published has no manifest and cannot deploy.
- **A second build recipe.** The PR and release paths call the same workflow and
  the same Dockerfiles.
- **Rebuild on deploy.** The deploy job has no build step; the host pulls the
  manifest digest.
- **Build-time secrets.** Only identity is a build argument; public config is
  generated at start; application secrets are host files.
- **Unverifiable deployment.** The SHA is baked, exposed in three places, checked
  by the host, and independently re-checked by the workflow.

## What this design does **not** protect against

- **A compromised AWS account administrator.** They can change roles, read
  secrets, and rewrite state. No amount of pipeline design prevents that.
- **A malicious maintainer with merge and approval rights.** The controls are
  about accidental and single-actor risk, not collusion.
- **A compromised dependency that is not yet known to scanners.** Pinning and
  Trivy reduce, but do not eliminate, this.
- **A compromised host at runtime.** Root on the host can change containers and
  read secrets; the instance role is narrow but not harmless.
- **Data exfiltration through the demo app.** It has no authentication or
  authorization. Do not put real data in it.
- **Network attacks on a public endpoint.** The reference has no public
  application port and no TLS termination. A fork that exposes one needs WAF,
  rate limiting, TLS, and authentication.
- **Availability during an AZ or instance failure.** One host, one database, no
  replica, no autoscaling.
- **Malicious image layers that pass a vulnerability scan.** Scan gates find
  known vulnerabilities, not backdoors.
- **GitHub itself being compromised.** The identity issuer and the reviewer UI
  are trusted infrastructure.

## STRIDE quick pass

| Threat | Example | Mitigation |
|---|---|---|
| Spoofing | A fork assumes the publisher role | Exact `repo:OWNER/REPO:ref:...` subject; account assertion |
| Tampering | Manifest digest edited | Schema + digest comparison with ECR before send; host label check |
| Repudiation | "I did not deploy that SHA" | Run summary, manifest artifact, SSM command ID, host record |
| Information disclosure | Account ID in a manifest or log | Relative repositories; masked registry; records store digests |
| Denial of service | A failed deploy leaves services down | Health checks, explicit failure semantics, visible outage over silent bad state |
| Elevation of privilege | PR job assumes a role | No `id-token` on PR jobs; environment-gated deployer |

## The most likely real incident

A misconfigured trust subject after a fork or a branch rename. The scanner or
deployer gets `AccessDenied`, the run fails before mutation, and the fix is a
one-line trust policy update. The second most likely is a failed deploy after a
migration, which is intentionally manual. Both are documented with exact
symptoms in `docs/troubleshooting.md` and `docs/rollback.md`.
