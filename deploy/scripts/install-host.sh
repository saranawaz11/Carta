#!/bin/bash
# Usage: deploy/scripts/install-host.sh <dev|prod> [letsencrypt-email]
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
source deploy/scripts/lib.sh
ENVIRONMENT="${1:?dev|prod}"
CERTBOT_EMAIL="${2:-}"
[[ "$ENVIRONMENT" =~ ^(dev|prod)$ ]] || die "environment must be dev or prod"
if [ -n "$CERTBOT_EMAIL" ] && [[ ! "$CERTBOT_EMAIL" =~ ^[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}$ ]]; then
  die "letsencrypt-email must be a valid email address"
fi
ARGS=()
if [ -n "$CERTBOT_EMAIL" ]; then
  ARGS=(-e "certbot_email=$CERTBOT_EMAIL")
fi
cd ansible
ansible-galaxy collection install -r requirements.yml
export ANSIBLE_ROLES_PATH="$PWD/roles"
ansible-playbook -i inventory/aws_ec2.yml playbooks/site.yml \
  --limit "$ENVIRONMENT" "${ARGS[@]}"