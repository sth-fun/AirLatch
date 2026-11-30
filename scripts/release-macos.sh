#!/usr/bin/env bash
set -euo pipefail

# Build, Developer-ID export, notarize, staple, and package AirLatchMac for distribution.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

VERSION="1.0.0"
BUILD_NUMBER=""
TEAM_ID="${AIRLATCH_TEAM_ID:-}"
NOTARY_PROFILE="${AIRLATCH_NOTARY_PROFILE:-AirLatchNotary}"
OUTPUT_DIR="$REPO_ROOT/dist"
DRY_RUN=false

usage() {
  cat <<'EOF'
Usage: scripts/release-macos.sh [options]

Options:
  --version <semver>          Marketing version (default: 1.0.0)
  --build-number <int>        Bundle build number (default: git rev-list --count HEAD)
  --team-id <team_id>         Apple Developer Team ID (or set AIRLATCH_TEAM_ID)
  --notary-profile <profile>  xcrun notarytool keychain profile (default: AirLatchNotary)
  --output-dir <path>         Output directory for archive/zip/dmg (default: ./dist)
  --dry-run                   Validate arguments and print commands without signing/notarizing
  -h, --help                  Show this help text
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --version)
      VERSION="${2:?Missing value for --version}"
      shift 2
      ;;
    --build-number)
      BUILD_NUMBER="${2:?Missing value for --build-number}"
      shift 2
      ;;
    --team-id)
      TEAM_ID="${2:?Missing value for --team-id}"
      shift 2
      ;;
    --notary-profile)
      NOTARY_PROFILE="${2:?Missing value for --notary-profile}"
      shift 2
      ;;
    --output-dir)
      OUTPUT_DIR="${2:?Missing value for --output-dir}"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ -z "$TEAM_ID" ]]; then
  echo "Error: --team-id (or AIRLATCH_TEAM_ID) is required." >&2
  exit 1
fi

if [[ -z "$BUILD_NUMBER" ]]; then
  BUILD_NUMBER="$(git -C "$REPO_ROOT" rev-list --count HEAD)"
fi

for tool in xcodebuild xcrun ditto hdiutil shasum spctl; do
  if ! command -v "$tool" >/dev/null 2>&1; then
    echo "Error: required tool '$tool' not found in PATH." >&2
    exit 1
  fi
done

EXPORT_TEMPLATE="$REPO_ROOT/packaging/ExportOptions-DeveloperID.plist"
if [[ ! -f "$EXPORT_TEMPLATE" ]]; then
  echo "Error: export template not found at $EXPORT_TEMPLATE" >&2
  exit 1
fi

ASSET_PREFIX="AirLatch-v${VERSION}-build${BUILD_NUMBER}"
WORK_DIR="$OUTPUT_DIR/build-$VERSION"
ARCHIVE_PATH="$WORK_DIR/AirLatchMac.xcarchive"
EXPORT_PATH="$WORK_DIR/export"
EXPORT_PLIST="$WORK_DIR/ExportOptions.plist"
APP_PATH="$EXPORT_PATH/AirLatchMac.app"
ZIP_PATH="$OUTPUT_DIR/${ASSET_PREFIX}-macos.zip"
DMG_PATH="$OUTPUT_DIR/${ASSET_PREFIX}-macos.dmg"

run_cmd() {
  if [[ "$DRY_RUN" == true ]]; then
    printf '[dry-run]'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

if [[ "$DRY_RUN" == false ]]; then
  mkdir -p "$WORK_DIR" "$EXPORT_PATH"
  sed "s/__TEAM_ID__/$TEAM_ID/g" "$EXPORT_TEMPLATE" > "$EXPORT_PLIST"
else
  echo "[dry-run] Render $EXPORT_TEMPLATE -> $EXPORT_PLIST (teamID=$TEAM_ID)"
fi

# 1. Archive Release build with Developer ID signing
run_cmd xcodebuild archive \
  -project "$REPO_ROOT/AirLatch.xcodeproj" \
  -scheme AirLatchMac \
  -configuration Release \
  -archivePath "$ARCHIVE_PATH" \
  MARKETING_VERSION="$VERSION" \
  CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
  DEVELOPMENT_TEAM="$TEAM_ID"

# 2. Export Developer-ID signed app bundle
run_cmd xcodebuild -exportArchive \
  -archivePath "$ARCHIVE_PATH" \
  -exportOptionsPlist "$EXPORT_PLIST" \
  -exportPath "$EXPORT_PATH"

# 3. Package zip for app notarization and staple app ticket
run_cmd ditto -c -k --keepParent "$APP_PATH" "$ZIP_PATH"
run_cmd xcrun notarytool submit "$ZIP_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
run_cmd xcrun stapler staple "$APP_PATH"
run_cmd ditto -c -k --keepParent "$APP_PATH" "$ZIP_PATH"

# 4. Create DMG, notarize, staple, and assess Gatekeeper acceptance
run_cmd hdiutil create -volname "AirLatch" -srcfolder "$APP_PATH" -ov -format UDZO "$DMG_PATH"
run_cmd xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
run_cmd xcrun stapler staple "$DMG_PATH"
run_cmd spctl --assess --type execute -vv "$APP_PATH"

if [[ "$DRY_RUN" == false ]]; then
  ZIP_SHA="$(shasum -a 256 "$ZIP_PATH" | awk '{print $1}')"
  DMG_SHA="$(shasum -a 256 "$DMG_PATH" | awk '{print $1}')"
  echo ""
  echo "Release artifacts ready:"
  echo "  ZIP: $ZIP_PATH (sha256: $ZIP_SHA)"
  echo "  DMG: $DMG_PATH (sha256: $DMG_SHA)"
else
  echo "[dry-run] Compute sha256 for $ZIP_PATH and $DMG_PATH"
fi
