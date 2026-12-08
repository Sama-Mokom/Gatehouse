# Tradeoffs

The design is a set of explicit bets. Each section states the alternative that
was rejected and why. If you disagree with a bet, the ADR that records it is the
place to argue.

## EC2 + Docker Compose vs ECS, EKS, or a PaaS

**Chosen:** one Ubuntu instance running Compose. It makes migrations, volume
ownership, health checks, and the "stop, migrate, recreate" sequence visible in
a shell script a beginner can read.

**Rejected:** ECS or EKS would remove host maintenance but hide the deployment
sequence behind a control plane and require a cluster, task definitions, and
networking. Kubernetes would be more impressive and much less legible; the
project explicitly does not add it.

**Cost:** no high availability, no autoscaling, manual host patching. A fork
with availability requirements should move the workload to ECS with a managed
database and keep the digest/manifest identity contract.

## SSM Parameter Store vs a dedicated release registry

**Chosen:** SSM parameters store a small manifest and two ordering values. It is
already required for Send Command and the runtime role, so adding an artifact
registry would add a service and an identity for a few kilobytes.

**Rejected:** A release registry or an OCI artifact with a custom media type is
a better answer at scale (versioning, replication, audit). For a single account
and one environment, it is more infrastructure than the contract needs.

**Cost:** 4 KiB per standard parameter, eventual consistency around writes, and
no built-in retention. The manifest is small and the workflow waits for read-
after-write behavior through the deploy dispatch.

## Manual deploy vs automatic deployment

**Chosen:** manual dispatch with an environment approval. It makes the release
SHA an explicit human input and gives the deployer role a real gate.

**Rejected:** auto-deploy on merge is faster but erases the decision point and
makes rollback the only brake. A "promote" label is action-at-a-distance.

**Cost:** a human is in the loop for every deploy, including a no-op. This is a
staging reference; the tradeoff would differ for a high-frequency service.

## Digest pinning vs freshness

**Chosen:** pin every base image by digest, pin every release image by digest,
and let Dependabot/Trivy propose updates. The artifact is immutable and the
tested bytes are the deployed bytes.

**Rejected:** floating tags get security updates automatically but make builds
nondeterministic and permit an untested change between build and deploy.

**Cost:** someone must merge base-image update PRs, and a stale digest is a known
vulnerability. The scheduled base-tag scan exists to make staleness visible.

## No automatic rollback after migration

**Chosen:** stop, record, and require a human after a completed migration.

**Rejected:** automatic image rollback is the conventional answer and is wrong
when the schema has moved forward. The visible outage is the lesser harm.

**Cost:** a failed post-migration deploy can page someone and leave staging down.
The manual recovery commands are in `docs/rollback.md`.

## One instance

**Chosen:** a single small instance, one database volume. It is cheap, easy to
reason about, and sufficient to demonstrate the delivery contract.

**Rejected:** an ASG, multi-AZ RDS, or blue/green would improve availability but
add resources and failure modes that distract from the identity contract.

**Cost:** an instance or AZ failure is an outage. There is no zero-downtime
claim anywhere in this repository.

## Issue-based alerting

**Chosen:** one GitHub issue per subject (digest, base tag, lockfile), with a
fingerprint/context marker and a bounded lifecycle.

**Rejected:** one issue per finding creates noise and a wall of duplicates. A
chat webhook is faster but less durable and harder to reconcile.

**Cost:** a digest issue is less actionable than a package-level issue; the
body contains the finding table. Closing is automated, which can surprise
someone who uses issue state as a personal to-do list.

## One build recipe, two permission wrappers

**Chosen:** one composite recipe (`.github/actions/build-image`), with a
validation wrapper (`build-image.yml`, no OIDC job) and a publication wrapper
(`publish-image.yml`, the only workflow that requests `id-token: write`).

**Rejected:** a single reusable workflow containing both jobs. GitHub validates
permission requests statically even for skipped jobs, so a pull request calling
it fails at startup with `The nested job 'publish' is requesting 'id-token:
write', but is only allowed 'id-token: none'`. Granting `id-token: write` to
every PR caller would make the call valid but gives pull requests a cloud
identity they do not need.

**Cost:** two thin wrapper files. The recipe, smoke tests, and scan
configuration remain single-sourced in the composite action.

## CloudFormation only

**Chosen:** one infrastructure language, no state bucket, readable IAM inline.

**Rejected:** Terraform is a fine fork, but mixing both in one reference would
create two state stories and two review vocabularies.

## AWS-specific, with documented seams

The implementation is deliberately AWS-specific. The portable seams are:

1. **An OCI-compatible registry** in place of ECR.
2. **A durable key-value store** in place of SSM Parameter Store for release
   state.
3. **An OIDC-capable CI system** in place of GitHub Actions.
4. **A fixed, authenticated command channel** in place of SSM Send Command.

Those are seams, not an abstraction layer. Do not add a `CloudProvider`
interface; it would be a fiction that hides the exact controls that make the
design reviewable.

## A second environment is a copy

Adding production is not an abstraction. Duplicate the GitHub environment, the
deploy workflow, the SSM parameter prefix, the SSM document, the stack names, and
the host, then get it working end to end. Only then consider a shared
multi-environment workflow. This keeps the trust subjects and the fixed host
channel explicit for each environment.

## What was rejected as scope creep

- Kubernetes, a service mesh, a chaos suite, or multi-cloud abstraction.
- A UI for deployments. The Actions tab and the summary are the UI.
- Automatic database failover or point-in-time recovery. The recovery module is
  a demonstration, not an RDS replacement.
- A custom vulnerability database or scanner. Trivy is boring and sufficient.
