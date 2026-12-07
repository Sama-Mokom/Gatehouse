import { defineConfig } from 'vitest/config';

export default defineConfig({
  test: {
    include: ['tests/**/*.test.ts'],
    exclude: ['tests/integration/**', 'node_modules/**'],
    environment: 'node',
    pool: 'threads',
    reporters: ['default'],
    coverage: { reporter: ['text', 'lcov'] },
  },
});
