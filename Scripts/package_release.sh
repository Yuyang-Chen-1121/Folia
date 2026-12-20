#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DERIVED_DATA="${FOLIA_DERIVED_DATA:-${TMPDIR:-/tmp}/folia-derived-data}"
DIST_DIR="${FOLIA_DIST_DIR:-$ROOT_DIR/dist}"
SIGN_IDENTITY="${FOLIA_SIGN_IDENTITY:--}"
NOTARY_PROFILE="${FOLIA_NOTARY_PROFILE:-}"

if [[ -n "$NOTARY_PROFILE" && "$SIGN_IDENTITY" == "-" ]]; then
  echo "FOLIA_NOTARY_PROFILE requires a Developer ID Application signing identity." >&2
  exit 1
fi

FOLIA_DERIVED_DATA="$DERIVED_DATA" bash "$ROOT_DIR/Scripts/build.sh" Release
BUILD_APP="$DERIVED_DATA/Build/Products/Release/Folia.app"
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$BUILD_APP/Contents/Info.plist")"
ARTIFACT="Folia-$VERSION-macOS-universal"

STAGING="$(mktemp -d "${TMPDIR:-/tmp}/folia-release.XXXXXX")"
trap 'rm -rf -- "$STAGING"' EXIT
mkdir -p "$STAGING/image"
APP="$STAGING/image/Folia.app"
/usr/bin/ditto --norsrc "$BUILD_APP" "$APP"
cp "$ROOT_DIR/LICENSE" "$APP/Contents/Resources/LICENSE.txt"

EXTENSION="$APP/Contents/PlugIns/FoliaShareExtension.appex"
for executable in "$APP/Contents/MacOS/Folia" "$EXTENSION/Contents/MacOS/FoliaShareExtension"; do
  architectures="$(xcrun lipo -archs "$executable")"
  case "$architectures" in
    "arm64 x86_64"|"x86_64 arm64") ;;
    *) echo "Expected a universal executable at $executable, found: $architectures" >&2; exit 1 ;;
  esac
done

TIMESTAMP="--timestamp=none"
if [[ "$SIGN_IDENTITY" != "-" ]]; then
  TIMESTAMP="--timestamp"
fi

/usr/bin/codesign --force --sign "$SIGN_IDENTITY" "$TIMESTAMP" --options runtime "$EXTENSION"
/usr/bin/codesign --force --sign "$SIGN_IDENTITY" "$TIMESTAMP" --options runtime \
  --entitlements "$ROOT_DIR/FoliaApp/Resources/FoliaApp.entitlements" "$APP"
/usr/bin/codesign --verify --deep --strict "$APP"

if [[ -n "$NOTARY_PROFILE" ]]; then
  /usr/bin/ditto -c -k --keepParent "$APP" "$STAGING/notarize.zip"
  xcrun notarytool submit "$STAGING/notarize.zip" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$APP"
fi

/usr/bin/ditto -c -k --keepParent "$APP" "$STAGING/$ARTIFACT.zip"
ln -s /Applications "$STAGING/image/Applications"
/usr/bin/hdiutil create -volname "Folia $VERSION" -fs HFS+ -format UDZO \
  -srcfolder "$STAGING/image" "$STAGING/$ARTIFACT.dmg"

if [[ "$SIGN_IDENTITY" != "-" ]]; then
  /usr/bin/codesign --sign "$SIGN_IDENTITY" --timestamp "$STAGING/$ARTIFACT.dmg"
fi

if [[ -n "$NOTARY_PROFILE" ]]; then
  xcrun notarytool submit "$STAGING/$ARTIFACT.dmg" --keychain-profile "$NOTARY_PROFILE" --wait
  xcrun stapler staple "$STAGING/$ARTIFACT.dmg"
fi

(
  cd "$STAGING"
  /usr/bin/unzip -tq "$ARTIFACT.zip"
  /usr/bin/hdiutil verify "$ARTIFACT.dmg"
  /usr/bin/shasum -a 256 "$ARTIFACT.zip" "$ARTIFACT.dmg" > SHA256SUMS.txt
)

mkdir -p "$DIST_DIR"
/bin/cp -X "$STAGING/$ARTIFACT.zip" "$STAGING/$ARTIFACT.dmg" "$STAGING/SHA256SUMS.txt" "$DIST_DIR/"
# External ExFAT volumes can create AppleDouble sidecars even when copying without xattrs.
rm -f -- "$DIST_DIR/._$ARTIFACT.zip" "$DIST_DIR/._$ARTIFACT.dmg" "$DIST_DIR/._SHA256SUMS.txt"
echo "Folia $VERSION artifacts: $DIST_DIR"
