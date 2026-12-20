from __future__ import annotations

import base64
import json
import re
import time
from dataclasses import dataclass
from typing import Any

import httpx

from .config import AIConfig, DEFAULT_SYSTEM_PROMPT, PROVIDER_PRESETS


@dataclass
class InspectionResult:
    status: str  # "ok" | "warning" | "spaghetti" | "error"
    confidence: float
    issue_type: str
    reason: str
    model: str
    provider: str
    latency_ms: int
    raw_text: str = ""


def _extract_json(text: str) -> dict[str, Any]:
    cleaned = text.strip()
    if cleaned.startswith("```"):
        cleaned = re.sub(r"^```(?:json)?\s*", "", cleaned)
        cleaned = re.sub(r"\s*```$", "", cleaned)
    try:
        return json.loads(cleaned)
    except Exception:
        match = re.search(r"\{[\s\S]*\}", cleaned)
        if match:
            return json.loads(match.group(0))
        raise ValueError(f"无法解析模型返回的 JSON: {text[:200]}")


async def analyze_frame(jpeg_bytes: bytes, cfg: AIConfig, context_note: str = "") -> InspectionResult:
    """Analyze a single JPEG frame from the printer camera using the configured Vision LLM."""
    t0 = time.perf_counter()
    provider = cfg.provider
    preset = PROVIDER_PRESETS.get(provider, PROVIDER_PRESETS["custom"])
    model = (cfg.model or preset["default_model"]).strip()
    base_url = (cfg.base_url or preset["base_url"]).strip().rstrip("/")
    api_key = cfg.api_key.strip()
    prompt = (cfg.system_prompt or DEFAULT_SYSTEM_PROMPT).strip()
    if context_note:
        prompt = f"{prompt}\n\n当前打印机状态参考：{context_note}"

    if not model:
        return InspectionResult(
            status="error",
            confidence=0.0,
            issue_type="config",
            reason="未配置模型名称",
            model="",
            provider=provider,
            latency_ms=0,
        )

    if provider != "ollama" and not api_key:
        return InspectionResult(
            status="error",
            confidence=0.0,
            issue_type="config",
            reason=f"请先在右侧填写 {preset['label']} 的 API Key",
            model=model,
            provider=provider,
            latency_ms=0,
        )

    b64_img = base64.b64encode(jpeg_bytes).decode("ascii")

    try:
        async with httpx.AsyncClient(timeout=45.0) as client:
            if provider == "gemini":
                raw_text = await _call_gemini(client, base_url, api_key, model, prompt, b64_img)
            else:
                raw_text = await _call_openai_compat(client, base_url, api_key, model, prompt, b64_img)

        parsed = _extract_json(raw_text)
        status = str(parsed.get("status", "warning")).lower().strip()
        if status not in ("ok", "warning", "spaghetti"):
            status = "warning"
        conf = float(parsed.get("confidence", 0.5))
        conf = max(0.0, min(1.0, conf))
        issue_type = str(parsed.get("issue_type", "none")).strip()
        reason = str(parsed.get("reason", "模型未返回描述")).strip()
        latency_ms = int((time.perf_counter() - t0) * 1000)

        return InspectionResult(
            status=status,
            confidence=round(conf, 2),
            issue_type=issue_type,
            reason=reason,
            model=model,
            provider=provider,
            latency_ms=latency_ms,
            raw_text=raw_text[:500],
        )
    except httpx.HTTPStatusError as exc:
        body = exc.response.text[:240]
        return InspectionResult(
            status="error",
            confidence=0.0,
            issue_type="http_error",
            reason=f"API 请求失败 ({exc.response.status_code}): {body}",
            model=model,
            provider=provider,
            latency_ms=int((time.perf_counter() - t0) * 1000),
        )
    except Exception as exc:
        return InspectionResult(
            status="error",
            confidence=0.0,
            issue_type="exception",
            reason=f"调用异常: {exc}",
            model=model,
            provider=provider,
            latency_ms=int((time.perf_counter() - t0) * 1000),
        )


async def _call_gemini(
    client: httpx.AsyncClient,
    base_url: str,
    api_key: str,
    model: str,
    prompt: str,
    b64_img: str,
) -> str:
    url = f"{base_url}/models/{model}:generateContent"
    payload = {
        "contents": [
            {
                "parts": [
                    {"text": prompt},
                    {"inline_data": {"mime_type": "image/jpeg", "data": b64_img}},
                ]
            }
        ],
        "generationConfig": {
            "temperature": 0.1,
            "responseMimeType": "application/json",
        },
    }
    resp = await client.post(url, params={"key": api_key}, json=payload)
    resp.raise_for_status()
    data = resp.json()
    candidates = data.get("candidates") or []
    if not candidates:
        raise ValueError(f"Gemini 未返回候选结果: {data}")
    parts = candidates[0].get("content", {}).get("parts", [])
    return "".join(p.get("text", "") for p in parts if isinstance(p, dict)).strip()


async def _call_openai_compat(
    client: httpx.AsyncClient,
    base_url: str,
    api_key: str,
    model: str,
    prompt: str,
    b64_img: str,
) -> str:
    if not base_url:
        raise ValueError("自定义接口必须填写 Base URL")
    url = f"{base_url}/chat/completions"
    headers = {"Content-Type": "application/json"}
    if api_key:
        headers["Authorization"] = f"Bearer {api_key}"
    payload = {
        "model": model,
        "temperature": 0.1,
        "max_tokens": 300,
        "messages": [
            {
                "role": "user",
                "content": [
                    {"type": "text", "text": prompt},
                    {
                        "type": "image_url",
                        "image_url": {"url": f"data:image/jpeg;base64,{b64_img}", "detail": "low"},
                    },
                ],
            }
        ],
    }
    resp = await client.post(url, headers=headers, json=payload)
    resp.raise_for_status()
    data = resp.json()
    choices = data.get("choices") or []
    if not choices:
        raise ValueError(f"模型未返回 choices: {data}")
    content = choices[0].get("message", {}).get("content", "")
    if isinstance(content, list):
        return "".join(c.get("text", "") for c in content if isinstance(c, dict)).strip()
    return str(content).strip()


async def list_provider_models(
    provider: str,
    api_key: str = "",
    base_url: str = "",
) -> tuple[bool, list[str], str]:
    """Query the provider's official models endpoint and return available model IDs."""
    preset = PROVIDER_PRESETS.get(provider, PROVIDER_PRESETS["custom"])
    eff_base = (base_url or str(preset.get("base_url") or "")).strip().rstrip("/")
    suggested = [str(m) for m in (preset.get("suggested_models") or [])]
    key = api_key.strip()

    if not eff_base:
        return False, suggested, "请先填写 Base URL"
    if provider != "ollama" and not key:
        return False, suggested, f"请先填写 {preset['label']} 的 API Key 后再在线拉取列表"

    try:
        async with httpx.AsyncClient(timeout=20.0) as client:
            if provider == "gemini":
                resp = await client.get(
                    f"{eff_base}/models",
                    params={"key": key, "pageSize": 200},
                )
                resp.raise_for_status()
                data = resp.json()
                models: list[str] = []
                for item in data.get("models") or []:
                    if not isinstance(item, dict):
                        continue
                    methods = item.get("supportedGenerationMethods") or []
                    if methods and "generateContent" not in methods:
                        continue
                    name = str(item.get("name") or "")
                    if name.startswith("models/"):
                        name = name[len("models/"):]
                    if name and "embedding" not in name.lower():
                        models.append(name)
                # Put gemini-* vision/multimodal models first
                models.sort(key=lambda m: (0 if m.startswith("gemini-") else 1, m))
                return True, _dedup_preserve(models + suggested), f"已获取 {len(models)} 个模型"

            # OpenAI-compatible GET /models (OpenAI / DashScope / Doubao / OpenRouter / Ollama / Custom)
            headers = {}
            if key:
                headers["Authorization"] = f"Bearer {key}"
            try:
                resp = await client.get(f"{eff_base}/models", headers=headers)
                resp.raise_for_status()
                data = resp.json()
                raw_list = data.get("data") if isinstance(data, dict) else data
                models = []
                if isinstance(raw_list, list):
                    for item in raw_list:
                        if isinstance(item, dict) and item.get("id"):
                            models.append(str(item["id"]))
                if models:
                    models.sort()
                    return True, _dedup_preserve(models), f"已获取 {len(models)} 个模型"
            except Exception as first_err:
                if provider != "ollama":
                    raise first_err

            # Ollama native fallback: GET /api/tags
            if provider == "ollama":
                root = eff_base[:-3] if eff_base.endswith("/v1") else eff_base
                resp = await client.get(f"{root}/api/tags")
                resp.raise_for_status()
                data = resp.json()
                models = [
                    str(item["name"])
                    for item in (data.get("models") or [])
                    if isinstance(item, dict) and item.get("name")
                ]
                return True, _dedup_preserve(models + suggested), f"已获取本地 Ollama {len(models)} 个模型"

            return False, suggested, "接口未返回模型列表，已展示默认推荐模型"
    except httpx.HTTPStatusError as exc:
        return False, suggested, f"拉取失败 ({exc.response.status_code}): {exc.response.text[:120]}"
    except Exception as exc:
        return False, suggested, f"拉取失败: {exc}"


def _dedup_preserve(items: list[str]) -> list[str]:
    seen: set[str] = set()
    out: list[str] = []
    for item in items:
        s = item.strip()
        if s and s not in seen:
            seen.add(s)
            out.append(s)
    return out
