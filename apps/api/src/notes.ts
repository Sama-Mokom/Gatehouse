import { and, desc, eq, isNull, lt } from 'drizzle-orm';

import type { Database } from './db.js';
import { notes } from './schema.js';

export interface Note {
  readonly id: string;
  readonly title: string;
  readonly body: string;
  readonly wordCount: number | null;
  readonly createdAt: Date;
  readonly archivedAt: Date | null;
}

export interface CreateNoteInput {
  readonly title: string;
  readonly body: string;
}

/**
 * The route layer depends on this interface rather than on Drizzle, so route
 * and validation tests need no database.
 */
export interface NotesStore {
  list(limit: number): Promise<Note[]>;
  get(id: string): Promise<Note | null>;
  create(input: CreateNoteInput): Promise<Note>;
  setWordCount(id: string, wordCount: number): Promise<void>;
  archiveBefore(cutoff: Date): Promise<number>;
}

function toNote(row: typeof notes.$inferSelect): Note {
  return {
    id: row.id,
    title: row.title,
    body: row.body,
    wordCount: row.wordCount,
    createdAt: row.createdAt,
    archivedAt: row.archivedAt,
  };
}

export class DrizzleNotesStore implements NotesStore {
  constructor(private readonly db: Database) {}

  async list(limit: number): Promise<Note[]> {
    const rows = await this.db
      .select()
      .from(notes)
      .orderBy(desc(notes.createdAt))
      .limit(limit);
    return rows.map(toNote);
  }

  async get(id: string): Promise<Note | null> {
    const [row] = await this.db.select().from(notes).where(eq(notes.id, id)).limit(1);
    return row ? toNote(row) : null;
  }

  async create(input: CreateNoteInput): Promise<Note> {
    const [row] = await this.db
      .insert(notes)
      .values({ title: input.title, body: input.body })
      .returning();
    if (!row) {
      throw new Error('failed to insert note');
    }
    return toNote(row);
  }

  async setWordCount(id: string, wordCount: number): Promise<void> {
    await this.db.update(notes).set({ wordCount }).where(eq(notes.id, id));
  }

  async archiveBefore(cutoff: Date): Promise<number> {
    const archived = await this.db
      .update(notes)
      .set({ archivedAt: new Date() })
      .where(and(isNull(notes.archivedAt), lt(notes.createdAt, cutoff)))
      .returning({ id: notes.id });
    return archived.length;
  }
}
