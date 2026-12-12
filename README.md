## Local development

Choose one local mode; do not run both at the same time on the default ports.

For local Docker Compose:

```powershell
docker compose up -d --build
```

Open `http://localhost:3000`. The browser calls
`NEXT_PUBLIC_API_URL=http://localhost:8000`.

For host-based development, stop the Compose frontend and backend first, then
run these commands from the repository root in separate terminals:

```powershell
npm run dev:backend
npm run dev:frontend
```

The backend command runs
`uv run uvicorn main:app --port 8000 --reload` from the repository root. The
root launcher loads the backend application and `backend/.env`. If port 3000
is already occupied, Next.js selects port 3001; the local backend accepts
either port. Prefer stopping the conflicting process so the browser continues
to use port 3000.

To run the commands directly instead:

```powershell
uv run uvicorn main:app --port 8000 --reload
```

```powershell
Set-Location .\frontend
npm run dev
```

Use localhost for local frontend and CORS origins; keep the Neon database URL
in `backend/.env`. Do not copy an EC2 IP or production origin into local files.
Set deployment values in the PowerShell build command and in the separate
environment files on EC2, as described in
[AWS_EC2_DEPLOYMENT.md](AWS_EC2_DEPLOYMENT.md).

## Application deployment with Docker Compose

The root `docker-compose.yml` runs the Next.js frontend, FastAPI backend, and Redis. Notes are stored in Neon PostgreSQL, not a local database container. Compose runs Alembic migrations against Neon before starting the backend. Frontend and backend are published on host ports 3000 and 8000; Redis is accessible on localhost port 6379.

### Configuration

Create root `.env` from `.env.example` and `backend/.env` from `backend/.env.example` only if each file does not already exist. Replace the Clerk placeholders and configure the Neon `DATABASE_URL`, Clerk, CORS, and OpenAI in `backend/.env`. Both the backend and migration service read `DATABASE_URL` from that file; Compose overrides only `REDIS_URL`. Never overwrite an existing environment file. The frontend `NEXT_PUBLIC_*` settings are image build arguments; changing them requires rebuilding the frontend. `CLERK_SECRET_KEY` is injected at runtime. Do not put secret values in the Compose file or Docker build arguments.

The browser must be able to resolve `NEXT_PUBLIC_API_URL` (default `http://localhost:8000`); `backend` is only a container-network name. Set `FRONTEND_ORIGIN` and `CLERK_AUTHORIZED_PARTIES` in `backend/.env` to the actual browser origin. For production, use externally reachable HTTPS addresses and protect both environment files.

### Validate and operate

Run from the repository root. The config check does not print resolved environment values:

```powershell
if (-not (Test-Path .env)) { Copy-Item .env.example .env }
if (-not (Test-Path backend/.env)) { Copy-Item backend/.env.example backend/.env }
# Edit .env and backend/.env with valid settings before building or starting.
docker compose config --quiet
docker compose build
docker compose up -d
docker compose ps
docker compose logs -f backend
docker compose stop
docker compose up -d --build backend
```

Use `docker compose logs -f frontend`, `docker compose logs -f redis`, or `docker compose logs migrate` for the other services. `docker compose ps` reports health. Redis has a health check; the backend `/test` and frontend HTTP checks show process responsiveness only, not Neon, Clerk, or OpenAI readiness. Backend startup waits for Redis health and successful migrations. `unless-stopped` restarts services after unexpected exits or host restart, but respects an intentional stop.

If a host port is occupied, change the host side of the mapping (for example `8001:8000`) and update `NEXT_PUBLIC_API_URL` accordingly; changing the frontend host port also requires matching `FRONTEND_ORIGIN` and `CLERK_AUTHORIZED_PARTIES`. Rebuild after changing public frontend values.

The named Redis volume survives normal stops and restarts. The old local PostgreSQL volume is not used or deleted. Do not use `docker compose down -v`, which deletes named volumes.