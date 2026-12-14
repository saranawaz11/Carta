#!/bin/bash
# Runs on the host as root from the verified deployment-config bundle.
# Args: <manifest.json> <release-key> <s3-version-id> [--accept-newer-schema] [--accept-incompatible]
set -Eeuo pipefail
umask 077
export PATH="$PATH:/snap/bin"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$HERE/names.sh"
EXPECTED_PROJECT="$PROJECT_NAME"
unset PROJECT_NAME
source "/etc/${APP_NAME}/host.env"
[ "${PROJECT_NAME:-}" = "$EXPECTED_PROJECT" ] || {
  echo "ERROR: host project name is missing or differs from the release; rerun host setup" >&2
  exit 2
}
export PROJECT_NAME

MANIFEST="$1"; KEY="$2"; VERSION_ID="$3"; shift 3
ACCEPT_NEWER=0; ACCEPT_INCOMPAT=0
for flag in "$@"; do
  case "$flag" in
    --accept-newer-schema) ACCEPT_NEWER=1 ;;
    --accept-incompatible) ACCEPT_INCOMPAT=1 ;;
    *) echo "unknown flag: $flag" >&2; exit 2 ;;
  esac
done

REGISTRY="${ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
STATE="/var/lib/${APP_NAME}/state"
LOG_GROUP="/${PROJECT_NAME}/${ENVIRONMENT}/deploy"
LOG_STREAM="deploys-$(date -u +%F)"
mkdir -p "$STATE"

log() {
  local msg="$1" ts
  ts=$(( $(date +%s) * 1000 ))
  echo "$(date -u +%FT%TZ) $msg"
  echo "{\"time\":\"$(date -u +%FT%TZ)\",\"key\":\"$KEY\",\"versionId\":\"$VERSION_ID\",\"msg\":$(jq -Rn --arg m "$msg" '$m')}" >> "/var/lib/${APP_NAME}/deployments.jsonl"
  local stream_error
  if ! stream_error=$(aws logs create-log-stream --log-group-name "$LOG_GROUP" --log-stream-name "$LOG_STREAM" --region "$AWS_REGION" 2>&1); then
    if [[ "$stream_error" != *ResourceAlreadyExistsException* ]]; then
      echo "WARNING: could not create CloudWatch deployment log stream: $stream_error" >&2
    fi
  fi
  if ! aws logs put-log-events --log-group-name "$LOG_GROUP" --log-stream-name "$LOG_STREAM" --region "$AWS_REGION" \
    --log-events "[{\"timestamp\":$ts,\"message\":$(jq -Rn --arg m "$msg" '$m')}]" >/dev/null; then
    echo "WARNING: could not publish deployment log to CloudWatch" >&2
  fi
}
trap 'log "FAILED at line $LINENO. Running release: $(jq -r .key "$STATE/current.json" 2>/dev/null || echo none)"' ERR

RELEASE=$(jq -r .release "$MANIFEST")
log "START release=$RELEASE env=$ENVIRONMENT"

# Do not migrate or replace services unless the HTTPS configuration can start.
if [ ! -s "/etc/letsencrypt/live/${SERVER_NAME}/fullchain.pem" ] \
  || [ ! -s "/etc/letsencrypt/live/${SERVER_NAME}/privkey.pem" ]; then
  log "ERROR TLS certificate is missing; run deploy/scripts/install-host.sh with a Certbot email before deploying"
  exit 2
fi

# ---- 1) validate the manifest
jq -e --arg env "$ENVIRONMENT" --arg reg "$REGISTRY" --arg project "$PROJECT_NAME" -f "$HERE/manifest-check.jq" "$MANIFEST" >/dev/null \
  || { log "ERROR manifest failed validation (environment, registry or digest format)"; exit 3; }
[ "$KEY" = "releases/${ENVIRONMENT}/${RELEASE}.json" ] \
  || { log "ERROR manifest key does not match its release/environment"; exit 3; }

# ---- 2) verify and pull the exact images by digest
aws ecr get-login-password --region "$AWS_REGION" | docker login --username AWS --password-stdin "$REGISTRY" >/dev/null
for svc in frontend backend; do
  repo=$(jq -r ".images.$svc.repository" "$MANIFEST")
  digest=$(jq -r ".images.$svc.digest" "$MANIFEST")
  found=$(aws ecr batch-get-image --repository-name "${PROJECT_NAME}-$svc" --image-ids imageDigest="$digest" \
            --region "$AWS_REGION" --query 'images[0].imageId.imageDigest' --output text)
  [ "$found" = "$digest" ] || { log "ERROR $svc digest $digest is not in ECR"; exit 4; }
  docker pull "$repo@$digest" >/dev/null
  docker image inspect "$repo@$digest" --format '{{range .RepoDigests}}{{println .}}{{end}}' | grep -qx "$repo@$digest" \
    || { log "ERROR $svc pulled image digest mismatch"; exit 4; }
  export "${svc^^}_IMAGE=$repo@$digest"
done

# ---- 3) secrets -> restricted env files (never echoed, never in command lines)
backend_tmp=$(mktemp "/etc/${APP_NAME}/.backend.env.XXXXXX")
frontend_tmp=$(mktemp "/etc/${APP_NAME}/.frontend.env.XXXXXX")
trap 'rm -f "$backend_tmp" "$frontend_tmp"' EXIT
declare -A SECRET_ENV=( [database-url]=DATABASE_URL [openai-api-key]=OPENAI_API_KEY [clerk-secret-key]=CLERK_SECRET_KEY )
for name in "${!SECRET_ENV[@]}"; do
  value=$(aws secretsmanager get-secret-value --secret-id "${PROJECT_NAME}/${ENVIRONMENT}/${name}" \
            --region "$AWS_REGION" --query SecretString --output text)
  printf '%s=%s\n' "${SECRET_ENV[$name]}" "$value" >> "$backend_tmp"
  if [ "$name" = "clerk-secret-key" ]; then
    printf 'CLERK_SECRET_KEY=%s\n' "$value" >> "$frontend_tmp"
  fi
done
chown root:root "$backend_tmp" "$frontend_tmp"
chmod 600 "$backend_tmp" "$frontend_tmp"
mv "$backend_tmp" "/etc/${APP_NAME}/backend.env"
mv "$frontend_tmp" "/etc/${APP_NAME}/frontend.env"
trap - EXIT

# ---- 4) compose settings
CLERK_ISSUER=$(jq -er --arg env "$ENVIRONMENT" '.[$env] | select(type == "string" and startswith("https://"))' "$HERE/clerk-issuers.json")
export ENVIRONMENT AWS_REGION SERVER_NAME CLERK_ISSUER CONFIG_DIR="$HERE"
export NGINX_TEMPLATE_NAME=https.conf.template
MODE=https; SCHEME=https; PORT=443
COMPOSE=(docker compose --project-name "$APP_NAME" -f "$HERE/docker-compose.yml")

# ---- 5) database migration, exactly once, compatibility-checked
TARGET_REV=$(jq -r .migration.revision "$MANIFEST")
set +e
CURRENT_OUT=$("${COMPOSE[@]}" run --rm --no-deps -T backend alembic current 2>&1)
set -e
if grep -q "Can't locate revision" <<<"$CURRENT_OUT"; then
  [ "$ACCEPT_NEWER" -eq 1 ] || { log "ERROR database is newer than this release (rollback). Confirm expand/contract compatibility, then rerun with --accept-newer-schema"; exit 5; }
  log "WARN database schema is ahead of this release; skipping migration"
else
  if [ "$(jq -r .migration.compatibleWithPrevious "$MANIFEST")" != "true" ] && [ "$ACCEPT_INCOMPAT" -ne 1 ]; then
    log "ERROR migration is not backward compatible. Confirm a verified Neon backup, then rerun with --accept-incompatible"; exit 5
  fi
  "${COMPOSE[@]}" run --rm --no-deps -T backend alembic upgrade head
  AFTER=$("${COMPOSE[@]}" run --rm --no-deps -T backend alembic current 2>&1)
  grep -q "$TARGET_REV" <<<"$AFTER" || { log "ERROR database revision does not match manifest revision $TARGET_REV"; exit 5; }
fi

# ---- 6) start services
"${COMPOSE[@]}" up -d --remove-orphans

# ---- 7) health checks
wait_for() {
  local desc="$1"; shift
  for _ in $(seq 1 30); do
    if "$@" >/dev/null 2>&1; then log "OK $desc"; return 0; fi
    sleep 5
  done
  log "FAIL $desc"; return 1
}
CURL=(curl -fsS --resolve "${SERVER_NAME}:${PORT}:127.0.0.1")
wait_for "redis ping" "${COMPOSE[@]}" exec -T redis redis-cli ping
wait_for "frontend through proxy" "${CURL[@]}" "${SCHEME}://${SERVER_NAME}/" -o /dev/null
wait_for "backend /ready (Neon + Redis) through proxy" "${CURL[@]}" "${SCHEME}://${SERVER_NAME}/api/ready" -o /dev/null

# ---- 8) record the outcome
[ -f "$STATE/current.json" ] && cp "$STATE/current.json" "$STATE/previous.json"
jq -n --arg key "$KEY" --arg vid "$VERSION_ID" --arg rel "$RELEASE" --arg t "$(date -u +%FT%TZ)" \
  '{key:$key,versionId:$vid,release:$rel,deployedAt:$t}' > "$STATE/current.json"
log "SUCCESS release=$RELEASE mode=$MODE"
echo "Manual checks still needed: Clerk sign-in, WebSocket, streaming, microphone (real browser)."