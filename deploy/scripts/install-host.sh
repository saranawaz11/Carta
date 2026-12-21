#!/bin/bash
# Usage: deploy/scripts/install-host.sh <dev|prod> [letsencrypt-email]
# Run once per host, and again if host-setup.sh changes.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source deploy/scripts/lib.sh
ENVIRONMENT="${1:?dev|prod}"
CERTBOT_EMAIL="${2:-}"
if [ -n "$CERTBOT_EMAIL" ] && [[ ! "$CERTBOT_EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; then
  die "letsencrypt-email must be a valid email address"
fi
source "deploy/env/$ENVIRONMENT.public.env"
REL="${PROJECT_NAME}-releases-${AWS_ACCOUNT_ID}-${AWS_REGION}"

SHA=$(sha256sum deploy/scripts/host-setup.sh | cut -d' ' -f1)
KEY="releases/${ENVIRONMENT}/host/host-setup-${SHA:0:12}.sh"
put_once "$REL" "$KEY" deploy/scripts/host-setup.sh >/dev/null

ID=$(find_instance "$ENVIRONMENT")
CMD="aws s3 cp s3://${REL}/${KEY} /tmp/host-setup.sh --region ${AWS_REGION} && echo '${SHA}  /tmp/host-setup.sh' | sha256sum -c - && bash /tmp/host-setup.sh ${ENVIRONMENT} ${AWS_ACCOUNT_ID} ${AWS_REGION} ${PUBLIC_HOSTNAME} ${REL} '${CERTBOT_EMAIL}' ${PROJECT_NAME}"
export PATH="$PATH"; ssm_run "$ID" "export PATH=\$PATH:/snap/bin; $CMD"