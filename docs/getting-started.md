# Getting started

This is the shortest honest path from a fork to the first staging deployment.
It uses placeholders (`OWNER`, `REPO`, `<ACCOUNT_ID>`, `<REGION>`) — replace
them; never commit your real values. The reference design needs no domain and
creates no secret in GitHub.

## Prerequisites

On your workstation:

- Git, Node.js 22+, Python 3.11+ with pip, Docker with the Compose plugin.
- AWS CLI v2, authenticated to the target account with permission to create
  CloudFormation stacks, IAM roles, ECR repositories, and an EC2 instance.
- A GitHub repository you can push to and administer.

You do not need an existing VPC, domain, certificate, or SSH key. The reference
host is reached through SSM Session Manager.

## 1. Fork and verify locally

```bash
git clone https://github.com/OWNER/REPO.git gatehouse
cd gatehouse
npm ci --prefix apps/api
npm ci --prefix apps/web
python3 -m pip install -r requirements-dev.txt
./scripts/verify-local.sh
make up   # optional; http://127.0.0.1:8080
```

Expected: the verification script prints `Local verification passed.` and all
tests pass. `make up` ends with a healthy Compose stack.

## 2. Rewrite the project contract

```bash
./scripts/init.sh \
  --project gatehouse \
  --display-name Gatehouse \
  --owner OWNER \
  --repo REPO \
  --region <REGION> \
  --account-id <ACCOUNT_ID>
```

The script is idempotent, never calls AWS, and never writes a secret or an
account ID. It prints the exact GitHub repository and environment variables to
create. If you kept the default project name, the diff should be empty.

## 3. Create the ECR repositories

```bash
aws cloudformation deploy \
  --region <REGION> \
  --stack-name gatehouse-ecr \
  --template-file infra/ecr.yaml \
  --parameter-overrides \
      ProjectSlug=gatehouse \
      ApiRepositoryName=gatehouse/api \
      WebRepositoryName=gatehouse/web
```

Expected outputs:

```bash
aws cloudformation describe-stacks --region <REGION> \
  --stack-name gatehouse-ecr \
  --query 'Stacks[0].Outputs' --output table
```

You should see `ApiRepositoryUri`, `WebRepositoryUri`, and the registry host.

## 4. Create the runtime identity

```bash
aws cloudformation deploy \
  --region <REGION> \
  --stack-name gatehouse-runtime \
  --template-file infra/runtime-role.yaml \
  --parameter-overrides \
      ProjectSlug=gatehouse \
      DisplayName=Gatehouse \
      ApiRepositoryName=gatehouse/api \
      WebRepositoryName=gatehouse/web \
      ParameterPrefix=/gatehouse \
  --capabilities CAPABILITY_NAMED_IAM
```

Record `InstanceProfileName` from the stack outputs. The role can pull images,
use SSM, and write the deployment parameter. It cannot push an image.

## 5. Create the host

Launch one Ubuntu 24.04 LTS AMD64 instance (a `t3.small` is enough for the
demo) with:

- the `GatehouseRuntimeProfile` instance profile;
- an encrypted gp3 root volume (20–30 GiB);
- IMDSv2 required;
- termination protection enabled;
- a security group with **no inbound rules**; outbound 443 for Docker Hub, ECR,
  SSM, and GitHub;
- the SSM Agent present (Ubuntu cloud images include it).

Record the instance ID. You do not need an Elastic IP, a public SSH port, or a
key pair.

## 6. Create the GitHub OIDC roles

```bash
aws cloudformation deploy \
  --region <REGION> \
  --stack-name gatehouse-oidc \
  --template-file infra/github-oidc.yaml \
  --parameter-overrides \
      ProjectSlug=gatehouse \
      DisplayName=Gatehouse \
      GitHubOwner=OWNER \
      GitHubRepository=REPO \
      ReleaseBranch=main \
      EnvironmentName=staging \
      ApiRepositoryName=gatehouse/api \
      WebRepositoryName=gatehouse/web \
      ParameterPrefix=/gatehouse \
      SsmDocumentName=Gatehouse-DeployStaging \
      StagingInstanceId=i-0123456789abcdef0 \
  --capabilities CAPABILITY_NAMED_IAM
```

The template creates the OIDC provider if the account does not have one. If it
does, pass `CreateOIDCProvider=false ExistingOIDCProviderArn=arn:aws:iam::...`.

Expected outputs: `PublisherRoleArn`, `ScannerRoleArn`, `DeployerRoleArn`.

## 7. Bootstrap the host

On the instance (through SSM Session Manager, as a user with sudo):

```bash
sudo apt-get update && sudo apt-get install -y git
sudo git clone https://github.com/OWNER/REPO.git /root/gatehouse-src
cd /root/gatehouse-src
sudo ./infra/bootstrap-host.sh
```

Expected: Docker Engine and the Compose plugin, AWS CLI v2, jq, and PyYAML are
installed; `/opt/gatehouse`, `/etc/gatehouse`, `/var/lib/gatehouse-deploy`,
`/var/lib/gatehouse/files`, and `/var/backups/gatehouse` exist; the compose file
and `/usr/local/sbin/gatehouse-deploy` are installed; and
`aws sts get-caller-identity` succeeds.

Create the staging environment file. It is never committed:

```bash
sudo install -m 0600 -o root -g root /dev/null /opt/gatehouse/.env.staging
sudo editor /opt/gatehouse/.env.staging
```

Copy `deploy/env/.env.staging.example` and fill it in. Generate a password with
`openssl rand -base64 32`; `POSTGRES_PASSWORD` and the password inside
`DATABASE_URL` must match. Leave `API_IMAGE` and `WEB_IMAGE` as placeholders;
the deploy script rewrites them.

Validate:

```bash
sudo docker compose --env-file /opt/gatehouse/.env.staging \
  -f /opt/gatehouse/compose.staging.yaml config --quiet
```

## 8. Register the SSM document

From your workstation, in the repository:

```bash
./infra/ssm/register.sh --region <REGION> --account-id <ACCOUNT_ID>
```

Expected: `register: Gatehouse-DeployStaging is now at version N (default)` and
an action to set `aws.ssm_document_version` to `N` in `platform.config.yaml`.
Make that change in the same reviewed commit as the registration.

## 9. Configure GitHub

Repository variables (Settings → Secrets and variables → Actions → Variables):

| Variable | Value |
|---|---|
| `AWS_ACCOUNT_ID` | `<ACCOUNT_ID>` |
| `AWS_REGION` | `<REGION>` |
| `AWS_PUBLISH_ROLE_ARN` | `PublisherRoleArn` output |
| `AWS_SCAN_ROLE_ARN` | `ScannerRoleArn` output |

Create an environment named exactly `staging` and add environment variables:

| Variable | Value |
|---|---|
| `AWS_DEPLOY_ROLE_ARN` | `DeployerRoleArn` output |
| `AWS_REGION` | `<REGION>` |
| `STAGING_INSTANCE_ID` | the instance ID |
| `SSM_DOCUMENT_NAME` | `Gatehouse-DeployStaging` |

Enable required reviewers, restrict deployment branches to `main`, and disable
administrator bypass. `docs/deployment.md` is the exact settings checklist.

## 10. First release and deployment

```bash
git add .
git commit -m "chore: configure gatehouse for OWNER/REPO"
git push origin main
```

Expected in the Actions tab: a CI run on `main` that publishes two immutable
image tags, scans the published digests, and writes a release manifest. Open the
run summary and copy the release SHA.

Then run **Deploy staging** from the `main` branch with that SHA. Approve the
environment. Expected:

- the job shows `normal` selection;
- the host prints matching build SHA evidence for API and web;
- `last-deployed-sha` equals the release;
- the summary contains both digests and the SSM command ID.

Reach the app:

```bash
aws ssm start-session --target <instance-id> \
  --document-name AWS-StartPortForwardingSession \
  --parameters '{"portNumber":["8080"],"localPortNumber":["8080"]}'
```

Open http://127.0.0.1:8080. The build identity panel should show the same SHA as
the release.

## 11. Cleanup

Terminate the EC2 instance first, then:

```bash
./infra/teardown.sh --project gatehouse --region <REGION> \
  --account-id <ACCOUNT_ID> --confirm delete-gatehouse
```

The script prints the stacks it will delete and waits for each deletion. ECR
repositories are emptied on delete, so rollback by digest is no longer possible
after teardown. See `docs/operations.md` for what is intentionally not removed
(the instance is yours to terminate).

## If something fails

Start with `docs/troubleshooting.md`. The most common first-deploy failures are:
missing `AWS_DEPLOY_ROLE_ARN` in the environment, the release manifest not yet
published, a digest mismatch, or a missing host environment file. Each has an
exact symptom and fix in that document.
