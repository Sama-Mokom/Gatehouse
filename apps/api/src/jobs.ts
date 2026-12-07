import { eq, sql } from 'drizzle-orm';

import type { Database } from './db.js';
import { jobs } from './schema.js';

export type JobType = 'notes.render' | 'notes.archive';

export interface Job {
  readonly id: string;
  readonly type: JobType;
  readonly payload: Record<string, unknown>;
}

export interface JobQueue {
  enqueue(type: JobType, payload: Record<string, unknown>, runAt?: Date): Promise<void>;
  claimNext(): Promise<Job | null>;
  complete(id: string): Promise<void>;
  fail(id: string, error: string): Promise<void>;
}

const MAX_ATTEMPTS = 5;

export class DrizzleJobQueue implements JobQueue {
  constructor(private readonly db: Database) {}

  async enqueue(type: JobType, payload: Record<string, unknown>, runAt = new Date()): Promise<void> {
    await this.db.insert(jobs).values({ type, payload, runAt });
  }

  /**
   * Claim one due job atomically. `FOR UPDATE SKIP LOCKED` makes running more
   * than one worker safe: two workers never claim the same row.
   */
  async claimNext(): Promise<Job | null> {
    return this.db.transaction(async (tx) => {
      const result = await tx.execute(sql`
        select id, type, payload
        from jobs
        where run_at <= now() and attempts < ${MAX_ATTEMPTS}
        order by run_at asc, id asc
        for update skip locked
        limit 1
      `);
      const row = result.rows[0];
      if (!row) {
        return null;
      }
      const id = String(row.id);
      await tx.execute(sql`update jobs set attempts = attempts + 1 where id = ${id}`);
      const payload = row.payload;
      return {
        id,
        type: String(row.type) as JobType,
        payload:
          typeof payload === 'object' && payload !== null
            ? (payload as Record<string, unknown>)
            : {},
      };
    });
  }

  async complete(id: string): Promise<void> {
    await this.db.delete(jobs).where(eq(jobs.id, id));
  }

  async fail(id: string, error: string): Promise<void> {
    await this.db
      .update(jobs)
      .set({ lastError: error.slice(0, 2_000) })
      .where(eq(jobs.id, id));
  }
}
