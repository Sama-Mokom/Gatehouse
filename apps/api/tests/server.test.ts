import { afterEach, describe, expect, it, vi } from 'vitest';

import { buildServer, type ServerDependencies } from '../src/server.js';
import { MemoryJobQueue, MemoryNotesStore } from './support/memory.js';

const SHA = '0123456789abcdef0123456789abcdef01234567';

function makeServer(overrides: Partial<ServerDependencies> = {}) {
  const notes = new MemoryNotesStore();
  const jobs = new MemoryJobQueue();
  const app = buildServer({
    notes,
    jobs,
    databaseReady: async () => true,
    identity: { sha: SHA, time: '2026-01-01T00:00:00.000Z' },
    logger: false,
    ...overrides,
  });
  return { app, notes, jobs };
}

describe('api routes', () => {
  const apps: Array<ReturnType<typeof buildServer>> = [];

  afterEach(async () => {
    await Promise.all(apps.splice(0).map((app) => app.close()));
  });

  it('serves liveness without touching the database', async () => {
    const ready = vi.fn(async () => {
      throw new Error('readiness must not be called by /healthz');
    });
    const { app } = makeServer({ databaseReady: ready });
    apps.push(app);

    const response = await app.inject({ method: 'GET', url: '/healthz' });

    expect(response.statusCode).toBe(200);
    expect(response.json()).toEqual({ status: 'ok' });
    expect(ready).not.toHaveBeenCalled();
  });

  it('reports readiness from the database probe', async () => {
    const { app } = makeServer();
    apps.push(app);
    const ok = await app.inject({ method: 'GET', url: '/readyz' });
    expect(ok.statusCode).toBe(200);
    expect(ok.json()).toEqual({ status: 'ready' });

    const degraded = makeServer({ databaseReady: async () => false });
    apps.push(degraded.app);
    const unavailable = await degraded.app.inject({ method: 'GET', url: '/readyz' });
    expect(unavailable.statusCode).toBe(503);
    expect(unavailable.json()).toEqual({ status: 'unavailable' });
  });

  it('serves the baked build identity with no-store', async () => {
    const { app } = makeServer();
    apps.push(app);
    const response = await app.inject({ method: 'GET', url: '/api/version' });
    expect(response.statusCode).toBe(200);
    expect(response.headers['cache-control']).toBe('no-store');
    expect(response.json()).toEqual({
      build_sha: SHA,
      build_time: '2026-01-01T00:00:00.000Z',
    });
  });

  it('creates a note, enqueues a render job, and lists it', async () => {
    const { app, jobs } = makeServer();
    apps.push(app);

    const created = await app.inject({
      method: 'POST',
      url: '/api/notes',
      payload: { title: '  Example note  ', body: 'Lorem ipsum dolor sit amet' },
    });
    expect(created.statusCode).toBe(201);
    const body = created.json<{ note: { id: string; title: string; word_count: null } }>();
    expect(body.note.title).toBe('Example note');
    expect(body.note.word_count).toBeNull();
    expect(jobs.enqueued).toHaveLength(1);
    expect(jobs.enqueued[0]?.type).toBe('notes.render');
    expect(jobs.enqueued[0]?.payload).toEqual({ noteId: body.note.id });

    const listed = await app.inject({ method: 'GET', url: '/api/notes' });
    expect(listed.statusCode).toBe(200);
    expect(listed.json<{ notes: unknown[] }>().notes).toHaveLength(1);
  });

  it('rejects an invalid note payload', async () => {
    const { app } = makeServer();
    apps.push(app);

    for (const payload of [
      { title: '', body: 'text' },
      { title: 'title' },
      { title: 'title', body: 'text', extra: 'nope' },
      { title: '   ', body: 'text' },
    ]) {
      const response = await app.inject({ method: 'POST', url: '/api/notes', payload });
      expect(response.statusCode).toBe(400);
    }
  });

  it('returns 404 for an unknown route', async () => {
    const { app } = makeServer();
    apps.push(app);
    const response = await app.inject({ method: 'GET', url: '/nope' });
    expect(response.statusCode).toBe(404);
  });
});
