#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRATCH_DIR="${FOLIA_SCRATCH_DIR:-${TMPDIR:-/tmp}/folia-swiftpm-build}"

echo "==> Running FoliaKit SwiftPM tests (scratch: $SCRATCH_DIR)"
swift test \
  --package-path "$ROOT_DIR/Packages/FoliaKit" \
  --scratch-path "$SCRATCH_DIR" \
  "$@"
