# Gatehouse

[![CI](https://github.com/OWNER/REPO/actions/workflows/ci.yml/badge.svg)](https://github.com/OWNER/REPO/actions/workflows/ci.yml)
[![Security scan](https://github.com/OWNER/REPO/actions/workflows/security-scan.yml/badge.svg)](https://github.com/OWNER/REPO/actions/workflows/security-scan.yml)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

**A small, auditable reference for build-once, digest-pinned, approval-gated
delivery to a staging host on AWS.**

Gatehouse is a two-service demo application wrapped in a production-shaped
delivery platform: GitHub Actions for continuous integration and delivery (CI/CD),
Amazon Elastic Container Registry (ECR) for immutable artifacts, AWS Systems
Manager (SSM) Parameter Store for release state, SSM Send Command for a fixed
host channel, CloudFormation for infrastructure, and Docker Compose on a single
EC2 instance for the runtime. The demo app is deliberately replaceable; the
pipeline, boundaries, and documentation are the point.

> The badge and clone URLs contain `OWNER/REPO` on purpose. Replace them when
> you fork; the rest of the repository is ready to use.

```mermaid
flowchart LR
    subgraph PR["Pull request"]
        P1[Lint · type-check · test] --> P2[Compose check]
        P2 --> P3[Build both images]
        P3 --> P4[Smoke test]
        P4 --> P5[Trivy gate]
    end

    subgraph MAIN["Push to main"]
        M1[Same gates] --> M2[Build once]
        M2 --> M3[Push SHA tag + provenance + SBOM]
        M3 --> M4[Scan published digests]
        M4 --> M5[Write release manifest to SSM]
    end

    subgraph DEPLOY["Manual dispatch + staging approval"]
        D1[Validate ref · SHA · ancestry] --> D2[Resolve manifest]
        D2 --> D3[Verify digests against ECR]
        D3 --> D4[Select normal / idempotent / rollback]
        D4 --> D5[Send fixed SSM command]
        D5 --> D6[Host pulls digest · verifies label · migrates once]
        D6 --> D7[Recreate · health-check · prove build identity]
        D7 --> D8[Verify record · write summary]
    end

    M5 --> D1
```

## What this demonstrates

- **Build once, promote by digest.** The PR path and the release path execute
  the same composite build recipe and the same Dockerfiles.
- **Immutable SHA tags plus digest verification.** Deployments never use
  `latest`, and every manifest digest is checked against ECR before it is used.
- **OIDC-only cloud access.** Four separate AWS identities for publish, scan,
  deploy, and runtime; no long-lived AWS access key exists anywhere.
- **A fixed command surface.** CI can invoke exactly one SSM document, which can
  invoke exactly one root-owned host script with validated arguments.
- **Approval-gated deployment.** The `staging` GitHub environment is the
  security boundary; the role trust policy names that environment.
- **Evidence over assertion.** The host prints the build SHA it observed, and
  the workflow compares it with the manifest before writing a deployment
  record.
- **Two scan cadences.** A blocking release-path scan and an informational
  scheduled scan that reconciles findings into GitHub issues.
- **Recovery with verification.** Optional backup capture, off-host
  verification, freshness monitoring, and an isolated restore test.

## Quickstart

```bash
git clone https://github.com/OWNER/REPO.git gatehouse && cd gatehouse
npm ci --prefix apps/api && npm ci --prefix apps/web
python3 -m pip install -r requirements-dev.txt
make up
# open http://127.0.0.1:8080
```

`make up` builds both images, runs migrations, starts PostgreSQL, the API, a
worker, a scheduler, and Nginx, then waits for health checks. Only the web port
is published.

## Release flow

1. Open a pull request. Quality gates, a compose check, a non-pushing image
   build, a container smoke test, and a Trivy gate run with **no AWS access**.
2. Merge to `main`. The same gates run again; images are built once, pushed by
   commit SHA, and published with provenance and an SBOM.
3. The published digests are scanned. A release manifest is written to
   `/<slug>/releases/<sha>` in SSM Parameter Store.
4. Run **Deploy staging** from `main` and enter the release SHA. A required
   reviewer approves the environment.
5. The workflow verifies the manifest, the digests, and the selection rules,
   then sends one restricted SSM command to the host.
6. The host pulls by digest, verifies the OCI revision label, migrates once,
   recreates the stack, health-checks it, proves the running build SHA, and
   writes the deployment record. The workflow verifies that record before it
   reports success.

## What to change for your project

| Change | File or setting |
|---|---|
| Project name, branch, region, image repositories | `platform.config.yaml` (or run `scripts/init.sh`) |
| Application code | `apps/api`, `apps/web` |
| Account ID, role ARNs, instance ID, document name | GitHub repository and `staging` environment variables |
| AWS infrastructure | `infra/*.yaml`, `infra/ssm/` |
| Deploy script behavior | `ops/deploy.sh`, then a reviewed host update |
| Scan cadence, issue labels | `.github/workflows/security-scan.yml` |

`docs/reuse-checklist.md` is the full adoption procedure, including how to add a
third service and how to remove the demo.

## Security model

- **No long-lived cloud credentials.** GitHub Actions assumes short-lived roles
  through OIDC; the host uses an instance role.
- **Four identities.** Publisher, scanner, deployer, and runtime have separate
  permissions. The deployer is only available to the approved environment.
- **Digest-only deployment.** The deploy job consumes digests from a validated
  manifest and cannot rebuild.
- **No public application port.** The web container binds `127.0.0.1:8080`; use
  SSM Session Manager port forwarding to reach it.
- **Runtime configuration, not build-time secrets.** The same image runs locally
  and in staging; public configuration is generated at container start.

See `docs/review/threat-model.md` for assets, adversaries, residual risk, and
what this design deliberately does not protect against.

## Cost

Ballpark on-demand cost for the reference stack in one region. A budget with
forecast alerts is part of `infra/ecr.yaml`, but a budget is an alert, not a
hard cap. Verify current prices with the AWS calculator before adopting.

| Item | Assumption | Approx. monthly |
|---|---|---|
| EC2 `t3.small` | 730 hours, on-demand | $15 |
| EBS root volume | 20 GiB gp3, encrypted | $2 |
| ECR | two repositories, ~2 GiB, lifecycle-pruned | $1 |
| SSM Parameter Store | standard parameters, a few hundred calls | $0 |
| CloudWatch alarms and logs | recovery stack plus instance metrics | $1–3 |
| S3 and KMS (optional recovery) | a few GiB, one customer-managed key | $2–4 |
| **Total** | excluding data transfer and long retention | **≈ $21–25** |

## Limitations

- **Single host, no high availability.** An instance or AZ failure is an outage;
  there is no autoscaling group or multi-AZ database.
- **No public TLS or domain.** Access is through SSM port forwarding. Adding
  CloudFront or an ALB with ACM is left as an exercise.
- **Forward-only migrations.** A failed deploy after migration intentionally
  does not auto-roll back; see `docs/rollback.md`.
- **Unauthenticated demo app.** There is no login, rate limiting, or tenant
  isolation. Those are application concerns, not demonstrated here.
- **AWS-specific by design.** The portable seams are documented in
  `docs/review/tradeoffs.md`; this is not a multi-cloud abstraction.
- **Demonstration-grade recovery.** RPO/RTO numbers are documented, but this is
  not a certified disaster-recovery plan.

## Documentation

Start with `docs/learning-path.md` (guided tour), `docs/getting-started.md`
(fork to first deploy), and `docs/architecture.md` (the system). Reviewers
should read `docs/review/threat-model.md`, `docs/review/tradeoffs.md`, and
`docs/review/open-questions.md`. The negative-test procedures and structural
checks are in `docs/verification.md`; the full index is `docs/README.md`.

## License

Apache-2.0. See `LICENSE`.
