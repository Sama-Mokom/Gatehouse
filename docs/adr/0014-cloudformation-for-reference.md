# ADR 0014: CloudFormation for the reference implementation

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

The infrastructure is deliberately small: ECR repositories, IAM roles, an
instance profile, a backup bucket/key/topic, and a few alarms. The choice of
tooling should make the security boundaries readable and the teardown honest,
not demonstrate a framework.

## Decision

Use CloudFormation YAML for everything. Parameterize account-specific and
environment-specific values. Emit outputs that map directly to the GitHub
variables and the host environment file. Do not mix Terraform and
CloudFormation in one reference implementation.

## Consequences

- Reviewers can read intrinsic functions and IAM policy documents in one file.
- No state bucket, provider lock, or local state file is created.
- CloudFormation is AWS-specific; portability seams are documented instead of
  abstracted.
- Template changes are validated with `cfn-lint` in review.

## Alternatives considered

- **Terraform.** Excellent, and would be a reasonable fork. Mixing both would
  double the surface and the state story.
- **AWS CDK.** More code and a build step for a small stack; harder to audit
  IAM inline.
- **Manual console setup.** Not reviewable and not reproducible.
