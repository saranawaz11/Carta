#!/bin/bash
# Usage: deploy/scripts/run-deploy.sh <dev|prod> <release-key> <s3-version-id> [--accept-newer-schema] [--accept-incompatible]
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source deploy/scripts/lib.sh
ENVIRONMENT="${1:?dev|prod}"; KEY="${2:?release key}"; VID="${3:?version id}"; shift 3
[[ "$KEY" == releases/$ENVIRONMENT/*.json ]] || die "key must be under releases/$ENVIRONMENT/"

if [ "$ENVIRONMENT" = "prod" ]; then
  echo "About to deploy $KEY (version $VID) to PRODUCTION."
  read -r -p "Type 'deploy prod' to approve: " ANSWER
  [ "$ANSWER" = "deploy prod" ] || die "not approved"
fi

ID=$(find_instance "$ENVIRONMENT")
FLAGS="$*"
ssm_run "$ID" "/usr/local/bin/carta-launcher '$KEY' '$VID' $FLAGS"