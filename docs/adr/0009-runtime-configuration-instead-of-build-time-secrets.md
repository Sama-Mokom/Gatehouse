# ADR 0009: Runtime configuration instead of build-time secrets

- **Status:** Accepted
- **Date:** 2026-12-07

## Context

Passing environment values as Docker build arguments makes an image
environment-specific and can bake secrets into layers or the frontend bundle.
It also forces a rebuild to change a URL or a public flag, which breaks the
build-once property.

## Decision

Bake only the build identity (`APP_BUILD_SHA`, `APP_BUILD_TIME`) and OCI labels.
The API reads its database URL and port at process start. The web container
generates `/config.js` at start from `APP_API_URL` and `APP_PUBLIC_FLAG`, serves
it with `Cache-Control: no-store`, and injects only the build SHA into
`index.html` at build time. Application secrets live only in the root-owned host
environment file.

## Consequences

- The same digest runs locally and in staging with different public config.
- No secret is a build argument, a layer, or a bundle value.
- The browser config is public by definition; anything secret stays server-side.
- A misconfigured public value is visible immediately and can be changed
  without a rebuild (the host still records the release, so changes are
  reviewed as a host env update).

## Alternatives considered

- **Framework-specific public key at build time.** Requires a rebuild per
  environment and couples the artifact to a deployment.
- **Server-rendered config only.** The demo is static; a start-time file is the
  smallest mechanism that proves the property.
- **Injecting all config into index.html at start.** More complex templating and
  a risk of HTML escaping mistakes.
