# Contributing to Gatehouse

Thanks for taking the time to look at this project. It is a reference
implementation, so clarity and evidence matter more than feature count.

## Before you start

- Read `docs/architecture.md` and `docs/review/tradeoffs.md` so a change fits the
  design instead of bypassing it.
- For anything that changes the deployment path, open an issue first. The
  build → publish → approve → deploy contract is deliberately narrow.
- Do not include real account IDs, ARNs, domains, email addresses, logs from a
  real environment, or secrets of any kind. Use the placeholders in
  `docs/reuse-checklist.md`.

## Local workflow

```bash
npm ci --prefix apps/api
npm ci --prefix apps/web
python3 -m pip install -r requirements-dev.txt
./scripts/verify-local.sh
```

`make up` starts the full stack at http://127.0.0.1:8080 when Docker is
available. `make test` runs unit tests; `make lint` runs linters and
type-checkers.

## What a pull request must contain

1. A short explanation of the failure mode it prevents or the behavior it
   changes. "Improves pipeline" is not enough.
2. Tests for changed logic. A workflow change needs the negative test from
   `docs/verification.md` updated or a new one.
3. Documentation or an ADR in the same change when behavior, a contract, or a
   tradeoff changes.
4. A Conventional Commit subject. One milestone or one coherent change per
   branch.
5. No new `@ts-ignore`, skipped test, disabled lint rule, or uncommented
   wildcard IAM resource. If a suppression is truly required, explain it in the
   same diff.

## Review checklist for maintainers

- Does the change keep exactly one image-build recipe?
- Can the deploy path still avoid rebuilding, AWS credentials on pull requests,
  and tag-based deployment?
- Is every new IAM action scoped and justified?
- Are new files free of secrets and account-specific values?
- Do the docs still describe what the code does?

## Commit messages

Use Conventional Commits: `feat:`, `fix:`, `docs:`, `test:`, `chore:`,
`refactor:`, `ci:`. Examples:

```text
feat(deploy): verify host identity evidence before writing the record
fix(scan): close no issue when the Trivy report is unparsable
docs(adr): record why deploy is manual
```

## Code of conduct

Participation is covered by `CODE_OF_CONDUCT.md`. Be direct about the work and
generous with the person.
