#!/bin/bash
# Compatibility entry point; release behavior lives in the typed Python CLI.
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
exec python3 deploy/operations/release.py "$@"
