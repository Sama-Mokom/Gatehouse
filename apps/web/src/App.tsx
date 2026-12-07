import { useCallback, useEffect, useState, type FormEvent } from 'react';

import { metaBuildSha, readAppConfig } from './config';

interface Note {
  id: string;
  title: string;
  body: string;
  word_count: number | null;
  created_at: string;
  archived_at: string | null;
}

type Status = 'loading' | 'ready' | 'error';

function formatTimestamp(value: string): string {
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? value : date.toISOString();
}

export function App() {
  const config = readAppConfig();
  const metaSha = metaBuildSha();
  const [notes, setNotes] = useState<Note[]>([]);
  const [title, setTitle] = useState('');
  const [body, setBody] = useState('');
  const [status, setStatus] = useState<Status>('loading');
  const [error, setError] = useState('');

  const loadNotes = useCallback(async (): Promise<void> => {
    try {
      const response = await fetch(`${config.apiUrl}/notes`, {
        headers: { accept: 'application/json' },
      });
      if (!response.ok) {
        throw new Error(`HTTP ${response.status}`);
      }
      const payload = (await response.json()) as { notes?: Note[] };
      setNotes(Array.isArray(payload.notes) ? payload.notes : []);
      setStatus('ready');
      setError('');
    } catch (caught) {
      setStatus('error');
      setError(caught instanceof Error ? caught.message : 'unknown error');
    }
  }, [config.apiUrl]);

  useEffect(() => {
    void loadNotes();
  }, [loadNotes]);

  async function submit(event: FormEvent<HTMLFormElement>): Promise<void> {
    event.preventDefault();
    setError('');
    try {
      const response = await fetch(`${config.apiUrl}/notes`, {
        method: 'POST',
        headers: { 'content-type': 'application/json', accept: 'application/json' },
        body: JSON.stringify({ title, body }),
      });
      if (!response.ok) {
        const message = await response.text();
        throw new Error(`HTTP ${response.status}: ${message}`);
      }
      setTitle('');
      setBody('');
      await loadNotes();
    } catch (caught) {
      setStatus('error');
      setError(caught instanceof Error ? caught.message : 'unknown error');
    }
  }

  return (
    <div className="shell">
      <header className="hero">
        <p className="eyebrow">Reference CI/CD platform</p>
        <h1>Gatehouse</h1>
        <p className="lede">
          A deliberately small note app used to prove that the image built, scanned, and
          promoted is the image running here.
        </p>
      </header>

      <section className="panel" aria-labelledby="identity-heading">
        <h2 id="identity-heading">Build identity</h2>
        <p className="hint">
          Compare these values with the release manifest and the workflow summary.
        </p>
        <dl className="identity">
          <div>
            <dt>Runtime config SHA</dt>
            <dd data-testid="runtime-build-sha">{config.buildSha}</dd>
          </div>
          <div>
            <dt>HTML meta SHA</dt>
            <dd data-testid="meta-build-sha">{metaSha}</dd>
          </div>
          <div>
            <dt>Public feature flag</dt>
            <dd data-testid="public-flag">{config.publicFlag ? 'enabled' : 'disabled'}</dd>
          </div>
        </dl>
      </section>

      <section className="panel" aria-labelledby="notes-heading">
        <h2 id="notes-heading">Notes</h2>
        <p className="hint">
          Creating a note enqueues a worker job; the word count appears after the worker
          runs.
        </p>

        <form className="note-form" onSubmit={submit}>
          <label>
            Title
            <input
              name="title"
              value={title}
              onChange={(event) => setTitle(event.target.value)}
              maxLength={200}
              required
              placeholder="Example note"
            />
          </label>
          <label>
            Body
            <textarea
              name="body"
              value={body}
              onChange={(event) => setBody(event.target.value)}
              maxLength={10_000}
              required
              rows={4}
              placeholder="Lorem ipsum dolor sit amet"
            />
          </label>
          <button type="submit">Add note</button>
        </form>

        {error ? (
          <p className="error" role="alert">
            {error}
          </p>
        ) : null}

        {status === 'loading' ? <p className="hint">Loading notes…</p> : null}
        {status !== 'loading' && notes.length === 0 ? (
          <p className="hint">No notes yet. Add the first one above.</p>
        ) : null}

        <ul className="notes">
          {notes.map((note) => (
            <li key={note.id}>
              <div className="note-heading">
                <h3>{note.title}</h3>
                <span className="badge">
                  {note.word_count === null ? 'pending render' : `${note.word_count} words`}
                </span>
              </div>
              <p>{note.body}</p>
              <p className="meta">
                Created {formatTimestamp(note.created_at)}
                {note.archived_at ? ` · archived ${formatTimestamp(note.archived_at)}` : ''}
              </p>
            </li>
          ))}
        </ul>
      </section>

      <footer className="footer">
        <p>
          Static shell served by Nginx. Public configuration is generated at container
          start; no API URL or feature flag is baked into this image.
        </p>
      </footer>
    </div>
  );
}
