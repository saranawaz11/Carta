#!/bin/bash
# Trigger deployment of an exact, versioned release manifest.
# Automation is intentionally explicit and is used only after workflow approval.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source deploy/scripts/lib.sh
ENVIRONMENT="${1:?dev|prod}"; KEY="${2:?release key}"; VID="${3:?version id}"; shift 3
[[ "$KEY" == releases/$ENVIRONMENT/*.json ]] || die "key must be under releases/$ENVIRONMENT/"
[[ "$KEY" =~ ^releases/(dev|prod)/v[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?\.json$ ]] \
  || die "release key must name a supported version"
[[ "$VID" =~ ^[A-Za-z0-9._+/=-]+$ ]] || die "invalid S3 version id"

AUTOMATION=0
DEPLOY_FLAGS=()
EXPECTED_RELEASE=""
EXPECTED_COMMIT=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --automation)
      [ "$AUTOMATION" -eq 0 ] || die "--automation may only be supplied once"
      AUTOMATION=1
      shift
      ;;
    --expected-release)
      [ "$#" -ge 2 ] || die "--expected-release requires a value"
      EXPECTED_RELEASE="$2"
      shift 2
      ;;
    --expected-commit)
      [ "$#" -ge 2 ] || die "--expected-commit requires a value"
      EXPECTED_COMMIT="$2"
      shift 2
      ;;
    --accept-newer-schema|--accept-incompatible)
      DEPLOY_FLAGS+=("$1")
      shift
      ;;
    *)
      die "unknown deployment option: $1"
      ;;
  esac
done

if [ "$ENVIRONMENT" = "prod" ]; then
  if [ "$AUTOMATION" -eq 1 ]; then
    [ "${GITHUB_ACTIONS:-}" = "true" ] \
      || die "production automation mode is only available in GitHub Actions"
    [ "${GITHUB_ENVIRONMENT:-}" = "production" ] \
      || die "production automation mode requires the production GitHub environment"
    [ "${GITHUB_EVENT_NAME:-}" = "release" ] \
      || die "production automation mode requires a release event"
    [ -n "$EXPECTED_RELEASE" ] && [ -n "$EXPECTED_COMMIT" ] \
      || die "automation mode requires --expected-release and --expected-commit"
  else
    echo "About to deploy $KEY (version $VID) to PRODUCTION."
    read -r -p "Type 'deploy prod' to approve: " ANSWER
    [ "$ANSWER" = "deploy prod" ] || die "not approved"
  fi
fi

source "deploy/env/$ENVIRONMENT.public.env"
RELEASE_FROM_KEY=${KEY#releases/$ENVIRONMENT/}
RELEASE_FROM_KEY=${RELEASE_FROM_KEY%.json}
if [ -n "$EXPECTED_RELEASE" ]; then
  [ "$RELEASE_FROM_KEY" = "$EXPECTED_RELEASE" ] \
    || die "release key does not match expected release $EXPECTED_RELEASE"
fi
[[ "$EXPECTED_COMMIT" =~ ^([0-9a-fA-F]{40})?$ ]] \
  || die "expected commit must be a full 40-character SHA"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
aws s3api get-object --bucket "${PROJECT_NAME}-releases-${AWS_ACCOUNT_ID}-${AWS_REGION}" \
  --key "$KEY" --version-id "$VID" "$TMP/manifest.json" >/dev/null \
  || die "could not fetch exact manifest $KEY at S3 VersionId $VID"
REG="${AWS_ACCOUNT_ID}.dkr.ecr.${AWS_REGION}.amazonaws.com"
jq -e --arg env "$ENVIRONMENT" --arg reg "$REG" --arg project "$PROJECT_NAME" \
  --arg release "$RELEASE_FROM_KEY" --arg commit "$EXPECTED_COMMIT" '
  .release == $release and .environment == $env
  and ($commit == "" or .sourceCommit == $commit)
' "$TMP/manifest.json" >/dev/null \
  || die "stored manifest does not match the requested environment, release or commit"
jq -e --arg env "$ENVIRONMENT" --arg reg "$REG" --arg project "$PROJECT_NAME" \
  -f deploy/config/manifest-check.jq "$TMP/manifest.json" >/dev/null \
  || die "stored manifest failed validation"
if [ "$AUTOMATION" -eq 1 ]; then
  [ "$(jq -r '.migration.compatibleWithPrevious' "$TMP/manifest.json")" = "true" ] \
    || die "automation mode requires a migration-compatible manifest"
fi

ID=$(find_instance "$ENVIRONMENT")
FLAGS=""
for flag in "${DEPLOY_FLAGS[@]}"; do
  [[ "$flag" =~ ^--(accept-newer-schema|accept-incompatible)$ ]] \
    || die "unknown deployment flag: $flag"
  [ "$AUTOMATION" -eq 0 ] || die "automation mode does not permit migration override flags"
  FLAGS+=" $flag"
done
ssm_run "$ID" "/usr/local/bin/${APP_NAME}-launcher '$KEY' '$VID'$FLAGS"