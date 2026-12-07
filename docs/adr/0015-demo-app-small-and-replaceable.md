# ADR 0015: The demo app is deliberately small and replaceable

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

A demo that grows product features stops demonstrating the delivery platform
and starts being a product with a pipeline attached. The pipeline mechanisms
only need a few surfaces: migrations, a worker, a scheduler, a static frontend,
runtime config, a version endpoint, health checks, and tests.

## Decision

Keep the demo to two small Node.js services, one PostgreSQL database, and a
tiny React shell, under roughly 1,500 lines excluding dependencies. Use boring,
explicit code. Document the surfaces in `platform.config.yaml` and the README.
A fork replaces the app directories and keeps the contract.

## Consequences

- A reader can hold the whole app in their head and focus on the pipeline.
- The demo intentionally lacks authentication, rate limiting, pagination, and
  product features; those are not the point.
- Replacing the app requires keeping `/healthz`, `/readyz`, `/api/version`,
  `/api/notes`, the worker, the scheduler, `/config.js`, and the meta tag, or
  updating the corresponding config and host checks.
- The synthetic seed data is obviously fake and contains no real people or
  institutions.

## Alternatives considered

- **A larger "realistic" app.** Consumes attention and review time without
  teaching more about delivery.
- **No app at all.** Then the pipeline cannot be exercised end to end.
- **Kubernetes and a service mesh.** Complexity for its own sake, explicitly out
  of scope.
