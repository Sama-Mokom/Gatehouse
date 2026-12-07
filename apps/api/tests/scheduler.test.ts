import { describe, expect, it } from 'vitest';

import { archiveCutoff, DEFAULT_ARCHIVE_AFTER_DAYS, enqueueArchive } from '../src/scheduler.js';
import { MemoryJobQueue } from './support/memory.js';

describe('scheduler', () => {
  it('computes a cutoff 30 days before now', () => {
    const now = new Date('2026-02-01T00:00:00.000Z');
    expect(archiveCutoff(now).toISOString()).toBe('2026-01-02T00:00:00.000Z');
    expect(DEFAULT_ARCHIVE_AFTER_DAYS).toBe(30);
  });

  it('rejects a non-positive archive window', () => {
    expect(() => archiveCutoff(new Date(), 0)).toThrow(/positive integer/);
  });

  it('enqueues an archival job with an ISO timestamp', async () => {
    const jobs = new MemoryJobQueue();
    const cutoff = await enqueueArchive(jobs, new Date('2026-02-01T00:00:00.000Z'));

    expect(cutoff.toISOString()).toBe('2026-01-02T00:00:00.000Z');
    expect(jobs.enqueued).toEqual([
      {
        type: 'notes.archive',
        payload: { before: '2026-01-02T00:00:00.000Z' },
        runAt: expect.any(Date) as Date,
      },
    ]);
  });
});
