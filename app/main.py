from __future__ import annotations

import asyncio
import hashlib
import hmac
import logging
import os
import secrets
import subprocess
import sys
import time
from contextlib import asynccontextmanager
from datetime import datetime
from pathlib import Path
from typing import Literal
from urllib.parse import quote

from fastapi import FastAPI, HTTPException, Request
from fastapi.responses import FileResponse, HTMLResponse, JSONResponse, Response, StreamingResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel

from .ai_detector import list_provider_models
from .bambu_camera import BambuCameraClient
from .bambu_cloud import fetch_cloud_devices, send_login_code, verify_login_code
from .bambu_mqtt import BambuMQTTClient
from .config import (
    AppConfig,
    ConfigStore,
    DEFAULT_SYSTEM_PROMPT,
    HISTORY_DIR,
    PRINTER_MODELS,
    PROVIDER_PRESETS,
)
from .monitor import PrintMonitor
from .notifier import send_notification
from .tunnel import CloudflareTunnelManager

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
)

if getattr(sys, "frozen", False) and hasattr(sys, "_MEIPASS"):
    STATIC_DIR = Path(sys._MEIPASS) / "app" / "static"
else:
    STATIC_DIR = Path(__file__).resolve().parent / "static"

config_store = ConfigStore()
camera_client = BambuCameraClient()
mqtt_client = BambuMQTTClient()
tunnel_manager = CloudflareTunnelManager()


def _sign_public_image(filename: str, exp: int, secret_key: str) -> str:
    msg = f"{filename}:{exp}".encode("utf-8")
    return hmac.new(secret_key.encode("utf-8"), msg, hashlib.sha256).hexdigest()[:24]


def _build_public_image_url(filename: str) -> str:
    """Return a time-limited HMAC-signed public image URL when remote tunnel is active."""
    cfg = config_store.get()
    if not cfg.remote.enabled or not filename:
        return ""
    token = cfg.remote.access_token.strip()
    if not token:
        return ""
    base = (
        cfg.remote.custom_url.strip().rstrip("/")
        if cfg.remote.mode == "custom"
        else str(tunnel_manager.status().get("public_url") or "").strip().rstrip("/")
    )
    if not base.startswith(("http://", "https://")):
        return ""
    exp = int(time.time()) + 86400  # valid for 24 hours for push notification clients
    sig = _sign_public_image(filename, exp, token)
    return f"{base}/api/public/image/{quote(filename)}?exp={exp}&sig={sig}"


monitor = PrintMonitor(
    config_store,
    camera_client,
    mqtt_client,
    public_image_url_builder=_build_public_image_url,
)


def _detect_server_port(request: Request | None = None) -> int:
    env_port = os.environ.get("BAMBUGUARD_ACTUAL_PORT") or os.environ.get("PORT")
    if env_port and env_port.isdigit():
        return int(env_port)
    if request is not None and request.url.port:
        return int(request.url.port)
    return 8765


@asynccontextmanager
async def lifespan(_app: FastAPI):
    cfg = config_store.get()
    camera_client.start(cfg.printer)
    mqtt_client.start(cfg.printer)
    monitor.start()
    if cfg.remote.enabled and cfg.remote.mode == "cloudflare":
        tunnel_manager.start(_detect_server_port())
    try:
        yield
    finally:
        tunnel_manager.stop()
        await monitor.stop()
        camera_client.stop()
        mqtt_client.stop()


app = FastAPI(title="BambuGuard", version="1.1.0", lifespan=lifespan)


def _is_remote_request(request: Request) -> bool:
    """Any request arriving via a reverse proxy / tunnel (CF-Connecting-IP,
    X-Forwarded-For, X-Forwarded-Host) or non-loopback client requires Token auth.
    """
    headers = request.headers
    if (
        headers.get("cf-connecting-ip")
        or headers.get("x-forwarded-for")
        or headers.get("x-forwarded-host")
        or headers.get("x-real-ip")
    ):
        return True
    client_host = request.client.host if request.client else ""
    return client_host not in ("127.0.0.1", "::1", "localhost")


@app.middleware("http")
async def remote_auth_middleware(request: Request, call_next):
    path = request.url.path
    if path.startswith("/api/public/image/"):
        return await call_next(request)
    if path.startswith("/api/") and _is_remote_request(request):
        expected = config_store.get().remote.access_token.strip()
        provided = (
            request.headers.get("x-bambuguard-token")
            or request.query_params.get("token")
            or ""
        ).strip()
        if not expected or not secrets.compare_digest(provided, expected):
            return JSONResponse(
                status_code=401,
                content={"ok": False, "detail": "远程访问密钥无效或缺失"},
            )
    return await call_next(request)


app.mount("/static", StaticFiles(directory=str(STATIC_DIR)), name="static")


class ControlRequest(BaseModel):
    action: Literal["pause", "resume", "stop", "light_on", "light_off", "refresh"]


class ModelListRequest(BaseModel):
    provider: str
    api_key: str = ""
    base_url: str = ""


class CloudSendCodeRequest(BaseModel):
    region: Literal["cn", "global"] = "cn"
    account: str


class CloudVerifyRequest(BaseModel):
    region: Literal["cn", "global"] = "cn"
    account: str
    code: str


@app.get("/", response_class=HTMLResponse)
async def index():
    return FileResponse(STATIC_DIR / "index.html")


@app.get("/api/presets")
async def get_presets():
    return {
        "printers": PRINTER_MODELS,
        "providers": PROVIDER_PRESETS,
        "default_prompt": DEFAULT_SYSTEM_PROMPT,
    }


@app.get("/api/config")
async def get_config():
    return config_store.get().model_dump()


@app.put("/api/config")
async def update_config(new_cfg: AppConfig, request: Request):
    old_cfg = config_store.get()
    old_printer = old_cfg.printer.model_dump()
    if not new_cfg.remote.access_token.strip():
        new_cfg.remote.access_token = old_cfg.remote.access_token or secrets.token_urlsafe(24)
    # Preserve saved cloud credentials unless explicitly cleared via /api/cloud/logout
    if not new_cfg.printer.cloud_token.strip() and old_cfg.printer.cloud_token:
        new_cfg.printer.cloud_token = old_cfg.printer.cloud_token
    if not new_cfg.printer.cloud_uid.strip() and old_cfg.printer.cloud_uid:
        new_cfg.printer.cloud_uid = old_cfg.printer.cloud_uid
    if not new_cfg.printer.cloud_account.strip() and old_cfg.printer.cloud_account:
        new_cfg.printer.cloud_account = old_cfg.printer.cloud_account
    saved = config_store.save(new_cfg)
    if saved.printer.model_dump() != old_printer:
        camera_client.start(saved.printer)
        mqtt_client.start(saved.printer)
    if saved.remote.mode != "cloudflare" or not saved.remote.enabled:
        if tunnel_manager.status().get("state") in ("starting", "running", "downloading"):
            tunnel_manager.stop()
    elif saved.remote.enabled and saved.remote.mode == "cloudflare":
        if tunnel_manager.status().get("state") in ("stopped", "error"):
            tunnel_manager.start(_detect_server_port(request))
    return {"ok": True, "config": saved.model_dump()}


@app.get("/api/temp-history")
async def get_temp_history():
    return mqtt_client.temp_history()


@app.get("/api/status")
async def get_status():
    return {
        "printer": mqtt_client.status(),
        "camera": camera_client.status(),
        "monitor": monitor.status(),
        "printer_name": config_store.get().printer.name,
    }


@app.post("/api/camera/reconnect")
async def camera_reconnect():
    camera_client.start(config_store.get().printer)
    return {"ok": True, "message": "已重新建立摄像头连接"}


@app.get("/api/camera/snapshot")
async def camera_snapshot():
    jpeg, _ts = camera_client.get_latest_frame()
    if not jpeg:
        raise HTTPException(status_code=503, detail="暂无摄像头画面")
    return Response(content=jpeg, media_type="image/jpeg", headers={"Cache-Control": "no-store"})


@app.get("/api/camera/stream")
async def camera_stream():
    async def frame_generator():
        last_seq = -1
        while True:
            jpeg, seq = await asyncio.to_thread(camera_client.wait_for_next_frame, last_seq, 4.0)
            if jpeg:
                last_seq = seq
                yield (
                    b"--frame\r\n"
                    b"Content-Type: image/jpeg\r\n"
                    b"Content-Length: " + str(len(jpeg)).encode("ascii") + b"\r\n\r\n"
                    + jpeg
                    + b"\r\n"
                )
            else:
                await asyncio.sleep(0.5)

    return StreamingResponse(
        frame_generator(),
        media_type="multipart/x-mixed-replace; boundary=frame",
        headers={"Cache-Control": "no-store, no-cache, must-revalidate"},
    )


@app.post("/api/printer/control")
async def printer_control(req: ControlRequest):
    if req.action in ("pause", "resume", "stop"):
        ok, msg = mqtt_client.send_print_command(req.action)
    elif req.action == "light_on":
        ok, msg = mqtt_client.set_light(True)
    elif req.action == "light_off":
        ok, msg = mqtt_client.set_light(False)
    else:
        ok, msg = mqtt_client.request_pushall()
    return {"ok": ok, "message": msg}


@app.post("/api/inspect/now")
async def inspect_now():
    return await monitor.inspect_once(trigger="manual")


@app.post("/api/alert/clear")
async def clear_alert():
    monitor.clear_alert()
    return {"ok": True}


@app.get("/api/history")
async def get_history():
    return {"items": monitor.get_history()}


@app.get("/api/history/image/{filename}")
async def get_history_image(filename: str):
    if "/" in filename or "\\" in filename or ".." in filename:
        raise HTTPException(status_code=400, detail="非法文件名")
    path = monitor.get_history_dir() / filename
    if not path.exists():
        path = HISTORY_DIR / filename
    if not path.exists():
        raise HTTPException(status_code=404, detail="图片不存在")
    return FileResponse(path, media_type="image/jpeg")


@app.get("/api/public/image/{filename}")
async def get_public_signed_image(filename: str, exp: int = 0, sig: str = ""):
    """Short-lived HMAC-signed snapshot endpoint for Bark / DingTalk / Feishu image previews."""
    if "/" in filename or "\\" in filename or ".." in filename or not filename.endswith(".jpg"):
        raise HTTPException(status_code=400, detail="非法文件名")
    token = config_store.get().remote.access_token.strip()
    if not token or exp < int(time.time()):
        raise HTTPException(status_code=403, detail="图片链接已过期")
    expected_sig = _sign_public_image(filename, exp, token)
    if not sig or not secrets.compare_digest(sig, expected_sig):
        raise HTTPException(status_code=403, detail="图片签名无效")
    path = monitor.get_history_dir() / filename
    if not path.exists():
        path = HISTORY_DIR / filename
    if not path.exists():
        raise HTTPException(status_code=404, detail="图片不存在")
    return FileResponse(path, media_type="image/jpeg", headers={"Cache-Control": "public, max-age=3600"})


def _open_local_dir(out_dir: Path) -> str:
    out_dir.mkdir(parents=True, exist_ok=True)
    path_str = str(out_dir)
    if sys.platform == "darwin":
        subprocess.Popen(["open", path_str])
    elif sys.platform == "win32":
        os.startfile(path_str)  # type: ignore[attr-defined]
    else:
        subprocess.Popen(["xdg-open", path_str])
    return path_str


@app.get("/api/storage/stats")
async def get_storage_stats():
    cfg = config_store.get()
    return {
        "recording_dir": cfg.storage.recording_dir,
        "recording_dir_resolved": str(_resolve_recording_dir()),
        "history_dir": cfg.storage.history_dir,
        **monitor.history_storage_stats(),
    }


@app.post("/api/history/clear")
async def clear_history():
    return monitor.clear_history()


@app.post("/api/history/open-dir")
async def open_history_dir():
    return {"ok": True, "dir": _open_local_dir(monitor.get_history_dir())}


def _resolve_recording_dir() -> Path:
    custom = config_store.get().storage.recording_dir.strip()
    target = Path(custom).expanduser() if custom else (Path.home() / "Downloads")
    target.mkdir(parents=True, exist_ok=True)
    return target


@app.post("/api/recordings/save")
async def save_recording(request: Request, ext: str = "webm"):
    safe_ext = "mp4" if ext.lower() == "mp4" else "webm"
    data = await request.body()
    if not data:
        raise HTTPException(status_code=400, detail="录屏数据为空")
    out_dir = _resolve_recording_dir()
    fname = f"bambu_record_{datetime.now().strftime('%Y%m%d_%H%M%S')}.{safe_ext}"
    out_path = out_dir / fname
    out_path.write_bytes(data)
    return {
        "ok": True,
        "filename": fname,
        "dir": str(out_dir),
        "path": str(out_path),
        "size_mb": round(len(data) / 1024 / 1024, 2),
    }


@app.post("/api/recordings/open-dir")
async def open_recording_dir():
    return {"ok": True, "dir": _open_local_dir(_resolve_recording_dir())}


@app.post("/api/cloud/send-code")
async def cloud_send_code(req: CloudSendCodeRequest):
    ok, msg = await send_login_code(req.region, req.account)
    return {"ok": ok, "message": msg}


@app.post("/api/cloud/verify")
async def cloud_verify(req: CloudVerifyRequest):
    ok, data, msg = await verify_login_code(req.region, req.account, req.code)
    if not ok:
        return {"ok": False, "message": msg}
    cfg = config_store.get()
    cfg.printer.connection_mode = "cloud"
    cfg.printer.cloud_region = req.region
    cfg.printer.cloud_account = data["account"]
    cfg.printer.cloud_uid = data["uid"]
    cfg.printer.cloud_token = data["access_token"]
    devices = data.get("devices") or []
    if devices:
        matched = next((d for d in devices if d["serial_number"] == cfg.printer.serial_number), None)
        target = matched or devices[0]
        if matched is None:
            cfg.printer.serial_number = target["serial_number"]
            cfg.printer.name = target["name"]
            cfg.printer.model = target["model"]  # type: ignore[assignment]
        if target.get("access_code"):
            cfg.printer.access_code = target["access_code"]
    saved = config_store.save(cfg)
    camera_client.start(saved.printer)
    mqtt_client.start(saved.printer)
    return {
        "ok": True,
        "message": msg,
        "account": saved.printer.cloud_account,
        "region": saved.printer.cloud_region,
        "uid": saved.printer.cloud_uid,
        "devices": devices,
        "printer": saved.printer.model_dump(),
    }


@app.get("/api/cloud/devices")
async def cloud_list_devices():
    cfg = config_store.get()
    ok, uid, devices, msg = await fetch_cloud_devices(
        cfg.printer.cloud_region,
        cfg.printer.cloud_token,
    )
    if not ok and "过期" in msg:
        mqtt_client.mark_cloud_auth_expired(msg)
    if ok:
        changed = False
        camera_changed = False
        if uid and uid != cfg.printer.cloud_uid:
            cfg.printer.cloud_uid = uid
            changed = True
        matched = next((d for d in devices if d["serial_number"] == cfg.printer.serial_number), None)
        if matched and matched.get("access_code") and matched["access_code"] != cfg.printer.access_code:
            cfg.printer.access_code = matched["access_code"]
            changed = True
            camera_changed = True
        if changed:
            saved = config_store.save(cfg)
            if camera_changed:
                camera_client.start(saved.printer)
    return {"ok": ok, "message": msg, "devices": devices}


@app.post("/api/cloud/logout")
async def cloud_logout():
    cfg = config_store.get()
    cfg.printer.cloud_token = ""
    cfg.printer.cloud_uid = ""
    cfg.printer.cloud_account = ""
    config_store.save(cfg)
    mqtt_client.stop()
    return {"ok": True, "message": "已退出拓竹账号"}


@app.post("/api/ai/models")
async def fetch_ai_models(req: ModelListRequest):
    ok, models, message = await list_provider_models(
        provider=req.provider,
        api_key=req.api_key,
        base_url=req.base_url,
    )
    return {"ok": ok, "models": models, "message": message}


def _build_remote_status_payload() -> dict:
    cfg = config_store.get()
    t = tunnel_manager.status()
    active_url = (
        cfg.remote.custom_url.strip().rstrip("/")
        if cfg.remote.mode == "custom"
        else t.get("public_url", "")
    )
    token = cfg.remote.access_token.strip()
    pair_uri = ""
    if active_url and token:
        pair_uri = f"bambuguard://pair?url={quote(active_url, safe='')}&token={quote(token, safe='')}"
    return {
        "enabled": cfg.remote.enabled,
        "mode": cfg.remote.mode,
        "access_token": token,
        "custom_url": cfg.remote.custom_url,
        "active_url": active_url,
        "pair_uri": pair_uri,
        "tunnel": t,
    }


@app.get("/api/remote/status")
async def get_remote_status():
    return _build_remote_status_payload()


@app.post("/api/remote/start")
async def start_remote_tunnel(request: Request):
    cfg = config_store.get()
    cfg.remote.enabled = True
    cfg.remote.mode = "cloudflare"
    if not cfg.remote.access_token.strip():
        cfg.remote.access_token = secrets.token_urlsafe(24)
    config_store.save(cfg)
    tunnel_manager.start(_detect_server_port(request))
    return {"ok": True, **_build_remote_status_payload()}


@app.post("/api/remote/stop")
async def stop_remote_tunnel():
    cfg = config_store.get()
    cfg.remote.enabled = False
    config_store.save(cfg)
    tunnel_manager.stop()
    return {"ok": True, **_build_remote_status_payload()}


@app.post("/api/remote/rotate-token")
async def rotate_remote_token():
    cfg = config_store.get()
    cfg.remote.access_token = secrets.token_urlsafe(24)
    config_store.save(cfg)
    return {"ok": True, **_build_remote_status_payload()}


@app.get("/api/remote/qr.svg")
async def get_remote_qr_svg():
    payload = _build_remote_status_payload()
    pair_uri = payload.get("pair_uri", "")
    if not pair_uri:
        raise HTTPException(status_code=404, detail="尚未生成远程访问地址")
    try:
        import io
        import segno  # type: ignore

        buf = io.BytesIO()
        qr = segno.make(pair_uri, error="m")
        qr.save(buf, kind="svg", scale=6, border=2, dark="#0f1216", light="#ffffff")
        return Response(
            content=buf.getvalue(),
            media_type="image/svg+xml",
            headers={"Cache-Control": "no-store"},
        )
    except Exception as exc:
        raise HTTPException(status_code=500, detail=f"二维码生成失败: {exc}")


@app.post("/api/notify/test")
async def test_notify():
    cfg = config_store.get()
    jpeg, img_url = monitor.capture_event_snapshot("test")
    ok, msg = await send_notification(
        cfg.notify,
        title=f"✅ {cfg.printer.name} 测试通知",
        body="BambuGuard 通知通道连接正常！检测到炒面、打印完成或断料故障时将第一时间推送。",
        force=True,
        image_bytes=jpeg,
        image_url=img_url,
    )
    return {"ok": ok, "message": msg}
