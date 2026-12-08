# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [1.0.2] - 2026-12-08

### Fixed

- Hardened both runtime images against the fixed CRITICAL/HIGH findings that
  blocked the release scan: apply current Debian/Alpine security updates in the
  runtime stage, remove the unused `npm`/`corepack` toolchain from the API
  runtime image, and move the web runtime to `nginx:1.31.0-alpine`. The images
  still build from digest-pinned base images and pass the smoke tests.
- Publication now skips cleanly when `AWS_PUBLISH_ROLE_ARN`, `AWS_ACCOUNT_ID`,
  or `AWS_REGION` are not configured yet. Removed the unsupported
  `allowed-account-ids` input from the pinned credentials action; the explicit
  STS account assertion remains.

## [1.0.1] - 2026-12-08

### Fixed

- Split the reusable image workflow into a no-OIDC validation wrapper
  (`build-image.yml`) and an OIDC publication wrapper (`publish-image.yml`).
  GitHub statically validates permission requests in called workflows, even for
  jobs that would be skipped, so the previous single workflow caused every pull
  request run to fail at startup with
  `The nested job 'publish' is requesting 'id-token: write', but is only allowed 'id-token: none'.`
- Documented the two-wrapper decision in ADR 0005 and the structural checks.

## [1.0.0] - 2026-12-07

### Added

- Repository skeleton, reusability contract (`platform.config.yaml`), and a
  strict validator with tests.
- Demo API (Fastify, TypeScript, PostgreSQL, Drizzle), worker, scheduler, and
  Drizzle migrations.
- Demo web shell (Vite, React, Nginx) with build-time identity and runtime
  public configuration generated at container start.
- Local Docker Compose stack, Makefile, and local verification script.
- Apache-2.0 license, contribution guide, security policy, and code of conduct.
- CI workflow: configuration validation, API and web quality gates, compose
  validation, and pull-request image builds with smoke tests and a blocking
  Trivy scan.
- One reusable image-build workflow backed by one composite build recipe, with
  permission-separated validation and publish jobs, OCI provenance and SBOM on
  publication, and reproducibility hash artifacts.
- CloudFormation for private immutable ECR repositories, the GitHub OIDC
  provider, and the publisher, scanner, and deployer roles.
- A separate runtime role and instance profile with pull-only ECR access and a
  single writable deployment parameter.
- Published-digest scanning with SARIF artifacts and a blocking CRITICAL/HIGH
  gate, plus the validated release manifest written to SSM Parameter Store and
  the explicit release-branch tip check for `/staging/latest`.
- Idempotent infrastructure teardown script in dependency order.
- Host bootstrap that installs Docker Engine with the Compose plugin, AWS CLI
  v2, jq, and PyYAML; creates host directories; installs the compose file and
  the fixed root-owned deploy script; and verifies the instance identity.
- A restricted SSM Command document with one release SHA parameter, one
  digest-pattern image parameter per service, `ENV_VAR` interpolation, a Linux
  precondition, and one fixed host script invocation; a registration script
  that renders, updates, versions, and prints the required config pin.
- The approval-gated deploy workflow: ref, SHA, and ancestry validation;
  manifest resolution and ECR digest verification; strict selection rules;
  restricted SSM invocation; invocation polling; independent verification of
  host identity evidence and the deployment record; and a verified summary.
- The host deploy script: digest pulls with OCI revision verification, a
  candidate environment file, an idempotent no-op path, one-shot migrations,
  service recreation and health checks, smoke tests, build-identity proof, the
  release record, and failure semantics with pre-migration rollback only.
- Scheduled security scanning over deployed digests, upstream base tags, and
  lockfiles, with drift classification, normalized findings, per-subject issue
  lifecycle, dry-run mode, and unit tests that need no Docker, AWS, Trivy, or
  network.
- A reproducibility workflow that runs two independent cold builds and diffs
  the hashed application files.
- Optional recovery stack: customer-managed rotating KMS key, private versioned
  SSE-KMS S3 bucket with a key-enforcing bucket policy, SNS alerts, the narrow
  runtime capture policy, and freshness/capture-failure alarms.
- Recovery scripts for capture, off-site upload and verification, freshness
  monitoring, and an isolated restore test, plus hardened systemd services and
  timers installed by bootstrap.

[1.0.2]: https://github.com/OWNER/REPO/releases/tag/v1.0.2
[1.0.1]: https://github.com/OWNER/REPO/releases/tag/v1.0.1
[1.0.0]: https://github.com/OWNER/REPO/releases/tag/v1.0.0
