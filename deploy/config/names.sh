#!/bin/bash
# Shared names for operator scripts and the bundled deployment configuration.
if ! source "$(dirname "${BASH_SOURCE[0]}")/app.env"; then
  echo "ERROR: could not load deployment naming configuration" >&2
  return 1 2>/dev/null || exit 1
fi

if [[ ! "${PROJECT_NAME:-}" =~ ^[a-z0-9]+(-[a-z0-9]+)*$ ]]; then
  echo "ERROR: PROJECT_NAME must contain lowercase letters, digits, and single hyphens" >&2
  return 1 2>/dev/null || exit 1
fi

APP_NAME="${PROJECT_NAME%-studio}"
REDIS_LABEL="${APP_NAME:0:10}-redis"
METRICS_PREFIX="${APP_NAME^}"
export PROJECT_NAME APP_NAME REDIS_LABEL METRICS_PREFIX
