.DEFAULT_GOAL := help
SHELL := /bin/bash

PYTHON ?= $(shell command -v python3 2>/dev/null || command -v python)
COMPOSE_LOCAL := docker compose -f deploy/compose.local.yaml
COMPOSE_STAGING_CHECK := docker compose --env-file deploy/env/.env.staging.example -f deploy/compose.staging.yaml
GIT_SHA := $(shell git rev-parse --verify HEAD 2>/dev/null || printf '0000000000000000000000000000000000000000')
BUILD_TIME := $(shell date -u +%Y-%m-%dT%H:%M:%SZ)

# Build identity is public configuration, not a secret.
export APP_BUILD_SHA ?= $(GIT_SHA)
export APP_BUILD_TIME ?= $(BUILD_TIME)

.PHONY: help up down reset logs ps test lint lint-shell compose-check config verify secret-scan clean

help: ## Show the commands a beginner needs
	@awk 'BEGIN {FS = ":.*?## "} /^[a-zA-Z_-]+:.*?## / {printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}' $(MAKEFILE_LIST)

up: ## Build images and start the local stack at http://127.0.0.1:8080
	$(COMPOSE_LOCAL) up -d --build
	@echo "Gatehouse is starting at http://127.0.0.1:8080 (run 'make logs' to follow)."

down: ## Stop the local stack, keeping the database volume
	$(COMPOSE_LOCAL) down

reset: ## Stop the stack and delete the local database (destructive)
	$(COMPOSE_LOCAL) down --volumes

logs: ## Follow logs from every local service
	$(COMPOSE_LOCAL) logs --follow --tail=100

ps: ## Show local service status
	$(COMPOSE_LOCAL) ps

test: ## Run API and web tests plus Python helper tests
	cd apps/api && npm test
	cd apps/web && npm test
	$(PYTHON) -m unittest discover -s .github/scripts/tests -p "test_*.py"
	$(PYTHON) -m unittest discover -s .github/scripts/security_scan/tests -p "test_*.py"

lint: ## Lint and type-check API, web, and Python helpers
	cd apps/api && npm run lint && npm run typecheck
	cd apps/web && npm run lint && npm run typecheck
	$(PYTHON) -m compileall -q .github/scripts scripts

lint-shell: ## Run shellcheck when it is installed
	@if command -v shellcheck >/dev/null 2>&1; then \
		shellcheck -x scripts/*.sh infra/*.sh ops/*.sh; \
	else \
		echo "shellcheck is not installed; install it or rely on CI"; \
	fi

config: ## Validate platform.config.yaml
	$(PYTHON) .github/scripts/platform_config.py validate

compose-check: ## Validate both compose files without a Docker daemon
	$(COMPOSE_STAGING_CHECK) config --quiet
	$(COMPOSE_LOCAL) config --quiet

verify: ## Run the full local verification script
	./scripts/verify-local.sh

secret-scan: ## Run gitleaks over files and history when it is installed
	@if command -v gitleaks >/dev/null 2>&1; then \
		gitleaks detect --source . --config .gitleaks.toml --redact \
			--no-banner --exit-code 1 --log-opts="--all"; \
	else \
		echo "gitleaks is not installed; CI runs it with a pinned checksum"; \
	fi

clean: ## Remove build output and local tool caches
	rm -rf apps/api/dist apps/web/dist apps/api/coverage apps/web/coverage .test-tmp
