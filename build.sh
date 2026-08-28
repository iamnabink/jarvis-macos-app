#!/usr/bin/env bash
#
# Build macOS JARVIS into a signed .app bundle.
#
#   ./build.sh              release build, signed with your Developer ID
#   ./build.sh debug        debug build (faster compile)
#   ./build.sh --notarize   release build, then notarize and staple
#
# The app is NOT sandboxed on purpose: it spawns the `claude` CLI, drives other
# apps over Apple Events, and reads arbitrary project directories. It ships
# Developer ID + notarized (direct distribution), not Mac App Store.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

APP_NAME="macOS JARVIS"
BINARY="MacOSJarvis"
BUNDLE_ID="ai.jarvis.macos"
CONFIG="release"
NOTARIZE=0

for arg in "$@"; do
    case "$arg" in
        debug)       CONFIG="debug" ;;
        release)     CONFIG="release" ;;
        --notarize)  NOTARIZE=1 ;;
        *) echo "unknown argument: $arg" >&2; exit 2 ;;
    esac
done

bold=$'\033[1m'; green=$'\033[32m'; yellow=$'\033[33m'; red=$'\033[31m'; dim=$'\033[2m'; off=$'\033[0m'
ok()   { printf '  %s✓%s %s\n' "$green" "$off" "$1"; }
warn() { printf '  %s!%s %s\n' "$yellow" "$off" "$1" >&2; }
note() { printf '  %s· %s%s\n' "$dim" "$1" "$off"; }
die()  { printf '  %s✗%s %s\n' "$red" "$off" "$1" >&2; exit 1; }

printf '\n%sBuilding %s%s (%s)\n\n' "$bold" "$APP_NAME" "$off" "$CONFIG"

BUILD_DIR="build"
APP="$BUILD_DIR/$APP_NAME.app"
CONTENTS="$APP/Contents"

# --- 1. Metal shaders ---------------------------------------------------------
# SwiftPM does not compile .metal files, so the orb's shader library is built
# here and dropped into Resources, where makeDefaultLibrary(bundle:) finds it.
note "Compiling Metal shaders"
mkdir -p "$BUILD_DIR/metal"
xcrun -sdk macosx metal -O -c Sources/MacOSJarvis/Orb/Particles.metal \
    -o "$BUILD_DIR/metal/Particles.air" || die "Metal compile failed"
xcrun -sdk macosx metallib "$BUILD_DIR/metal/Particles.air" \
    -o "$BUILD_DIR/metal/default.metallib" || die "metallib failed"
ok "default.metallib"

# --- 2. Swift -----------------------------------------------------------------
note "Compiling Swift ($CONFIG)"
swift build -c "$CONFIG" >/dev/null || die "swift build failed"
BIN_PATH="$(swift build -c "$CONFIG" --show-bin-path)"
[ -x "$BIN_PATH/$BINARY" ] || die "binary not found at $BIN_PATH/$BINARY"
ok "$BINARY"

# --- 3. Assemble the bundle ---------------------------------------------------
note "Assembling the app bundle"
rm -rf "$APP"
mkdir -p "$CONTENTS/MacOS" "$CONTENTS/Resources"

cp "$BIN_PATH/$BINARY"              "$CONTENTS/MacOS/$BINARY"
cp Resources/Info.plist             "$CONTENTS/Info.plist"
cp "$BUILD_DIR/metal/default.metallib" "$CONTENTS/Resources/default.metallib"
printf 'APPL????' > "$CONTENTS/PkgInfo"

# SwiftPM may emit a resource bundle for the target; carry it along if so.
if [ -d "$BIN_PATH/MacOSJarvis_MacOSJarvis.bundle" ]; then
    cp -R "$BIN_PATH/MacOSJarvis_MacOSJarvis.bundle" "$CONTENTS/Resources/"
fi

if [ -f Resources/AppIcon.icns ]; then
    cp Resources/AppIcon.icns "$CONTENTS/Resources/AppIcon.icns"
    /usr/libexec/PlistBuddy -c "Add :CFBundleIconFile string AppIcon" "$CONTENTS/Info.plist" 2>/dev/null || true
fi
ok "$APP"

# --- 4. Sign ------------------------------------------------------------------
# A stable signing identity matters more here than usual: macOS keys TCC grants
# to the signature, so an ad-hoc rebuild makes the app re-ask for everything.
IDENTITY="${JARVIS_SIGN_IDENTITY:-}"
if [ -z "$IDENTITY" ]; then
    IDENTITY=$(security find-identity -v -p codesigning 2>/dev/null \
        | grep "Developer ID Application" | head -1 \
        | sed -E 's/.*"(.*)"/\1/') || true
fi

if [ -n "$IDENTITY" ]; then
    note "Signing as: $IDENTITY"
    codesign --force --deep --options runtime --timestamp \
        --entitlements Resources/MacOSJarvis.entitlements \
        --sign "$IDENTITY" "$APP" || die "codesign failed"
    ok "Signed with hardened runtime"
else
    warn "No Developer ID found — signing ad-hoc"
    warn "TCC permissions will reset on every rebuild. Set JARVIS_SIGN_IDENTITY to fix."
    codesign --force --deep \
        --entitlements Resources/MacOSJarvis.entitlements \
        --sign - "$APP" || die "ad-hoc codesign failed"
fi

codesign --verify --strict --verbose=1 "$APP" 2>&1 | sed 's/^/      /' || die "signature verification failed"

# --- 5. Notarize --------------------------------------------------------------
if [ "$NOTARIZE" = 1 ]; then
    [ -n "$IDENTITY" ] || die "Notarization needs a Developer ID identity"
    : "${JARVIS_NOTARY_PROFILE:?Set JARVIS_NOTARY_PROFILE to a stored notarytool keychain profile}"

    note "Notarizing (this takes a few minutes)"
    ZIP="$BUILD_DIR/$BINARY.zip"
    rm -f "$ZIP"
    ditto -c -k --keepParent "$APP" "$ZIP"
    xcrun notarytool submit "$ZIP" --keychain-profile "$JARVIS_NOTARY_PROFILE" --wait \
        || die "notarization failed"
    xcrun stapler staple "$APP" || die "stapling failed"
    ok "Notarized and stapled"
fi

printf '\n  %s%s%s\n' "$bold" "$(cd "$BUILD_DIR" && pwd)/$APP_NAME.app" "$off"
printf '  Run it:  open %s\n' "\"$APP\""
printf '  Install: cp -R %s /Applications/\n\n' "\"$APP\""
