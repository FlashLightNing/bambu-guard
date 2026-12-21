from __future__ import annotations

import io
import logging
import shutil
import socket
import ssl
import struct
import subprocess
import threading
import time
from typing import Optional

from .config import PRINTER_MODELS, PrinterConfig

logger = logging.getLogger("bambuguard.camera")


class BambuCameraClient:
    """Unified Bambu Lab LAN camera client:
    - A1 / A1 mini / P1P / P1S: Direct TLS TCP binary JPEG stream (port 6000, zero external deps).
    - X1 / X1C / X1E / H2D: RTSPS stream (port 322) via PyAV or system ffmpeg.
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._frame_cond = threading.Condition(self._lock)
        self._latest_jpeg: Optional[bytes] = None
        self._latest_ts: float = 0.0
        self._frame_seq: int = 0
        self._connected: bool = False
        self._last_error: str = ""
        self._protocol: str = "jpeg_6000"
        self._stop_event = threading.Event()
        self._thread: Optional[threading.Thread] = None
        self._cfg: Optional[PrinterConfig] = None

    def start(self, cfg: PrinterConfig) -> None:
        self.stop()
        self._cfg = cfg
        model_meta = PRINTER_MODELS.get(cfg.model, PRINTER_MODELS["a1"])
        self._protocol = model_meta["camera_protocol"]

        if not cfg.ip or not cfg.access_code:
            with self._lock:
                self._connected = False
                self._last_error = "未配置打印机 IP 或访问码"
            return

        self._stop_event.clear()
        target = self._run_rtsps_loop if self._protocol == "rtsps_322" else self._run_jpeg6000_loop
        self._thread = threading.Thread(target=target, name="bambu-camera", daemon=True)
        self._thread.start()

    def stop(self) -> None:
        self._stop_event.set()
        if self._thread and self._thread.is_alive():
            self._thread.join(timeout=2.5)
        self._thread = None
        with self._lock:
            self._connected = False

    def status(self) -> dict:
        with self._lock:
            age = round(time.time() - self._latest_ts, 1) if self._latest_ts > 0 else None
            return {
                "connected": self._connected,
                "protocol": self._protocol,
                "has_frame": self._latest_jpeg is not None,
                "frame_seq": self._frame_seq,
                "frame_age_sec": age,
                "last_error": self._last_error,
            }

    def get_latest_frame(self) -> tuple[Optional[bytes], float]:
        with self._lock:
            return self._latest_jpeg, self._latest_ts

    def wait_for_next_frame(self, last_seq: int, timeout: float = 5.0) -> tuple[Optional[bytes], int]:
        with self._frame_cond:
            if self._frame_seq == last_seq:
                self._frame_cond.wait(timeout=timeout)
            return self._latest_jpeg, self._frame_seq

    def _publish_frame(self, jpeg: bytes) -> None:
        if len(jpeg) > 4 and jpeg[0] == 0xFF and jpeg[1] == 0xD8:
            with self._frame_cond:
                self._latest_jpeg = jpeg
                self._latest_ts = time.time()
                self._frame_seq += 1
                self._connected = True
                self._last_error = ""
                self._frame_cond.notify_all()

    @staticmethod
    def _build_auth_packet(access_code: str, username: str = "bblp") -> bytes:
        user_bytes = username.encode("ascii")[:32].ljust(32, b"\x00")
        pass_bytes = access_code.encode("ascii")[:32].ljust(32, b"\x00")
        return struct.pack("<IIII", 0x40, 0x3000, 0, 0) + user_bytes + pass_bytes

    @staticmethod
    def _recv_exact(
        sock: ssl.SSLSocket,
        n: int,
        stop_event: threading.Event,
        max_idle_sec: float = 15.0,
    ) -> Optional[bytes]:
        buf = bytearray()
        last_data_ts = time.time()
        while len(buf) < n:
            if stop_event.is_set():
                return None
            try:
                chunk = sock.recv(n - len(buf))
            except socket.timeout:
                if (time.time() - last_data_ts) >= max_idle_sec:
                    raise TimeoutError(f"摄像头超过 {int(max_idle_sec)} 秒无数据，触发自动重连")
                continue
            if not chunk:
                return None
            last_data_ts = time.time()
            buf.extend(chunk)
        return bytes(buf)

    def _run_jpeg6000_loop(self) -> None:
        assert self._cfg is not None
        ip = self._cfg.ip.strip()
        port = self._cfg.camera_port or 6000
        access_code = self._cfg.access_code.strip()

        ssl_ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
        ssl_ctx.check_hostname = False
        ssl_ctx.verify_mode = ssl.CERT_NONE

        while not self._stop_event.is_set():
            raw_sock: Optional[socket.socket] = None
            tls_sock: Optional[ssl.SSLSocket] = None
            try:
                logger.info("Connecting to Bambu JPEG camera at %s:%s ...", ip, port)
                raw_sock = socket.create_connection((ip, port), timeout=8.0)
                tls_sock = ssl_ctx.wrap_socket(raw_sock, server_hostname=ip)
                tls_sock.settimeout(5.0)
                tls_sock.sendall(self._build_auth_packet(access_code))

                got_any_frame = False
                while not self._stop_event.is_set():
                    header = self._recv_exact(tls_sock, 16, self._stop_event)
                    if not header:
                        if not got_any_frame:
                            raise ConnectionError("打印机拒绝了视频连接（访问码可能已变更或未开启局域网画面）")
                        break
                    payload_size, _itrack, _flags, _reserved = struct.unpack("<IIII", header)
                    if payload_size == 0 or payload_size > 10_000_000:
                        raise ValueError(f"Unexpected frame size: {payload_size}")
                    jpeg = self._recv_exact(tls_sock, payload_size, self._stop_event)
                    if not jpeg:
                        break
                    got_any_frame = True
                    self._publish_frame(jpeg)
            except Exception as exc:
                logger.warning("Bambu JPEG camera error (%s:%s): %s", ip, port, exc)
                with self._lock:
                    self._connected = False
                    self._last_error = str(exc)
            finally:
                for s in (tls_sock, raw_sock):
                    if s is not None:
                        try:
                            s.close()
                        except Exception:
                            pass
            if not self._stop_event.is_set():
                self._stop_event.wait(timeout=4.0)

    def _run_rtsps_loop(self) -> None:
        """RTSPS port 322 reader for X1 / X1C / X1E / H2D using PyAV (if installed) or ffmpeg."""
        assert self._cfg is not None
        ip = self._cfg.ip.strip()
        access_code = self._cfg.access_code.strip()
        rtsp_url = f"rtsps://bblp:{access_code}@{ip}:322/streaming/live/1"

        while not self._stop_event.is_set():
            try:
                try:
                    import av  # type: ignore
                    self._stream_via_pyav(av, rtsp_url)
                    continue
                except ImportError:
                    pass

                ffmpeg_bin = shutil.which("ffmpeg")
                if not ffmpeg_bin:
                    with self._lock:
                        self._connected = False
                        self._last_error = "X1/H2D 机型拉取 RTSPS 需要安装 ffmpeg 或 PyAV (pip install av)"
                    self._stop_event.wait(timeout=8.0)
                    continue

                self._stream_via_ffmpeg(ffmpeg_bin, rtsp_url)
            except Exception as exc:
                logger.warning("Bambu RTSPS camera error (%s): %s", ip, exc)
                with self._lock:
                    self._connected = False
                    self._last_error = str(exc)
            if not self._stop_event.is_set():
                self._stop_event.wait(timeout=4.0)

    def _stream_via_pyav(self, av_mod, rtsp_url: str) -> None:
        container = av_mod.open(
            rtsp_url,
            options={"rtsp_transport": "tcp", "stimeout": "5000000"},
            timeout=8.0,
        )
        try:
            last_emit = 0.0
            for frame in container.decode(video=0):
                if self._stop_event.is_set():
                    break
                now = time.time()
                # Cap UI stream at ~8 FPS to keep CPU super low
                if now - last_emit < 0.12:
                    continue
                last_emit = now
                img = frame.to_image()
                buf = io.BytesIO()
                img.save(buf, format="JPEG", quality=82)
                self._publish_frame(buf.getvalue())
        finally:
            container.close()

    def _stream_via_ffmpeg(self, ffmpeg_bin: str, rtsp_url: str) -> None:
        cmd = [
            ffmpeg_bin,
            "-loglevel", "error",
            "-rtsp_transport", "tcp",
            "-i", rtsp_url,
            "-vf", "fps=6",
            "-f", "image2pipe",
            "-vcodec", "mjpeg",
            "-q:v", "5",
            "pipe:1",
        ]
        proc = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        try:
            assert proc.stdout is not None
            buf = bytearray()
            while not self._stop_event.is_set():
                chunk = proc.stdout.read(8192)
                if not chunk:
                    break
                buf.extend(chunk)
                while True:
                    soi = buf.find(b"\xff\xd8")
                    if soi == -1:
                        buf.clear()
                        break
                    eoi = buf.find(b"\xff\xd9", soi + 2)
                    if eoi == -1:
                        if soi > 0:
                            del buf[:soi]
                        break
                    jpeg = bytes(buf[soi : eoi + 2])
                    del buf[: eoi + 2]
                    self._publish_frame(jpeg)
        finally:
            try:
                proc.terminate()
                proc.wait(timeout=2)
            except Exception:
                proc.kill()
