#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_DIR="$BUILD_DIR/TabGlide.app"

rm -rf "$BUILD_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

echo "==> [1/3] Building Android arm64 static daemon (tabglide-agent)..."
(
  cd "$ROOT_DIR/agent"
  CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o "$BUILD_DIR/tabglide-agent" .
)
cp "$BUILD_DIR/tabglide-agent" "$APP_DIR/Contents/Resources/tabglide-agent"
chmod +x "$APP_DIR/Contents/Resources/tabglide-agent"

echo "==> [2/3] Building native macOS menu-bar app (TabGlide)..."
swiftc \
  -O \
  -target arm64-apple-macos13.0 \
  -framework Cocoa \
  -framework CoreGraphics \
  -framework ApplicationServices \
  -framework Network \
  "$ROOT_DIR"/macos/Sources/*.swift \
  -o "$APP_DIR/Contents/MacOS/TabGlide"

cp "$ROOT_DIR/macos/Info.plist" "$APP_DIR/Contents/Info.plist"

echo "==> [3/3] Ad-hoc code signing TabGlide.app..."
codesign --force --deep --sign - "$APP_DIR"

echo ""
echo "Build complete!"
echo "  App bundle: $APP_DIR"
echo "  Agent bin:  $BUILD_DIR/tabglide-agent"
echo ""
echo "Run with:"
echo "  open \"$APP_DIR\""
