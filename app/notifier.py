from __future__ import annotations

import base64
import hashlib
import logging
from typing import Any, Optional

import httpx

from .config import NotifyConfig

logger = logging.getLogger("bambuguard.notify")


def _feishu_card_template(title: str) -> str:
    if "🚨" in title or "❌" in title or "炒面" in title or "失败" in title:
        return "red"
    if "⚠️" in title or "🔑" in title or "异常" in title or "过期" in title:
        return "orange"
    if "✅" in title or "完成" in title:
        return "green"
    return "blue"


async def send_notification(
    cfg: NotifyConfig,
    title: str,
    body: str,
    force: bool = False,
    *,
    image_bytes: Optional[bytes] = None,
    image_url: str = "",
) -> tuple[bool, str]:
    if not force and not cfg.enabled:
        return False, "通知未开启"
    url = cfg.url.strip()
    if not url:
        return False, "未填写通知 URL"

    clean_img_url = image_url.strip()
    has_img_url = clean_img_url.startswith(("http://", "https://"))
    has_img_bytes = bool(image_bytes)

    try:
        async with httpx.AsyncClient(timeout=15.0) as client:
            if cfg.channel == "bark":
                # POST JSON supports long bodies and native iOS `image` preview
                base = url.rstrip("/")
                payload: dict[str, Any] = {
                    "title": title,
                    "body": body,
                    "group": "BambuGuard",
                    "level": "timeSensitive",
                }
                if has_img_url:
                    payload["image"] = clean_img_url
                    payload["url"] = clean_img_url
                r = await client.post(base, json=payload)
                r.raise_for_status()
            elif cfg.channel == "feishu":
                if has_img_url:
                    elements: list[dict[str, Any]] = [
                        {
                            "tag": "div",
                            "text": {"tag": "lark_md", "content": body},
                        },
                        {
                            "tag": "action",
                            "actions": [
                                {
                                    "tag": "button",
                                    "text": {"tag": "plain_text", "content": "查看现场截图"},
                                    "type": "primary",
                                    "url": clean_img_url,
                                }
                            ],
                        },
                    ]
                    r = await client.post(
                        url,
                        json={
                            "msg_type": "interactive",
                            "card": {
                                "config": {"wide_screen_mode": True},
                                "header": {
                                    "title": {"tag": "plain_text", "content": title},
                                    "template": _feishu_card_template(title),
                                },
                                "elements": elements,
                            },
                        },
                    )
                else:
                    r = await client.post(
                        url,
                        json={
                            "msg_type": "text",
                            "content": {"text": f"【{title}】\n{body}"},
                        },
                    )
                r.raise_for_status()
            elif cfg.channel == "dingtalk":
                if has_img_url:
                    md_body = body.replace("\n", "  \n")
                    r = await client.post(
                        url,
                        json={
                            "msgtype": "markdown",
                            "markdown": {
                                "title": title,
                                "text": f"### {title}\n\n{md_body}\n\n![现场画面]({clean_img_url})",
                            },
                        },
                    )
                else:
                    r = await client.post(
                        url,
                        json={
                            "msgtype": "text",
                            "text": {"content": f"【{title}】\n{body}"},
                        },
                    )
                r.raise_for_status()
            elif cfg.channel == "wecom":
                # 1) Send text summary
                r = await client.post(
                    url,
                    json={
                        "msgtype": "text",
                        "text": {"content": f"【{title}】\n{body}"},
                    },
                )
                r.raise_for_status()
                # 2) WeCom natively supports direct base64 + md5 image messages (<= 2MB), works on LAN!
                if has_img_bytes and image_bytes is not None and len(image_bytes) <= 2 * 1024 * 1024:
                    try:
                        img_b64 = base64.b64encode(image_bytes).decode("ascii")
                        img_md5 = hashlib.md5(image_bytes).hexdigest()
                        r_img = await client.post(
                            url,
                            json={
                                "msgtype": "image",
                                "image": {"base64": img_b64, "md5": img_md5},
                            },
                        )
                        r_img.raise_for_status()
                    except Exception as img_exc:
                        logger.warning("WeCom image follow-up failed: %s", img_exc)
            else:
                payload = {
                    "title": title,
                    "body": body,
                    "source": "BambuGuard",
                }
                if has_img_url:
                    payload["image_url"] = clean_img_url
                if has_img_bytes and image_bytes is not None:
                    payload["image_base64"] = base64.b64encode(image_bytes).decode("ascii")
                r = await client.post(url, json=payload)
                r.raise_for_status()
        with_img = (
            (cfg.channel == "wecom" and has_img_bytes)
            or (cfg.channel == "webhook" and (has_img_bytes or has_img_url))
            or (cfg.channel in ("bark", "dingtalk", "feishu") and has_img_url)
        )
        return True, "通知发送成功（已附现场图）" if with_img else "通知发送成功"
    except Exception as exc:
        logger.warning("Notification failed (%s): %s", cfg.channel, exc)
        return False, f"通知发送失败: {exc}"
