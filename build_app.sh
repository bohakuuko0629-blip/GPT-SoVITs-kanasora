#!/bin/bash
set -euo pipefail

APP_ROOT="$(cd "$(dirname "$0")" && pwd)"
BUILD_DIR="$APP_ROOT/build"
DIST_DIR="$APP_ROOT/dist"
APP_NAME="GPT-SoVITS カナソラ"
APP_BUNDLE="${INSTALL_DIR:-$HOME/Applications}/${APP_NAME}.app"
DESKTOP_LINK="$HOME/Desktop/${APP_NAME}.app"
CREATE_DMG=false

if [ "${1:-}" = "--dmg" ]; then
    CREATE_DMG=true
fi

# Find a Python interpreter with Pillow for icon generation (optional fallback)
PYTHON_BIN=""
for candidate in \
    "${GSV_ROOT:-$HOME/Documents/GPT-SoVITS}/.venv/bin/python" \
    "$(command -v python3 || true)"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
        PYTHON_BIN="$candidate"
        break
    fi
done

mkdir -p "$BUILD_DIR"

echo "[1/5] Compiling SwiftUI macOS app (${APP_NAME})..."
xcrun swiftc -swift-version 5 -O -parse-as-library \
    "$APP_ROOT/app/Theme.swift" \
    "$APP_ROOT/app/Models.swift" \
    "$APP_ROOT/app/StudioEngine.swift" \
    "$APP_ROOT/app/SynthesisView.swift" \
    "$APP_ROOT/app/TrainingStudioView.swift" \
    "$APP_ROOT/app/KuronekoApp.swift" \
    -o "$BUILD_DIR/GPTSoVITSKanasora" \
    -framework SwiftUI \
    -framework AppKit \
    -framework AVFoundation \
    -framework UniformTypeIdentifiers \
    -framework CryptoKit

echo "[2/5] Generating ${APP_NAME} app icon..."
if [ -n "$PYTHON_BIN" ]; then
    "$PYTHON_BIN" "$APP_ROOT/scripts/make_icon.py" "$BUILD_DIR/AppIcon.icns" || true
fi

echo "[3/5] Assembling portable .app bundle (including backend scripts)..."
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources/backend"
cp -f "$BUILD_DIR/GPTSoVITSKanasora" "$APP_BUNDLE/Contents/MacOS/GPTSoVITSKanasora"
if [ -f "$BUILD_DIR/AppIcon.icns" ]; then
    cp -f "$BUILD_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"
fi
cp -f "$APP_ROOT/backend/server.py" "$APP_BUNDLE/Contents/Resources/backend/server.py"
cp -f "$APP_ROOT/backend/training_worker.py" "$APP_BUNDLE/Contents/Resources/backend/training_worker.py"

"$PYTHON_BIN" - "$APP_BUNDLE" "$DESKTOP_LINK" <<'PY'
from pathlib import Path
import plistlib, sys

app = Path(sys.argv[1])
link = Path(sys.argv[2])
info = {
    "CFBundleName": "GPT-SoVITS カナソラ",
    "CFBundleDisplayName": "GPT-SoVITS カナソラ",
    "CFBundleIdentifier": "local.kanasora.gptsovits",
    "CFBundleVersion": "2",
    "CFBundleShortVersionString": "2.0.0",
    "CFBundleExecutable": "GPTSoVITSKanasora",
    "CFBundleIconFile": "AppIcon",
    "CFBundlePackageType": "APPL",
    "LSMinimumSystemVersion": "14.0",
    "NSHighResolutionCapable": True,
    "NSAppTransportSecurity": {"NSAllowsLocalNetworking": True},
}
with (app / "Contents/Info.plist").open("wb") as f:
    plistlib.dump(info, f)

if link.parent.is_dir():
    if link.is_symlink() or link.exists():
        link.unlink()
    link.symlink_to(app)
    print("Updated Desktop shortcut:", link, "->", app)
PY

echo "[4/5] Ad-hoc codesigning bundle..."
codesign --force --deep --sign - "$APP_BUNDLE"

if [ "$CREATE_DMG" = true ]; then
    echo "[5/5] Creating distributable .dmg for GitHub Releases..."
    mkdir -p "$DIST_DIR"
    STAGING="$BUILD_DIR/dmg_staging"
    rm -rf "$STAGING"
    mkdir -p "$STAGING"
    cp -R "$APP_BUNDLE" "$STAGING/"
    cp -f "$APP_ROOT/setup.sh" "$STAGING/setup.sh"
    cp -f "$APP_ROOT/README.md" "$STAGING/README.md"
    ln -s /Applications "$STAGING/Applications"
    DMG_PATH="$DIST_DIR/GPT-SoVITS-Kanasora-macOS.dmg"
    rm -f "$DMG_PATH"
    hdiutil create -volname "GPT-SoVITS カナソラ" -srcfolder "$STAGING" -ov -format UDZO "$DMG_PATH"
    rm -rf "$STAGING"
    echo "Release DMG created: $DMG_PATH"
else
    echo "[5/5] Skipped DMG (pass --dmg to package a GitHub Release .dmg)."
fi

echo "Build complete: $APP_BUNDLE"
