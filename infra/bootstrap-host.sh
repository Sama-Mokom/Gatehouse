#!/usr/bin/env bash
# Prepare an Ubuntu 24.04 host for Gatehouse. Idempotent. No secrets.
#
# Installs Docker Engine and the Compose plugin from Docker's official apt
# repository, AWS CLI v2, jq, curl, and PyYAML; creates the host directories;
# installs the staging compose file and the fixed deploy script with the modes
# from the deployment contract; and verifies the instance identity.
#
# Run from a checkout of this repository, as root:
#   sudo ./infra/bootstrap-host.sh
#
# It never runs `docker login` and never writes an environment file or a
# credential. Those are separate, documented operator steps.
set -Eeuo pipefail
umask 022

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$REPO_ROOT"

DRY_RUN="false"
SKIP_TOOLS="false"

usage() {
    cat <<'EOF'
Usage: infra/bootstrap-host.sh [options]

  --dry-run       print the resolved values and planned actions; change nothing
  --skip-tools    do not install Docker/AWS CLI/system packages
  --help          show this message

Must run as root on Ubuntu 24.04 (AMD64 or ARM64). No secret is read or
written. The staging environment file is a separate operator step.
EOF
}

die() {
    printf 'bootstrap: %s\n' "$*" >&2
    exit 1
}

log() {
    printf 'bootstrap: %s\n' "$*"
}

cleanup() {
    if [ -n "${TMP_DIR:-}" ] && [ -d "${TMP_DIR:-}" ]; then
        rm -rf -- "$TMP_DIR"
    fi
}
trap cleanup EXIT

while [ "$#" -gt 0 ]; do
    case "$1" in
        --dry-run) DRY_RUN="true"; shift ;;
        --skip-tools) SKIP_TOOLS="true"; shift ;;
        --help|-h) usage; exit 0 ;;
        *) die "unknown argument: $1" ;;
    esac
done

[ "$(id -u)" -eq 0 ] || die "run as root (sudo)"
[ -r /etc/os-release ] || die "cannot read /etc/os-release"
# shellcheck disable=SC1091
. /etc/os-release
[ "${ID:-}" = "ubuntu" ] || die "this script supports Ubuntu only (found ${ID:-unknown})"
case "${VERSION_ID:-}" in
    24.04*) : ;;
    *) log "warning: designed for Ubuntu 24.04; found ${VERSION_ID:-unknown}. Continuing." ;;
esac

arch="$(uname -m)"
case "$arch" in
    x86_64|aarch64) : ;;
    *) die "unsupported architecture: ${arch}" ;;
esac

TMP_DIR="$(mktemp -d)"

install_base_packages() {
    local missing=()
    local package
    for package in curl jq unzip python3 python3-yaml ca-certificates gnupg; do
        if ! dpkg -s "$package" >/dev/null 2>&1; then
            missing+=("$package")
        fi
    done
    if [ "${#missing[@]}" -gt 0 ]; then
        log "installing base packages: ${missing[*]}"
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq
        apt-get install -y -qq "${missing[@]}"
    fi
}

install_docker() {
    if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
        log "Docker Engine and the Compose plugin are already installed"
        return 0
    fi

    log "installing Docker Engine from download.docker.com"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y -qq ca-certificates curl gnupg
    install -m 0755 -d /etc/apt/keyrings
    if [ ! -f /etc/apt/keyrings/docker.asc ]; then
        curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
        chmod a+r /etc/apt/keyrings/docker.asc
    fi
    local codename
    codename="$(. /etc/os-release && printf '%s' "${VERSION_CODENAME:-}")"
    [ -n "$codename" ] || die "could not determine the Ubuntu codename"
    printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu %s stable\n' \
        "$(dpkg --print-architecture)" "$codename" >/etc/apt/sources.list.d/docker.list
    apt-get update -qq
    apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
    systemctl enable --now docker
}

install_awscli() {
    if command -v aws >/dev/null 2>&1; then
        aws_version="$(aws --version 2>&1 || true)"
        if [[ "$aws_version" == *"aws-cli/2"* ]]; then
            log "AWS CLI v2 is already installed"
            return 0
        fi
    fi

    log "installing AWS CLI v2"
    local zip_name="awscli-exe-linux-${arch}.zip"
    curl -fsSL "https://awscli.amazonaws.com/${zip_name}" -o "${TMP_DIR}/awscliv2.zip"
    unzip -q "${TMP_DIR}/awscliv2.zip" -d "$TMP_DIR"
    "$TMP_DIR/aws/install" --update
}

if [ "$DRY_RUN" != "true" ] && [ "$SKIP_TOOLS" != "true" ]; then
    install_base_packages
    install_docker
    install_awscli
fi

if ! command -v python3 >/dev/null 2>&1; then
    die "python3 is required to read platform.config.yaml"
fi
if ! python3 -c 'import yaml' 2>/dev/null; then
    die "PyYAML is required: apt-get install -y python3-yaml"
fi
if ! command -v jq >/dev/null 2>&1; then
    die "jq is required: apt-get install -y jq"
fi

log "reading platform.config.yaml"
config_outputs="$(python3 .github/scripts/platform_config.py outputs)"
project="$(jq -r '.project' <<<"$config_outputs")"
display_name="$(jq -r '.display_name' <<<"$config_outputs")"
region="$(jq -r '.region' <<<"$config_outputs")"
parameter_prefix="$(jq -r '.parameter_prefix' <<<"$config_outputs")"
images="$(jq -r '.images' <<<"$config_outputs")"
service_names="$(jq -r '[.[].name] | join(" ")' <<<"$images")"
repository_list="$(jq -r '[.[] | "\(.name)=\(.repository)"] | join(" ")' <<<"$images")"

[ -n "$project" ] || die "platform.config.yaml has no project slug"
[ -n "$service_names" ] || die "platform.config.yaml has no images"

host_root="/opt/${project}"
state_dir="/var/lib/${project}-deploy"
backup_dir="/var/backups/${project}"
deploy_script="/usr/local/sbin/${project}-deploy"

log "project: ${project} (${display_name})"
log "region: ${region}"
log "services: ${service_names}"
log "host root: ${host_root}"

if [ "$DRY_RUN" = "true" ]; then
    log "dry run: no directory or file was changed"
    printf 'project=%s\n' "$project"
    printf 'region=%s\n' "$region"
    printf 'parameter_prefix=%s\n' "$parameter_prefix"
    printf 'services=%s\n' "$service_names"
    printf 'repositories=%s\n' "$repository_list"
    printf 'deploy_script=%s\n' "$deploy_script"
    exit 0
fi

log "creating host directories"
install -d -m 0755 -o root -g root "$host_root" "/etc/${project}"
install -d -m 0700 -o root -g root "$state_dir" "$backup_dir"

log "rendering the deploy script for this project"
rendered="${TMP_DIR}/${project}-deploy"
sed \
    -e "s|<PROJECT_SLUG>|${project}|g" \
    -e "s|<DISPLAY_NAME>|${display_name}|g" \
    -e "s|<PARAMETER_PREFIX>|${parameter_prefix}|g" \
    -e "s|<REGION>|${region}|g" \
    -e "s|<SERVICE_NAMES>|${service_names}|g" \
    -e "s|<REPOSITORY_LIST>|${repository_list}|g" \
    ops/deploy.sh >"$rendered"
if grep -qE '<(PROJECT_SLUG|DISPLAY_NAME|PARAMETER_PREFIX|REGION|SERVICE_NAMES|REPOSITORY_LIST)>' "$rendered"; then
    die "the rendered deploy script still contains a placeholder"
fi
install -m 0750 -o root -g root "$rendered" "$deploy_script"

log "installing the staging compose file"
install -m 0644 -o root -g root deploy/compose.staging.yaml "${host_root}/compose.staging.yaml"

if [ -f ops/recovery/capture.sh ]; then
    log "installing optional recovery scripts and systemd units"
    install -d -m 0755 -o root -g root /var/lib/"${project}"/files
    render_recovery() {
        sed -e "s|<PROJECT_SLUG>|${project}|g" "$1"
    }
    rendered_recovery="${TMP_DIR}/${project}-recovery"
    render_recovery ops/recovery/common.sh >"$rendered_recovery"
    install -m 0640 -o root -g root "$rendered_recovery" \
        "/usr/local/sbin/${project}-recovery-common.sh"
    for recovery_script in capture offsite monitor restore-test; do
        render_recovery "ops/recovery/${recovery_script}.sh" >"$rendered_recovery"
        install -m 0750 -o root -g root "$rendered_recovery" \
            "/usr/local/sbin/${project}-backup-${recovery_script}"
    done
    for unit in backup-capture.service backup-capture.timer backup-monitor.service backup-monitor.timer; do
        render_recovery "ops/recovery/${unit}" >"$rendered_recovery"
        install -m 0644 -o root -g root "$rendered_recovery" \
            "/etc/systemd/system/${project}-${unit}"
    done
    systemctl daemon-reload
    log "recovery units are installed but not enabled; create /etc/${project}/backup.env first"
fi

log "verifying the instance identity"
if ! aws sts get-caller-identity >/dev/null 2>&1; then
    die "aws sts get-caller-identity failed; attach the runtime instance profile to this instance"
fi
identity_account="$(aws sts get-caller-identity --query Account --output text)"
log "instance identity verified for account ${identity_account}"

cat <<EOF

Bootstrap complete. Remaining manual steps:

  1. Create the staging environment file (never commit it):
       sudo install -m 0600 -o root -g root /dev/null ${host_root}/.env.staging
       sudo editor ${host_root}/.env.staging
     Use deploy/env/.env.staging.example as the template. POSTGRES_PASSWORD and
     the password inside DATABASE_URL must match. API_IMAGE and WEB_IMAGE are
     rewritten by the deploy script on every release.

  2. Validate the compose file against that environment:
       sudo docker compose --env-file ${host_root}/.env.staging \\
         -f ${host_root}/compose.staging.yaml config --quiet

  3. Register the SSM document from your workstation:
       ./infra/ssm/register.sh

  4. Create the GitHub "staging" environment with the variables listed in
     docs/deployment.md, then run the Deploy staging workflow.

  5. Reach the app only through port forwarding:
       aws ssm start-session --target <instance-id> \\
         --document-name AWS-StartPortForwardingSession \\
         --parameters '{"portNumber":["8080"],"localPortNumber":["8080"]}'

  6. Optional recovery module:
       sudo install -m 0600 -o root -g root /dev/null /etc/${project}/backup.env
       sudo editor /etc/${project}/backup.env   # use the BackupEnvFile stack output
       sudo systemctl enable --now ${project}-backup-capture.timer
       sudo systemctl enable --now ${project}-backup-monitor.timer

This script did not create a credential, run docker login, or write an
environment file.
EOF
