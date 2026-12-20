#!/usr/bin/env python3
"""BambuGuard Native Desktop App (Standalone WKWebView / Edge WebView2 Window + Embedded FastAPI)."""
from __future__ import annotations

import os
import socket
import sys
import threading
import time

# Windows PyInstaller --windowed sets sys.stdout/stderr to None, which breaks uvicorn's default TTY check.
if sys.stdout is None:
    sys.stdout = open(os.devnull, "w", encoding="utf-8")
if sys.stderr is None:
    sys.stderr = open(os.devnull, "w", encoding="utf-8")

import uvicorn
import webview

from app.main import app as fastapi_app

HOST = os.environ.get("HOST", "127.0.0.1")
PORT = int(os.environ.get("PORT", "8765"))


def _is_port_open(host: str, port: int) -> bool:
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.settimeout(0.3)
        return s.connect_ex((host, port)) == 0


def _pick_port(host: str, preferred: int) -> int:
    if not _is_port_open(host, preferred):
        return preferred
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
        s.bind((host, 0))
        return int(s.getsockname()[1])


def main() -> None:
    port = _pick_port(HOST, PORT)
    os.environ["BAMBUGUARD_ACTUAL_PORT"] = str(port)
    url = f"http://{HOST}:{port}"

    config = uvicorn.Config(
        fastapi_app,
        host=HOST,
        port=port,
        log_config=None,
        log_level="warning",
        access_log=False,
    )
    server = uvicorn.Server(config)
    server_thread = threading.Thread(target=server.run, name="uvicorn-desktop", daemon=True)
    server_thread.start()

    for _ in range(50):
        if _is_port_open(HOST, port):
            break
        time.sleep(0.1)

    window = webview.create_window(
        title="BambuGuard · 拓竹 AI 炒面监控",
        url=url,
        width=1360,
        height=860,
        min_size=(960, 640),
        background_color="#0f1216",
    )

    def _on_closed() -> None:
        server.should_exit = True

    window.events.closed += _on_closed
    webview.start(debug=False)
    server.should_exit = True


if __name__ == "__main__":
    main()
