import { createDatabase } from './db.js';
import { isDirectRun } from './entry.js';
import { readRuntimeConfig } from './env.js';
import { DrizzleJobQueue, type JobQueue } from './jobs.js';

export const DEFAULT_ARCHIVE_AFTER_DAYS = 30;
export const DEFAULT_INTERVAL_MS = 60 * 60 * 1_000;

/** The boundary used by the archival job: strictly older than N days. */
export function archiveCutoff(now: Date = new Date(), days: number = DEFAULT_ARCHIVE_AFTER_DAYS): Date {
  if (!Number.isInteger(days) || days < 1) {
    throw new Error('archive window must be a positive integer number of days');
  }
  return new Date(now.getTime() - days * 24 * 60 * 60 * 1_000);
}

/**
 * Enqueue one archival job. Deliberately enqueues even when the queue already
 * holds an archival job: the worker operation is idempotent (it archives rows
 * that are still unarchived), so duplicates are harmless and a crashed
 * scheduler never loses the schedule.
 */
export async function enqueueArchive(
  jobs: JobQueue,
  now: Date = new Date(),
): Promise<Date> {
  const cutoff = archiveCutoff(now);
  await jobs.enqueue('notes.archive', { before: cutoff.toISOString() });
  return cutoff;
}

export async function runScheduler(
  jobs: JobQueue,
  options: { intervalMs: number; signal: AbortSignal; log?: Pick<Console, 'info' | 'error'> },
): Promise<void> {
  const log = options.log ?? console;
  log.info(`scheduler started (interval ${options.intervalMs} ms)`);
  while (!options.signal.aborted) {
    try {
      const cutoff = await enqueueArchive(jobs);
      log.info(`enqueued archival job for notes older than ${cutoff.toISOString()}`);
    } catch (error) {
      log.error(`scheduler error: ${error instanceof Error ? error.message : String(error)}`);
    }
    await new Promise<void>((resolve) => {
      const timer = setTimeout(resolve, options.intervalMs);
      options.signal.addEventListener(
        'abort',
        () => {
          clearTimeout(timer);
          resolve();
        },
        { once: true },
      );
    });
  }
  log.info('scheduler stopped');
}

async function start(): Promise<void> {
  const config = readRuntimeConfig();
  const database = createDatabase(config.databaseUrl);
  const controller = new AbortController();
  process.once('SIGTERM', () => controller.abort());
  process.once('SIGINT', () => controller.abort());

  const interval = Number.parseInt(process.env.SCHEDULER_INTERVAL_MS ?? String(DEFAULT_INTERVAL_MS), 10);
  if (!Number.isInteger(interval) || interval < 1_000) {
    throw new Error('SCHEDULER_INTERVAL_MS must be an integer of at least 1000');
  }

  try {
    await runScheduler(new DrizzleJobQueue(database.db), {
      intervalMs: interval,
      signal: controller.signal,
    });
  } finally {
    await database.close();
  }
}

if (isDirectRun(import.meta.url)) {
  start().catch((error: unknown) => {
    console.error('scheduler failed to start', error);
    process.exitCode = 1;
  });
}
