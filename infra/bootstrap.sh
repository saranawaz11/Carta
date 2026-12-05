#!/bin/bash
set -Eeuo pipefail

if [[ $# -ne 6 ]]; then
  echo "bootstrap: invalid invocation" >&2
  exit 2
fi

DEPLOYMENT_NAME="$1"
PARAMETER_PREFIX="$2"
STATUS_PARAMETER_NAME="$3"
GITHUB_REPOSITORY="$4"
GIT_REF="$5"
AWS_REGION="$6"
SOURCE_DIR="/opt/carta"
STATE_DIR="/var/lib/carta"
STAGE="initializing"
RESOLVED_COMMIT=""
PUBLIC_IP=""
PARAMETERS_FILE=""

publish_status() {
  local state="$1"
  local detail="$2"
  local payload

  command -v aws >/dev/null 2>&1 || return 0
  payload="$(python3 - "$state" "$STAGE" "$detail" "$RESOLVED_COMMIT" <<'PY'
import json
import sys

state, stage, detail, commit = sys.argv[1:]
print(json.dumps({
    "state": state,
    "stage": stage,
    "detail": detail,
    "commit": commit,
}))
PY
)"
  for _ in $(seq 1 6); do
    if aws ssm put-parameter \
      --region "$AWS_REGION" \
      --name "$STATUS_PARAMETER_NAME" \
      --type String \
      --overwrite \
      --value "$payload" \
      >/dev/null 2>&1; then
      return 0
    fi
    sleep 5
  done
  return 1
}

on_error() {
  local exit_code=$?
  trap - ERR
  publish_status "failed" "Bootstrap failed during ${STAGE} (exit ${exit_code}); inspect /var/log/carta-bootstrap.log." || true
  if [[ -n "$PARAMETERS_FILE" ]]; then
    rm -f "$PARAMETERS_FILE"
  fi
  exit "$exit_code"
}
trap on_error ERR

get_public_ip() {
  local token
  token="$(curl -fsS --max-time 2 -X PUT \
    -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' \
    http://169.254.169.254/latest/api/token 2>/dev/null)" || return 1
  curl -fsS --max-time 2 \
    -H "X-aws-ec2-metadata-token: $token" \
    http://169.254.169.254/latest/meta-data/public-ipv4 2>/dev/null
}

STAGE="waiting-for-elastic-ip"
publish_status "creating" "$STAGE" || true
for _ in $(seq 1 60); do
  PUBLIC_IP="$(get_public_ip || true)"
  if [[ -n "$PUBLIC_IP" ]] && curl -fsS --max-time 5 https://github.com >/dev/null; then
    break
  fi
  sleep 5
done
if [[ -z "$PUBLIC_IP" ]]; then
  echo "Elastic IP association timed out." >&2
  exit 1
fi
if ! curl -fsS --max-time 5 https://github.com >/dev/null; then
  echo "Outbound HTTPS access is unavailable." >&2
  exit 1
fi

STAGE="installing-host-tools"
publish_status "creating" "$STAGE" || true
dnf -y update --refresh
dnf -y install docker git openssl python3 unzip
if ! command -v aws >/dev/null 2>&1; then
  aws_bundle="$(mktemp --suffix=.zip)"
  curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-x86_64.zip" \
    -o "$aws_bundle"
  unzip -q "$aws_bundle" -d /tmp
  /tmp/aws/install
  rm -f "$aws_bundle"
  rm -rf /tmp/aws
fi
aws --version >/dev/null
systemctl enable --now docker
mkdir -p /usr/local/lib/docker/cli-plugins
curl -fsSL \
  https://github.com/docker/compose/releases/download/v2.32.4/docker-compose-linux-x86_64 \
  -o /usr/local/lib/docker/cli-plugins/docker-compose
chmod 755 /usr/local/lib/docker/cli-plugins/docker-compose
docker compose version >/dev/null

STAGE="fetching-source"
rm -rf "$SOURCE_DIR"
mkdir -p "$SOURCE_DIR" "$STATE_DIR"
git -C "$SOURCE_DIR" init --quiet
git -C "$SOURCE_DIR" remote add origin "https://github.com/${GITHUB_REPOSITORY}.git"
git -C "$SOURCE_DIR" fetch --depth 1 origin "$GIT_REF"
git -C "$SOURCE_DIR" checkout --quiet FETCH_HEAD
RESOLVED_COMMIT="$(git -C "$SOURCE_DIR" rev-parse HEAD)"
printf '%s\n' "$RESOLVED_COMMIT" > "$STATE_DIR/resolved-commit"
chmod 644 "$STATE_DIR/resolved-commit"
publish_status "creating" "Fetched ${GITHUB_REPOSITORY}@${GIT_REF}."

STAGE="loading-configuration"
PARAMETERS_FILE="$(mktemp)"
chmod 600 "$PARAMETERS_FILE"
aws ssm get-parameters-by-path \
  --region "$AWS_REGION" \
  --path "$PARAMETER_PREFIX" \
  --recursive \
  --with-decryption \
  --output json > "$PARAMETERS_FILE"

python3 - "$PARAMETERS_FILE" "$SOURCE_DIR" "$PUBLIC_IP" <<'PY'
import json
import os
import pathlib
import sys

parameters_file, source_dir, public_ip = sys.argv[1:]
with open(parameters_file, encoding="utf-8") as stream:
    payload = json.load(stream)

values = {"frontend": {}, "backend": {}}
for parameter in payload.get("Parameters", []):
    name = parameter["Name"]
    parts = name.rsplit("/", 2)
    if len(parts) != 3 or parts[-2] not in values:
        raise RuntimeError("Unexpected deployment parameter name")
    values[parts[-2]][parts[-1]] = parameter["Value"]

origin = f"https://{public_ip}"
values["frontend"]["NEXT_PUBLIC_API_URL"] = origin
values["backend"]["CLERK_AUTHORIZED_PARTIES"] = origin
values["backend"]["FRONTEND_ORIGIN"] = origin

for group, relative_path in (("frontend", ".env"), ("backend", "backend/.env")):
    if not values[group]:
        raise RuntimeError(f"No {group} deployment parameters found")
    path = pathlib.Path(source_dir, relative_path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as stream:
        for key in sorted(values[group]):
            value = values[group][key]
            if "\n" in value or "\r" in value:
                raise RuntimeError(f"Invalid multiline value for {key}")
            stream.write(f"{key}={value}\n")
PY
chmod 600 "$SOURCE_DIR/.env" "$SOURCE_DIR/backend/.env"
rm -f "$PARAMETERS_FILE"
PARAMETERS_FILE=""

cat > /etc/carta-deployment.env <<EOF
DEPLOYMENT_NAME='${DEPLOYMENT_NAME}'
PARAMETER_PREFIX='${PARAMETER_PREFIX}'
STATUS_PARAMETER_NAME='${STATUS_PARAMETER_NAME}'
AWS_REGION='${AWS_REGION}'
SOURCE_DIR='${SOURCE_DIR}'
STATE_DIR='${STATE_DIR}'
EOF
chmod 600 /etc/carta-deployment.env

cat > /usr/local/sbin/carta-start <<'EOF'
#!/bin/bash
set -Eeuo pipefail
source /etc/carta-deployment.env
STAGE="initializing"
RESOLVED_COMMIT=""
PUBLIC_IP=""

publish_status() {
  local state="$1"
  local detail="$2"
  local payload
  payload="$(python3 - "$state" "$STAGE" "$detail" "$RESOLVED_COMMIT" <<'PY'
import json
import sys

state, stage, detail, commit = sys.argv[1:]
print(json.dumps({
    "state": state,
    "stage": stage,
    "detail": detail,
    "commit": commit,
}))
PY
)"
  aws ssm put-parameter \
    --region "$AWS_REGION" \
    --name "$STATUS_PARAMETER_NAME" \
    --type String \
    --overwrite \
    --value "$payload" \
    >/dev/null
}

on_error() {
  local exit_code=$?
  trap - ERR
  publish_status "failed" "Startup failed during ${STAGE} (exit ${exit_code}); inspect protected system logs." || true
  exit "$exit_code"
}
trap on_error ERR
RESOLVED_COMMIT="$(cat "$STATE_DIR/resolved-commit")"

get_public_ip() {
  local token
  token="$(curl -fsS --max-time 2 -X PUT \
    -H 'X-aws-ec2-metadata-token-ttl-seconds: 60' \
    http://169.254.169.254/latest/api/token 2>/dev/null)" || return 1
  curl -fsS --max-time 2 \
    -H "X-aws-ec2-metadata-token: $token" \
    http://169.254.169.254/latest/meta-data/public-ipv4 2>/dev/null
}

STAGE="waiting-for-elastic-ip"
publish_status "creating" "$STAGE"
for _ in $(seq 1 60); do
  PUBLIC_IP="$(get_public_ip || true)"
  if [[ -n "$PUBLIC_IP" ]]; then
    break
  fi
  sleep 5
done
if [[ -z "$PUBLIC_IP" ]]; then
  echo "Elastic IP association timed out." >&2
  exit 1
fi
if [[ ! "$PUBLIC_IP" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
  echo "The associated address is not a valid IPv4 address." >&2
  exit 1
fi

STAGE="preparing-certificate"
CERT_DIR="$SOURCE_DIR/infra/certs"
CERT_FILE="$CERT_DIR/carta-self-signed.crt"
KEY_FILE="$CERT_DIR/carta-self-signed.key"
mkdir -p "$CERT_DIR" /etc/carta
chmod 700 "$CERT_DIR"
if [[ -s "$CERT_FILE" && -s "$KEY_FILE" ]] &&
   openssl x509 -in "$CERT_FILE" -noout -checkend 0 >/dev/null 2>&1 &&
   openssl x509 -in "$CERT_FILE" -noout -ext subjectAltName 2>/dev/null |
     grep -Fq "IP Address:${PUBLIC_IP}"; then
  cert_pub="$(openssl x509 -in "$CERT_FILE" -pubkey -noout 2>/dev/null |
    openssl pkey -pubin -outform DER 2>/dev/null | sha256sum | awk '{print $1}')" || cert_pub=""
  key_pub="$(openssl pkey -in "$KEY_FILE" -pubout -outform DER 2>/dev/null |
    sha256sum | awk '{print $1}')" || key_pub=""
else
  cert_pub=""
  key_pub=""
fi
if [[ -z "$cert_pub" || "$cert_pub" != "$key_pub" ]]; then
  umask 077
  rm -f "$CERT_FILE" "$KEY_FILE"
  openssl req -x509 -newkey rsa:2048 -nodes -days 90 \
    -keyout "$KEY_FILE" \
    -out "$CERT_FILE" \
    -subj "/CN=${PUBLIC_IP}/O=Carta development" \
    -addext "subjectAltName=IP:${PUBLIC_IP}" >/dev/null 2>&1
fi
chmod 600 "$KEY_FILE"
chmod 644 "$CERT_FILE"
sed "s/__CARTA_PUBLIC_IP__/${PUBLIC_IP}/g" \
  "$SOURCE_DIR/infra/nginx.conf" > /etc/carta/nginx.conf
chmod 644 /etc/carta/nginx.conf

cd "$SOURCE_DIR"
compose() {
  docker compose -f docker-compose.yml -f infra/docker-compose.deploy.yml "$@"
}

STAGE="building-images"
publish_status "creating" "$STAGE"
compose build backend frontend

STAGE="running-migrations"
publish_status "creating" "$STAGE"
umask 077
if ! compose run --rm --no-deps --no-build migrate > /var/log/carta-migrations.log 2>&1; then
  chmod 600 /var/log/carta-migrations.log
  publish_status "failed" "Database access or migration failed. Verify Neon allows ${PUBLIC_IP} and inspect /var/log/carta-migrations.log as root; Carta was not started."
  trap - ERR
  echo "Database access or migration failed; Carta was not started. See the protected migration log." >&2
  exit 1
fi
chmod 600 /var/log/carta-migrations.log

STAGE="starting-services"
publish_status "creating" "$STAGE"
compose up -d redis
compose up -d --no-build --no-deps backend
for _ in $(seq 1 60); do
  container_id="$(compose ps -q backend)"
  if [[ -n "$container_id" ]] &&
     [[ "$(docker inspect -f '{{.State.Health.Status}}' "$container_id")" == "healthy" ]]; then
    break
  fi
  sleep 5
done
container_id="$(compose ps -q backend)"
if [[ -z "$container_id" ]] ||
   [[ "$(docker inspect -f '{{.State.Health.Status}}' "$container_id")" != "healthy" ]]; then
  echo "Backend failed its health check." >&2
  exit 1
fi
compose up -d --no-build --no-deps frontend
for _ in $(seq 1 60); do
  container_id="$(compose ps -q frontend)"
  if [[ -n "$container_id" ]] &&
     [[ "$(docker inspect -f '{{.State.Health.Status}}' "$container_id")" == "healthy" ]]; then
    break
  fi
  sleep 5
done
container_id="$(compose ps -q frontend)"
if [[ -z "$container_id" ]] ||
   [[ "$(docker inspect -f '{{.State.Health.Status}}' "$container_id")" != "healthy" ]]; then
  echo "Frontend failed its health check." >&2
  exit 1
fi
compose up -d --no-deps nginx

STAGE="verifying-health"
for _ in $(seq 1 60); do
  if curl -fsS --max-time 5 http://127.0.0.1/health >/dev/null &&
     curl -kfsS --max-time 5 https://127.0.0.1/health >/dev/null; then
    publish_status "ready" "server-ready; authentication=unverified"
    exit 0
  fi
  sleep 5
done
echo "Local HTTP/HTTPS health check timed out." >&2
exit 1
EOF
chmod 700 /usr/local/sbin/carta-start

cat > /etc/systemd/system/carta-compose.service <<'EOF'
[Unit]
Description=Carta Docker Compose deployment
Requires=docker.service
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/local/sbin/carta-start
TimeoutStartSec=1800

[Install]
WantedBy=multi-user.target
EOF
systemctl daemon-reload
systemctl enable carta-compose.service
STAGE="starting-services"
publish_status "creating" "$STAGE"
trap - ERR
if ! systemctl start carta-compose.service; then
  echo "Carta startup failed; inspect the non-secret SSM status and protected system logs." >&2
  exit 1
fi
