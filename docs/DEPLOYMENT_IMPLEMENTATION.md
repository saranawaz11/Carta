# Carta Deployment Implementation

## Technology Purpose

| Component | Purpose |
| --- | --- |
| Neon PostgreSQL | Managed persistent storage for users' notes, folders, tasks, tags, summaries, and note chunks, accessed through `DATABASE_URL`. |
| SQLAlchemy | Python ORM, connection pooling, and database queries. |
| Alembic | Versioned PostgreSQL schema and `pgvector` migrations. |
| `pgvector` | Stores 1536-dimension OpenAI embeddings and supports semantic note retrieval. |
| Redis | Seven-day AI conversation/scope state and 15-minute folder-action proposals with atomic state transitions. |
| MCP | Development/automation tooling for GitHub and Spec Kit; not used by the running Carta application. |
| `__pycache__` | Temporary Python bytecode cache; ignored by Git and excluded from Docker builds. It has no production data or deployment role. |

## Required External Services

- Clerk: authentication and JWT verification.
- OpenAI: embeddings, AI chat, and voice transcription.
- Neon PostgreSQL with `vector` support.
- Redis.
- AWS ECR for production backend/frontend images.

## Environment Rules

| File | Required values |
| --- | --- |
| Root `.env` | `NEXT_PUBLIC_*`, `CLERK_SECRET_KEY`, image repository names, image tag |
| `backend/.env` | `DATABASE_URL`, `REDIS_URL`, Clerk issuer/origins, OpenAI key and models |
| `frontend/.env.local` | Local frontend `NEXT_PUBLIC_*` values when running Next.js outside Compose |

Never commit `.env` files. `NEXT_PUBLIC_*` values are public, embedded at frontend build time, and require a frontend rebuild when changed.

## Scenario 1: Run Locally with Host Frontend/Backend, Redis, and Neon

Required because this is the fastest edit/reload workflow; Neon provides durable state, Redis provides expiring AI state, and Alembic keeps the schema current.

### Prerequisites

Install Python 3.11+, `uv`, Node.js 24, npm, Docker, and Git.

### First-Time Setup

```powershell
git clone https://github.com/saranawaz11/Carta.git
Set-Location .\Carta
git switch main
git pull --ff-only

if (-not (Test-Path .env)) { Copy-Item .env.example .env }
if (-not (Test-Path backend\.env)) { Copy-Item backend\.env.example backend\.env }
if (-not (Test-Path frontend\.env.local)) { Copy-Item frontend\.env.example frontend\.env.local }
```

```powershell
docker volume create carta-redis-data
docker run -d --name carta-redis --restart unless-stopped `
  -p 6379:6379 `
  -v carta-redis-data:/data `
  redis:7-alpine redis-server --appendonly yes
```

Set `backend/.env`:

```dotenv
DATABASE_URL=postgresql://USER:PASSWORD@YOUR-NEON-HOST/DATABASE?sslmode=require
REDIS_URL=redis://localhost:6379/0
FRONTEND_ORIGIN=http://localhost:3000
CLERK_AUTHORIZED_PARTIES=http://localhost:3000
CLERK_ISSUER=<clerk-issuer>
OPENAI_API_KEY=<openai-key>
```

Set `frontend/.env.local`:

```dotenv
NEXT_PUBLIC_API_URL=http://localhost:8000
NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY=<clerk-publishable-key>
NEXT_PUBLIC_CLERK_SIGN_IN_URL=/sign-in
NEXT_PUBLIC_CLERK_SIGN_UP_URL=/sign-up
CLERK_SECRET_KEY=<clerk-secret-key>
```

```powershell
uv sync --frozen
Set-Location .\backend
uv run alembic upgrade head
Set-Location ..\frontend
npm ci
Set-Location ..
```

### Each Run

Terminal 1:

```powershell
docker start carta-redis
npm run dev:backend
```

Terminal 2:

```powershell
npm run dev:frontend
```

### Verification

```powershell
curl.exe -fsS http://localhost:8000/test
curl.exe -I http://localhost:3000/
```

Open `http://localhost:3000`, sign in, and test notes, AI chat, tasks, and voice.

### Run Process

`Browser -> Next.js :3000 -> FastAPI :8000 -> Neon PostgreSQL / Redis :6379 -> Clerk and OpenAI`

## Scenario 2: Run Locally with Docker Compose

Required because Compose reproduces container networking, dependency order, health checks, and image behavior without managing each service manually.

The Compose file runs frontend, backend, migrations, and Redis. Both backend and migrations use the Neon `DATABASE_URL` from `backend/.env`; the Compose network hostname for Redis is `redis`.

### First-Time Setup

```powershell
if (-not (Test-Path .env)) { Copy-Item .env.example .env }
if (-not (Test-Path backend\.env)) { Copy-Item backend\.env.example backend\.env }
```

Set root `.env`:

```dotenv
NEXT_PUBLIC_API_URL=http://localhost:8000
NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY=<clerk-publishable-key>
CLERK_SECRET_KEY=<clerk-secret-key>
BACKEND_REPO=carta-backend
FRONTEND_REPO=carta-frontend
IMAGE_TAG=v1.0.0
```

Set `backend/.env`:

```dotenv
DATABASE_URL=<neon-postgresql-url-with-ssl>
CLERK_ISSUER=<clerk-issuer>
CLERK_AUTHORIZED_PARTIES=http://localhost:3000
FRONTEND_ORIGIN=http://localhost:3000
OPENAI_API_KEY=<openai-key>
```

### Build, Migrate, and Start

```powershell
docker compose config --quiet
docker compose build
docker compose up -d
docker compose ps
```

### Each Run

```powershell
docker compose start
docker compose ps
docker compose logs -f backend frontend redis
```

After source or `NEXT_PUBLIC_*` changes:

```powershell
docker compose up -d --build
```

### Stop Without Losing Redis Data

```powershell
docker compose stop
```

Do not run `docker compose down -v`.

### Run Process

`Compose -> Neon migrations succeed and Redis healthy -> FastAPI healthy -> Next.js healthy`

FastAPI connects to the Neon `DATABASE_URL`; the browser reaches `http://localhost:8000`; Redis is bound to localhost port 6379.

## Scenario 3: Run on AWS EC2 with GitHub and ECR

### Production Changes

- Use a domain and HTTPS before public use or voice input.
- Build frontend with `https://api.example.com`; do not use `localhost` or the Docker service name.
- Set exact HTTPS frontend origins in backend CORS, Clerk, and `CLERK_AUTHORIZED_PARTIES`.
- Use Neon/RDS PostgreSQL with `pgvector`, backups, and restricted inbound access.
- Expose only `22`, `80`, and `443`; keep Redis `6379`, frontend `3000`, and backend `8000` private.
- Put Nginx/ALB in front of frontend and backend; preserve WebSocket upgrade and streaming headers.
- Attach an EC2 IAM role with `AmazonEC2ContainerRegistryReadOnly`; do not store AWS keys on EC2.
- Use immutable release tags such as `v1.0.1`, ECR scan-on-push, and lifecycle retention.
- Use GitHub Actions with GitHub OIDC for ECR publishing instead of stored AWS access keys.

### AWS Setup

```text
ECR: carta-backend
ECR: carta-frontend
EC2: Amazon Linux 2023, t3.small or larger, 20 GB gp3, IAM instance profile, Elastic IP
Security group: 22 trusted IP, 80/443 public, 3000/8000/6379 private
DNS: carta.example.com -> EC2/ALB; api.example.com -> EC2/ALB
```

### Build and Push from GitHub/Workstation

```powershell
$AWS_REGION = "ap-south-1"
$AWS_ACCOUNT_ID = (aws sts get-caller-identity --query Account --output text).Trim()
$ECR_REGISTRY = "$AWS_ACCOUNT_ID.dkr.ecr.$AWS_REGION.amazonaws.com"
$IMAGE_TAG = "v1.0.1"

aws ecr describe-repositories --region $AWS_REGION --repository-names carta-backend *> $null
if ($LASTEXITCODE -ne 0) {
  aws ecr create-repository --region $AWS_REGION --repository-name carta-backend `
    --image-scanning-configuration scanOnPush=true
}

aws ecr describe-repositories --region $AWS_REGION --repository-names carta-frontend *> $null
if ($LASTEXITCODE -ne 0) {
  aws ecr create-repository --region $AWS_REGION --repository-name carta-frontend `
    --image-scanning-configuration scanOnPush=true
}

aws ecr get-login-password --region $AWS_REGION |
  docker login --username AWS --password-stdin $ECR_REGISTRY

docker build -t "$ECR_REGISTRY/carta-backend`:$IMAGE_TAG" .\backend
docker build `
  -t "$ECR_REGISTRY/carta-frontend`:$IMAGE_TAG" `
  --build-arg NEXT_PUBLIC_API_URL=https://api.example.com `
  --build-arg NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY=<clerk-publishable-key> `
  --build-arg NEXT_PUBLIC_CLERK_SIGN_IN_URL=/sign-in `
  --build-arg NEXT_PUBLIC_CLERK_SIGN_UP_URL=/sign-up `
  .\frontend

docker push "$ECR_REGISTRY/carta-backend`:$IMAGE_TAG"
docker push "$ECR_REGISTRY/carta-frontend`:$IMAGE_TAG"
```

### EC2 First-Time Setup

```bash
sudo dnf update -y
sudo dnf install -y docker git unzip docker-compose-plugin
sudo systemctl enable --now docker
sudo usermod -aG docker ec2-user
exit
```

Reconnect, then:

```bash
git clone https://github.com/saranawaz11/Carta.git
cd Carta
git switch main
cp -n .env.example .env
cp -n backend/.env.example backend/.env
chmod 600 .env backend/.env
```

Set `.env`:

```dotenv
AWS_REGION=ap-south-1
BACKEND_REPO=<account>.dkr.ecr.ap-south-1.amazonaws.com/carta-backend
FRONTEND_REPO=<account>.dkr.ecr.ap-south-1.amazonaws.com/carta-frontend
IMAGE_TAG=v1.0.1
NEXT_PUBLIC_API_URL=https://api.example.com
NEXT_PUBLIC_CLERK_PUBLISHABLE_KEY=<clerk-publishable-key>
CLERK_SECRET_KEY=<clerk-secret-key>
```

Set `backend/.env`:

```dotenv
DATABASE_URL=<managed-postgresql-url-with-ssl>
REDIS_URL=redis://redis:6379/0
CLERK_ISSUER=<clerk-issuer>
CLERK_AUTHORIZED_PARTIES=https://carta.example.com
FRONTEND_ORIGIN=https://carta.example.com
OPENAI_API_KEY=<openai-key>
```

### Pull, Migrate, and Start

```bash
set -a
source .env
set +a

ECR_REGISTRY="${BACKEND_REPO%%/*}"
aws ecr get-login-password --region "$AWS_REGION" |
  docker login --username AWS --password-stdin "$ECR_REGISTRY"

docker compose -f docker-compose.ecr.yml config --quiet
docker compose -f docker-compose.ecr.yml pull
docker compose -f docker-compose.ecr.yml up -d redis
docker compose -f docker-compose.ecr.yml run --rm --no-deps backend alembic upgrade head
docker compose -f docker-compose.ecr.yml up -d
docker compose -f docker-compose.ecr.yml ps
```

### Verification

```bash
curl -fsS http://127.0.0.1:8000/test
curl -I http://127.0.0.1:3000/
docker compose -f docker-compose.ecr.yml logs --tail=200 backend frontend redis
```

Verify sign-in, notes, folders, tasks, embeddings/search, chat, and voice over HTTPS.

### New Release Process

```text
GitHub main commit
-> build/test
-> create unique tag
-> build backend/frontend
-> scan and push ECR images
-> update IMAGE_TAG on EC2
-> pull images
-> back up database
-> run Alembic migration
-> recreate Compose services
-> health and smoke test
```

```bash
cd ~/Carta
git pull --ff-only
nano .env
# Set IMAGE_TAG=<new-release-tag>

set -a
source .env
set +a

aws ecr get-login-password --region "$AWS_REGION" |
  docker login --username AWS --password-stdin "${BACKEND_REPO%%/*}"

docker compose -f docker-compose.ecr.yml pull
docker compose -f docker-compose.ecr.yml run --rm --no-deps backend alembic upgrade head
docker compose -f docker-compose.ecr.yml up -d
docker compose -f docker-compose.ecr.yml ps
```

### Production Operations

```bash
docker compose -f docker-compose.ecr.yml logs -f backend
docker compose -f docker-compose.ecr.yml logs --tail=200 frontend redis
docker system df
docker image ls
docker image prune -f
```

- Maintain PostgreSQL backups and a tested restore process.
- Monitor CPU, memory, disk, container health, application logs, database connections, and ECR scan findings.
- Rotate Clerk, OpenAI, and database credentials.
- Keep a previous image tag available for rollback.
- Test migrations and rollback compatibility before production.
- Schedule `scripts/cleanup_completed_tasks.py` only after confirming retention policy.
