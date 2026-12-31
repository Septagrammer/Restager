#!/bin/bash
# Universal release. Keep signed artifacts off iCloud; dist is a local symlink.
set -euo pipefail
cd "$(dirname "$0")"
REPO="$(pwd -P)"
source scripts/release-common.sh

VERSION="0.1.0"
mkdir -p .build
LOCK="$REPO/.build/restager-build.lock"
if ! mkdir "$LOCK" 2>/dev/null; then
  echo "ERROR: another build owns $LOCK. If it exited, remove this empty lock and retry." >&2
  exit 1
fi
STAGE=""
PUBLISH=""
ACTIVATED=0
cleanup() {
  local status=$?
  trap - EXIT
  if [ "$status" -ne 0 ] && [ -n "$PUBLISH" ]; then
    if [ "$ACTIVATED" -eq 1 ] && { [ -e "$REPO/dist" ] || [ -L "$REPO/dist" ]; }; then
      mv "$REPO/dist" "$PUBLISH/Failed-dist" || echo "ERROR: cannot retain failed dist; inspect $PUBLISH" >&2
    fi
    if [ -e "$PUBLISH/Previous-dist" ] || [ -L "$PUBLISH/Previous-dist" ]; then
      if [ ! -e "$REPO/dist" ] && [ ! -L "$REPO/dist" ]; then
        mv "$PUBLISH/Previous-dist" "$REPO/dist" || echo "ERROR: rollback failed; previous release is in $PUBLISH/Previous-dist" >&2
      else
        echo "ERROR: previous release retained in $PUBLISH/Previous-dist; dist needs manual recovery" >&2
      fi
    fi
  fi
  if [ "$status" -ne 0 ] && [ -n "$STAGE" ]; then
    echo "Build failed. Release files retained: $STAGE" >&2
    if [ -n "$PUBLISH" ]; then echo "Publication recovery files: $PUBLISH" >&2; fi
  fi
  rmdir "$LOCK" || true
  exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# This local directory is authoritative. Copying signed apps back into an
# iCloud repo races FinderInfo reattachment even immediately after xattr cleanup.
RELEASES="${RESTAGER_RELEASES_DIR:-$HOME/Library/Application Support/Restager/Releases}"
mkdir -p "$RELEASES"
RELEASES="$(cd "$RELEASES" && pwd -P)"
test "$RELEASES" != /
STAGE="$(mktemp -d "$RELEASES/release.XXXXXX")"
APP="$STAGE/dist/Restager.app"
DMG="$STAGE/dist/Restager-${VERSION}.dmg"
swift package resolve
swift build -c release --arch arm64
ARM_DIR="$(swift build -c release --arch arm64 --show-bin-path)"
# Toolchains can share one output directory between architectures. Retain the
# first result before the next build overwrites it; never use legacy paths.
ARM_BIN="$STAGE/Restager-arm64"
cp "$ARM_DIR/Restager" "$ARM_BIN"
lipo "$ARM_BIN" -verify_arch arm64
swift build -c release --arch x86_64
INTEL_DIR="$(swift build -c release --arch x86_64 --show-bin-path)"
INTEL_BIN="$INTEL_DIR/Restager"
lipo "$INTEL_BIN" -verify_arch x86_64
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create -output "$APP/Contents/MacOS/Restager" "$ARM_BIN" "$INTEL_BIN"
rm "$ARM_BIN"
cp Sources/Restager/Info.plist "$APP/Contents/Info.plist"
cp Sources/Restager/Icon.icns "$APP/Contents/Resources/Icon.icns"
xcrun actool --compile "$APP/Contents/Resources" --platform macosx \
  --minimum-deployment-target 26.0 --app-icon AppIcon --include-all-app-icons \
  --output-partial-info-plist "$STAGE/partial-info.plist" \
  Sources/Restager/Assets.xcassets 2>&1 | tail -5
restager_clean_bundle "$APP"
restager_sign_app "$APP"
restager_verify_app "$APP"

mkdir "$STAGE/dmg-staging"
ditto "$APP" "$STAGE/dmg-staging/Restager.app"
ln -s /Applications "$STAGE/dmg-staging/Applications"
hdiutil create -volname "Restager ${VERSION}" -srcfolder "$STAGE/dmg-staging" \
  -ov -format UDZO "$DMG" >/dev/null
hdiutil verify "$DMG" >/dev/null
# The DMG holds the staging copy; a second registered bundle serves no purpose.
restager_unregister "$STAGE/dmg-staging/Restager.app"
rm -rf "$STAGE/dmg-staging"

# Publish only a pointer inside iCloud; the verified target stays local and is
# retained. Renames preserve a previous ordinary directory OR symlink as-is,
# including a dangling link, without traversing or removing its target.
PUBLISH="$(mktemp -d "$REPO/.build/restager-release.XXXXXX")"
ln -s "$STAGE/dist" "$PUBLISH/Candidate-dist"
restager_verify_app "$PUBLISH/Candidate-dist/Restager.app"
hdiutil verify "$PUBLISH/Candidate-dist/Restager-${VERSION}.dmg" >/dev/null
if [ -e "$REPO/dist" ] || [ -L "$REPO/dist" ]; then
  if [ ! -d "$REPO/dist" ] && [ ! -L "$REPO/dist" ]; then
    echo "ERROR: dist is neither a directory nor a symlink; refusing to replace it" >&2
    exit 1
  fi
  mv "$REPO/dist" "$PUBLISH/Previous-dist"
fi
mv "$PUBLISH/Candidate-dist" "$REPO/dist"
ACTIVATED=1
restager_verify_app "$REPO/dist/Restager.app"
hdiutil verify "$REPO/dist/Restager-${VERSION}.dmg" >/dev/null
# Unregister this and every retained release copy (older builds kept DMG staging too).
restager_unregister "$RELEASES"/release.*/dist/Restager.app "$RELEASES"/release.*/dmg-staging/Restager.app
echo "Built: $REPO/dist/Restager.app and Restager-${VERSION}.dmg"
echo "Authoritative local release: $STAGE/dist"
if [ -e "$PUBLISH/Previous-dist" ] || [ -L "$PUBLISH/Previous-dist" ]; then echo "Previous release retained: $PUBLISH/Previous-dist"; fi
echo "Install: bash install.sh"
