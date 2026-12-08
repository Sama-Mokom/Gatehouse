# syntax=docker/dockerfile:1.7
#
# Base images are pinned by digest; the human-readable tag is recorded above
# each FROM. `npm ci` uses the committed lockfile. The runtime stage installs
# production dependencies only and runs as an unprivileged user.

# node:22.23.5-bookworm-slim
FROM node:22.23.5-bookworm-slim@sha256:be979e5523c76fa4d5ca4ebd3099078f220aa47ec39c48ad5b5df9314debd6eb AS deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund

FROM deps AS build
COPY tsconfig.json tsconfig.build.json ./
COPY src ./src
RUN npm run build

# node:22.23.5-bookworm-slim
FROM node:22.23.5-bookworm-slim@sha256:be979e5523c76fa4d5ca4ebd3099078f220aa47ec39c48ad5b5df9314debd6eb AS prod-deps
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev --no-audit --no-fund \
    && npm cache clean --force

# node:22.23.5-bookworm-slim
FROM node:22.23.5-bookworm-slim@sha256:be979e5523c76fa4d5ca4ebd3099078f220aa47ec39c48ad5b5df9314debd6eb AS runtime

ENV NODE_ENV=production \
    NPM_CONFIG_UPDATE_NOTIFIER=false \
    NPM_CONFIG_FUND=false

WORKDIR /app

RUN groupadd --system --gid 10001 app \
    && useradd --system --uid 10001 --gid app --home-dir /app --shell /usr/sbin/nologin app

# Apply current Debian security updates from the pinned base image, and remove
# the image's bundled npm/corepack toolchain: the runtime executes the compiled
# application directly and does not need a package manager. Keeping npm would
# ship its large transitive dependency tree (tar, sigstore, pacote, ...) in the
# scanned runtime image.
RUN apt-get update \
    && apt-get upgrade -y \
    && rm -rf /usr/local/lib/node_modules/npm \
              /usr/local/lib/node_modules/corepack \
              /usr/local/bin/npm /usr/local/bin/npx /usr/local/bin/corepack \
    && rm -rf /var/lib/apt/lists/* \
    && apt-get clean

COPY --from=prod-deps --chown=app:app /app/node_modules ./node_modules
COPY --from=build --chown=app:app /app/dist ./dist
COPY --chown=app:app drizzle ./drizzle
COPY --chown=app:app package.json ./

# Identity only. No secret, account ID, or environment-specific value is ever a
# build argument.
ARG APP_BUILD_SHA=0000000000000000000000000000000000000000
ARG APP_BUILD_TIME=1970-01-01T00:00:00.000Z
ARG APP_SOURCE_URL=https://github.com/OWNER/REPO

ENV APP_BUILD_SHA=${APP_BUILD_SHA} \
    APP_BUILD_TIME=${APP_BUILD_TIME}

LABEL org.opencontainers.image.title="gatehouse/api" \
      org.opencontainers.image.description="Gatehouse demo API, worker, and scheduler" \
      org.opencontainers.image.source="${APP_SOURCE_URL}" \
      org.opencontainers.image.revision="${APP_BUILD_SHA}" \
      org.opencontainers.image.version="${APP_BUILD_SHA}" \
      org.opencontainers.image.created="${APP_BUILD_TIME}" \
      org.opencontainers.image.licenses="Apache-2.0"

USER app

EXPOSE 8000

HEALTHCHECK --interval=30s --timeout=5s --start-period=15s --retries=3 \
    CMD ["node", "-e", "fetch('http://127.0.0.1:8000/healthz').then((r) => process.exit(r.ok ? 0 : 1)).catch(() => process.exit(1))"]

CMD ["node", "dist/server.js"]
