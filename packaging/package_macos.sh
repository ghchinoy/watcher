#!/usr/bin/env bash
set -euo pipefail

# Embed watcher-daemon into Watcher.app with portable bundled ICU dylibs,
# run the mandatory otool -L portability gate, sign inside-out (NEVER --deep),
# and optionally notarize, staple, and package a Gatekeeper-verified .dmg.
#
# Local ad-hoc dev build (default):
#   ./packaging/package_macos.sh
#
# Signed, notarized & stapled .dmg (Keychain profile on local Mac):
#   SIGN_ID="45F90CC4B7730DB802D7B10C8106B6BADC94B8DD" \
#   NOTARY_PROFILE="AC_NOTARY_PROFILE" \
#   BUILD_DMG=1 \
#     ./packaging/package_macos.sh
#
# Signed, notarized & stapled .dmg (GitHub Actions API key auth):
#   SIGN_ID="Developer ID Application: ..." \
#   APPLE_API_KEY_PATH="/tmp/AuthKey.p8" \
#   APPLE_API_KEY_ID="..." \
#   APPLE_API_ISSUER_ID="..." \
#   BUILD_DMG=1 \
#     ./packaging/package_macos.sh

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

APP_NAME="${APP_NAME:-Watcher}"
APP_PATH="${APP_PATH:-$REPO_ROOT/build/macos/Build/Products/Release/${APP_NAME}.app}"
DAEMON_BIN="${DAEMON_BIN:-$REPO_ROOT/daemon/watcher-daemon}"
DIST_DIR="${DIST_DIR:-$REPO_ROOT/dist}"
SIGN_ID="${SIGN_ID:--}"
NOTARY_PROFILE="${NOTARY_PROFILE:-AC_NOTARY_PROFILE}"
APPLE_API_KEY_PATH="${APPLE_API_KEY_PATH:-}"
APPLE_API_KEY_ID="${APPLE_API_KEY_ID:-}"
APPLE_API_ISSUER_ID="${APPLE_API_ISSUER_ID:-}"
APP_ENTITLEMENTS="${APP_ENTITLEMENTS:-$REPO_ROOT/macos/Runner/Release.entitlements}"
HELPER_ENTITLEMENTS="${HELPER_ENTITLEMENTS:-$SCRIPT_DIR/helper.entitlements}"
DMG_NAME="${DMG_NAME:-${APP_NAME}-macOS.dmg}"
ZIP_NAME="${ZIP_NAME:-${APP_NAME}-macOS.zip}"

if [ "$SIGN_ID" = "-" ]; then
  SKIP_NOTARIZE="${SKIP_NOTARIZE:-1}"
  BUILD_DMG="${BUILD_DMG:-0}"
else
  SKIP_NOTARIZE="${SKIP_NOTARIZE:-0}"
  BUILD_DMG="${BUILD_DMG:-1}"
fi

if [ ! -d "$APP_PATH" ]; then
  echo "ERROR: App bundle not found at $APP_PATH (run 'flutter build macos --release' first)" >&2
  exit 1
fi
if [ ! -x "$DAEMON_BIN" ]; then
  echo "ERROR: Daemon binary not found at $DAEMON_BIN (run 'make build-daemon' first)" >&2
  exit 1
fi

CONTENTS="$APP_PATH/Contents"
HELPERS_DIR="$CONTENTS/Helpers"
FRAMEWORKS_DIR="$CONTENTS/Frameworks"
HELPER_DEST="$HELPERS_DIR/watcher-daemon"

echo "==> Embedding watcher-daemon into $HELPERS_DIR..."
mkdir -p "$HELPERS_DIR" "$FRAMEWORKS_DIR"
rm -f "$CONTENTS/Resources/watcher-daemon"
cp -f "$DAEMON_BIN" "$HELPER_DEST"
chmod 755 "$HELPER_DEST"

# Bundle any non-system dylibs (e.g. Homebrew icu4c) into Contents/Frameworks/
# and rewrite load paths so the .app runs on any Apple Silicon Mac without Homebrew.
bundle_non_system_dylibs() {
  local binary="$1"
  local loader_prefix="$2"
  local deps
  deps="$(otool -L "$binary" | tail -n +2 | awk '{print $1}' | grep -E '^(/opt/homebrew/|/usr/local/)' || true)"
  for dep in $deps; do
    local base
    base="$(basename "$dep")"
    local dest="$FRAMEWORKS_DIR/$base"
    if [ ! -f "$dest" ]; then
      echo "    Bundling dylib: $dep -> Contents/Frameworks/$base"
      cp -fL "$dep" "$dest"
      chmod 755 "$dest"
      install_name_tool -id "@loader_path/$base" "$dest"
      # Recursively rewrite any non-system deps inside the copied dylib itself
      bundle_non_system_dylibs "$dest" "@loader_path"
    fi
    install_name_tool -change "$dep" "${loader_prefix}/${base}" "$binary"
  done
}

echo "==> Bundling non-system dylibs for watcher-daemon..."
bundle_non_system_dylibs "$HELPER_DEST" "@executable_path/../Frameworks"

verify_portable_dylibs() {
  local target="$1"
  local bad_links
  bad_links="$(otool -L "$target" | tail -n +2 | grep -E '^[[:space:]]+' | grep -E '(/opt/homebrew/|/usr/local/|/Users/)' || true)"
  if [ -n "$bad_links" ]; then
    echo "ERROR: Non-portable dylib links remain in $target:" >&2
    echo "$bad_links" >&2
    exit 1
  fi
}

echo "==> Running mandatory otool -L portability gate..."
verify_portable_dylibs "$HELPER_DEST"
for dylib in "$FRAMEWORKS_DIR"/*.dylib; do
  [ -f "$dylib" ] && verify_portable_dylibs "$dylib"
done

echo "==> Stripping extended attributes (xattr -cr)..."
xattr -cr "$APP_PATH" || true

sign_item() {
  local item="$1"
  local ent="${2:-}"
  if [ "$SIGN_ID" = "-" ]; then
    if [ -n "$ent" ] && [ -f "$ent" ]; then
      codesign --force --sign - --entitlements "$ent" "$item"
    else
      codesign --force --sign - "$item"
    fi
  else
    if [ -n "$ent" ] && [ -f "$ent" ]; then
      codesign --force --options runtime --timestamp --entitlements "$ent" --sign "$SIGN_ID" "$item"
    else
      codesign --force --options runtime --timestamp --sign "$SIGN_ID" "$item"
    fi
  fi
}

echo "==> Signing inside-out (SIGN_ID=$SIGN_ID, NO --deep)..."

# 1. Loose dylibs in Contents/Frameworks/
for dylib in "$FRAMEWORKS_DIR"/*.dylib; do
  [ -f "$dylib" ] && sign_item "$dylib"
done

# 2. Nested frameworks in Contents/Frameworks/
for fw in "$FRAMEWORKS_DIR"/*.framework; do
  if [ -d "$fw" ]; then
    while IFS= read -r nested_dylib; do
      [ -f "$nested_dylib" ] && sign_item "$nested_dylib"
    done < <(find "$fw" -type f -name "*.dylib" 2>/dev/null)
    sign_item "$fw"
  fi
done

# 3. Helper executables in Contents/Helpers/
for helper in "$HELPERS_DIR"/*; do
  [ -x "$helper" ] && sign_item "$helper" "$HELPER_ENTITLEMENTS"
done

# 4. Any nested plugins/XPCs if present
if [ -d "$CONTENTS/PlugIns" ]; then
  for plugin in "$CONTENTS/PlugIns"/*; do
    [ -e "$plugin" ] && sign_item "$plugin"
  done
fi

# 5. Outer .app bundle LAST (never --deep)
sign_item "$APP_PATH" "$APP_ENTITLEMENTS"

echo "==> Verifying code signature..."
codesign --verify --deep --strict --verbose=2 "$APP_PATH"

mkdir -p "$DIST_DIR"
APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$CONTENTS/Info.plist" 2>/dev/null || echo "0.0.0")"

submit_notary() {
  local artifact="$1"
  if [ -n "$APPLE_API_KEY_PATH" ] && [ -n "$APPLE_API_KEY_ID" ] && [ -n "$APPLE_API_ISSUER_ID" ]; then
    xcrun notarytool submit "$artifact" \
      --key "$APPLE_API_KEY_PATH" \
      --key-id "$APPLE_API_KEY_ID" \
      --issuer "$APPLE_API_ISSUER_ID" \
      --wait
  else
    xcrun notarytool submit "$artifact" \
      --keychain-profile "$NOTARY_PROFILE" \
      --wait
  fi
}

if [ "$SIGN_ID" != "-" ] && [ "$SKIP_NOTARIZE" != "1" ]; then
  TMP_ZIP="$(mktemp -u /tmp/watcher-notary-app.XXXXXX).zip"
  trap 'rm -f "$TMP_ZIP"' EXIT

  echo "==> Submitting ${APP_NAME}.app for Apple Notarization..."
  ditto -c -k --keepParent "$APP_PATH" "$TMP_ZIP"
  submit_notary "$TMP_ZIP"
  xcrun stapler staple "$APP_PATH"
  xcrun stapler validate "$APP_PATH"
  spctl --assess --type execute --verbose=4 "$APP_PATH"
  rm -f "$TMP_ZIP"
fi

if [ "$BUILD_DMG" = "1" ]; then
  DMG_PATH="$DIST_DIR/$DMG_NAME"
  STAGING_DIR="$(mktemp -d /tmp/watcher-dmg-stage.XXXXXX)"
  trap 'rm -rf "$STAGING_DIR"' EXIT

  echo "==> Creating drag-and-drop DMG: $DMG_PATH..."
  rm -f "$DMG_PATH"
  cp -R "$APP_PATH" "$STAGING_DIR/${APP_NAME}.app"
  ln -s /Applications "$STAGING_DIR/Applications"
  hdiutil create -volname "${APP_NAME} ${APP_VERSION}" -srcfolder "$STAGING_DIR" -ov -format UDZO "$DMG_PATH"
  rm -rf "$STAGING_DIR"

  if [ "$SIGN_ID" != "-" ]; then
    codesign --force --timestamp --sign "$SIGN_ID" "$DMG_PATH"
    if [ "$SKIP_NOTARIZE" != "1" ]; then
      echo "==> Submitting $DMG_NAME for Apple Notarization..."
      submit_notary "$DMG_PATH"
      xcrun stapler staple "$DMG_PATH"
      xcrun stapler validate "$DMG_PATH"
      spctl --assess --type open --context context:primary-signature --verbose=4 "$DMG_PATH"
    fi
  fi
  echo "==> DMG ready: $DMG_PATH"
else
  if [ "${BUILD_ZIP:-0}" = "1" ]; then
    ZIP_PATH="$DIST_DIR/$ZIP_NAME"
    rm -f "$ZIP_PATH"
    ditto -c -k --keepParent "$APP_PATH" "$ZIP_PATH"
    echo "==> ZIP ready: $ZIP_PATH"
  fi
fi

echo "==> Packaging complete: $APP_PATH"
