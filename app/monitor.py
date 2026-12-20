from __future__ import annotations

import asyncio
import json
import logging
import time
from datetime import datetime
from typing import Any, Optional

from .ai_detector import InspectionResult, analyze_frame
from .bambu_camera import BambuCameraClient
from .bambu_mqtt import BambuMQTTClient
from .config import ConfigStore, HISTORY_DIR, HISTORY_JSON, resolve_history_dir
from .notifier import send_notification

logger = logging.getLogger("bambuguard.monitor")

MAX_HISTORY_ITEMS = 60


class PrintMonitor:
    def __init__(
        self,
        config_store: ConfigStore,
        camera: BambuCameraClient,
        mqtt_client: BambuMQTTClient,
    ) -> None:
        self._config_store = config_store
        self._camera = camera
        self._mqtt = mqtt_client
        self._task: Optional[asyncio.Task] = None
        self._inspect_lock = asyncio.Lock()
        self._consecutive_failures: int = 0
        self._last_check_ts: float = 0.0
        self._next_check_ts: float = 0.0
        self._is_checking: bool = False
        self._alert_active: bool = False
        self._history: list[dict[str, Any]] = self._load_history()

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
        # Clean up old snapshot images beyond retention
        keep_files = {item.get("image_file") for item in self._history if item.get("image_file")}
        for f in hist_dir.glob("*.jpg"):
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

    async def _loop(self) -> None:
        while True:
            cfg = self._config_store.get()
            interval = max(15, int(cfg.ai.interval_seconds))
            now = time.time()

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
                        ok_n, n_msg = await send_notification(cfg.notify, title, body)
                        actions.append(f"通知({'已推送' if ok_n else n_msg})")
                    action_taken = "；".join(actions)
                elif res.status == "warning" and cfg.notify.enabled and cfg.notify.notify_on_warning:
                    title = f"⚠️ {cfg.printer.name} 打印预警"
                    body = f"AI 提示：{res.reason}（置信度 {int(res.confidence * 100)}%）"
                    await send_notification(cfg.notify, title, body)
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
