#!/bin/bash
# Usage: host-setup.sh <env> <account-id> <region> <server-name> <release-bucket> <letsencrypt-email> <project>
set -euo pipefail
export PATH="$PATH:/snap/bin"
ENVIRONMENT=$1; ACCOUNT_ID=$2; AWS_REGION=$3; SERVER_NAME=$4; RELEASE_BUCKET=$5
CERTBOT_EMAIL="${6:-}"
PROJECT_NAME="${7:?project name required}"
if [[ ! "$PROJECT_NAME" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]]; then
  echo "ERROR: invalid project name" >&2
  exit 1
fi
APP_NAME="${PROJECT_NAME%-studio}"
REDIS_LABEL="${APP_NAME:0:10}-redis"
METRICS_PREFIX="${APP_NAME^}"

apt-get update -y
apt-get install -y certbot
mkdir -p "/etc/${APP_NAME}" "/opt/${APP_NAME}/config" "/var/lib/${APP_NAME}/state" /var/www/letsencrypt
chmod 700 "/etc/${APP_NAME}"

if [ ! -s "/etc/letsencrypt/live/${SERVER_NAME}/fullchain.pem" ] \
  || [ ! -s "/etc/letsencrypt/live/${SERVER_NAME}/privkey.pem" ]; then
  [ -n "$CERTBOT_EMAIL" ] || { echo "ERROR: a Certbot email is required to request the initial TLS certificate" >&2; exit 1; }
  certbot certonly --standalone --non-interactive --agree-tos \
    --email "$CERTBOT_EMAIL" --domain "$SERVER_NAME"
fi

cat > "/etc/${APP_NAME}/host.env" <<EOF
ENVIRONMENT=$ENVIRONMENT
ACCOUNT_ID=$ACCOUNT_ID
AWS_REGION=$AWS_REGION
SERVER_NAME=$SERVER_NAME
RELEASE_BUCKET=$RELEASE_BUCKET
PROJECT_NAME=$PROJECT_NAME
REDIS_LABEL=$REDIS_LABEL
METRICS_PREFIX=$METRICS_PREFIX
EOF
chmod 600 "/etc/${APP_NAME}/host.env"

# Collect host memory and both filesystem metrics; Docker sends container logs.
if [ ! -x /opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl ]; then
  AGENT_DEB=$(mktemp)
  trap 'rm -f "$AGENT_DEB"' EXIT
  curl -fsSL --retry 3 https://amazoncloudwatch-agent.s3.amazonaws.com/ubuntu/amd64/latest/amazon-cloudwatch-agent.deb -o "$AGENT_DEB"
  dpkg -i "$AGENT_DEB"
  rm -f "$AGENT_DEB"
  trap - EXIT
fi
cat > "/etc/${APP_NAME}/cloudwatch-agent.json" <<AGENT
{
  "agent": { "metrics_collection_interval": 60 },
  "metrics": {
    "append_dimensions": { "InstanceId": "\${aws:InstanceId}" },
    "aggregation_dimensions": [["InstanceId", "path"]],
    "metrics_collected": {
      "mem": { "measurement": ["used_percent"] },
      "disk": {
        "resources": ["/", "/var/lib/${APP_NAME}/redis"],
        "measurement": ["used_percent"],
        "drop_original_metrics": ["used_percent"]
      }
    }
  }
}
AGENT
/opt/aws/amazon-cloudwatch-agent/bin/amazon-cloudwatch-agent-ctl \
  -a fetch-config -m ec2 -s -c "file:/etc/${APP_NAME}/cloudwatch-agent.json"
systemctl enable amazon-cloudwatch-agent

{
printf '#!/bin/bash\nAPP_NAME=%q\n' "$APP_NAME"
cat <<'HEALTH'
set -euo pipefail
export PATH="$PATH:/snap/bin"
export AWS_MAX_ATTEMPTS=2
source "/etc/${APP_NAME}/host.env"
failures=0
for service in proxy frontend backend redis; do
  ids=$(docker ps -q --filter "label=com.docker.compose.project=${APP_NAME}" \
    --filter "label=com.docker.compose.service=$service")
  if [ -z "$ids" ]; then
    echo "Missing running container: $service" >&2
    failures=$((failures + 1))
    continue
  fi
  while IFS= read -r id; do
    health=$(docker inspect --format '{{if .State.Health}}{{.State.Health.Status}}{{else}}none{{end}}' "$id")
    if [ "$health" != "none" ] && [ "$health" != "healthy" ]; then
      echo "Unhealthy container: $service ($health)" >&2
      failures=$((failures + 1))
    fi
  done <<< "$ids"
done
if ! findmnt -rn -M "/var/lib/${APP_NAME}/redis" -o LABEL | grep -Fxq "$REDIS_LABEL"; then
  echo "Redis data volume is not mounted" >&2
  failures=$((failures + 1))
fi
aws cloudwatch put-metric-data --region "$AWS_REGION" --namespace "${METRICS_PREFIX}/Host" \
  --metric-name HostChecksFailed --dimensions Environment="$ENVIRONMENT" \
  --value "$failures" --unit Count --cli-connect-timeout 5 --cli-read-timeout 10
HEALTH
} > "/usr/local/bin/${APP_NAME}-host-health"
chmod 755 "/usr/local/bin/${APP_NAME}-host-health"
cat > "/etc/systemd/system/${APP_NAME}-host-health.service" <<UNIT
[Unit]
Description=Publish ${APP_NAME} container and Redis volume health
After=docker.service

[Service]
Type=oneshot
ExecStart=/usr/local/bin/${APP_NAME}-host-health
UNIT
cat > "/etc/systemd/system/${APP_NAME}-host-health.timer" <<UNIT
[Unit]
Description=Check ${APP_NAME} host health every minute

[Timer]
OnBootSec=60
OnUnitActiveSec=60

[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now "${APP_NAME}-host-health.timer"

# ---- launcher: the trust anchor. Fetches + verifies a release, then runs its deploy.sh
{
printf '#!/bin/bash\nAPP_NAME=%q\n' "$APP_NAME"
cat <<'LAUNCHER'
# launcher <release-key> <s3-version-id> [flags passed to deploy.sh]
set -euo pipefail
umask 077
export PATH="$PATH:/snap/bin"
source "/etc/${APP_NAME}/host.env"
KEY="${1:?release key}"; VERSION_ID="${2:?s3 version id}"; shift 2
case "$KEY" in "releases/${ENVIRONMENT}/"*.json) ;; *) echo "ERROR: key must be under releases/${ENVIRONMENT}/"; exit 2 ;; esac

WORK=
on_exit() {
  local result=$? stream_error timestamp
  if [ -n "$WORK" ]; then rm -rf "$WORK"; fi
  if [ "$result" -eq 0 ]; then return; fi
  timestamp=$(( $(date +%s) * 1000 ))
  local group="/${PROJECT_NAME}/${ENVIRONMENT}/deploy" stream="deploys-$(date -u +%F)"
  if ! stream_error=$(aws logs create-log-stream --log-group-name "$group" --log-stream-name "$stream" --region "$AWS_REGION" 2>&1); then
    if [[ "$stream_error" != *ResourceAlreadyExistsException* ]]; then
      echo "WARNING: could not create deployment log stream: $stream_error" >&2
    fi
  fi
  if ! aws logs put-log-events --log-group-name "$group" --log-stream-name "$stream" --region "$AWS_REGION" \
    --log-events "timestamp=$timestamp,message=CARTA_DEPLOY_FAILED" >/dev/null; then
    echo "WARNING: could not publish launcher failure to CloudWatch" >&2
  fi
}
trap on_exit EXIT

exec 9>"/var/lock/${APP_NAME}-deploy.lock"
flock -n 9 || { echo "ERROR: another deploy is running"; exit 2; }

WORK=$(mktemp -d "/opt/${APP_NAME}/tmp.XXXXXX")
aws s3api get-object --bucket "$RELEASE_BUCKET" --key "$KEY" --version-id "$VERSION_ID" --region "$AWS_REGION" "$WORK/manifest.json" >/dev/null
CFG_VERSION=$(jq -er '.deploymentConfig.version' "$WORK/manifest.json")
CFG_SHA=$(jq -er '.deploymentConfig.sha256' "$WORK/manifest.json")
aws s3api get-object --bucket "$RELEASE_BUCKET" --key "releases/${ENVIRONMENT}/config/${CFG_VERSION}.tar.gz" --region "$AWS_REGION" "$WORK/config.tar.gz" >/dev/null
echo "${CFG_SHA}  $WORK/config.tar.gz" | sha256sum -c -

DEST="/opt/${APP_NAME}/config/${CFG_VERSION}"
rm -rf "$DEST"; mkdir -p "$DEST"
tar -xzf "$WORK/config.tar.gz" -C "$DEST"
"$DEST/deploy.sh" "$WORK/manifest.json" "$KEY" "$VERSION_ID" "$@"
LAUNCHER
} > "/usr/local/bin/${APP_NAME}-launcher"
chmod 755 "/usr/local/bin/${APP_NAME}-launcher"

# ---- certificate days-to-expiry metric (hourly) for the alarm
{
printf '#!/bin/bash\nAPP_NAME=%q\n' "$APP_NAME"
cat <<'METRIC'
set -euo pipefail
export PATH="$PATH:/snap/bin"
source "/etc/${APP_NAME}/host.env"
CERT="/etc/letsencrypt/live/${SERVER_NAME}/fullchain.pem"
[ -f "$CERT" ] || exit 0
END=$(openssl x509 -enddate -noout -in "$CERT" | cut -d= -f2)
DAYS=$(( ( $(date -d "$END" +%s) - $(date +%s) ) / 86400 ))
aws cloudwatch put-metric-data --region "$AWS_REGION" --namespace "${METRICS_PREFIX}/Host" \
  --metric-name CertDaysToExpiry --dimensions Environment="$ENVIRONMENT" --value "$DAYS" --unit Count
METRIC
} > "/usr/local/bin/${APP_NAME}-cert-metric"
chmod 755 "/usr/local/bin/${APP_NAME}-cert-metric"

cat > "/etc/systemd/system/${APP_NAME}-cert-metric.service" <<UNIT
[Unit]
Description=Publish TLS certificate days-to-expiry metric
[Service]
Type=oneshot
ExecStart=/usr/local/bin/${APP_NAME}-cert-metric
UNIT
cat > "/etc/systemd/system/${APP_NAME}-cert-metric.timer" <<UNIT
[Unit]
Description=Hourly certificate expiry metric
[Timer]
OnCalendar=hourly
Persistent=true
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now "${APP_NAME}-cert-metric.timer"

# ---- reload nginx only after a SUCCESSFUL renewal
mkdir -p /etc/letsencrypt/renewal-hooks/deploy
{
printf '#!/bin/bash\nAPP_NAME=%q\n' "$APP_NAME"
cat <<'HOOK'
set -euo pipefail
docker exec "${APP_NAME}-proxy" nginx -t
docker exec "${APP_NAME}-proxy" nginx -s reload
HOOK
} > /etc/letsencrypt/renewal-hooks/deploy/reload-proxy.sh
chmod 755 /etc/letsencrypt/renewal-hooks/deploy/reload-proxy.sh

systemctl enable --now certbot.timer
echo "host setup finished for $ENVIRONMENT ($SERVER_NAME)"