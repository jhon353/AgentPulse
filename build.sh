#!/bin/bash
set -euo pipefail

# Agent Pulse macOS .app builder
#
# Environment variables:
#   OUTPUT_DIR        Output directory for "Agent Pulse.app" (default: ./dist)
#   SCRATCH_PATH      Optional SwiftPM --scratch-path (e.g. /tmp/agentpulse-build)
#   BUILD_UNIVERSAL   Set to 1 to build an arm64 + x86_64 universal binary (default: 0)
#   APP_VERSION       Optional CFBundleShortVersionString override for the built bundle
#   APP_BUILD         Optional CFBundleVersion override for the built bundle
#   SIGN_IDENTITY     Code signing identity (default: "-" ad-hoc)
#   BUNDLE_LOCAL_AGY  Set to 1 ONLY for private local dev to bundle .tools/agy (default: 0)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

APP_NAME="Agent Pulse"
EXECUTABLE_NAME="AgentPulse"
BUNDLE_ID="local.agentpulse.monitor"

OUTPUT_DIR="${OUTPUT_DIR:-$SCRIPT_DIR/dist}"
SCRATCH_PATH="${SCRATCH_PATH:-}"
BUILD_UNIVERSAL="${BUILD_UNIVERSAL:-0}"
APP_VERSION="${APP_VERSION:-}"
APP_BUILD="${APP_BUILD:-}"
SIGN_IDENTITY="${SIGN_IDENTITY:--}"
BUNDLE_LOCAL_AGY="${BUNDLE_LOCAL_AGY:-0}"

SWIFT_FLAGS=(-c release)
if [ -n "$SCRATCH_PATH" ]; then
    SWIFT_FLAGS+=(--scratch-path "$SCRATCH_PATH")
fi
if [ "$BUILD_UNIVERSAL" = "1" ]; then
    SWIFT_FLAGS+=(--arch arm64 --arch x86_64)
fi

echo "==> Building $EXECUTABLE_NAME (${BUILD_UNIVERSAL:+universal=$BUILD_UNIVERSAL})..."
swift build "${SWIFT_FLAGS[@]}" --product "$EXECUTABLE_NAME"

BIN_DIR="$(swift build --show-bin-path "${SWIFT_FLAGS[@]}")"
BINARY="$BIN_DIR/$EXECUTABLE_NAME"
if [ ! -x "$BINARY" ]; then
    echo "Error: compiled binary not found at $BINARY" >&2
    exit 1
fi

TMP_WORK="$(mktemp -d "${TMPDIR:-/tmp}/agentpulse-icon.XXXXXX")"
cleanup() {
    rm -rf "$TMP_WORK"
}
trap cleanup EXIT

ICON_PNG="$TMP_WORK/Pulse.png"
ICONSET_DIR="$TMP_WORK/Pulse.iconset"
mkdir -p "$ICONSET_DIR"

echo "==> Generating app icon..."
"$BINARY" --icon "$ICON_PNG"
if [ ! -s "$ICON_PNG" ]; then
    echo "Error: failed to render app icon to $ICON_PNG" >&2
    exit 1
fi

for size in 16 32 128 256 512; do
    sips -z "$size" "$size" "$ICON_PNG" --out "$ICONSET_DIR/icon_${size}x${size}.png" >/dev/null
    sips -z "$((size * 2))" "$((size * 2))" "$ICON_PNG" --out "$ICONSET_DIR/icon_${size}x${size}@2x.png" >/dev/null
done

mkdir -p "$OUTPUT_DIR"
OUTPUT_APP="$OUTPUT_DIR/$APP_NAME.app"
rm -rf "$OUTPUT_APP"
mkdir -p "$OUTPUT_APP/Contents/MacOS" "$OUTPUT_APP/Contents/Resources"

iconutil --convert icns --output "$OUTPUT_APP/Contents/Resources/Pulse.icns" "$ICONSET_DIR"
cp "$SCRIPT_DIR/Info.plist" "$OUTPUT_APP/Contents/Info.plist"
install -m 755 "$BINARY" "$OUTPUT_APP/Contents/MacOS/$EXECUTABLE_NAME"

if [ -n "$APP_VERSION" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $APP_VERSION" "$OUTPUT_APP/Contents/Info.plist"
fi
if [ -n "$APP_BUILD" ]; then
    /usr/libexec/PlistBuddy -c "Set :CFBundleVersion $APP_BUILD" "$OUTPUT_APP/Contents/Info.plist"
fi

# Open-source builds must NEVER bundle proprietary third-party binaries by default.
if [ "$BUNDLE_LOCAL_AGY" = "1" ]; then
    if [ -x "$SCRIPT_DIR/.tools/agy" ]; then
        echo "Warning: BUNDLE_LOCAL_AGY=1 set; bundling local .tools/agy (DO NOT distribute publicly)." >&2
        mkdir -p "$OUTPUT_APP/Contents/Helpers"
        cp -p "$SCRIPT_DIR/.tools/agy" "$OUTPUT_APP/Contents/Helpers/agy"
    else
        echo "Warning: BUNDLE_LOCAL_AGY=1 set, but .tools/agy was not found or not executable." >&2
    fi
fi

echo "==> Signing $OUTPUT_APP (identity: $SIGN_IDENTITY)..."
# Do NOT pass --deep to codesign --sign: it would re-sign nested signed helpers
# (such as Contents/Helpers/agy when BUNDLE_LOCAL_AGY=1) and break Google's
# Developer ID signature verification in AgyUsage.isGoogleCLI.
if [ "$SIGN_IDENTITY" = "-" ]; then
    codesign --force --sign - --identifier "$BUNDLE_ID" "$OUTPUT_APP"
else
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$OUTPUT_APP"
fi
codesign --verify --deep --strict --verbose=2 "$OUTPUT_APP"

BUILT_VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$OUTPUT_APP/Contents/Info.plist")"
ARCHS="$(lipo -archs "$OUTPUT_APP/Contents/MacOS/$EXECUTABLE_NAME" 2>/dev/null || uname -m)"
echo "==> Done: $OUTPUT_APP (v$BUILT_VERSION, arch: $ARCHS)"
