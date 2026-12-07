import Fastify, { type FastifyInstance } from 'fastify';

import { createDatabase } from './db.js';
import { isDirectRun } from './entry.js';
import { readRuntimeConfig } from './env.js';
import { DrizzleJobQueue, type JobQueue } from './jobs.js';
import { DrizzleNotesStore, type Note, type NotesStore } from './notes.js';
import type { BuildIdentity } from './version.js';

export interface ServerDependencies {
  readonly notes: NotesStore;
  readonly jobs: JobQueue;
  readonly databaseReady: () => Promise<boolean>;
  readonly identity: BuildIdentity;
  /** Disabled in tests; enabled by default for production logs. */
  readonly logger?: boolean;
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

function serializeNote(note: Note) {
  return {
    id: note.id,
    title: note.title,
    body: note.body,
    word_count: note.wordCount,
    created_at: note.createdAt.toISOString(),
    archived_at: note.archivedAt?.toISOString() ?? null,
  };
}

/**
 * Build the HTTP application. Dependencies are injected so route tests need
 * neither PostgreSQL nor a running worker.
 */
export function buildServer(deps: ServerDependencies): FastifyInstance {
  const app = Fastify({
    logger: deps.logger ?? true,
    bodyLimit: 64 * 1024,
    // Fastify's Ajv default silently strips unknown body properties. This
    // service rejects them instead, so a typo cannot be accepted silently.
    ajv: { customOptions: { removeAdditional: false } },
  });

  app.get('/healthz', async (_request, reply) => {
    // Liveness must not touch the database: a database blip should not cause
    // the orchestrator to kill an otherwise healthy process.
    reply.header('cache-control', 'no-store');
    return { status: 'ok' };
  });

  app.get('/readyz', async (_request, reply) => {
    reply.header('cache-control', 'no-store');
    const ready = await deps.databaseReady();
    if (!ready) {
      return reply.code(503).send({ status: 'unavailable' });
    }
    return { status: 'ready' };
  });

  app.get('/api/version', async (_request, reply) => {
    reply.header('cache-control', 'no-store');
    return {
      build_sha: deps.identity.sha,
      build_time: deps.identity.time,
    };
  });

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

  return app;
}

async function start(): Promise<void> {
  const config = readRuntimeConfig();
  const database = createDatabase(config.databaseUrl);
  const app = buildServer({
    notes: new DrizzleNotesStore(database.db),
    jobs: new DrizzleJobQueue(database.db),
    databaseReady: () => database.ready(),
    identity: config.identity,
    logger: true,
  });

  let shuttingDown = false;
  const shutdown = (signal: NodeJS.Signals): void => {
    if (shuttingDown) {
      return;
    }
    shuttingDown = true;
    app.log.info({ signal }, 'shutting down');
    void app
      .close()
      .then(() => database.close())
      .then(() => process.exit(0))
      .catch((error: unknown) => {
        app.log.error({ error }, 'failed to shut down cleanly');
        process.exit(1);
      });
  };

  process.once('SIGTERM', () => shutdown('SIGTERM'));
  process.once('SIGINT', () => shutdown('SIGINT'));

  await app.listen({ host: '0.0.0.0', port: config.port });
}

if (isDirectRun(import.meta.url)) {
  start().catch((error: unknown) => {
    console.error('api failed to start', error);
    process.exitCode = 1;
  });
}
