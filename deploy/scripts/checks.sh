#!/bin/bash
# Usage: checks.sh <backend-image> <backend-test-image>
set -euo pipefail
BACKEND_IMAGE="$1"; TEST_IMAGE="$2"

# 1) backend tests in an image that includes development dependencies
docker run --rm "$TEST_IMAGE" python -m pytest -q

# 2) exactly one Alembic head
[ "$(docker run --rm "$BACKEND_IMAGE" alembic heads | grep -c .)" -eq 1 ] || { echo "multiple Alembic heads"; exit 1; }