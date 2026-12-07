# Security policy

## Reporting a vulnerability

Please do not open a public issue for a security problem. Use GitHub's private
vulnerability reporting on this repository (Security → Advisories → Report a
vulnerability), or contact the repository maintainers privately. Include:

- the affected file or workflow;
- a reproduction that does not require real credentials;
- the impact you believe it has (for example: "any pull request can assume the
  publish role").

You should receive an acknowledgement within 5 working days. This is a
reference project maintained on a best-effort basis, not a commercial product.

## Supported versions

The `main` branch is the supported version. Tagged releases receive fixes when
the vulnerability affects the documented architecture.

## What is in scope

- Workflow logic that could let an unapproved commit deploy.
- IAM trust or permission scopes that are broader than documented.
- Secret leakage into images, logs, artifacts, or the repository.
- Digest or tag confusion in the build and deploy paths.
- The fixed SSM document / host script boundary.

## What is out of scope

- The demo application's business logic (it is synthetic, unauthenticated, and
  not a product).
- Vulnerabilities in dependencies that are already reported by the scheduled
  scan; open an issue through the normal scan lifecycle instead.
- Findings that require an operator to intentionally disable a documented
  control, such as enabling administrator bypass on the `staging` environment.
- Cost or denial-of-service observations on a reference deployment.

## Good practices this repository expects

- Never commit AWS keys, `.env` files, private keys, or account-specific ARNs.
- Use OIDC. Long-lived access keys are not supported.
- Report a leaked credential immediately; rotate it first, then tell us.
