import { describe, expect, it } from 'vitest';

import type { Job } from '../src/jobs.js';
import { countWords, handleJob, runOnce } from '../src/worker.js';
import { MemoryJobQueue, MemoryNotesStore, makeNote } from './support/memory.js';

const log = { info: () => undefined, error: () => undefined };

describe('countWords', () => {
  it('counts whitespace-separated words', () => {
    expect(countWords('Lorem ipsum dolor sit amet')).toBe(5);
    expect(countWords('  one\n\ntwo\tthree  ')).toBe(3);
    expect(countWords('   ')).toBe(0);
  });
});

describe('handleJob', () => {
  it('stores a word count for notes.render', async () => {
    const notes = new MemoryNotesStore([
      makeNote({ id: 'note-1', body: 'Lorem ipsum dolor sit amet' }),
    ]);
    await handleJob(
      { id: 'job-1', type: 'notes.render', payload: { noteId: 'note-1' } },
      notes,
      log,
    );
    expect(notes.notes.get('note-1')?.wordCount).toBe(5);
  });

  it('fails notes.render when the note is gone', async () => {
    const notes = new MemoryNotesStore();
    await expect(
      handleJob(
        { id: 'job-1', type: 'notes.render', payload: { noteId: 'missing' } },
        notes,
        log,
      ),
    ).rejects.toThrow(/no longer exists/);
  });

  it('rejects a malformed render payload', async () => {
    const notes = new MemoryNotesStore();
    await expect(
      handleJob({ id: 'job-1', type: 'notes.render', payload: {} }, notes, log),
    ).rejects.toThrow(/missing the string field/);
  });

  it('archives notes older than the cutoff', async () => {
    const notes = new MemoryNotesStore([
      makeNote({ id: 'old', createdAt: new Date('2025-01-01T00:00:00Z') }),
      makeNote({ id: 'new', createdAt: new Date('2026-06-01T00:00:00Z') }),
    ]);
    await handleJob(
      {
        id: 'job-1',
        type: 'notes.archive',
        payload: { before: '2026-01-01T00:00:00.000Z' },
      },
      notes,
      log,
    );
    expect(notes.notes.get('old')?.archivedAt).toBeInstanceOf(Date);
    expect(notes.notes.get('new')?.archivedAt).toBeNull();
  });

  it('rejects an invalid archive timestamp', async () => {
    const notes = new MemoryNotesStore();
    await expect(
      handleJob(
        { id: 'job-1', type: 'notes.archive', payload: { before: 'not-a-date' } },
        notes,
        log,
      ),
    ).rejects.toThrow(/invalid 'before' timestamp/);
  });

  it('rejects an unknown job type', async () => {
    const notes = new MemoryNotesStore();
    const job = { id: 'job-1', type: 'notes.unknown', payload: {} } as unknown as Job;
    await expect(handleJob(job, notes, log)).rejects.toThrow(/unknown job type/);
  });
});

describe('runOnce', () => {
  it('completes a successful job', async () => {
    const notes = new MemoryNotesStore([makeNote({ id: 'note-1' })]);
    const jobs = new MemoryJobQueue();
    jobs.push({ id: 'job-1', type: 'notes.render', payload: { noteId: 'note-1' } });

    await expect(runOnce({ notes, jobs, log })).resolves.toBe(true);
    expect(jobs.completed).toEqual(['job-1']);
    expect(jobs.failures).toEqual([]);
  });

  it('records a failure instead of throwing', async () => {
    const notes = new MemoryNotesStore();
    const jobs = new MemoryJobQueue();
    jobs.push({ id: 'job-2', type: 'notes.render', payload: { noteId: 'missing' } });

    await expect(runOnce({ notes, jobs, log })).resolves.toBe(true);
    expect(jobs.completed).toEqual([]);
    expect(jobs.failures).toHaveLength(1);
    expect(jobs.failures[0]?.error).toMatch(/no longer exists/);
  });

  it('returns false when the queue is empty', async () => {
    const notes = new MemoryNotesStore();
    const jobs = new MemoryJobQueue();
    await expect(runOnce({ notes, jobs, log })).resolves.toBe(false);
    expect(jobs.completed).toEqual([]);
  });
});
