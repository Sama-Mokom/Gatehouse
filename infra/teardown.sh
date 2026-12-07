#!/usr/bin/env bash
# Delete the Gatehouse CloudFormation stacks in dependency order.
#
# Destructive. Requires an explicit confirmation string, prints every stack it
# will delete, and never deletes anything else. It does not run in CI.
set -Eeuo pipefail

PROJECT="gatehouse"
REGION=""
ACCOUNT_ID=""
CONFIRM=""
STACK_PREFIX=""

usage() {
    cat <<'EOF'
Usage: infra/teardown.sh --confirm delete-<slug> [options]

  --project SLUG       project slug used in stack names (default: gatehouse)
  --region REGION      AWS region (default: AWS_REGION / configured region)
  --account-id ID      12-digit account ID, asserted before deleting
  --stack-prefix NAME  stack name prefix (default: <slug>)
  --confirm STRING     must equal delete-<slug>
  --help               show this message

Stacks are deleted in this order:
  1. recovery stack (if present)
  2. OIDC roles
  3. runtime role and instance profile
  4. ECR repositories

Terminate the EC2 instance first. Deleting its role while it is running leaves
the instance unable to pull images or report deployments.
EOF
}

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

while [ "$#" -gt 0 ]; do
    case "$1" in
        --project) PROJECT="${2:-}"; shift 2 ;;
        --region) REGION="${2:-}"; shift 2 ;;
        --account-id) ACCOUNT_ID="${2:-}"; shift 2 ;;
        --stack-prefix) STACK_PREFIX="${2:-}"; shift 2 ;;
        --confirm) CONFIRM="${2:-}"; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument: $1 (try --help)" ;;
    esac
done

command -v aws >/dev/null 2>&1 || die "aws CLI v2 is required"

[[ "$PROJECT" =~ ^[a-z][a-z0-9]*$ ]] || die "invalid project slug"
[ -n "$STACK_PREFIX" ] || STACK_PREFIX="$PROJECT"
[ -n "$REGION" ] || REGION="${AWS_REGION:-}"
[ -n "$REGION" ] || die "--region or AWS_REGION is required"
[ "$CONFIRM" = "delete-${PROJECT}" ] || die "refusing to delete: pass --confirm delete-${PROJECT}"

if [ -n "$ACCOUNT_ID" ]; then
    [[ "$ACCOUNT_ID" =~ ^[0-9]{12}$ ]] || die "--account-id must be 12 digits"
    actual="$(aws sts get-caller-identity --query Account --output text)"
    [ "$actual" = "$ACCOUNT_ID" ] || die "caller account ${actual} does not match --account-id"
fi

RECOVERY_STACK="${STACK_PREFIX}-backup"
OIDC_STACK="${STACK_PREFIX}-oidc"
RUNTIME_STACK="${STACK_PREFIX}-runtime"
ECR_STACK="${STACK_PREFIX}-ecr"

printf 'This will delete the following CloudFormation stacks in %s:\n' "$REGION"
for stack in "$RECOVERY_STACK" "$OIDC_STACK" "$RUNTIME_STACK" "$ECR_STACK"; do
    printf '  - %s (if it exists)\n' "$stack"
done
printf '\nThe ECR repositories are emptied on delete. Deployed containers keep running,\n'
printf 'but the host will not be able to pull those digests again, and rollback by\n'
printf 'digest becomes impossible. Take a backup or accept that loss.\n\n'

for stack in "$RECOVERY_STACK" "$OIDC_STACK" "$RUNTIME_STACK" "$ECR_STACK"; do
    status="$(aws cloudformation describe-stacks \
        --region "$REGION" \
        --stack-name "$stack" \
        --query 'Stacks[0].StackStatus' \
        --output text 2>/dev/null || true)"
    if [ -z "$status" ] || [ "$status" = "None" ]; then
        printf 'skip: %s does not exist\n' "$stack"
        continue
    fi
    printf 'deleting %s (%s)...\n' "$stack" "$status"
    aws cloudformation delete-stack --region "$REGION" --stack-name "$stack"
    aws cloudformation wait stack-delete-complete --region "$REGION" --stack-name "$stack"
    printf 'deleted: %s\n' "$stack"
done

printf '\nTeardown complete. The EC2 instance and its volume are not part of these\n'
printf 'stacks; terminate the instance separately if you no longer need it.\n'
