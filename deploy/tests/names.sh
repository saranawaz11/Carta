#!/bin/bash
set -euo pipefail

root=$(git rev-parse --show-toplevel)
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cp "$root/deploy/config/names.sh" "$tmp/names.sh"

check_name() {
  local project=$1 app=$2 label=$3 namespace=$4 actual
  printf 'PROJECT_NAME=%s\n' "$project" > "$tmp/app.env"
  actual=$(bash -c 'source "$1"; printf "%s %s %s %s" "$PROJECT_NAME" "$APP_NAME" "$REDIS_LABEL" "$METRICS_PREFIX"' _ "$tmp/names.sh")
  [ "$actual" = "$project $app $label $namespace" ]
}
check_name carta-studio carta carta-redis Carta
check_name acme-studio acme acme-redis Acme
check_name longapplication longapplication longapplic-redis Longapplication
check_name a a a-redis A

for invalid in '' '-bad' 'Bad' 'bad--name' 'bad_name' 'bad;command'; do
  printf 'PROJECT_NAME=%q\n' "$invalid" > "$tmp/app.env"
  if bash -c 'source "$1"' _ "$tmp/names.sh" 2>/dev/null; then
    echo "Invalid project name was accepted: $invalid" >&2
    exit 1
  fi
done

reg=123456789012.dkr.ecr.us-east-1.amazonaws.com
digest="sha256:$(printf 'a%.0s' {1..64})"
for project in carta-studio acme-studio; do
  jq -n --arg reg "$reg" --arg project "$project" --arg digest "$digest" '{
    schemaVersion: 1, environment: "dev", release: "v1.0.0",
    sourceCommit: ("a" * 40),
    images: {
      frontend: {repository: ($reg + "/" + $project + "-frontend"), digest: $digest},
      backend: {repository: ($reg + "/" + $project + "-backend"), digest: $digest}
    },
    deploymentConfig: {version: ("a" * 12), sha256: ("a" * 64)},
    migration: {revision: "abc", compatibleWithPrevious: true}
  }' > "$tmp/manifest.json"
  jq -e --arg env dev --arg reg "$reg" --arg project "$project" \
    -f "$root/deploy/config/manifest-check.jq" "$tmp/manifest.json" >/dev/null
  if jq -e --arg env dev --arg reg "$reg" --arg project other \
    -f "$root/deploy/config/manifest-check.jq" "$tmp/manifest.json" >/dev/null; then
    echo "Manifest accepted a different project" >&2
    exit 1
  fi
done
echo "Deployment naming checks passed"
