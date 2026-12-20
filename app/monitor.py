from __future__ import annotations

import asyncio
import json
import logging
import time
from datetime import datetime
from typing import Any, Callable, Optional

from .ai_detector import InspectionResult, analyze_frame
from .bambu_camera import BambuCameraClient
from .bambu_mqtt import BambuMQTTClient
from .config import ConfigStore, HISTORY_DIR, HISTORY_JSON, resolve_history_dir
from .notifier import send_notification

logger = logging.getLogger("bambuguard.monitor")

MAX_HISTORY_ITEMS = 60


def _format_duration(seconds: float) -> str:
    secs = max(0, int(seconds))
    hours, rem = divmod(secs, 3600)
    mins, _ = divmod(rem, 60)
    if hours > 0:
        return f"{hours} 小时 {mins} 分钟"
    if mins > 0:
        return f"{mins} 分钟"
    return f"{secs} 秒"


class PrintMonitor:
    def __init__(
        self,
        config_store: ConfigStore,
        camera: BambuCameraClient,
        mqtt_client: BambuMQTTClient,
        public_image_url_builder: Optional[Callable[[str], str]] = None,
    ) -> None:
        self._config_store = config_store
        self._camera = camera
        self._mqtt = mqtt_client
        self._public_image_url_builder = public_image_url_builder
        self._task: Optional[asyncio.Task] = None
        self._inspect_lock = asyncio.Lock()
        self._consecutive_failures: int = 0
        self._last_check_ts: float = 0.0
        self._next_check_ts: float = 0.0
        self._is_checking: bool = False
        self._alert_active: bool = False
        self._history: list[dict[str, Any]] = self._load_history()
        # Printer lifecycle & fault event tracking
        self._prev_gcode_state: str = ""
        self._was_actively_printing: bool = False
        self._job_start_ts: float = 0.0
        self._job_name: str = ""
        self._notified_error_codes: set[str] = set()
        self._error_baseline_ready: bool = False
        self._cloud_expired_notified: bool = False

    def _load_history(self) -> list[dict[str, Any]]:
        if HISTORY_JSON.exists():
            try:
                data = json.loads(HISTORY_JSON.read_text(encoding="utf-8"))
                if isinstance(data, list):
                    return data[:MAX_HISTORY_ITEMS]
            except Exception:
                pass
        return []

    def get_history_dir(self):
        return resolve_history_dir(self._config_store.get())

    def _save_history(self) -> None:
        hist_dir = self.get_history_dir()
        hist_dir.mkdir(parents=True, exist_ok=True)
        HISTORY_JSON.parent.mkdir(parents=True, exist_ok=True)
        HISTORY_JSON.write_text(
            json.dumps(self._history[:MAX_HISTORY_ITEMS], ensure_ascii=False, indent=2),
            encoding="utf-8",
        )
        # Clean up old AI inspection snapshots beyond retention (keep recent evt_*.jpg event images)
        keep_files = {item.get("image_file") for item in self._history if item.get("image_file")}
        for f in hist_dir.glob("snap_*.jpg"):
            if f.name not in keep_files:
                try:
                    f.unlink()
                except Exception:
                    pass

    def history_storage_stats(self) -> dict[str, Any]:
        hist_dir = self.get_history_dir()
        files = list(hist_dir.glob("*.jpg")) if hist_dir.exists() else []
        total_bytes = sum(f.stat().st_size for f in files if f.is_file())
        return {
            "history_dir_resolved": str(hist_dir),
            "record_count": len(self._history),
            "image_count": len(files),
            "size_mb": round(total_bytes / 1024 / 1024, 2),
        }

    def clear_history(self) -> dict[str, Any]:
        removed_files = 0
        freed_bytes = 0
        dirs = {self.get_history_dir(), HISTORY_DIR}
        for d in dirs:
            if not d.exists():
                continue
            for f in d.glob("*.jpg"):
                try:
                    freed_bytes += f.stat().st_size
                    f.unlink()
                    removed_files += 1
                except Exception:
                    pass
        self._history = []
        HISTORY_JSON.parent.mkdir(parents=True, exist_ok=True)
        HISTORY_JSON.write_text("[]", encoding="utf-8")
        return {
            "ok": True,
            "removed_files": removed_files,
            "freed_mb": round(freed_bytes / 1024 / 1024, 2),
        }

    def start(self) -> None:
        if self._task is None or self._task.done():
            self._task = asyncio.create_task(self._loop(), name="print-monitor")

    async def stop(self) -> None:
        if self._task and not self._task.done():
            self._task.cancel()
            try:
                await self._task
            except asyncio.CancelledError:
                pass
        self._task = None

    def clear_alert(self) -> None:
        self._alert_active = False
        self._consecutive_failures = 0

    def get_history(self) -> list[dict[str, Any]]:
        return list(self._history)

    def status(self) -> dict[str, Any]:
        cfg = self._config_store.get()
        return {
            "ai_enabled": cfg.ai.enabled,
            "is_checking": self._is_checking,
            "consecutive_failures": self._consecutive_failures,
            "threshold": cfg.ai.consecutive_failures_to_trigger,
            "alert_active": self._alert_active,
            "last_check_ts": self._last_check_ts,
            "next_check_ts": self._next_check_ts,
            "last_result": self._history[0] if self._history else None,
        }

    def build_public_image_url(self, filename: str) -> str:
        if not filename or not self._public_image_url_builder:
            return ""
        try:
            return self._public_image_url_builder(filename) or ""
        except Exception:
            return ""

    def capture_event_snapshot(self, tag: str) -> tuple[Optional[bytes], str]:
        """Grab latest camera JPEG and persist under history dir for signed public image URL."""
        jpeg, _ = self._camera.get_latest_frame()
        if not jpeg:
            return None, ""
        hist_dir = self.get_history_dir()
        hist_dir.mkdir(parents=True, exist_ok=True)
        fname = f"evt_{int(time.time())}_{tag}.jpg"
        try:
            (hist_dir / fname).write_bytes(jpeg)
            # Keep at most 20 recent event snapshots so disk won't grow unbounded
            evt_files = sorted(hist_dir.glob("evt_*.jpg"), key=lambda p: p.stat().st_mtime, reverse=True)
            for stale in evt_files[20:]:
                try:
                    stale.unlink()
                except Exception:
                    pass
            return jpeg, self.build_public_image_url(fname)
        except Exception:
            return jpeg, ""

    async def _check_printer_events(self) -> None:
        cfg = self._config_store.get()
        mqtt_state = self._mqtt.status()

        # 1) Bambu Cloud token expiry reminder (deduplicated until recovered)
        cloud_expired = bool(mqtt_state.get("cloud_auth_expired"))
        if cloud_expired and not self._cloud_expired_notified:
            self._cloud_expired_notified = True
            if cfg.notify.enabled:
                await send_notification(
                    cfg.notify,
                    title=f"🔑 {cfg.printer.name} 拓竹账号登录已过期",
                    body=(
                        "云端 MQTT 鉴权被拒绝，当前无法自动暂停或读取打印机状态。\n"
                        "请打开 BambuGuard 配置页重新获取验证码登录。"
                    ),
                )
        elif not cloud_expired and self._cloud_expired_notified:
            self._cloud_expired_notified = False

        if not mqtt_state.get("connected") or not mqtt_state.get("last_update_ts"):
            return

        # 2) Hardware / HMS / filament runout / clog errors
        active_errors = mqtt_state.get("active_errors") or []
        current_codes = {str(e.get("code") or "") for e in active_errors if e.get("code")}
        if not self._error_baseline_ready:
            self._notified_error_codes = set(current_codes)
            self._error_baseline_ready = True
        else:
            # Clear resolved errors so future recurrences can notify again
            self._notified_error_codes &= current_codes
            new_errors = [
                e for e in active_errors
                if e.get("code") and str(e["code"]) not in self._notified_error_codes
            ]
            if new_errors:
                for e in new_errors:
                    self._notified_error_codes.add(str(e["code"]))
                if cfg.notify.enabled and cfg.notify.notify_on_printer_error:
                    first = new_errors[0]
                    summary_lines = [f"• {e.get('title', '硬件异常')}（{e.get('code')}）" for e in new_errors[:3]]
                    job_name = str(mqtt_state.get("subtask_name") or "").strip()
                    body_lines = [
                        *summary_lines,
                        f"状态：{mqtt_state.get('gcode_state')} · 进度 {mqtt_state.get('mc_percent')}%（第 {mqtt_state.get('layer_num')} 层）",
                        f"温度：喷嘴 {round(float(mqtt_state.get('nozzle_temper') or 0))}°C / 热床 {round(float(mqtt_state.get('bed_temper') or 0))}°C",
                    ]
                    if job_name:
                        body_lines.insert(0, f"任务：{job_name}")
                    jpeg, img_url = self.capture_event_snapshot("error")
                    await send_notification(
                        cfg.notify,
                        title=f"⚠️ {cfg.printer.name} {first.get('title', '打印机异常')}",
                        body="\n".join(body_lines),
                        image_bytes=jpeg,
                        image_url=img_url,
                    )

        # 3) Print finish / failed transition alerts (ignore cold-start snapshots)
        curr_state = str(mqtt_state.get("gcode_state") or "UNKNOWN").upper()
        if curr_state == "UNKNOWN":
            return

        subtask = str(mqtt_state.get("subtask_name") or "").strip()
        if subtask:
            self._job_name = subtask

        if curr_state in ("RUNNING", "PREPARE"):
            if not self._was_actively_printing:
                self._was_actively_printing = True
                self._job_start_ts = time.time()
        elif curr_state == "FINISH":
            if self._prev_gcode_state in ("RUNNING", "PREPARE", "PAUSE") and self._was_actively_printing:
                elapsed = (time.time() - self._job_start_ts) if self._job_start_ts > 0 else 0
                if cfg.notify.enabled and cfg.notify.notify_on_finish:
                    lines = []
                    if self._job_name:
                        lines.append(f"任务：{self._job_name}")
                    lines.append(
                        f"总层数：{mqtt_state.get('layer_num')}/{mqtt_state.get('total_layer_num')} · 进度 100%"
                    )
                    if elapsed >= 60:
                        lines.append(f"本次监测耗时：{_format_duration(elapsed)}")
                    lines.append("热床降温后即可取件。")
                    jpeg, img_url = self.capture_event_snapshot("finish")
                    await send_notification(
                        cfg.notify,
                        title=f"✅ {cfg.printer.name} 打印完成",
                        body="\n".join(lines),
                        image_bytes=jpeg,
                        image_url=img_url,
                    )
            self._was_actively_printing = False
            self._job_start_ts = 0.0
        elif curr_state == "FAILED":
            if self._prev_gcode_state in ("RUNNING", "PREPARE", "PAUSE") and self._was_actively_printing:
                if cfg.notify.enabled and cfg.notify.notify_on_finish:
                    lines = []
                    if self._job_name:
                        lines.append(f"任务：{self._job_name}")
                    lines.append(
                        f"中止进度：{mqtt_state.get('mc_percent')}%（第 {mqtt_state.get('layer_num')}/{mqtt_state.get('total_layer_num')} 层）"
                    )
                    lines.append("请查看现场画面确认是否已手动取消或发生异常。")
                    jpeg, img_url = self.capture_event_snapshot("failed")
                    await send_notification(
                        cfg.notify,
                        title=f"❌ {cfg.printer.name} 打印已中止",
                        body="\n".join(lines),
                        image_bytes=jpeg,
                        image_url=img_url,
                    )
            self._was_actively_printing = False
            self._job_start_ts = 0.0
        elif curr_state == "IDLE":
            self._was_actively_printing = False
            self._job_start_ts = 0.0

        self._prev_gcode_state = curr_state

    async def _loop(self) -> None:
        while True:
            cfg = self._config_store.get()
            interval = max(15, int(cfg.ai.interval_seconds))
            now = time.time()

            try:
                await self._check_printer_events()
            except Exception as exc:
                logger.warning("Printer event check error: %s", exc)

            if cfg.ai.enabled:
                should_run = True
                if cfg.ai.only_when_printing and not self._mqtt.is_printing():
                    should_run = False
                    self._next_check_ts = 0.0
                if should_run:
                    if self._last_check_ts == 0.0 or (now - self._last_check_ts) >= interval:
                        await self.inspect_once(trigger="auto")
                    self._next_check_ts = self._last_check_ts + interval
            else:
                self._next_check_ts = 0.0

            await asyncio.sleep(3.0)

    async def inspect_once(self, trigger: str = "manual") -> dict[str, Any]:
        async with self._inspect_lock:
            self._is_checking = True
            try:
                cfg = self._config_store.get()
                jpeg, frame_ts = self._camera.get_latest_frame()
                if not jpeg:
                    return {
                        "ok": False,
                        "error": "尚未获取到打印机摄像头画面，请确认打印机已开机且 IP / 访问码正确",
                    }

                mqtt_state = self._mqtt.status()
                context_note = (
                    f"状态={mqtt_state.get('gcode_state')}, "
                    f"进度={mqtt_state.get('mc_percent')}%, "
                    f"层数={mqtt_state.get('layer_num')}/{mqtt_state.get('total_layer_num')}, "
                    f"喷嘴={mqtt_state.get('nozzle_temper')}°C, 热床={mqtt_state.get('bed_temper')}°C"
                )

                res: InspectionResult = await analyze_frame(jpeg, cfg.ai, context_note=context_note)
                now = time.time()
                self._last_check_ts = now

                # Save snapshot image
                hist_dir = self.get_history_dir()
                hist_dir.mkdir(parents=True, exist_ok=True)
                img_name = f"snap_{int(now)}_{trigger}.jpg"
                (hist_dir / img_name).write_bytes(jpeg)

                # Anti-false-positive consecutive counter
                action_taken = ""
                is_severe = res.status == "spaghetti" and res.confidence >= cfg.ai.min_confidence
                if is_severe:
                    self._consecutive_failures += 1
                elif res.status == "ok":
                    self._consecutive_failures = 0
                    self._alert_active = False

                triggered_alert = False
                if is_severe and self._consecutive_failures >= cfg.ai.consecutive_failures_to_trigger:
                    self._alert_active = True
                    triggered_alert = True
                    actions = []
                    if cfg.ai.auto_pause_on_failure:
                        ok_pause, pause_msg = self._mqtt.send_print_command("pause")
                        actions.append(f"自动暂停({'成功' if ok_pause else pause_msg})")
                    if cfg.notify.enabled:
                        title = f"🚨 {cfg.printer.name} 疑似炒面！"
                        body = (
                            f"AI 判定：{res.reason}\n"
                            f"置信度：{int(res.confidence * 100)}%（连续 {self._consecutive_failures} 次异常）\n"
                            f"当前进度：{mqtt_state.get('mc_percent')}%（第 {mqtt_state.get('layer_num')} 层）"
                        )
                        if actions:
                            body += f"\n已执行：{' / '.join(actions)}"
                        ok_n, n_msg = await send_notification(
                            cfg.notify,
                            title,
                            body,
                            image_bytes=jpeg,
                            image_url=self.build_public_image_url(img_name),
                        )
                        actions.append(f"通知({'已推送' if ok_n else n_msg})")
                    action_taken = "；".join(actions)
                elif res.status == "warning" and cfg.notify.enabled and cfg.notify.notify_on_warning:
                    title = f"⚠️ {cfg.printer.name} 打印预警"
                    body = f"AI 提示：{res.reason}（置信度 {int(res.confidence * 100)}%）"
                    await send_notification(
                        cfg.notify,
                        title,
                        body,
                        image_bytes=jpeg,
                        image_url=self.build_public_image_url(img_name),
                    )
                    action_taken = "已推送预警"

                record = {
                    "id": f"{int(now * 1000)}",
                    "timestamp": now,
                    "time_str": datetime.fromtimestamp(now).strftime("%H:%M:%S"),
                    "trigger": trigger,
                    "status": res.status,
                    "confidence": res.confidence,
                    "issue_type": res.issue_type,
                    "reason": res.reason,
                    "model": res.model,
                    "provider": res.provider,
                    "latency_ms": res.latency_ms,
                    "image_url": f"/api/history/image/{img_name}",
                    "image_file": img_name,
                    "consecutive_failures": self._consecutive_failures,
                    "triggered_alert": triggered_alert,
                    "action_taken": action_taken,
                    "layer_num": mqtt_state.get("layer_num", 0),
                    "mc_percent": mqtt_state.get("mc_percent", 0),
                }
                self._history.insert(0, record)
                self._history = self._history[:MAX_HISTORY_ITEMS]
                self._save_history()
                return {"ok": True, "record": record}
            finally:
                self._is_checking = False
