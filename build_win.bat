@echo off
setlocal
cd /d "%~dp0"

if not exist .venv (
    python -m venv .venv
)
.venv\Scripts\pip.exe install -r requirements-desktop.txt
.venv\Scripts\python.exe make_icons.py

rmdir /s /q build dist 2>nul

.venv\Scripts\python.exe -m PyInstaller ^
  --noconfirm ^
  --clean ^
  --onefile ^
  --windowed ^
  --name BambuGuard-Windows ^
  --icon assets\icon.ico ^
  --add-data "app\static;app\static" ^
  --hidden-import uvicorn.logging ^
  --hidden-import uvicorn.loops.auto ^
  --hidden-import uvicorn.protocols.http.auto ^
  --hidden-import uvicorn.protocols.websockets.auto ^
  --hidden-import uvicorn.lifespan.on ^
  --hidden-import webview ^
  --hidden-import webview.platforms.edgechromium ^
  --hidden-import segno ^
  desktop.py

echo.
echo Build complete: dist\BambuGuard-Windows.exe
pause
