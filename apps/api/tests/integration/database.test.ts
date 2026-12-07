import { fileURLToPath } from 'node:url';

import { drizzle } from 'drizzle-orm/node-postgres';
import { migrate } from 'drizzle-orm/node-postgres/migrator';
import pg from 'pg';
import { afterAll, beforeAll, describe, expect, it } from 'vitest';

import { DrizzleJobQueue } from '../../src/jobs.js';
import { DrizzleNotesStore } from '../../src/notes.js';
import * as schema from '../../src/schema.js';

const { Pool } = pg;
const MIGRATIONS_FOLDER = fileURLToPath(new URL('../../drizzle', import.meta.url));

const connectionString = process.env.DATABASE_URL;
if (!connectionString) {
  throw new Error(
    'DATABASE_URL is required for the integration suite; run it with ' +
      '`DATABASE_URL=postgres://... npm run test:integration`',
  );
}

const pool = new Pool({ connectionString, max: 2 });
const db = drizzle(pool, { schema });

beforeAll(async () => {
  await migrate(db, { migrationsFolder: MIGRATIONS_FOLDER });
  await pool.query('truncate table notes, jobs restart identity cascade');
});

afterAll(async () => {
  await pool.query('truncate table notes, jobs restart identity cascade');
  await pool.end();
});

describe('drizzle repositories', () => {
  it('creates, lists, and updates notes', async () => {
    const store = new DrizzleNotesStore(db);
    const created = await store.create({ title: 'Example note', body: 'Lorem ipsum dolor sit amet' });
    expect(created.wordCount).toBeNull();
    expect(created.archivedAt).toBeNull();

    const listed = await store.list(10);
    expect(listed.map((note) => note.id)).toContain(created.id);

    await store.setWordCount(created.id, 5);
    expect((await store.get(created.id))?.wordCount).toBe(5);

    const archived = await store.archiveBefore(new Date(Date.now() + 60_000));
    expect(archived).toBe(1);
    expect((await store.get(created.id))?.archivedAt).toBeInstanceOf(Date);
  });

  it('claims, completes, and fails jobs', async () => {
    const queue = new DrizzleJobQueue(db);
    await queue.enqueue('notes.render', { noteId: 'note-x' }, new Date(Date.now() - 1_000));

    const claimed = await queue.claimNext();
    expect(claimed?.type).toBe('notes.render');
    expect(claimed?.payload).toEqual({ noteId: 'note-x' });

    await queue.fail(claimed!.id, 'boom');
    const failed = await pool.query<{ attempts: number; last_error: string }>(
      'select attempts, last_error from jobs where id = $1',
      [claimed!.id],
    );
    expect(failed.rows[0]?.attempts).toBe(1);
    expect(failed.rows[0]?.last_error).toBe('boom');

    await queue.complete(claimed!.id);
    expect(await queue.claimNext()).toBeNull();
  });

  it('does not claim a job scheduled in the future', async () => {
    const queue = new DrizzleJobQueue(db);
    await queue.enqueue('notes.archive', { before: '2026-01-01T00:00:00.000Z' }, new Date(Date.now() + 60_000));
    expect(await queue.claimNext()).toBeNull();
  });
});
