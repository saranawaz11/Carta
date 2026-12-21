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

## AWS Terraform

The `iac` stacks keep shared state, budget, DNS and release artifacts separate
from the dev and prod hosts; the CloudTrail audit stack is optional. Each host
uses an EIP and public subnet without a NAT gateway. Redis keeps its separate
volume and snapshots because it stores chat history and in-progress actions.
Dev can be stopped outside working hours, but its status alarm treats missing
data as a failure and will alert while it is stopped.

Dev defaults to `t3.small` and 14-day log retention; prod defaults to
`t3.medium` and 30 days. Existing `*.tfvars` values override these defaults:
update them too. These files are Git-ignored; preserve the prod availability
zone and Redis volume size when configuring another workstation. Reducing log
retention eventually deletes older logs.
Existing EBS volumes cannot be shrunk: retain the 30 GB dev root disk, or
set 20 GB when creating or deliberately rebuilding the host after backing up
its root disk. Rebuilding requires host setup and deployment again. Do not
shrink the existing Redis volume.

### Deployment name

Set `PROJECT_NAME` once in `deploy/config/app.env` for the deployment shell
scripts and release bundle. Use lowercase letters, digits and single hyphens.
The default `carta-studio` keeps the existing AWS names and derives the host
and Docker name `carta`. A trailing `-studio` is removed for host names;
otherwise the project name is used as-is. The Redis filesystem label uses
the first ten characters of the host name plus `-redis`. Different project
names can therefore share a host name or filesystem label; do not deploy
them onto the same host or attach volumes with conflicting labels.

Terraform is configured separately: set its `project` variable to the same
value in bootstrap, artifacts, dev, prod and the optional audit stack. Check
their ignored `*.tfvars` files and backend/state configuration; changing the
shell setting does not rename Terraform resources or move state. The domain,
Clerk issuer and public URLs are independent and must be configured separately.
The `CARTA_*` log markers are stable monitoring identifiers, not resource names.
For an existing host, rerun `deploy/scripts/install-host.sh` before deploying
the first release with this naming configuration; the host and release names
must match.

**Do not change the name in place on a running deployment.** Terraform may
replace resources, while existing services, Redis mounts and data remain under
the old names; changing a setting does not migrate them. Back up and test
restoring Redis and other data, review every stack's plan and state, and plan
a maintenance window. Prefer deploying a new host with the new name, restoring
the data without formatting an existing volume, reinstalling host setup and
deploying a new release, then deliberately cutting over the EIP/DNS. Existing
instances ignore user-data changes, so changing Terraform alone will not
reconfigure their mounts. Keep the old resources until the new deployment and
backups are verified; handle EIP, DNS and state ownership explicitly.

### Automated production release

Publishing a stable `vX.Y.Z` GitHub release triggers the production workflow.
The release notes must contain exactly one `migration-compatible: true` line.
Only add this attestation after confirming the release's migrations are compatible.
If verification fails because the line is missing or incorrect, correct the
release notes and rerun the failed job; verification reads the current release
metadata. Runs created before this change use the original workflow and event,
so publish a new release from a commit containing this change instead.
The workflow verifies that the tag is unchanged, reachable from `main`, and
still names the latest stable release; runs the application checks; and waits
for approval in the protected `production` environment before using OIDC.

Production runs are serialized without cancelling an in-flight deployment. A
queued run is rechecked before and after publication, so an older release cannot
overwrite a newer approved release. After publication, the workflow deploys the
exact manifest version over SSM, runs the public smoke checks, and records the
commit, manifest identifiers, image digests, health result, and log links in the
Actions summary. Manual `run-deploy.sh prod` deployments still require the
interactive `deploy prod` confirmation.

### First-time GitHub and AWS setup

1. Confirm the operator is authenticated to the intended GitHub repository and
   AWS account. Never print an OIDC token or access key.
2. Run `deploy/scripts/check-prereqs.sh` with an operator profile. It validates
   the expected account/region, OIDC provider audience, exact production-subject
   role trust, permissions, resources, host state, DNS, and public health.
3. Run `deploy/scripts/setup-github.sh` with repository-admin permissions. It
   configures the protected `production` environment, required reviewer, tag-only
   deployment policy, release protections, and non-secret OIDC variables.
4. In GitHub, verify required review, disabled administrator bypass, the
   `v*.*.*` tag-only policy, protected `main`, and immutable `v*` tags.
5. Run the `OIDC production preflight` workflow from an existing allowed
   `vX.Y.Z` tag. It is approval-gated, assumes the production role, checks its
   exact identity, and performs read-only EC2, ECR, and S3 discovery only.
6. Exercise CI on a pull request before the first low-risk production release.

OIDC policy simulation is advisory: resource policies and runtime request
conditions still require the real protected preflight. Do not add fallback AWS
access-key secrets to the workflows. After OIDC and production deployment are
proven, inventory other consumers, then remove obsolete repository/environment
AWS secrets. Deactivate and later delete only unused keys for the dedicated CI
user; never alter the separate operator user's keys or remove rollback access
before the OIDC path is verified.

### Failed runs and recovery

Re-run a GitHub release job only after the approval and release metadata remain
unchanged. If the immutable manifest was already written, `release.sh` validates
its environment, release, commit, compatibility decision, image digests, and S3
VersionId, then reuses it without rebuilding or overwriting images. If an image
tag exists but the manifest does not, the publication was partial: do not keep
retrying that tag; create a new `vX.Y.Z` release after reviewing the failure.

SSM and deployment failures remain visible in the Actions job. To inspect the
exact host-side attempt, find the command ID in the job and run:

```bash
aws ssm get-command-invocation \
  --command-id <command-id> --instance-id <instance-id> \
  --query '{Status:Status,Output:StandardOutputContent,Error:StandardErrorContent}'
aws logs tail /carta-studio-lab/prod/deploy --since 2h
```

The launcher records successful releases in
`/var/lib/carta-studio-lab/state/current.json` and preserves the previous verified release
in `previous.json`. Read either file on the production host and confirm its
`key` and `versionId` against S3 before a manual recovery:

```bash
aws s3api get-object \
  --bucket carta-studio-lab-releases-912243546242-us-east-1 \
  --key <release-key> --version-id <s3-version-id> manifest.json
jq . manifest.json
deploy/scripts/run-deploy.sh prod <release-key> <s3-version-id> \
  --expected-release <vX.Y.Z> --expected-commit <40-character-sha>
```

Review database expand/contract compatibility and the migration history before
redeploying an older release. Automation never adds `--accept-newer-schema` or
`--accept-incompatible`; neither application nor database rollback is automatic.
Those overrides require a separately reviewed manual procedure and backup.

After a successful public smoke test, manually verify production Clerk sign-in,
create and retrieve a disposable note, streaming chat, a WebSocket connection,
and microphone input. DNS, TLS, frontend, and `/api/ready` checks do not prove
those signed-in browser flows.

Prod serves `cartastudio.me`, while dev serves `dev.cartastudio.me`. Before
applying prod, check whether an apex A record already exists and who owns it.
Terraform does not overwrite existing records. If prod state already tracks
`prod.cartastudio.me`, back up state and remove that record from state with
`terraform state rm 'module.host.aws_route53_record.host[0]'` from
`iac/environments/prod` (the old AWS record remains). Import an existing apex
record with `terraform import -var-file=prod.tfvars 'module.host.aws_route53_record.host[0]' '<zone-id>_cartastudio.me_A'`;
if another Terraform state manages it, remove it from that state first. Import
before planning; if there is no apex record, let Terraform create it. Coordinate
the cutover and inspect the plan before changing traffic. Once DNS points to
the prod EIP, stop the existing proxy if it occupies port 80, run host setup
with a Certbot email, deploy, and smoke-test prod. Certbot uses standalone
mode, so plan for downtime. Remove the old subdomain record separately only
after confirming it is unused.

### Monitoring

Apply the environment Terraform plans, then rerun
`deploy/scripts/install-host.sh <dev|prod> <certbot-email>` on each existing
host to install the CloudWatch agent and host-health timer. Publish and deploy a
new release to enable the nginx status logs and backend signals. Confirm the
SNS email subscription; outside `us-east-1`, the Route 53 alarm uses a second
SNS topic in `us-east-1`, which also requires confirmation. Before applying,
review the extra recurring costs for the health check, custom metrics, alarms,
and ingested logs. Per environment this adds up to 16 alarms, eight log-derived
metrics, host metrics, and one health check, in addition to existing alarms.
Alarms may fire until the host is set up and a release is deployed.

The public Route 53 check requests `https://<host>/api/ready` and alerts when
it is unhealthy. It exercises nginx, backend, and the database, but Route 53
does **not** validate the TLS certificate; the separate certificate-expiry
alarm checks expiration only and is enabled by default. Existing `*.tfvars` can
override `enable_cert_alarm`; enable it after the host publishes its metric.
The host monitor also checks that all four containers are running, Redis is
healthy, and the Redis volume is mounted. It does not count container restarts.

Memory over 85% and either root or Redis disk over 80% for five minutes alert;
missing host metrics also alert. Nginx 5xx alerts at five events per five
minutes, and 401s at ten. Backend errors, failed deploys, and OpenAI,
transcription, Redis, or database error signals alert on one event per five
minutes. Tune these thresholds for actual traffic. OpenAI and Redis log
signals cover the instrumented error paths, not every possible SDK failure.
The DLM alarms report failed snapshot creation and missing daily successes;
the missing alarm can take more than two days to fire because CloudWatch
evaluates sparse daily metrics. Check snapshots and test restores separately.

New nginx access logs contain only status codes, and the added backend signals
omit request contents and tokens. Do not put credentials in URLs or enable
request-body logging. Existing application exception logs should also be
reviewed before forwarding sensitive workloads. Log retention is 14 days in
dev and 30 days in prod unless overridden. Set an OpenAI spend alert in the
OpenAI dashboard separately; AWS Budgets does not track that bill. Stopping dev
will also trigger missing-data and public-health alarms.

For permanent, console-only cleanup and domain guidance, see
[SHUTDOWN.md](SHUTDOWN.md).