# Architecture

Gatehouse separates four concerns: the demo application, the build and release
pipeline, the release state, and the host that runs it. The defining property is
that **the artifact tested is the artifact deployed, and the deployment can
prove which commit is running.**

## Components

| Component | Where | Responsibility |
|---|---|---|
| Demo API | `apps/api` | Fastify HTTP routes, Drizzle migrations, background worker, scheduler |
| Demo web | `apps/web` | Vite/React bundle served by Nginx; public config generated at start |
| CI workflow | `.github/workflows/ci.yml` | Quality gates, PR validation, release publication |
| Build recipe | `.github/actions/build-image` + `build-image.yml` / `publish-image.yml` | One recipe; validation and publication are separate permission wrappers |
| Release manifest | SSM `/<slug>/releases/<sha>` | The deploy contract: digests, scan status, provenance |
| Deploy workflow | `.github/workflows/deploy-staging.yml` | Validation, selection, restricted command, evidence verification |
| Host deploy script | `ops/deploy.sh` | Digest pulls, migrations, recreation, health and identity proof |
| Host | EC2 + Docker Compose | Runs PostgreSQL, API, worker, scheduler, and web |
| State parameters | SSM `/<slug>/staging/latest`, `/<slug>/staging/last-deployed-sha` | Ordering and deployment record |
| Recovery module | `infra/backup.yaml`, `ops/recovery/` | Off-site backup, freshness monitoring, restore test |

## Request path

```mermaid
flowchart LR
    U[Reviewer] -->|SSM port forwarding| H[127.0.0.1:8080 on host]
    H --> N[Nginx]
    N -->|/api/*| A[Fastify API]
    N -->|static| W[React bundle + config.js]
    A --> D[(PostgreSQL)]
    A --> Q[(jobs)]
    K[Worker] --> Q
    K --> D
    S[Scheduler] --> Q
```

Only `127.0.0.1:8080` is published on the host. There is no inbound application
port and no load balancer. Access is through SSM Session Manager port
forwarding; see `docs/operations.md`.

## Trust boundaries

```mermaid
flowchart TB
    subgraph GitHub["GitHub (untrusted input, trusted identity issuer)"]
        PR[Pull request code]
        WF[Workflows on main]
        ENV[staging environment + reviewers]
    end

    subgraph AWS["AWS account"]
        OIDC[GitHub OIDC provider]
        PUB[Publisher role]
        SCAN[Scanner role]
        DEP[Deployer role]
        ECR[(ECR immutable repos)]
        SSM[(SSM parameters)]
        HOST[EC2 host]
        RT[Runtime role]
    end

    PR -->|no credentials| WF
    WF -->|OIDC sub ref| PUB
    WF -->|OIDC sub ref| SCAN
    ENV -->|OIDC sub environment| DEP
    PUB --> ECR
    PUB --> SSM
    SCAN --> ECR
    SCAN --> SSM
    DEP --> SSM
    DEP -->|SendCommand document + instance| HOST
    HOST --> RT
    RT -->|pull only| ECR
    RT -->|one parameter write| SSM
```

The boundaries that matter:

1. **Pull request → AWS.** There is none. PR jobs run with `contents: read` and
   never receive an OIDC token.
2. **Branch → publish.** Only `refs/heads/main` can assume the publisher or
   scanner role.
3. **Environment → deploy.** Only the approved `staging` environment can assume
   the deployer role. The trust policy names
   `repo:OWNER/REPO:environment:staging`, not a branch.
4. **CI → host.** CI cannot run arbitrary shell. One SSM document accepts one
   release SHA and digest-pinned image references, and invokes one root-owned
   script.
5. **Host → registry.** The instance role can pull project images but cannot
   push.

## Release state machine

```mermaid
stateDiagram-v2
    [*] --> Built: build-image (push=false)
    Built --> Published: build-image (push=true, SHA tag)
    Published --> Scanned: scan-release passes
    Published --> Rejected: scan-release fails
    Scanned --> Manifested: release-manifest writes /releases/SHA
    Manifested --> Latest: SHA == branch tip
    Latest --> Deployed: approved deploy (normal)
    Deployed --> Deployed: deploy same SHA (idempotent no-op)
    Deployed --> RolledBack: allow_previous_release + reason
    RolledBack --> Deployed: deploy forward again
```

A release can be built and scanned without ever becoming `latest`: the tip can
move while a run is in flight. `latest` is only updated when the release SHA
equals the branch tip fetched explicitly at manifest time.

## Build and publish sequence

```mermaid
sequenceDiagram
    participant Dev as Developer
    participant CI as ci.yml
    participant B as build-image / publish-image
    participant E as ECR
    participant S as SSM

    Dev->>CI: push to main
    CI->>CI: config, lint, typecheck, unit + integration tests
    CI->>B: service=api, push=true, image_tag=SHA
    B->>B: build once, smoke test exact digest, provenance + SBOM
    B->>E: push image:SHA (immutable)
    B-->>CI: digest
    CI->>CI: scan-release pulls digest, Trivy gate
    CI->>S: put /releases/SHA with digests + scan status
    alt SHA is branch tip
        CI->>S: put /staging/latest = SHA
    end
```

The build is skipped when the immutable tag already exists; the existing digest
is reused and the smoke test still runs against that digest. A re-run is safe
and never tests a stale local build.

## Deploy and verify sequence

```mermaid
sequenceDiagram
    participant Op as Operator
    participant D as deploy-staging.yml
    participant S as SSM
    participant E as ECR
    participant H as Host script
    participant A as API

    Op->>D: dispatch commit_sha + approval
    D->>D: verify ref, SHA format, existence, ancestry
    D->>S: read /releases/SHA
    D->>E: describe images and compare every digest
    D->>S: read latest and last-deployed
    D->>D: apply selection rules
    D->>S: send-command (document version pinned)
    S->>H: exec fixed script with validated parameters
    H->>E: pull digests and verify OCI revision labels
    H->>H: stop app, run migrations once, recreate
    H->>A: GET /healthz, /api/version
    H->>H: GET web /, /config.js, meta build SHA
    H->>S: put last-deployed-sha
    H-->>D: stable key=value evidence
    D->>S: read last-deployed-sha (must equal release)
    D->>D: verify evidence independently and summarise
```

The host is not trusted to have verified itself: the workflow parses the
stable stdout keys and compares them with the release it resolved from SSM.

## Why each failure mode is blocked

| Failure mode | Control |
|---|---|
| Ancestor-only deployment | A published manifest is required; the manifest is only written after publication and scanning. |
| Duplicated build recipes | PR and release paths call the same composite build action and Dockerfiles; only the permission wrapper differs. |
| Rebuild on deploy | The deploy workflow has no build step and sends digests. The host pulls those digests. |
| Build-time secrets | Only identity is baked. Public config is generated at container start; application secrets live in the host env file. |
| Unverifiable deployment | The SHA is baked into both images, exposed by `/api/version` and `meta[name=app-build]`/`config.js`, verified by the host, and re-verified by the workflow. |

## Repository state is not host state

CI never copies `ops/deploy.sh` or the compose file to the host. Installing a new
host script or compose file is a separate, reviewed operator action
(`docs/operations.md`). A pipeline run cannot change host behavior by changing a
file in the repository.

## Data contracts

The release manifest written by CI:

```json
{
  "schema": 1,
  "project": "gatehouse",
  "sha": "0123456789abcdef0123456789abcdef01234567",
  "ref": "refs/heads/main",
  "run_id": "1234567890",
  "run_attempt": "1",
  "created_at": "2026-01-01T00:00:00Z",
  "images": {
    "api": {
      "repository": "gatehouse/api",
      "tag": "0123456789abcdef0123456789abcdef01234567",
      "digest": "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    },
    "web": {
      "repository": "gatehouse/web",
      "tag": "0123456789abcdef0123456789abcdef01234567",
      "digest": "sha256:abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"
    }
  },
  "scan": { "status": "passed", "report_artifact": "release-scan-0123456789abcdef0123456789abcdef01234567" }
}
```

Rules: relative repository names only; no account ID, registry host, or secret.
The workflow reconstructs the pull reference from `AWS_ACCOUNT_ID` and
`AWS_REGION`. The sample shows a 40-character SHA-1 repository; a SHA-256
repository uses 64-character commit SHAs, and every release validator accepts
either form.

The host record written to `/opt/<slug>/release.json`:

```json
{
  "schema": 1,
  "release_sha": "0123456789abcdef0123456789abcdef01234567",
  "images": {
    "api": "sha256:0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef",
    "web": "sha256:abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789"
  },
  "version": { "sha": "0123456789abcdef0123456789abcdef01234567", "build_time": "2026-01-01T00:00:00Z" },
  "web": { "build_sha": "0123456789abcdef0123456789abcdef01234567", "meta_sha": "0123456789abcdef0123456789abcdef01234567" },
  "scan_status": "passed",
  "previous_release_sha": "unknown",
  "action": "recreate",
  "migration_step_completed": true,
  "recorded_at": "2026-01-01T00:05:00Z"
}
```

Rules: digests only, no registry host; written atomically, mode `0644`, owned by
root. The root-only state file `/var/lib/<slug>-deploy/current-release.env`
keeps the full references needed for the next deploy.

The host's stable stdout protocol is:

```text
release_sha=<sha>
action=recreate|noop
version_sha=<sha>
version_build_time=<ISO-8601>
web_build_sha=<sha>
web_meta_sha=<sha>
scan_status=passed|not-recorded
migration_step_completed=true|false
```

The workflow parses these exact keys; changing one is a coordinated change to
`ops/deploy.sh`, `deploy-staging.yml`, and this document.
