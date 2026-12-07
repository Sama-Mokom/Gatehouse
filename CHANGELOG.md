# Changelog

All notable changes to this project are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and this project
adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Added

- Repository skeleton, reusability contract (`platform.config.yaml`), and a
  strict validator with tests.
- Demo API (Fastify, TypeScript, PostgreSQL, Drizzle), worker, scheduler, and
  Drizzle migrations.
- Demo web shell (Vite, React, Nginx) with build-time identity and runtime
  public configuration generated at container start.
- Local Docker Compose stack, Makefile, and local verification script.
- Apache-2.0 license, contribution guide, security policy, and code of conduct.
- CI workflow: configuration validation, API and web quality gates, compose
  validation, and pull-request image builds with smoke tests and a blocking
  Trivy scan.
- One reusable image-build workflow backed by one composite build recipe, with
  permission-separated validation and publish jobs, OCI provenance and SBOM on
  publication, and reproducibility hash artifacts.

[Unreleased]: https://github.com/OWNER/REPO/compare/v1.0.0...HEAD
