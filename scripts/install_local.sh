#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
CURRENT_VER="$(defaults read /Applications/StreamSub.app/Contents/Info.plist CFBundleShortVersionString 2>/dev/null || echo "1.7.0")"
CURRENT_BUILD="$(defaults read /Applications/StreamSub.app/Contents/Info.plist CFBundleVersion 2>/dev/null || echo "21")"

VERSION="${1:-$CURRENT_VER}"
BUILD_NUM="${2:-$((CURRENT_BUILD + 1))}"

"$ROOT_DIR/scripts/build_app.sh" "$VERSION" "$BUILD_NUM"

echo "==> Stopping existing StreamSub (if running)..."
pkill -9 StreamSub 2>/dev/null || true
sleep 0.4

echo "==> Installing to /Applications/StreamSub.app..."
rm -rf /Applications/StreamSub.app
ditto "$ROOT_DIR/dist/StreamSub.app" /Applications/StreamSub.app

echo "==> Launching StreamSub v$VERSION (build $BUILD_NUM)..."
open /Applications/StreamSub.app
sleep 1
pgrep -fl StreamSub || true
echo "==> Done! Installed StreamSub v$VERSION (build $BUILD_NUM)."
