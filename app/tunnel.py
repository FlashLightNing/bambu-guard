from __future__ import annotations

import logging
import os
import platform
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import threading
import time
from pathlib import Path
from typing import Optional

import httpx

from .config import DATA_DIR

logger = logging.getLogger("bambuguard.tunnel")

TRYCLOUDFLARE_RE = re.compile(r"https://[a-zA-Z0-9-]+\.trycloudflare\.com")


class CloudflareTunnelManager:
    """Manages an outbound Cloudflare Quick Tunnel (`cloudflared`) so users can
    securely reach this desktop backend from outside their home LAN with zero
    port-forwarding and zero server costs.
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._proc: Optional[subprocess.Popen[str]] = None
        self._reader_thread: Optional[threading.Thread] = None
        self._download_thread: Optional[threading.Thread] = None
        self._state: str = "stopped"  # stopped | downloading | starting | running | error
        self._public_url: str = ""
        self._last_error: str = ""
        self._target_port: int = 8765
        self._started_at: float = 0.0

    @staticmethod
    def _managed_bin_path() -> Path:
        exe = "cloudflared.exe" if sys.platform == "win32" else "cloudflared"
        return DATA_DIR / "bin" / exe

    @classmethod
    def find_binary(cls) -> Optional[Path]:
        # 1. Bundled inside PyInstaller app (if packaged with cloudflared)
        if getattr(sys, "frozen", False) and hasattr(sys, "_MEIPASS"):
            exe = "cloudflared.exe" if sys.platform == "win32" else "cloudflared"
            bundled = Path(sys._MEIPASS) / "bin" / exe
            if bundled.exists():
                return bundled

        # 2. Managed auto-downloaded binary inside app data dir
        managed = cls._managed_bin_path()
        if managed.exists() and os.access(managed, os.X_OK):
            return managed

        # 3. System PATH or common Homebrew / usr-local paths
        which_path = shutil.which("cloudflared")
        if which_path:
            return Path(which_path)

        for candidate in (
            Path("/opt/homebrew/bin/cloudflared"),
            Path("/usr/local/bin/cloudflared"),
            Path("/usr/bin/cloudflared"),
        ):
            if candidate.exists() and os.access(candidate, os.X_OK):
                return candidate
        return None

    @staticmethod
    def _download_spec() -> tuple[str, bool]:
        """Returns (download_url, is_tgz) for the current OS & CPU arch."""
        machine = platform.machine().lower()
        is_arm64 = machine in ("arm64", "aarch64")
        base = "https://github.com/cloudflare/cloudflared/releases/latest/download"
        if sys.platform == "darwin":
            arch = "arm64" if is_arm64 else "amd64"
            return f"{base}/cloudflared-darwin-{arch}.tgz", True
        if sys.platform == "win32":
            arch = "amd64" if ("64" in machine or is_arm64) else "386"
            return f"{base}/cloudflared-windows-{arch}.exe", False
        arch = "arm64" if is_arm64 else "amd64"
        return f"{base}/cloudflared-linux-{arch}", False

    def status(self) -> dict:
        with self._lock:
            alive = self._proc is not None and self._proc.poll() is None
            if self._state in ("starting", "running") and not alive:
                self._state = "error" if self._last_error else "stopped"
                self._public_url = ""
            binary = self.find_binary()
            return {
                "state": self._state,
                "running": self._state == "running" and alive,
                "public_url": self._public_url,
                "last_error": self._last_error,
                "binary_installed": binary is not None,
                "binary_path": str(binary) if binary else "",
                "started_at": self._started_at,
            }

    def start(self, port: int) -> dict:
        self.stop()
        with self._lock:
            self._target_port = port
            self._public_url = ""
            self._last_error = ""

        binary = self.find_binary()
        if binary is not None:
            self._launch(binary, port)
            return self.status()

        with self._lock:
            self._state = "downloading"
            self._last_error = ""

        t = threading.Thread(
            target=self._download_and_launch,
            args=(port,),
            name="cloudflared-download",
            daemon=True,
        )
        self._download_thread = t
        t.start()
        return self.status()

    def _download_and_launch(self, port: int) -> None:
        url, is_tgz = self._download_spec()
        dest = self._managed_bin_path()
        dest.parent.mkdir(parents=True, exist_ok=True)
        tmp_path = dest.with_suffix(".download")

        try:
            logger.info("Downloading cloudflared from %s ...", url)
            with httpx.Client(follow_redirects=True, timeout=120.0) as client:
                with client.stream("GET", url) as resp:
                    resp.raise_for_status()
                    with tmp_path.open("wb") as f:
                        for chunk in resp.iter_bytes(chunk_size=65536):
                            if chunk:
                                f.write(chunk)

            if is_tgz:
                with tarfile.open(tmp_path, "r:gz") as tar:
                    member = next(
                        (m for m in tar.getmembers() if Path(m.name).name == "cloudflared"),
                        None,
                    )
                    if member is None:
                        raise RuntimeError("下载的压缩包中未找到 cloudflared 二进制")
                    src = tar.extractfile(member)
                    if src is None:
                        raise RuntimeError("无法解压 cloudflared 二进制")
                    with dest.open("wb") as out_f:
                        shutil.copyfileobj(src, out_f)
                tmp_path.unlink(missing_ok=True)
            else:
                tmp_path.replace(dest)

            if sys.platform != "win32":
                dest.chmod(dest.stat().st_mode | stat.S_IXUSR | stat.S_IXGRP | stat.S_IXOTH)

            logger.info("cloudflared downloaded to %s", dest)
            with self._lock:
                if self._state != "downloading":
                    return
            self._launch(dest, port)
        except Exception as exc:
            logger.warning("Failed to download cloudflared: %s", exc)
            tmp_path.unlink(missing_ok=True)
            with self._lock:
                self._state = "error"
                self._last_error = f"自动下载 cloudflared 失败（请检查网络或手动安装）: {exc}"

    def _launch(self, binary: Path, port: int) -> None:
        cmd = [
            str(binary),
            "tunnel",
            "--no-autoupdate",
            "--url",
            f"http://127.0.0.1:{port}",
        ]
        creationflags = 0
        if sys.platform == "win32":
            creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0)

        try:
            proc = subprocess.Popen(
                cmd,
                stdout=subprocess.PIPE,
                stderr=subprocess.STDOUT,
                text=True,
                encoding="utf-8",
                errors="replace",
                bufsize=1,
                creationflags=creationflags,
            )
        except Exception as exc:
            with self._lock:
                self._state = "error"
                self._last_error = f"启动 cloudflared 失败: {exc}"
            return

        with self._lock:
            self._proc = proc
            self._state = "starting"
            self._public_url = ""
            self._last_error = ""
            self._started_at = time.time()

        t = threading.Thread(
            target=self._watch_output,
            args=(proc,),
            name="cloudflared-watcher",
            daemon=True,
        )
        self._reader_thread = t
        t.start()

    def _watch_output(self, proc: subprocess.Popen[str]) -> None:
        assert proc.stdout is not None
        last_lines: list[str] = []
        try:
            for line in proc.stdout:
                text = line.strip()
                if not text:
                    continue
                last_lines.append(text)
                if len(last_lines) > 12:
                    last_lines.pop(0)
                match = TRYCLOUDFLARE_RE.search(text)
                if match:
                    url = match.group(0)
                    logger.info("Cloudflare Quick Tunnel ready: %s", url)
                    with self._lock:
                        if self._proc is proc:
                            self._public_url = url
                            self._state = "running"
                            self._last_error = ""
        except Exception as exc:
            logger.debug("Tunnel output reader ended: %s", exc)
        finally:
            rc = proc.poll()
            with self._lock:
                if self._proc is proc:
                    self._proc = None
                    if self._state != "stopped":
                        self._state = "error"
                        if not self._last_error:
                            hint = last_lines[-1] if last_lines else f"exit={rc}"
                            self._last_error = f"隧道进程已退出: {hint[:160]}"
                        self._public_url = ""

    def stop(self) -> None:
        with self._lock:
            proc = self._proc
            self._proc = None
            self._state = "stopped"
            self._public_url = ""
            self._last_error = ""
        if proc is not None:
            try:
                proc.terminate()
                proc.wait(timeout=3.0)
            except Exception:
                try:
                    proc.kill()
                except Exception:
                    pass
