import type { FastifyInstance } from 'fastify';

import type { JobQueue } from '../jobs.js';
import type { Note, NotesStore } from '../notes.js';

export interface NoteRouteDependencies {
  readonly notes: NotesStore;
  readonly jobs: JobQueue;
}

interface CreateNoteBody {
  title: string;
  body: string;
}

const createNoteSchema = {
  body: {
    type: 'object',
    additionalProperties: false,
    required: ['title', 'body'],
    properties: {
      title: { type: 'string', minLength: 1, maxLength: 200 },
      body: { type: 'string', minLength: 1, maxLength: 10_000 },
    },
  },
} as const;

export function serializeNote(note: Note) {
  return {
    id: note.id,
    title: note.title,
    body: note.body,
    word_count: note.wordCount,
    created_at: note.createdAt.toISOString(),
    archived_at: note.archivedAt?.toISOString() ?? null,
  };
}

export function registerNoteRoutes(app: FastifyInstance, deps: NoteRouteDependencies): void {
  app.get('/api/notes', async (_request, reply) => {
    reply.header('cache-control', 'no-store');
    const notes = await deps.notes.list(50);
    return { notes: notes.map(serializeNote) };
  });

  app.post<{ Body: CreateNoteBody }>(
    '/api/notes',
    { schema: createNoteSchema },
    async (request, reply) => {
      const title = request.body.title.trim();
      if (title.length === 0) {
        return reply.code(400).send({ error: 'title must not be blank' });
      }
      const note = await deps.notes.create({ title, body: request.body.body });
      await deps.jobs.enqueue('notes.render', { noteId: note.id });
      reply.header('cache-control', 'no-store');
      return reply.code(201).send({ note: serializeNote(note) });
    },
  );
}
