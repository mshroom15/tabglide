#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
BUILD_DIR="$ROOT_DIR/build"
APP_DIR="$BUILD_DIR/TabGlide.app"
ICONSET_DIR="$BUILD_DIR/AppIcon.iconset"
INSTALL_TO_APPS=false

if [[ "${1:-}" == "--install" ]]; then
  INSTALL_TO_APPS=true
fi

rm -rf "$BUILD_DIR"
mkdir -p "$APP_DIR/Contents/MacOS" "$APP_DIR/Contents/Resources"

echo "==> [1/4] Generating macOS AppIcon.icns..."
swift "$ROOT_DIR/scripts/generate_icon.swift" "$ICONSET_DIR"
iconutil -c icns "$ICONSET_DIR" -o "$APP_DIR/Contents/Resources/AppIcon.icns"
rm -rf "$ICONSET_DIR"

echo "==> [2/4] Building Android arm64 static daemon (tabglide-agent)..."
(
  cd "$ROOT_DIR/agent"
  CGO_ENABLED=0 GOOS=linux GOARCH=arm64 go build -trimpath -ldflags="-s -w" -o "$BUILD_DIR/tabglide-agent" .
)
cp "$BUILD_DIR/tabglide-agent" "$APP_DIR/Contents/Resources/tabglide-agent"
chmod +x "$APP_DIR/Contents/Resources/tabglide-agent"

echo "==> [3/4] Building native macOS app (TabGlide)..."
swiftc \
  -O \
  -target arm64-apple-macos13.0 \
  -framework Cocoa \
  -framework SwiftUI \
  -framework CoreGraphics \
  -framework ApplicationServices \
  -framework Network \
  -framework ServiceManagement \
  "$ROOT_DIR"/macos/Sources/*.swift \
  -o "$APP_DIR/Contents/MacOS/TabGlide"

cp "$ROOT_DIR/macos/Info.plist" "$APP_DIR/Contents/Info.plist"

echo "==> [4/4] Signing TabGlide.app..."
xattr -cr "$APP_DIR" 2>/dev/null || true
codesign --force --deep --sign - "$APP_DIR"
codesign --verify --deep --strict "$APP_DIR"

if [[ "$INSTALL_TO_APPS" == "true" ]]; then
  echo "==> Installing to /Applications/TabGlide.app..."
  killall TabGlide 2>/dev/null || true
  sleep 0.4
  rm -rf "/Applications/TabGlide.app"
  ditto "$APP_DIR" "/Applications/TabGlide.app"
  xattr -cr "/Applications/TabGlide.app" 2>/dev/null || true
  codesign --verify --deep --strict "/Applications/TabGlide.app"
  echo ""
  echo "Installed cleanly to: /Applications/TabGlide.app"
else
  echo ""
  echo "Build complete!"
  echo "  App bundle: $APP_DIR"
  echo "  Agent bin:  $BUILD_DIR/tabglide-agent"
  echo ""
  echo "Install to /Applications with:"
  echo "  make install"
fi
