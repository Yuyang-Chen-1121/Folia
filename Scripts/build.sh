#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA="${FOLIA_DERIVED_DATA:-${TMPDIR:-/tmp}/folia-derived-data}"
CONFIGURATION="${1:-Release}"

echo "==> Building Folia.app ($CONFIGURATION) with DerivedData: $DERIVED_DATA"
xcodebuild \
  -project "$ROOT_DIR/Folia.xcodeproj" \
  -scheme "Folia" \
  -configuration "$CONFIGURATION" \
  -derivedDataPath "$DERIVED_DATA" \
  CODE_SIGN_IDENTITY="-" \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGNING_ALLOWED=NO \
  build

APP_PATH="$DERIVED_DATA/Build/Products/$CONFIGURATION/Folia.app"
if [[ -d "$APP_PATH" ]]; then
  # Update top-level bundle mtime so macOS IconServices & Dock immediately drop stale icon caches
  touch "$APP_PATH"
  SIZE_KB=$(du -sk "$APP_PATH" | awk '{print $1}')
  SIZE_MB=$(awk "BEGIN {printf \"%.2f\", $SIZE_KB / 1024}")
  echo "==> Built successfully: $APP_PATH (${SIZE_MB} MB)"
fi
