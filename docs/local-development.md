# Local development

The local stack is the same two images and the same compose contract as
staging. It exists to make the pipeline mechanisms observable without an AWS
account: migrations, a worker, a scheduler, runtime configuration, a version
endpoint, health checks, and tests.

## Start

```bash
make up
```

Open http://127.0.0.1:8080. The first run builds both images, waits for
PostgreSQL, runs migrations once, then starts the API, worker, scheduler, and
web. Only the web port is published; `/api` is proxied by Nginx.

If you do not have `make`:

```bash
APP_BUILD_SHA="$(git rev-parse HEAD)" \
APP_BUILD_TIME="$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
docker compose -f deploy/compose.local.yaml up -d --build
```

## Commands

| Command | What it does |
|---|---|
| `make up` | Build and start everything |
| `make down` | Stop everything, keep the database volume |
| `make reset` | Stop and delete the database volume (destructive) |
| `make logs` | Follow all logs |
| `make ps` | Show service status |
| `make test` | API, web, config validator, and scan helper tests |
| `make lint` | ESLint, TypeScript, and Python compilation checks |
| `make compose-check` | Validate both compose files without a daemon |
| `make verify` | Full local verification script |

## What to look at

- **Build identity.** The web page shows the runtime `config.js` SHA and the
  HTML meta SHA. The API exposes `/api/version`. They should all equal the
  commit SHA that `make up` exported.
- **Runtime configuration.** The web image contains no API URL or feature flag.
  `/config.js` is written at container start from `APP_API_URL` and
  `APP_PUBLIC_FLAG`. Change those variables in `deploy/compose.local.yaml`, run
  `make up` again, and the same image reports the new values. The file is served
  with `Cache-Control: no-store`.
- **Worker.** Add a note; the word count appears after the worker processes the
  `notes.render` job. `docker compose logs worker` shows the job.
- **Scheduler.** It enqueues an archival job every hour. The job archives notes
  older than 30 days; the seeded demo has none, so it logs `archived 0`.
- **Migrations.** The `migrate` service runs once and exits. `make ps` shows it
  as exited with code 0.

## Tests

```bash
npm --prefix apps/api test          # unit tests, no database
npm --prefix apps/api run test:integration  # needs DATABASE_URL
npm --prefix apps/web test
python3 -m unittest discover -s .github/scripts/tests -p "test_*.py"
python3 -m unittest discover -s .github/scripts/security_scan/tests -p "test_*.py"
```

The integration suite expects a real PostgreSQL and is what CI runs with a
service container:

```bash
docker run -d --name gatehouse-test-db \
  -e POSTGRES_USER=gatehouse -e POSTGRES_PASSWORD=gatehouse-test-only \
  -e POSTGRES_DB=gatehouse_test -p 5432:5432 postgres:16.16-alpine
DATABASE_URL=postgres://gatehouse:gatehouse-test-only@127.0.0.1:5432/gatehouse_test \
  npm --prefix apps/api run test:integration
docker rm -f gatehouse-test-db
```

## Reset

```bash
make reset
make up
```

`make reset` deletes the database volume. It does not touch images or the
repository.

## Common local failures

| Symptom | Cause | Fix |
|---|---|---|
| `port is already allocated` on 8080 | Another process owns the port | Stop it, or change the published port in `deploy/compose.local.yaml` |
| `api` keeps restarting with `DATABASE_URL is required` | Compose env did not reach the container | Re-run `make up`; check `docker compose -f deploy/compose.local.yaml config` |
| `migrate` exits non-zero | Database not ready or migration SQL invalid | `make logs`; `docker compose -f deploy/compose.local.yaml logs migrate` |
| Web shows `0000…` build SHA | The image was built without `APP_BUILD_SHA` | Run through `make up` or pass the build args explicitly |
| `config.js` 404 | The web entrypoint did not run | Check `docker compose logs web`; regenerate with `make up --force-recreate` |
| Worker does not update the word count | Job was enqueued but worker is stopped or polling is slow | Check `docker compose ps worker`; wait a few seconds or inspect logs |
| `docker compose config` fails on `${API_IMAGE}` | You used the staging file without an env file | Use `--env-file deploy/env/.env.staging.example` for a syntax check |

## Why the local stack is not staging

Local compose builds images and publishes a port. Staging compose consumes
digests and publishes `127.0.0.1:8080` only. The config validator enforces that
the staging file contains no `build:` key, so the two paths cannot quietly
collapse into one.
