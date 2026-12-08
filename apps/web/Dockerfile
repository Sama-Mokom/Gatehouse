# syntax=docker/dockerfile:1.7
#
# The web image bakes only the build identity into index.html. Public runtime
# configuration (API URL, feature flag) is generated at container start, which
# is what lets the same digest run in more than one environment.

# node:22.23.5-bookworm-slim
FROM node:22.23.5-bookworm-slim@sha256:be979e5523c76fa4d5ca4ebd3099078f220aa47ec39c48ad5b5df9314debd6eb AS build
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --no-audit --no-fund
COPY tsconfig.json vite.config.ts index.html ./
COPY src ./src
ARG APP_BUILD_SHA=0000000000000000000000000000000000000000
ARG APP_BUILD_TIME=1970-01-01T00:00:00.000Z
ENV APP_BUILD_SHA=${APP_BUILD_SHA} \
    APP_BUILD_TIME=${APP_BUILD_TIME}
RUN npm run build

# nginx:1.31.0-alpine
FROM nginx:1.31.0-alpine@sha256:2f07d83bf561b506400dc183b1b2003803e39efbd22451f848adaba14d28c7c7 AS runtime

ARG APP_BUILD_SHA=0000000000000000000000000000000000000000
ARG APP_BUILD_TIME=1970-01-01T00:00:00.000Z
ARG APP_SOURCE_URL=https://github.com/OWNER/REPO

# The runtime entrypoint reads APP_BUILD_SHA when it generates /config.js.
ENV APP_BUILD_SHA=${APP_BUILD_SHA} \
    APP_BUILD_TIME=${APP_BUILD_TIME}

LABEL org.opencontainers.image.title="gatehouse/web" \
      org.opencontainers.image.description="Gatehouse demo web shell served by Nginx" \
      org.opencontainers.image.source="${APP_SOURCE_URL}" \
      org.opencontainers.image.revision="${APP_BUILD_SHA}" \
      org.opencontainers.image.version="${APP_BUILD_SHA}" \
      org.opencontainers.image.created="${APP_BUILD_TIME}" \
      org.opencontainers.image.licenses="Apache-2.0"

# The official image starts as root. Apply current Alpine security updates,
# then install a file capability so the unprivileged nginx user can bind port
# 80, and drop the tool.
RUN apk upgrade --no-cache \
    && apk add --no-cache libcap \
    && setcap 'cap_net_bind_service=+ep' /usr/sbin/nginx \
    && apk del libcap

COPY docker/nginx.conf /etc/nginx/nginx.conf
COPY docker/entrypoint.sh /entrypoint.sh
COPY docker/40-generate-config.sh /docker-entrypoint.d/40-generate-config.sh
COPY --from=build /app/dist /usr/share/nginx/html

RUN chmod 0755 /entrypoint.sh /docker-entrypoint.d/40-generate-config.sh \
    && chown -R nginx:nginx /usr/share/nginx/html /etc/nginx

USER nginx

EXPOSE 80

HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD ["wget", "-q", "-O", "/dev/null", "http://127.0.0.1/healthz"]

ENTRYPOINT ["/entrypoint.sh"]
