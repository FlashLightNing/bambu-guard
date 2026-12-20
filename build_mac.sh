#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"

PY=".venv/bin/python"
$PY make_icons.py

rm -rf build dist
$PY -m PyInstaller \
  --noconfirm \
  --clean \
  --windowed \
  --name BambuGuard \
  --icon assets/icon.icns \
  --osx-bundle-identifier com.bambuguard.desktop \
  --add-data "app/static:app/static" \
  --hidden-import uvicorn.logging \
  --hidden-import uvicorn.loops.auto \
  --hidden-import uvicorn.protocols.http.auto \
  --hidden-import uvicorn.protocols.websockets.auto \
  --hidden-import uvicorn.lifespan.on \
  --hidden-import webview \
  --hidden-import webview.platforms.cocoa \
  --hidden-import segno \
  desktop.py

# Create drag-to-Applications DMG
DMG_STAGE="build/dmg_stage"
rm -rf "$DMG_STAGE" dist/BambuGuard-macOS.dmg
mkdir -p "$DMG_STAGE"
cp -R dist/BambuGuard.app "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create -volname "BambuGuard" -srcfolder "$DMG_STAGE" -ov -format UDZO dist/BambuGuard-macOS.dmg

echo "✅ Build complete:"
ls -lh dist/BambuGuard-macOS.dmg
