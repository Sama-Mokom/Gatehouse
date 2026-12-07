import { fileURLToPath } from 'node:url';

import { drizzle } from 'drizzle-orm/node-postgres';
import { migrate } from 'drizzle-orm/node-postgres/migrator';
import pg from 'pg';

const { Pool } = pg;

const MIGRATIONS_FOLDER = fileURLToPath(new URL('../drizzle', import.meta.url));
const MAX_CONNECT_ATTEMPTS = 30;
const CONNECT_RETRY_MS = 2_000;

function sleep(ms: number): Promise<void> {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

/**
 * Run pending migrations exactly once. The deployment script invokes this as a
 * one-shot container before recreating the application services; the script
 * records that this command succeeded, not that migrations were pending.
 */
async function main(): Promise<void> {
  const connectionString = process.env.DATABASE_URL?.trim();
  if (!connectionString) {
    throw new Error('DATABASE_URL is required');
  }

  const pool = new Pool({ connectionString, max: 1, connectionTimeoutMillis: 5_000 });
  try {
    let connected = false;
    let lastError: unknown;
    for (let attempt = 1; attempt <= MAX_CONNECT_ATTEMPTS; attempt += 1) {
      try {
        await pool.query('select 1');
        connected = true;
        break;
      } catch (error) {
        lastError = error;
        console.error(`database not ready (attempt ${attempt}/${MAX_CONNECT_ATTEMPTS})`);
        await sleep(CONNECT_RETRY_MS);
      }
    }
    if (!connected) {
      throw lastError instanceof Error ? lastError : new Error('database is not reachable');
    }

    await migrate(drizzle(pool), { migrationsFolder: MIGRATIONS_FOLDER });
    console.log('database migrations completed');
  } finally {
    await pool.end();
  }
}

main().catch((error: unknown) => {
  console.error('migration failed', error);
  process.exitCode = 1;
});
