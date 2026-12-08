# Security

This document is the reviewer's path through the security model. The deeper
asset/adversary analysis is in `docs/review/threat-model.md`.

## Credentials

There are no long-lived AWS access keys, no SSH key material, no application
secret in GitHub, and no secret in an image layer. There are exactly two kinds
of credentials:

1. **Short-lived OIDC tokens** minted by GitHub Actions for a specific
   repository, branch or environment. The AWS roles trust one exact subject.
2. **The EC2 instance profile**, which the host uses to pull images and report
   one deployment parameter.

Application secrets live in `/opt/gatehouse/.env.staging`, root-owned, mode
`0600`. The deploy script preserves the file and rewrites only `API_IMAGE` and
`WEB_IMAGE`. The recovery module uses `/etc/gatehouse/backup.env`, also root
owned and `0600`.

## Four identities

| Role | Trusted subject | Can | Cannot |
|---|---|---|---|
| `GatehousePublisher` | `repo:OWNER/REPO:ref:refs/heads/main` | Push/pull project images, describe images, write release parameters and `latest` | Send SSM commands, read application secrets, write the deployed record |
| `GatehouseScanner` | `repo:OWNER/REPO:ref:refs/heads/main` | Pull project images, read release manifests and `last-deployed-sha` | Push images, write any parameter, deploy |
| `GatehouseDeployer` | `repo:OWNER/REPO:environment:staging` | Describe images, read release parameters, send one SSM command to one instance | Pull/push images, write parameters, run another SSM document |
| `GatehouseRuntime` | `ec2.amazonaws.com` | Pull project images, SSM managed instance, write `last-deployed-sha`, optional recovery policy | Push images, change releases or other parameters |

The deployer is only reachable through the `staging` environment, so approval is
not a UI convention: the role cannot be assumed without it.

### Wildcard resources and why

| Wildcard | Role | Reason |
|---|---|---|
| `ecr:GetAuthorizationToken` on `*` | Publisher, Scanner, Runtime | The ECR authorization token is a registry-scoped API. AWS does not support resource scoping for it. |
| `ssm:GetCommandInvocation` on `*` | Deployer | The command ID is generated at send time, so the invocation cannot be known in advance. SendCommand itself is scoped to one document and one instance. |
| `cloudwatch:PutMetricData` on `*` | Runtime recovery policy | CloudWatch does not support resource ARNs for this action. A `cloudwatch:namespace` condition restricts it to `Gatehouse/Backup`. |

Everything else is scoped: project ECR repository ARNs, exact SSM parameter
paths, the exact instance, the exact SSM document, the exact S3 prefix, the
exact KMS key, and the exact SNS topic.

## OIDC rules that matter

- The subject is `repo:OWNER/REPO:ref:refs/heads/main`, not a
  `https://github.com/...` URL.
- The deploy subject is `repo:OWNER/REPO:environment:staging`, not a branch ref.
- Branch names with slashes must match exactly; the template takes the branch as
  a parameter.
- The audience is `sts.amazonaws.com` for all roles.
- The workflow asserts the caller account with `aws sts get-caller-identity` in
  addition to the role-scoped ARN. The pinned credentials action version does
  not support `allowed-account-ids`, so the explicit assertion is the defense
  against a misconfigured role ARN.
- `mask-aws-account-id: true` is on every credentials/login action.
- Scheduled workflows run from the default branch. If a fork makes a different
  branch the default, give the scanner its own environment and change its trust
  subject to that environment; otherwise the scanner gets an opaque
  `AccessDenied`. This project's default branch is `main`.

## No AWS on pull requests

PR jobs run with `permissions: contents: read` and call `build-image.yml`,
which contains no OIDC job at all. Publication is the separate
`publish-image.yml`, called only by release jobs that grant `id-token: write`.
GitHub statically validates a called workflow's permission requests, so a pull
request cannot even call a wrapper that contains an `id-token` job. A pull
request cannot assume any role. The `build-image` composite action never
configures credentials unless `push` is true.

## Secret handling

- Only `deploy/env/*.example` files are committed, and they contain obvious
  placeholders.
- `.env`, `.env.*` (except examples), private keys, and the build prompt are
  ignored.
- The platform config validator rejects `AKIA`/`ASIA` access key IDs, private
  key blocks, ARNs, 12-digit account IDs, GitHub tokens, API tokens, Slack
  tokens, emails, and password assignments.
- The release manifest and host record contain no account ID or registry host.
- Logs avoid printing the registry host where possible; values are masked.
- The host deploy script removes its ECR login token on exit and never leaves a
  registry credential on disk.
- CI runs gitleaks over the working tree and full history with a pinned binary
  checksum. The allowlist contains only synthetic test vectors and example
  files, not real-looking secrets.

## Image supply chain

- Multi-stage Dockerfiles with digest-pinned base images. The tag is recorded in
  a comment beside the digest so a human can read it.
- Non-root runtime users. The web image installs a file capability so the
  unprivileged Nginx user can bind port 80, then removes the capability tool.
- Public runtime configuration is generated at container start; the web image
  contains no API URL or feature flag.
- OCI labels carry the revision, source, version, created time, and license.
- Published images carry BuildKit provenance (`mode=max`) and an SBOM.
- Deployment consumes digests, not tags; the host verifies the OCI revision
  label before stopping anything.
- Trivy CRITICAL/HIGH gates the release path. The scheduled scan is
  informational and reconciles findings into one issue per subject.

## Action pinning policy

Third-party actions are pinned to a full commit SHA with a comment naming the
version. First-party `actions/*` are also pinned by SHA in this repository;
that is stricter than necessary and means Dependabot updates action pins as
normal dependency updates. A new action must be pinned in the same change that
introduces it. Docker base images are pinned by digest; `latest` is forbidden.

## Residual risks

- **Account compromise.** A compromised AWS administrator can do anything. This
  design reduces the blast radius of a compromised repository, not of the
  account.
- **GitHub compromise or a malicious maintainer.** A maintainer who can edit
  `main` and approve the environment can deploy code. Required reviewers and
  branch protection reduce accidental and single-actor risk; they are not a
  defense against a colluding administrator.
- **Dependency compromise.** Lockfiles and digests pin known inputs, and Trivy
  watches them, but a malicious new package version can still pass a scan.
- **Host compromise.** Root on the instance can read application secrets and
  the instance role's credentials. The role is deliberately narrow but not
  powerless.
- **No runtime WAF or rate limiting.** The app is unauthenticated and reachable
  only through SSM forwarding in the reference design; a fork exposing it
  publicly needs those controls.
- **The demo application has no authentication or tenant isolation.** It is not
  a product.

## Self-review exception

With a single maintainer, GitHub cannot require a second person. Enabling
required reviewers with self-review is acceptable only when documented here and
when the environment's branch restriction and administrator-bypass settings are
still enforced. With two or more maintainers, enable "prevent self-review".
