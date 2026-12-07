import type { Job, JobQueue, JobType } from '../../src/jobs.js';
import type { CreateNoteInput, Note, NotesStore } from '../../src/notes.js';

export function makeNote(overrides: Partial<Note> = {}): Note {
  return {
    id: 'note-1',
    title: 'Example note',
    body: 'Lorem ipsum dolor sit amet',
    wordCount: null,
    createdAt: new Date('2026-01-01T00:00:00.000Z'),
    archivedAt: null,
    ...overrides,
  };
}

export class MemoryNotesStore implements NotesStore {
  readonly notes = new Map<string, Note>();
  private sequence = 0;

  constructor(initial: Note[] = []) {
    for (const note of initial) {
      this.notes.set(note.id, note);
    }
  }

  async list(limit: number): Promise<Note[]> {
    return [...this.notes.values()]
      .sort((left, right) => right.createdAt.getTime() - left.createdAt.getTime())
      .slice(0, limit);
  }

  async get(id: string): Promise<Note | null> {
    return this.notes.get(id) ?? null;
  }

  async create(input: CreateNoteInput): Promise<Note> {
    this.sequence += 1;
    const note = makeNote({
      id: `note-${this.sequence}`,
      title: input.title,
      body: input.body,
      createdAt: new Date(),
    });
    this.notes.set(note.id, note);
    return note;
  }

  async setWordCount(id: string, wordCount: number): Promise<void> {
    const note = this.notes.get(id);
    if (!note) {
      throw new Error(`note ${id} does not exist`);
    }
    this.notes.set(id, { ...note, wordCount });
  }

  async archiveBefore(cutoff: Date): Promise<number> {
    let archived = 0;
    for (const [id, note] of this.notes) {
      if (note.archivedAt === null && note.createdAt.getTime() < cutoff.getTime()) {
        this.notes.set(id, { ...note, archivedAt: new Date() });
        archived += 1;
      }
    }
    return archived;
  }
}

export interface EnqueuedJob {
  readonly type: JobType;
  readonly payload: Record<string, unknown>;
  readonly runAt: Date;
}

export class MemoryJobQueue implements JobQueue {
  readonly enqueued: EnqueuedJob[] = [];
  readonly completed: string[] = [];
  readonly failures: Array<{ id: string; error: string }> = [];
  private pending: Job[] = [];

  push(job: Job): void {
    this.pending.push(job);
  }

  async enqueue(
    type: JobType,
    payload: Record<string, unknown>,
    runAt: Date = new Date(),
  ): Promise<void> {
    this.enqueued.push({ type, payload, runAt });
  }

  async claimNext(): Promise<Job | null> {
    return this.pending.shift() ?? null;
  }

  async complete(id: string): Promise<void> {
    this.completed.push(id);
  }

  async fail(id: string, error: string): Promise<void> {
    this.failures.push({ id, error });
  }
}
