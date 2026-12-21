from __future__ import annotations

import json
import os
import secrets
import sys
from pathlib import Path
from typing import Literal

from pydantic import BaseModel, Field

BASE_DIR = Path(__file__).resolve().parent.parent


def _resolve_data_dir() -> Path:
    if os.environ.get("BAMBUGUARD_DATA_DIR"):
        return Path(os.environ["BAMBUGUARD_DATA_DIR"])
    if getattr(sys, "frozen", False):
        if sys.platform == "darwin":
            return Path.home() / "Library" / "Application Support" / "BambuGuard"
        if sys.platform == "win32":
            appdata = os.environ.get("APPDATA") or str(Path.home())
            return Path(appdata) / "BambuGuard"
        return Path.home() / ".local" / "share" / "BambuGuard"
    return BASE_DIR / "data"


DATA_DIR = _resolve_data_dir()
CONFIG_PATH = DATA_DIR / "config.json"
HISTORY_DIR = DATA_DIR / "history"
HISTORY_JSON = DATA_DIR / "history.json"
TEMP_HISTORY_JSON = DATA_DIR / "temp_history.json"


DEFAULT_SYSTEM_PROMPT = """你是一名专业的 3D 打印质量监控专家。请仔细观察这张拓竹 3D 打印机热床的实时摄像头画面，判断当前打印是否出现严重异常。

重点检查以下故障：
1. 炒面（spaghetti）：大量散乱、悬空、缠绕的丝状耗材团，模型已经脱离正常形状。
2. 脱板/移位（detached）：打印件整体或大面积脱离热床、歪斜倒塌。
3. 严重拉丝/喷头裹料（blob）：喷头处聚集成大块熔融塑料坨或极严重的失控拉丝。
4. 严重翘边（warping）：底部边角明显翘起脱离热床。

注意区分正常情况：
- 正常的网格/螺旋体内部填充、少量细微拉丝、打印头移动拖影、光线偏暗、热床网格线、第一层薄铺料，均属于正常（ok），不要误报！
- 如果画面完全黑屏或严重遮挡看不清，请返回 warning 并说明原因，不要误判为 spaghetti。

请严格只输出一个 JSON 对象，不要包含任何 Markdown 代码块或额外文字，格式如下：
{
  "status": "ok" | "warning" | "spaghetti",
  "confidence": 0.0 到 1.0 之间的小数,
  "issue_type": "none" | "spaghetti" | "detached" | "blob" | "warping" | "unclear",
  "reason": "用一句简短清晰的中文描述你看到的画面状态（不超过40字）"
}"""


PROVIDER_PRESETS: dict[str, dict[str, object]] = {
    "gemini": {
        "label": "Google Gemini",
        "base_url": "https://generativelanguage.googleapis.com/v1beta",
        "default_model": "gemini-2.5-flash",
        "suggested_models": [
            "gemini-2.5-flash",
            "gemini-2.5-pro",
            "gemini-2.5-flash-lite",
            "gemini-2.0-flash",
        ],
    },
    "openai": {
        "label": "OpenAI",
        "base_url": "https://api.openai.com/v1",
        "default_model": "gpt-4o-mini",
        "suggested_models": [
            "gpt-4o-mini",
            "gpt-4o",
            "gpt-4.1-mini",
            "gpt-4.1",
        ],
    },
    "qwen": {
        "label": "通义千问 (DashScope)",
        "base_url": "https://dashscope.aliyuncs.com/compatible-mode/v1",
        "default_model": "qwen-vl-plus",
        "suggested_models": [
            "qwen-vl-plus",
            "qwen-vl-max",
            "qwen2.5-vl-72b-instruct",
            "qwen2.5-vl-7b-instruct",
        ],
    },
    "doubao": {
        "label": "豆包视觉 (火山方舟)",
        "base_url": "https://ark.cn-beijing.volces.com/api/v3",
        "default_model": "doubao-1-5-vision-pro-32k-250115",
        "suggested_models": [
            "doubao-1-5-vision-pro-32k-250115",
            "doubao-1-5-vision-lite-250315",
            "doubao-seed-1-6-vision-250815",
        ],
    },
    "openrouter": {
        "label": "OpenRouter",
        "base_url": "https://openrouter.ai/api/v1",
        "default_model": "google/gemini-2.5-flash",
        "suggested_models": [
            "google/gemini-2.5-flash",
            "openai/gpt-4o-mini",
            "qwen/qwen2.5-vl-72b-instruct",
            "anthropic/claude-3.5-sonnet",
        ],
    },
    "ollama": {
        "label": "本地 Ollama (完全离线免费)",
        "base_url": "http://127.0.0.1:11434/v1",
        "default_model": "qwen2.5vl:3b",
        "suggested_models": [
            "qwen2.5vl:3b",
            "qwen2.5vl:7b",
            "llama3.2-vision:11b",
            "gemma3:4b",
        ],
    },
    "custom": {
        "label": "自定义 OpenAI 兼容接口",
        "base_url": "",
        "default_model": "",
        "suggested_models": [],
    },
}


PRINTER_MODELS: dict[str, dict[str, str]] = {
    "a1": {"label": "Bambu Lab A1", "camera_protocol": "jpeg_6000"},
    "a1_mini": {"label": "Bambu Lab A1 mini", "camera_protocol": "jpeg_6000"},
    "p1p": {"label": "Bambu Lab P1P", "camera_protocol": "jpeg_6000"},
    "p1s": {"label": "Bambu Lab P1S", "camera_protocol": "jpeg_6000"},
    "x1c": {"label": "Bambu Lab X1 / X1C", "camera_protocol": "rtsps_322"},
    "x1e": {"label": "Bambu Lab X1E", "camera_protocol": "rtsps_322"},
    "h2d": {"label": "Bambu Lab H2D", "camera_protocol": "rtsps_322"},
}


class PrinterConfig(BaseModel):
    connection_mode: Literal["", "lan", "cloud"] = ""
    name: str = "Bambu Lab A1"
    model: Literal["a1", "a1_mini", "p1p", "p1s", "x1c", "x1e", "h2d"] = "a1"
    ip: str = ""
    serial_number: str = ""
    access_code: str = ""
    camera_port: int = 6000
    mqtt_port: int = 8883
    # Bambu Cloud fields (used when connection_mode == "cloud")
    cloud_region: Literal["cn", "global"] = "cn"
    cloud_account: str = ""
    cloud_uid: str = ""
    cloud_token: str = ""


class AIConfig(BaseModel):
    enabled: bool = True
    provider: Literal["gemini", "openai", "qwen", "doubao", "openrouter", "ollama", "custom"] = "gemini"
    api_key: str = ""
    base_url: str = ""
    model: str = "gemini-2.5-flash"
    interval_seconds: int = Field(default=120, ge=15, le=3600)
    only_when_printing: bool = True
    consecutive_failures_to_trigger: int = Field(default=2, ge=1, le=5)
    min_confidence: float = Field(default=0.75, ge=0.1, le=1.0)
    auto_pause_on_failure: bool = False
    system_prompt: str = DEFAULT_SYSTEM_PROMPT
    provider_profiles: dict[str, dict[str, str]] = Field(default_factory=dict)


class NotifyConfig(BaseModel):
    enabled: bool = False
    channel: Literal["bark", "feishu", "dingtalk", "wecom", "webhook"] = "bark"
    url: str = ""
    notify_on_warning: bool = False
    notify_on_finish: bool = True
    notify_on_printer_error: bool = True


class StorageConfig(BaseModel):
    recording_dir: str = ""
    history_dir: str = ""


def resolve_history_dir(cfg: "AppConfig") -> Path:
    custom = (cfg.storage.history_dir or "").strip()
    target = Path(custom).expanduser() if custom else HISTORY_DIR
    target.mkdir(parents=True, exist_ok=True)
    return target


class RemoteConfig(BaseModel):
    enabled: bool = False
    mode: Literal["cloudflare", "custom"] = "cloudflare"
    access_token: str = Field(default_factory=lambda: secrets.token_urlsafe(24))
    custom_url: str = ""


class AppConfig(BaseModel):
    printer: PrinterConfig = Field(default_factory=PrinterConfig)
    ai: AIConfig = Field(default_factory=AIConfig)
    notify: NotifyConfig = Field(default_factory=NotifyConfig)
    storage: StorageConfig = Field(default_factory=StorageConfig)
    remote: RemoteConfig = Field(default_factory=RemoteConfig)


class ConfigStore:
    def __init__(self) -> None:
        DATA_DIR.mkdir(parents=True, exist_ok=True)
        HISTORY_DIR.mkdir(parents=True, exist_ok=True)
        self._config = self._load()

    def _load(self) -> AppConfig:
        if CONFIG_PATH.exists():
            try:
                raw = json.loads(CONFIG_PATH.read_text(encoding="utf-8"))
                return AppConfig.model_validate(raw)
            except Exception:
                pass
        cfg = AppConfig()
        # Allow optional env bootstrap (great for Docker deployments)
        if os.environ.get("PRINTER_IP"):
            cfg.printer.ip = os.environ["PRINTER_IP"].strip()
        if os.environ.get("SERIAL_NUMBER"):
            cfg.printer.serial_number = os.environ["SERIAL_NUMBER"].strip()
        if os.environ.get("ACCESS_CODE"):
            cfg.printer.access_code = os.environ["ACCESS_CODE"].strip()
        if os.environ.get("AI_PROVIDER") in PROVIDER_PRESETS:
            cfg.ai.provider = os.environ["AI_PROVIDER"]  # type: ignore[assignment]
            cfg.ai.model = PROVIDER_PRESETS[cfg.ai.provider]["default_model"]
        if os.environ.get("AI_API_KEY"):
            cfg.ai.api_key = os.environ["AI_API_KEY"].strip()
        if os.environ.get("AI_MODEL"):
            cfg.ai.model = os.environ["AI_MODEL"].strip()
        self.save(cfg)
        return cfg

    def get(self) -> AppConfig:
        return self._config

    def save(self, cfg: AppConfig) -> AppConfig:
        self._config = cfg
        DATA_DIR.mkdir(parents=True, exist_ok=True)
        CONFIG_PATH.write_text(
            json.dumps(cfg.model_dump(), ensure_ascii=False, indent=2),
            encoding="utf-8",
        )
        return self._config
