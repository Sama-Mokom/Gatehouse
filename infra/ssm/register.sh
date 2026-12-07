#!/usr/bin/env bash
# Render infra/ssm/deploy.template.json for this account and project, then
# create or update the SSM document and make the new version the default.
#
# Registration is a reviewed operator action, not a CI step. The document
# version is pinned in platform.config.yaml (aws.ssm_document_version); update
# the pin in the same reviewed change as the registration.
set -Eeuo pipefail
umask 077

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$REPO_ROOT"

TEMPLATE="infra/ssm/deploy.template.json"
REGION=""
ACCOUNT_ID=""
DRY_RUN="false"
RENDERED=""

usage() {
    cat <<'EOF'
Usage: infra/ssm/register.sh [options]

  --region REGION      AWS region (default: platform.config.yaml aws.region)
  --account-id ID      12-digit account ID (default: STS caller identity)
  --dry-run            render and validate the document without calling AWS
  --help               show this message

Requires: aws CLI v2, jq, python3 with PyYAML (requirements-dev.txt).
EOF
}

die() {
    printf 'register: %s\n' "$*" >&2
    exit 1
}

cleanup() {
    if [ -n "$RENDERED" ] && [ -f "$RENDERED" ]; then
        rm -f -- "$RENDERED"
    fi
}
trap cleanup EXIT

while [ "$#" -gt 0 ]; do
    case "$1" in
        --region) REGION="${2:-}"; shift 2 ;;
        --account-id) ACCOUNT_ID="${2:-}"; shift 2 ;;
        --dry-run) DRY_RUN="true"; shift ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

for tool in jq python3; do
    command -v "$tool" >/dev/null 2>&1 || die "${tool} is required"
done
python3 -c 'import yaml' 2>/dev/null || die "PyYAML is required: python3 -m pip install -r requirements-dev.txt"

[ -f "$TEMPLATE" ] || die "template not found: ${TEMPLATE}"

config_outputs="$(python3 .github/scripts/platform_config.py outputs)"
project="$(jq -r '.project' <<<"$config_outputs")"
display_name="$(jq -r '.display_name' <<<"$config_outputs")"
document_name="$(jq -r '.ssm_document' <<<"$config_outputs")"
parameter_prefix="$(jq -r '.parameter_prefix' <<<"$config_outputs")"
pinned_version="$(jq -r '.ssm_document_version' <<<"$config_outputs")"
images="$(jq -r '.images' <<<"$config_outputs")"
api_repository="$(jq -r '.[] | select(.name == "api") | .repository' <<<"$images")"
web_repository="$(jq -r '.[] | select(.name == "web") | .repository' <<<"$images")"
api_parameter="$(jq -r '.[] | select(.name == "api") | .ssm_parameter' <<<"$images")"
web_parameter="$(jq -r '.[] | select(.name == "web") | .ssm_parameter' <<<"$images")"

[ -n "$api_repository" ] || die "platform.config.yaml has no api image"
[ -n "$web_repository" ] || die "platform.config.yaml has no web image"

if [ -z "$REGION" ]; then
    REGION="$(jq -r '.region' <<<"$config_outputs")"
fi
[[ "$REGION" =~ ^[a-z]{2}(-[a-z]+)+-[0-9]+$ ]] || die "invalid region: ${REGION}"

if [ -z "$ACCOUNT_ID" ]; then
    if command -v aws >/dev/null 2>&1; then
        ACCOUNT_ID="$(aws sts get-caller-identity --query Account --output text 2>/dev/null || true)"
    fi
fi
if [ -n "$ACCOUNT_ID" ] && [[ ! "$ACCOUNT_ID" =~ ^[0-9]{12}$ ]]; then
    die "account ID must be exactly 12 digits"
fi
if [ -z "$ACCOUNT_ID" ] && [ "$DRY_RUN" != "true" ]; then
    die "could not resolve the account ID; pass --account-id"
fi

RENDERED="$(mktemp "${TMPDIR:-/tmp}/gatehouse-ssm.XXXXXX.json")"

ACCOUNT_ID="$ACCOUNT_ID" REGION="$REGION" PROJECT_SLUG="$project" \
DISPLAY_NAME="$display_name" API_REPOSITORY="$api_repository" \
WEB_REPOSITORY="$web_repository" API_PARAMETER="$api_parameter" \
WEB_PARAMETER="$web_parameter" \
python3 - "$TEMPLATE" "$RENDERED" <<'PY'
import os
import sys

template_path, output_path = sys.argv[1], sys.argv[2]
text = open(template_path, encoding="utf-8").read()
replacements = {
    "<ACCOUNT_ID>": os.environ["ACCOUNT_ID"] or "<ACCOUNT_ID>",
    "<REGION>": os.environ["REGION"],
    "<PROJECT_SLUG>": os.environ["PROJECT_SLUG"],
    "<DISPLAY_NAME>": os.environ["DISPLAY_NAME"],
    "<API_REPOSITORY>": os.environ["API_REPOSITORY"],
    "<WEB_REPOSITORY>": os.environ["WEB_REPOSITORY"],
    "<API_SSM_PARAMETER>": os.environ["API_PARAMETER"],
    "<WEB_SSM_PARAMETER>": os.environ["WEB_PARAMETER"],
}
for needle, value in replacements.items():
    text = text.replace(needle, value)
open(output_path, "w", encoding="utf-8").write(text)
PY

jq -e . "$RENDERED" >/dev/null || die "rendered document is not valid JSON"
if grep -q '<[A-Z_]*>' "$RENDERED"; then
    if [ "$DRY_RUN" = "true" ]; then
        printf 'register: dry run left documented placeholders in the rendered template (pass --account-id to resolve them)\n' >&2
    else
        die "rendered document still contains placeholders"
    fi
fi

if [ "$DRY_RUN" = "true" ]; then
    printf 'register: dry run\n'
    printf '  document: %s\n' "$document_name"
    printf '  parameter prefix: %s\n' "$parameter_prefix"
    printf '  rendered: %s\n' "$RENDERED"
    printf '  pinned version: %s\n' "$pinned_version"
    jq . "$RENDERED"
    exit 0
fi

command -v aws >/dev/null 2>&1 || die "aws CLI v2 is required"

existing="$(aws ssm describe-document --region "$REGION" --name "$document_name" --query 'Document.Name' --output text 2>/dev/null || true)"
if [ -n "$existing" ] && [ "$existing" != "None" ]; then
    printf 'register: updating SSM document %s\n' "$document_name"
    aws ssm update-document \
        --region "$REGION" \
        --name "$document_name" \
        --content "file://${RENDERED}" \
        --document-format JSON >/dev/null
else
    printf 'register: creating SSM document %s\n' "$document_name"
    aws ssm create-document \
        --region "$REGION" \
        --name "$document_name" \
        --content "file://${RENDERED}" \
        --document-type Command \
        --document-format JSON >/dev/null
fi

latest="$(aws ssm describe-document \
    --region "$REGION" \
    --name "$document_name" \
    --query 'Document.LatestVersion' \
    --output text)"
if ! [[ "$latest" =~ ^[0-9]+$ ]]; then
    die "could not read the new document version"
fi

aws ssm update-document-default-version \
    --region "$REGION" \
    --name "$document_name" \
    --document-version "$latest" >/dev/null

cat <<EOF

register: ${document_name} is now at version ${latest} (default).

ACTION REQUIRED, in the same reviewed change:
  platform.config.yaml  aws.ssm_document_version: ${pinned_version}  ->  ${latest}

If you do not update the pin, the deploy workflow keeps invoking version
${pinned_version}. Re-run with --dry-run to inspect the rendered policy first.
EOF
