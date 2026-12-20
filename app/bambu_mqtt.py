from __future__ import annotations

import json
import logging
import ssl
import threading
import time
from typing import Any, Optional

import paho.mqtt.client as mqtt

from .bambu_cloud import get_cloud_endpoints
from .bambu_errors import parse_printer_errors
from .config import PrinterConfig

logger = logging.getLogger("bambuguard.mqtt")


def _is_auth_failure_reason(reason_code: Any) -> bool:
    """Detect MQTT v3.1.1 / v5 authentication rejection codes."""
    val = getattr(reason_code, "value", reason_code)
    if val in (4, 5, 134, 135):
        return True
    text = str(reason_code).lower()
    return any(
        kw in text
        for kw in (
            "not authorized",
            "notauthorized",
            "bad user name",
            "badusername",
            "unauthorized",
            "authentication",
        )
    )


class BambuMQTTClient:
    """Unified Bambu Lab MQTT client supporting both:
    - LAN Developer Mode (direct TLS to printer IP:8883, user `bblp` + access_code)
    - Bambu Cloud Account Mode (TLS to cn/us.mqtt.bambulab.com:8883, user `u_{uid}` + cloud_token)
    """

    def __init__(self) -> None:
        self._lock = threading.Lock()
        self._client: Optional[mqtt.Client] = None
        self._cfg: Optional[PrinterConfig] = None
        self._connected: bool = False
        self._cloud_auth_expired: bool = False
        self._last_error: str = ""
        self._last_update_ts: float = 0.0
        self._seq_id: int = 1
        self._state: dict[str, Any] = {
            "gcode_state": "UNKNOWN",
            "mc_percent": 0,
            "mc_remaining_time": 0,
            "layer_num": 0,
            "total_layer_num": 0,
            "nozzle_temper": 0.0,
            "nozzle_target_temper": 0.0,
            "bed_temper": 0.0,
            "bed_target_temper": 0.0,
            "subtask_name": "",
            "chamber_light": "unknown",
            "print_error": 0,
            "hms": [],
            "active_errors": [],
        }

    def mark_cloud_auth_expired(self, message: str = "拓竹账号登录已过期，请重新验证码登录") -> None:
        with self._lock:
            self._connected = False
            self._cloud_auth_expired = True
            self._last_error = message
        if self._client is not None:
            try:
                self._client.disconnect()
            except Exception:
                pass

    def start(self, cfg: PrinterConfig) -> None:
        self.stop()
        self._cfg = cfg
        with self._lock:
            self._cloud_auth_expired = False
            self._state["print_error"] = 0
            self._state["hms"] = []
            self._state["active_errors"] = []
        use_cloud = cfg.connection_mode == "cloud"

        if use_cloud:
            if not cfg.serial_number or not cfg.cloud_token or not cfg.cloud_uid:
                with self._lock:
                    self._connected = False
                    self._last_error = "请先登录拓竹账号并选择打印机"
                return
            host = get_cloud_endpoints(cfg.cloud_region)["mqtt_host"]
            port = 8883
            username = f"u_{cfg.cloud_uid.strip()}"
            password = cfg.cloud_token.strip()
        else:
            if not cfg.ip or not cfg.serial_number or not cfg.access_code:
                with self._lock:
                    self._connected = False
                    self._last_error = "未配置打印机 IP / SN / 访问码"
                return
            host = cfg.ip.strip()
            port = cfg.mqtt_port or 8883
            username = "bblp"
            password = cfg.access_code.strip()

        client = mqtt.Client(
            callback_api_version=mqtt.CallbackAPIVersion.VERSION2,
            client_id=f"bambuguard-{int(time.time())}",
            protocol=mqtt.MQTTv311,
        )
        client.username_pw_set(username, password)
        if use_cloud:
            client.tls_set(cert_reqs=ssl.CERT_REQUIRED)
        else:
            client.tls_set(cert_reqs=ssl.CERT_NONE)
            client.tls_insecure_set(True)
        client.reconnect_delay_set(min_delay=3, max_delay=30)

        client.on_connect = self._on_connect
        client.on_disconnect = self._on_disconnect
        client.on_message = self._on_message

        self._client = client
        try:
            client.connect_async(host, port, keepalive=45)
            client.loop_start()
        except Exception as exc:
            logger.warning("MQTT start failed (%s): %s", host, exc)
            with self._lock:
                self._connected = False
                self._last_error = str(exc)

    def stop(self) -> None:
        if self._client is not None:
            try:
                self._client.loop_stop()
                self._client.disconnect()
            except Exception:
                pass
            self._client = None
        with self._lock:
            self._connected = False

    def _on_connect(self, client: mqtt.Client, userdata: Any, flags: Any, reason_code: Any, properties: Any = None) -> None:
        assert self._cfg is not None
        if reason_code == 0:
            topic = f"device/{self._cfg.serial_number.strip()}/report"
            client.subscribe(topic)
            logger.info("Connected to Bambu MQTT %s, subscribed %s", self._cfg.ip, topic)
            with self._lock:
                self._connected = True
                self._cloud_auth_expired = False
                self._last_error = ""
            self.request_pushall()
        else:
            is_cloud_auth = self._cfg.connection_mode == "cloud" and _is_auth_failure_reason(reason_code)
            with self._lock:
                self._connected = False
                if is_cloud_auth:
                    self._cloud_auth_expired = True
                    self._last_error = "拓竹账号登录已过期，请重新验证码登录"
                else:
                    self._last_error = f"MQTT 连接被拒绝 (code={reason_code})"
            if is_cloud_auth:
                logger.warning("Bambu Cloud MQTT rejected auth (%s); pausing reconnect until re-login", reason_code)
                try:
                    client.disconnect()
                except Exception:
                    pass

    def _on_disconnect(self, client: mqtt.Client, userdata: Any, flags: Any, reason_code: Any, properties: Any = None) -> None:
        with self._lock:
            self._connected = False
            if self._cloud_auth_expired:
                return
            if reason_code != 0:
                if self._cfg and self._cfg.connection_mode == "cloud" and _is_auth_failure_reason(reason_code):
                    self._cloud_auth_expired = True
                    self._last_error = "拓竹账号登录已过期，请重新验证码登录"
                else:
                    self._last_error = f"MQTT 断开 (code={reason_code})"

    def _on_message(self, client: mqtt.Client, userdata: Any, msg: mqtt.MQTTMessage) -> None:
        try:
            payload = json.loads(msg.payload.decode("utf-8", errors="ignore"))
        except Exception:
            return
        p = payload.get("print")
        if not isinstance(p, dict):
            return
        with self._lock:
            self._last_update_ts = time.time()
            for key in (
                "gcode_state",
                "mc_percent",
                "mc_remaining_time",
                "layer_num",
                "total_layer_num",
                "nozzle_temper",
                "nozzle_target_temper",
                "bed_temper",
                "bed_target_temper",
                "subtask_name",
            ):
                if key in p and p[key] is not None:
                    self._state[key] = p[key]
            lights = p.get("lights_report")
            if isinstance(lights, list):
                for item in lights:
                    if isinstance(item, dict) and item.get("node") == "chamber_light":
                        self._state["chamber_light"] = item.get("mode", "unknown")
            error_updated = False
            if "print_error" in p and p["print_error"] is not None:
                try:
                    self._state["print_error"] = int(p["print_error"])
                except Exception:
                    self._state["print_error"] = 0
                error_updated = True
            if "hms" in p and isinstance(p["hms"], list):
                self._state["hms"] = p["hms"]
                error_updated = True
            if error_updated:
                self._state["active_errors"] = parse_printer_errors(
                    self._state.get("print_error", 0),
                    self._state.get("hms", []),
                )

    def _publish(self, payload: dict[str, Any]) -> tuple[bool, str]:
        with self._lock:
            client = self._client
            cfg = self._cfg
            connected = self._connected
        if not client or not cfg or not connected:
            return False, "打印机 MQTT 未连接"
        topic = f"device/{cfg.serial_number.strip()}/request"
        info = client.publish(topic, json.dumps(payload), qos=0)
        if info.rc == mqtt.MQTT_ERR_SUCCESS:
            return True, "指令已发送"
        return False, f"指令发送失败 (rc={info.rc})"

    def _next_seq(self) -> str:
        with self._lock:
            self._seq_id += 1
            return str(self._seq_id)

    def request_pushall(self) -> tuple[bool, str]:
        return self._publish({
            "pushing": {
                "sequence_id": self._next_seq(),
                "command": "pushall",
                "version": 1,
                "push_target": 1,
            }
        })

    def send_print_command(self, cmd: str) -> tuple[bool, str]:
        if cmd not in ("pause", "resume", "stop"):
            return False, f"不支持的指令: {cmd}"
        return self._publish({
            "print": {
                "sequence_id": self._next_seq(),
                "command": cmd,
                "param": "",
            }
        })

    def set_light(self, on: bool) -> tuple[bool, str]:
        return self._publish({
            "system": {
                "sequence_id": self._next_seq(),
                "command": "ledctrl",
                "led_node": "chamber_light",
                "led_mode": "on" if on else "off",
                "led_on_time": 500,
                "led_off_time": 500,
                "loop_times": 0,
                "interval_time": 0,
            }
        })

    def is_printing(self) -> bool:
        with self._lock:
            return str(self._state.get("gcode_state", "")).upper() in ("RUNNING", "PREPARE")

    def status(self) -> dict[str, Any]:
        with self._lock:
            return {
                "connected": self._connected,
                "cloud_auth_expired": self._cloud_auth_expired,
                "last_error": self._last_error,
                "last_update_ts": self._last_update_ts,
                **self._state,
            }
