#!/bin/bash
# Usage: checks.sh <backend-image> <frontend-image>. Edit to fit your app.
set -euo pipefail
BACKEND_IMAGE="$1"; FRONTEND_IMAGE="$2"

# 1) backend tests inside the image (replace with your real test command)
docker run --rm "$BACKEND_IMAGE" python -m pytest -q

# 2) exactly one Alembic head
[ "$(docker run --rm "$BACKEND_IMAGE" alembic heads | grep -c .)" -eq 1 ] || { echo "multiple Alembic heads"; exit 1; }