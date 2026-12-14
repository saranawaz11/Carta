#!/bin/bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

awk "/^cat <<'HEALTH'$/ { in_script=1; next }
     /^HEALTH$/ && in_script { exit }
     in_script { print }" "$root/deploy/scripts/host-setup.sh" |
  sed "s|source \"/etc/\${APP_NAME}/host.env\"|source \"$tmp/host.env\"|" > "$tmp/health"

cat > "$tmp/docker" <<'MOCK'
#!/bin/bash
if [ "${DOCKER_ERROR:-0}" = 1 ]; then exit 1; fi
if [ "$1" = ps ]; then
  [[ " $* " == *" label=com.docker.compose.project=${APP_NAME} "* ]] || exit 1
  service="${@: -1}"
  service="${service##*=}"
  if [ "$service" != "${MISSING_SERVICE:-}" ]; then echo "$service"; fi
elif [ "$1" = inspect ]; then
  if [ "${@: -1}" = "${UNHEALTHY_SERVICE:-}" ]; then echo unhealthy; else echo healthy; fi
else
  exit 1
fi
MOCK
cat > "$tmp/findmnt" <<'MOCK'
#!/bin/bash
if [ "${MISSING_MOUNT:-0}" = 1 ]; then exit 1; fi
[ "$3" = "/var/lib/${APP_NAME}/redis" ] || exit 1
echo "$REDIS_LABEL"
MOCK
cat > "$tmp/aws" <<'MOCK'
#!/bin/bash
printf '%s\n' "$*" > "$METRIC_OUTPUT"
MOCK
chmod +x "$tmp/docker" "$tmp/findmnt" "$tmp/aws"
export PATH="$tmp:$PATH" METRIC_OUTPUT="$tmp/metric"

for project in carta-studio acme-studio; do
  APP_NAME="${project%-studio}"
  REDIS_LABEL="${APP_NAME:0:10}-redis"
  METRICS_PREFIX="${APP_NAME^}"
  export APP_NAME REDIS_LABEL METRICS_PREFIX
  printf 'ENVIRONMENT=dev\nAWS_REGION=us-east-1\nPROJECT_NAME=%s\nREDIS_LABEL=%s\nMETRICS_PREFIX=%s\n' \
    "$project" "$REDIS_LABEL" "$METRICS_PREFIX" > "$tmp/host.env"
  bash "$tmp/health"
  grep -q -- "--namespace ${METRICS_PREFIX}/Host .* --value 0 --unit Count" "$METRIC_OUTPUT"
  MISSING_SERVICE=backend bash "$tmp/health"
  grep -q -- '--value 1 --unit Count' "$METRIC_OUTPUT"
  UNHEALTHY_SERVICE=redis MISSING_MOUNT=1 bash "$tmp/health"
  grep -q -- '--value 2 --unit Count' "$METRIC_OUTPUT"
done
rm -f "$METRIC_OUTPUT"
if DOCKER_ERROR=1 bash "$tmp/health"; then
  echo "Docker errors must fail the monitor" >&2
  exit 1
fi
[ ! -e "$METRIC_OUTPUT" ]

{
  printf '#!/bin/bash\nset -euo pipefail\nsource "%s"\nWORK=\n' "$tmp/host.env"
  awk '/^on_exit\(\) \{/ { in_function=1 }
       in_function { print }
       in_function && /^}$/ { exit }' "$root/deploy/scripts/host-setup.sh"
  printf 'trap on_exit EXIT\nexit "${TEST_EXIT_CODE:-1}"\n'
} > "$tmp/launcher-test"
if bash "$tmp/launcher-test"; then
  echo "A failed launcher must preserve its exit code" >&2
  exit 1
fi
grep -q 'message=CARTA_DEPLOY_FAILED' "$METRIC_OUTPUT"
grep -q -- '--log-group-name /acme-studio/dev/deploy' "$METRIC_OUTPUT"
rm -f "$METRIC_OUTPUT"
TEST_EXIT_CODE=0 bash "$tmp/launcher-test"
[ ! -e "$METRIC_OUTPUT" ]
echo "Host health checks passed"
