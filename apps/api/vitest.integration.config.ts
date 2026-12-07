import { defineConfig } from 'vitest/config';

// The integration suite needs a real PostgreSQL 16 server. CI provides one as
// a service container and sets DATABASE_URL; `npm test` does not include it.
export default defineConfig({
  test: {
    include: ['tests/integration/**/*.test.ts'],
    environment: 'node',
    pool: 'threads',
    fileParallelism: false,
    testTimeout: 30_000,
    hookTimeout: 60_000,
  },
});
