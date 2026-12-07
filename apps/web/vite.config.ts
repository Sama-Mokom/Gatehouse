import react from '@vitejs/plugin-react';
import { defineConfig, type Plugin } from 'vite';

const SHA_PATTERN = /^(?:[0-9a-f]{40}|[0-9a-f]{64})$/;
const UNKNOWN_SHA = '0'.repeat(40);
const UNKNOWN_TIME = '1970-01-01T00:00:00.000Z';

interface BuildIdentity {
  readonly sha: string;
  readonly time: string;
}

export function readBuildIdentity(source: NodeJS.ProcessEnv): BuildIdentity {
  const sha = source.APP_BUILD_SHA?.trim() || UNKNOWN_SHA;
  if (!SHA_PATTERN.test(sha)) {
    throw new Error('APP_BUILD_SHA must be a 40- or 64-character lowercase hexadecimal commit SHA');
  }
  const rawTime = source.APP_BUILD_TIME?.trim() || UNKNOWN_TIME;
  const parsed = Date.parse(rawTime);
  if (Number.isNaN(parsed)) {
    throw new Error(`APP_BUILD_TIME must be an ISO-8601 timestamp, got ${rawTime}`);
  }
  return { sha, time: new Date(parsed).toISOString() };
}

/**
 * Replace the build-identity placeholders in index.html. Only identity is
 * baked into the web image; API URLs and feature flags are generated from the
 * environment at container start.
 */
export function buildMetaPlugin(identity: BuildIdentity): Plugin {
  return {
    name: 'gatehouse-build-meta',
    transformIndexHtml(html: string): string {
      return html
        .replaceAll('__APP_BUILD_SHA__', identity.sha)
        .replaceAll('__APP_BUILD_TIME__', identity.time);
    },
  };
}

export default defineConfig({
  plugins: [react(), buildMetaPlugin(readBuildIdentity(process.env))],
  server: {
    host: '127.0.0.1',
    port: 5173,
    strictPort: true,
  },
  build: {
    outDir: 'dist',
    sourcemap: false,
  },
});
