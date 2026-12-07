#!/usr/bin/env bash
# Adapt this reference project to another project name, GitHub repository, and
# AWS region/account. Idempotent, never calls AWS, and never writes a secret or
# an account ID to disk.
#
#   ./scripts/init.sh \
#     --project gatehouse --display-name Gatehouse \
#     --owner OWNER --repo REPO \
#     --region eu-west-1 --account-id 123456789012
#
# Re-running with the same values changes nothing.
set -Eeuo pipefail
umask 022

cd "$(dirname "${BASH_SOURCE[0]}")/.."

usage() {
    cat <<'EOF'
Usage: scripts/init.sh [options]

  --project SLUG          lowercase, letters and digits only (default: gatehouse)
  --display-name NAME     human name used in the SSM document (default: Gatehouse)
  --branch BRANCH         release branch (default: main)
  --owner OWNER           GitHub owner, used only for printed instructions
  --repo REPO             GitHub repository name, used only for printed instructions
  --region REGION         AWS region written to platform.config.yaml
  --account-id ID         12-digit AWS account ID, printed but never written
  --dry-run               show what would change without writing
  --yes                   do not prompt; use flags and defaults

No secret is accepted or stored. Account-specific values belong in GitHub
repository/environment variables.
EOF
}

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

PROJECT="gatehouse"
DISPLAY_NAME="Gatehouse"
BRANCH="main"
OWNER="${OWNER:-OWNER}"
REPO="${REPO:-REPO}"
REGION=""
ACCOUNT_ID=""
DRY_RUN="false"
ASSUME_YES="false"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --project) PROJECT="${2:-}"; shift 2 ;;
        --display-name) DISPLAY_NAME="${2:-}"; shift 2 ;;
        --branch) BRANCH="${2:-}"; shift 2 ;;
        --owner) OWNER="${2:-}"; shift 2 ;;
        --repo) REPO="${2:-}"; shift 2 ;;
        --region) REGION="${2:-}"; shift 2 ;;
        --account-id) ACCOUNT_ID="${2:-}"; shift 2 ;;
        --dry-run) DRY_RUN="true"; shift ;;
        --yes|-y) ASSUME_YES="true"; shift ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument: $1 (try --help)" ;;
    esac
done

# Reject anything that looks like a credential early, before it can reach a
# shell history file or a template.
for value in "$PROJECT" "$DISPLAY_NAME" "$BRANCH" "$OWNER" "$REPO" "$REGION" "$ACCOUNT_ID"; do
    case "$value" in
        AKIA*|ASIA*|*BEGIN*PRIVATE*KEY*|ghp_*|gho_*|sk-*)
            die "input looks like a credential; use GitHub variables, never a secret flag" ;;
        *@*)
            die "input looks like an email address; this project does not store emails" ;;
    esac
done

[[ "$PROJECT" =~ ^[a-z][a-z0-9]*$ ]] || die "--project must be lowercase letters and digits (e.g. gatehouse)"
[[ "$DISPLAY_NAME" =~ ^[A-Za-z][A-Za-z0-9-]*$ ]] || die "--display-name must be letters, digits, and hyphens"
[[ "$BRANCH" =~ ^[A-Za-z0-9][A-Za-z0-9._/-]*$ ]] || die "--branch is not a valid branch name"
[[ "$OWNER" =~ ^[A-Za-z0-9_.-]+$ ]] || die "--owner contains invalid characters"
[[ "$REPO" =~ ^[A-Za-z0-9_.-]+$ ]] || die "--repo contains invalid characters"

if [ -z "$REGION" ]; then
    REGION="$(awk '/^  region:/ {print $2; exit}' platform.config.yaml)"
fi
[[ "$REGION" =~ ^[a-z]{2}(-[a-z]+)+-[0-9]+$ ]] || die "--region must look like eu-west-1"

if [ -n "$ACCOUNT_ID" ] && [[ ! "$ACCOUNT_ID" =~ ^[0-9]{12}$ ]]; then
    die "--account-id must be exactly 12 digits"
fi

if [ "$ASSUME_YES" != "true" ] && [ -t 0 ]; then
    printf 'Project slug [%s]: ' "$PROJECT"
    read -r answer && [ -n "$answer" ] && PROJECT="$answer"
    printf 'Display name [%s]: ' "$DISPLAY_NAME"
    read -r answer && [ -n "$answer" ] && DISPLAY_NAME="$answer"
    printf 'GitHub owner [%s]: ' "$OWNER"
    read -r answer && [ -n "$answer" ] && OWNER="$answer"
    printf 'GitHub repo [%s]: ' "$REPO"
    read -r answer && [ -n "$answer" ] && REPO="$answer"
    printf 'AWS region [%s]: ' "$REGION"
    read -r answer && [ -n "$answer" ] && REGION="$answer"
    printf 'AWS account ID (12 digits, not written to disk) [%s]: ' "${ACCOUNT_ID:-<ACCOUNT_ID>}"
    read -r answer && [ -n "$answer" ] && ACCOUNT_ID="$answer"
fi

[[ "$PROJECT" =~ ^[a-z][a-z0-9]*$ ]] || die "invalid project slug: $PROJECT"
[[ "$DISPLAY_NAME" =~ ^[A-Za-z][A-Za-z0-9-]*$ ]] || die "invalid display name: $DISPLAY_NAME"
[[ "$REGION" =~ ^[a-z]{2}(-[a-z]+)+-[0-9]+$ ]] || die "invalid region: $REGION"
if [ -n "$ACCOUNT_ID" ] && [[ ! "$ACCOUNT_ID" =~ ^[0-9]{12}$ ]]; then
    die "invalid account ID: expected 12 digits"
fi

PARAMETER_PREFIX="/${PROJECT}"
SSM_DOCUMENT="${DISPLAY_NAME}-DeployStaging"

if command -v python3 >/dev/null 2>&1; then
    PYTHON=python3
elif command -v python >/dev/null 2>&1; then
    PYTHON=python
else
    die "python3 (or python) is required"
fi

printf '\n==> Updating platform.config.yaml, compose project names, and infra placeholders\n'
printf '    project: %s\n    display name: %s\n    region: %s\n    branch: %s\n' \
    "$PROJECT" "$DISPLAY_NAME" "$REGION" "$BRANCH"

PROJECT="$PROJECT" DISPLAY_NAME="$DISPLAY_NAME" BRANCH="$BRANCH" \
REGION="$REGION" PARAMETER_PREFIX="$PARAMETER_PREFIX" SSM_DOCUMENT="$SSM_DOCUMENT" \
OWNER="$OWNER" REPO="$REPO" DRY_RUN="$DRY_RUN" \
"$PYTHON" - <<'PY'
import os
import re
import sys
from pathlib import Path

slug = os.environ["PROJECT"]
display = os.environ["DISPLAY_NAME"]
branch = os.environ["BRANCH"]
region = os.environ["REGION"]
prefix = os.environ["PARAMETER_PREFIX"]
document = os.environ["SSM_DOCUMENT"]
owner = os.environ["OWNER"]
repo = os.environ["REPO"]
dry_run = os.environ["DRY_RUN"] == "true"

changed: list[str] = []


def write(path: Path, text: str) -> None:
    if path.read_text(encoding="utf-8") == text:
        return
    changed.append(str(path))
    if not dry_run:
        path.write_text(text, encoding="utf-8")


def set_scalar(text: str, key: str, value: str, indent: int = 2) -> str:
    pattern = re.compile(rf"(?m)^([ ]{{{indent}}}{re.escape(key)}: )\S+")
    return pattern.sub(lambda match: match.group(1) + value, text, count=1)


config = Path("platform.config.yaml")
text = config.read_text(encoding="utf-8")
text = set_scalar(text, "slug", slug)
text = set_scalar(text, "display_name", display)
text = set_scalar(text, "release_branch", branch)
text = set_scalar(text, "region", region)
text = set_scalar(text, "parameter_prefix", prefix)
text = set_scalar(text, "ssm_document", document)
text = re.sub(
    r"(?m)^(    repository: )[a-z0-9]+/(api|web)$",
    lambda match: f"{match.group(1)}{slug}/{match.group(2)}",
    text,
)
write(config, text)

for compose_path, suffix in (
    (Path("deploy/compose.local.yaml"), "local"),
    (Path("deploy/compose.staging.yaml"), "staging"),
):
    compose = compose_path.read_text(encoding="utf-8")
    compose = re.sub(r"(?m)^name: .*$", f"name: {slug}-{suffix}", compose, count=1)
    compose = compose.replace("gatehouse/api:local", f"{slug}/api:local")
    compose = compose.replace("gatehouse/web:local", f"{slug}/web:local")
    write(compose_path, compose)

placeholder_values = {
    "<PROJECT_SLUG>": slug,
    "<DISPLAY_NAME>": display,
    "<REGION>": region,
    "<BRANCH>": branch,
    "<OWNER>": owner,
    "<REPO>": repo,
}
# Only CloudFormation templates are scanned. Scripts and JSON documents contain
# placeholder tokens as part of their rendering logic; rewriting those would
# break registration and bootstrap.
infra_paths = []
if Path("infra").exists():
    infra_paths = sorted(Path("infra").glob("*.yaml")) + sorted(Path("infra").glob("*.yml"))
for path in infra_paths:
    if not path.is_file() or path.suffix not in {".yaml", ".yml", ".json", ".sh", ".env"}:
        continue
    text = path.read_text(encoding="utf-8")
    original = text
    for needle, value in placeholder_values.items():
        text = text.replace(needle, value)
    if text != original:
        write(path, text)

if dry_run:
    print("dry run: files that would change:")
    for path in changed:
        print(f"  {path}")
    if not changed:
        print("  (none)")
else:
    print(f"updated {len(changed)} file(s)" + (":" if changed else ""))
    for path in changed:
        print(f"  {path}")
PY

printf '\n==> GitHub repository variables to create\n'
printf '    AWS_ACCOUNT_ID        %s\n' "${ACCOUNT_ID:-<ACCOUNT_ID>}"
printf '    AWS_REGION            %s\n' "$REGION"
printf '    AWS_PUBLISH_ROLE_ARN  arn:aws:iam::%s:role/%sPublisher\n' "${ACCOUNT_ID:-<ACCOUNT_ID>}" "$DISPLAY_NAME"
printf '    AWS_SCAN_ROLE_ARN     arn:aws:iam::%s:role/%sScanner\n' "${ACCOUNT_ID:-<ACCOUNT_ID>}" "$DISPLAY_NAME"

printf '\n==> Variables for the "staging" GitHub environment\n'
printf '    AWS_DEPLOY_ROLE_ARN   arn:aws:iam::%s:role/%sDeployer\n' "${ACCOUNT_ID:-<ACCOUNT_ID>}" "$DISPLAY_NAME"
printf '    AWS_REGION            %s\n' "$REGION"
printf '    STAGING_INSTANCE_ID   <HostInstanceId output from infra/ecr.yaml stack>\n'
printf '    SSM_DOCUMENT_NAME     %s\n' "$SSM_DOCUMENT"

cat <<EOF

==> Next steps
  1. Review the diff:  git diff -- platform.config.yaml deploy/ infra/
  2. Create the OIDC roles:  aws cloudformation deploy ... (docs/getting-started.md)
  3. Register the SSM document:  ./infra/ssm/register.sh
  4. Create the "staging" GitHub environment and the variables printed above.
  5. Push to ${OWNER}/${REPO}:${BRANCH}; CI validates, main publishes, staging deploys
     only after approval.

No secret and no account ID were written to disk. Nothing here called AWS.
EOF
