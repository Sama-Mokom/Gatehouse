import pg from 'pg';
import { drizzle } from 'drizzle-orm/node-postgres';

import * as schema from './schema.js';

const { Pool } = pg;

function createDrizzle(pool: pg.Pool) {
  return drizzle(pool, { schema });
}

export type Database = ReturnType<typeof createDrizzle>;

export interface DatabaseHandle {
  readonly db: Database;
  readonly pool: pg.Pool;
  /** True when a trivial query succeeds. Used by `/readyz`. */
  ready(): Promise<boolean>;
  close(): Promise<void>;
}

/**
 * Create the PostgreSQL pool and the Drizzle client used by the API, worker,
 * and scheduler. Connection strings are runtime configuration: the same image
 * runs locally and in staging.
 */
export function createDatabase(connectionString: string): DatabaseHandle {
  if (!connectionString) {
    throw new Error('DATABASE_URL is required');
  }
  const pool = new Pool({
    connectionString,
    max: 10,
    connectionTimeoutMillis: 5_000,
    idleTimeoutMillis: 30_000,
  });
  // A pool error must not crash the whole process; the next readiness probe
  // reports the degraded state and the deployment health check fails.
  pool.on('error', (error) => {
    console.error('database pool error', error.message);
  });

  return {
    db: createDrizzle(pool),
    pool,
    async ready(): Promise<boolean> {
      try {
        const result = await pool.query('select 1 as ok');
        return result.rowCount === 1;
      } catch {
        return false;
      }
    },
    async close(): Promise<void> {
      await pool.end();
    },
  };
}
