#!/usr/bin/env bash
# Verify everything that can be checked without an AWS account or a Docker
# daemon. Intended for a fresh clone and for use before opening a pull request.
set -Eeuo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

printf '\n==> Checking required local tools\n'
for tool in git node npm; do
    if ! command -v "$tool" >/dev/null 2>&1; then
        printf 'error: %s is required but was not found on PATH\n' "$tool" >&2
        exit 1
    fi
done

if [ -n "${PYTHON:-}" ]; then
    :
elif command -v python3 >/dev/null 2>&1; then
    PYTHON=python3
elif command -v python >/dev/null 2>&1; then
    PYTHON=python
else
    printf 'error: python3 (or python) is required\n' >&2
    exit 1
fi
"$PYTHON" -c 'import yaml' 2>/dev/null || {
    printf 'error: PyYAML is required. Install it with:\n  %s -m pip install -r requirements-dev.txt\n' "$PYTHON" >&2
    exit 1
}

if [ ! -d apps/api/node_modules ] || [ ! -d apps/web/node_modules ]; then
    printf 'error: dependencies are not installed. Run:\n  npm ci --prefix apps/api\n  npm ci --prefix apps/web\n' >&2
    exit 1
fi

printf '\n==> Validating platform.config.yaml\n'
"$PYTHON" .github/scripts/platform_config.py validate

printf '\n==> Running Python helper tests\n'
"$PYTHON" -m unittest discover -s .github/scripts/tests -p "test_*.py"
"$PYTHON" -m unittest discover -s .github/scripts/security_scan/tests -p "test_*.py"

printf '\n==> Running API tests\n'
npm --prefix apps/api test

printf '\n==> Running web tests\n'
npm --prefix apps/web test

if command -v docker >/dev/null 2>&1; then
    printf '\n==> Validating compose files\n'
    docker compose --env-file deploy/env/.env.staging.example \
        -f deploy/compose.staging.yaml config --quiet
    docker compose -f deploy/compose.local.yaml config --quiet
else
    printf '\n==> Docker is not installed; skipping compose validation\n'
fi

printf '\nLocal verification passed.\n'
