#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRATCH_DIR="${FOLIA_SCRATCH_DIR:-${TMPDIR:-/tmp}/folia-swiftpm-build}"
DERIVED_DATA="${FOLIA_DERIVED_DATA:-${TMPDIR:-/tmp}/folia-derived-data}"

echo "==> 1. Verifying 10,000-document FTS5 search latency (< 100 ms target)"
swift test \
  --package-path "$ROOT_DIR/Packages/FoliaKit" \
  --scratch-path "$SCRATCH_DIR" \
  --filter "FTS5BenchmarkTests"

echo "==> 2. Verifying Release app bundle size (< 30 MB target)"
APP_PATH="$DERIVED_DATA/Build/Products/Release/Folia.app"
if [[ ! -d "$APP_PATH" ]]; then
  bash "$ROOT_DIR/Scripts/build.sh" Release
fi

SIZE_BYTES=$(du -sk "$APP_PATH" | awk '{print $1 * 1024}')
SIZE_MB=$(awk "BEGIN {printf \"%.2f\", $SIZE_BYTES / (1024*1024)}")
echo "Folia.app bundle size: ${SIZE_MB} MB (limit: 30.00 MB)"

if (( SIZE_BYTES >= 30 * 1024 * 1024 )); then
  echo "ERROR: Bundle size exceeds 30 MB budget!" >&2
  exit 1
fi

echo "==> All performance targets verified!"
