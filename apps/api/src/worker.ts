import { createDatabase } from './db.js';
import { isDirectRun } from './entry.js';
import { readRuntimeConfig } from './env.js';
import { DrizzleJobQueue } from './jobs.js';
import { DrizzleNotesStore, type NotesStore } from './notes.js';
import type { Job, JobQueue } from './jobs.js';

export function countWords(text: string): number {
  return text.trim().split(/\s+/).filter(Boolean).length;
}

function requireString(payload: Record<string, unknown>, key: string): string {
  const value = payload[key];
  if (typeof value !== 'string' || value.length === 0) {
    throw new Error(`job payload is missing the string field ${JSON.stringify(key)}`);
  }
  return value;
}

/**
 * Execute one job. Kept free of database and timer concerns so it can be
 * tested with in-memory fakes.
 */
export async function handleJob(
  job: Job,
  notes: NotesStore,
  log: Pick<Console, 'info'> = console,
): Promise<void> {
  switch (job.type) {
    case 'notes.render': {
      const noteId = requireString(job.payload, 'noteId');
      const note = await notes.get(noteId);
      if (!note) {
        throw new Error(`note ${noteId} no longer exists`);
      }
      const words = countWords(note.body);
      await notes.setWordCount(noteId, words);
      log.info(`rendered note ${noteId} (${words} words)`);
      return;
    }
    case 'notes.archive': {
      const before = requireString(job.payload, 'before');
      const cutoff = new Date(before);
      if (Number.isNaN(cutoff.getTime())) {
        throw new Error(`job payload has an invalid 'before' timestamp: ${before}`);
      }
      const archived = await notes.archiveBefore(cutoff);
      log.info(`archived ${archived} note(s) older than ${cutoff.toISOString()}`);
      return;
    }
    default: {
      const unknownType: never = job.type;
      throw new Error(`unknown job type ${String(unknownType)}`);
    }
  }
}

export interface WorkerDependencies {
  readonly notes: NotesStore;
  readonly jobs: JobQueue;
  readonly log?: Pick<Console, 'info' | 'error'>;
}

/** Claim and process at most one job. Returns true when a job was processed. */
export async function runOnce(deps: WorkerDependencies): Promise<boolean> {
  const log = deps.log ?? console;
  const job = await deps.jobs.claimNext();
  if (!job) {
    return false;
  }
  try {
    await handleJob(job, deps.notes, log);
    await deps.jobs.complete(job.id);
  } catch (error) {
    const message = error instanceof Error ? error.message : String(error);
    log.error(`job ${job.id} (${job.type}) failed: ${message}`);
    await deps.jobs.fail(job.id, message);
  }
  return true;
}

function sleep(ms: number, signal: AbortSignal): Promise<void> {
  return new Promise((resolve) => {
    if (signal.aborted) {
      resolve();
      return;
    }
    const timer = setTimeout(resolve, ms);
    signal.addEventListener(
      'abort',
      () => {
        clearTimeout(timer);
        resolve();
      },
      { once: true },
    );
  });
}

export async function runWorker(
  deps: WorkerDependencies,
  options: { pollIntervalMs: number; signal: AbortSignal },
): Promise<void> {
  const log = deps.log ?? console;
  log.info(`worker started (poll interval ${options.pollIntervalMs} ms)`);
  while (!options.signal.aborted) {
    try {
      const processed = await runOnce(deps);
      if (!processed) {
        await sleep(options.pollIntervalMs, options.signal);
      }
    } catch (error) {
      log.error(`worker loop error: ${error instanceof Error ? error.message : String(error)}`);
      await sleep(options.pollIntervalMs, options.signal);
    }
  }
  log.info('worker stopped');
}

async function start(): Promise<void> {
  const config = readRuntimeConfig();
  const database = createDatabase(config.databaseUrl);
  const controller = new AbortController();
  process.once('SIGTERM', () => controller.abort());
  process.once('SIGINT', () => controller.abort());

  const interval = Number.parseInt(process.env.WORKER_POLL_INTERVAL_MS ?? '2000', 10);
  if (!Number.isInteger(interval) || interval < 100) {
    throw new Error('WORKER_POLL_INTERVAL_MS must be an integer of at least 100');
  }

  try {
    await runWorker(
      {
        notes: new DrizzleNotesStore(database.db),
        jobs: new DrizzleJobQueue(database.db),
      },
      { pollIntervalMs: interval, signal: controller.signal },
    );
  } finally {
    await database.close();
  }
}

if (isDirectRun(import.meta.url)) {
  start().catch((error: unknown) => {
    console.error('worker failed to start', error);
    process.exitCode = 1;
  });
}
