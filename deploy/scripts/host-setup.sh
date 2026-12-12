#!/bin/bash
# Usage: host-setup.sh <env> <account-id> <region> <server-name> <release-bucket> [letsencrypt-email]
set -euo pipefail
export PATH="$PATH:/snap/bin"
ENVIRONMENT=$1; ACCOUNT_ID=$2; AWS_REGION=$3; SERVER_NAME=$4; RELEASE_BUCKET=$5
CERTBOT_EMAIL="${6:-}"

apt-get update -y
apt-get install -y certbot
mkdir -p /etc/carta /opt/carta/config /var/lib/carta/state /var/www/letsencrypt
chmod 700 /etc/carta

if [ ! -s "/etc/letsencrypt/live/${SERVER_NAME}/fullchain.pem" ] \
  || [ ! -s "/etc/letsencrypt/live/${SERVER_NAME}/privkey.pem" ]; then
  [ -n "$CERTBOT_EMAIL" ] || { echo "ERROR: a Certbot email is required to request the initial TLS certificate" >&2; exit 1; }
  certbot certonly --standalone --non-interactive --agree-tos \
    --email "$CERTBOT_EMAIL" --domain "$SERVER_NAME"
fi

cat > /etc/carta/host.env <<EOF
ENVIRONMENT=$ENVIRONMENT
ACCOUNT_ID=$ACCOUNT_ID
AWS_REGION=$AWS_REGION
SERVER_NAME=$SERVER_NAME
RELEASE_BUCKET=$RELEASE_BUCKET
EOF
chmod 600 /etc/carta/host.env

# ---- launcher: the trust anchor. Fetches + verifies a release, then runs its deploy.sh
cat > /usr/local/bin/carta-launcher <<'LAUNCHER'
#!/bin/bash
# carta-launcher <release-key> <s3-version-id> [flags passed to deploy.sh]
set -euo pipefail
umask 077
export PATH="$PATH:/snap/bin"
source /etc/carta/host.env
KEY="${1:?release key}"; VERSION_ID="${2:?s3 version id}"; shift 2
case "$KEY" in "releases/${ENVIRONMENT}/"*.json) ;; *) echo "ERROR: key must be under releases/${ENVIRONMENT}/"; exit 2 ;; esac

exec 9>/var/lock/carta-deploy.lock
flock -n 9 || { echo "ERROR: another deploy is running"; exit 2; }

WORK=$(mktemp -d /opt/carta/tmp.XXXXXX); trap 'rm -rf "$WORK"' EXIT
aws s3api get-object --bucket "$RELEASE_BUCKET" --key "$KEY" --version-id "$VERSION_ID" --region "$AWS_REGION" "$WORK/manifest.json" >/dev/null
CFG_VERSION=$(jq -er '.deploymentConfig.version' "$WORK/manifest.json")
CFG_SHA=$(jq -er '.deploymentConfig.sha256' "$WORK/manifest.json")
aws s3api get-object --bucket "$RELEASE_BUCKET" --key "releases/${ENVIRONMENT}/config/${CFG_VERSION}.tar.gz" --region "$AWS_REGION" "$WORK/config.tar.gz" >/dev/null
echo "${CFG_SHA}  $WORK/config.tar.gz" | sha256sum -c -

DEST="/opt/carta/config/${CFG_VERSION}"
rm -rf "$DEST"; mkdir -p "$DEST"
tar -xzf "$WORK/config.tar.gz" -C "$DEST"
"$DEST/deploy.sh" "$WORK/manifest.json" "$KEY" "$VERSION_ID" "$@"
LAUNCHER
chmod 755 /usr/local/bin/carta-launcher

# ---- certificate days-to-expiry metric (hourly) for the alarm
cat > /usr/local/bin/carta-cert-metric <<'METRIC'
#!/bin/bash
set -euo pipefail
export PATH="$PATH:/snap/bin"
source /etc/carta/host.env
CERT="/etc/letsencrypt/live/${SERVER_NAME}/fullchain.pem"
[ -f "$CERT" ] || exit 0
END=$(openssl x509 -enddate -noout -in "$CERT" | cut -d= -f2)
DAYS=$(( ( $(date -d "$END" +%s) - $(date +%s) ) / 86400 ))
aws cloudwatch put-metric-data --region "$AWS_REGION" --namespace Carta/Host \
  --metric-name CertDaysToExpiry --dimensions Environment="$ENVIRONMENT" --value "$DAYS" --unit Count
METRIC
chmod 755 /usr/local/bin/carta-cert-metric

cat > /etc/systemd/system/carta-cert-metric.service <<'UNIT'
[Unit]
Description=Publish TLS certificate days-to-expiry metric
[Service]
Type=oneshot
ExecStart=/usr/local/bin/carta-cert-metric
UNIT
cat > /etc/systemd/system/carta-cert-metric.timer <<'UNIT'
[Unit]
Description=Hourly certificate expiry metric
[Timer]
OnCalendar=hourly
Persistent=true
[Install]
WantedBy=timers.target
UNIT
systemctl daemon-reload
systemctl enable --now carta-cert-metric.timer

# ---- reload nginx only after a SUCCESSFUL renewal
mkdir -p /etc/letsencrypt/renewal-hooks/deploy
cat > /etc/letsencrypt/renewal-hooks/deploy/reload-proxy.sh <<'HOOK'
#!/bin/bash
set -euo pipefail
docker exec carta-proxy nginx -t
docker exec carta-proxy nginx -s reload
HOOK
chmod 755 /etc/letsencrypt/renewal-hooks/deploy/reload-proxy.sh

systemctl enable --now certbot.timer
echo "host setup finished for $ENVIRONMENT ($SERVER_NAME)"