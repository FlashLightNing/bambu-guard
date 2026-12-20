from __future__ import annotations

import logging
from urllib.parse import quote

import httpx

from .config import NotifyConfig

logger = logging.getLogger("bambuguard.notify")


async def send_notification(cfg: NotifyConfig, title: str, body: str, force: bool = False) -> tuple[bool, str]:
    if not force and not cfg.enabled:
        return False, "通知未开启"
    url = cfg.url.strip()
    if not url:
        return False, "未填写通知 URL"

    try:
        async with httpx.AsyncClient(timeout=15.0) as client:
            if cfg.channel == "bark":
                # Supports https://api.day.app/<device_key>
                base = url.rstrip("/")
                push_url = f"{base}/{quote(title)}/{quote(body)}?group=BambuGuard&level=timeSensitive"
                r = await client.get(push_url)
                r.raise_for_status()
            elif cfg.channel == "feishu":
                r = await client.post(
                    url,
                    json={
                        "msg_type": "text",
                        "content": {"text": f"【{title}】\n{body}"},
                    },
                )
                r.raise_for_status()
            elif cfg.channel == "dingtalk":
                r = await client.post(
                    url,
                    json={
                        "msgtype": "text",
                        "text": {"content": f"【{title}】\n{body}"},
                    },
                )
                r.raise_for_status()
            elif cfg.channel == "wecom":
                r = await client.post(
                    url,
                    json={
                        "msgtype": "text",
                        "text": {"content": f"【{title}】\n{body}"},
                    },
                )
                r.raise_for_status()
            else:
                r = await client.post(url, json={"title": title, "body": body, "source": "BambuGuard"})
                r.raise_for_status()
        return True, "通知发送成功"
    except Exception as exc:
        logger.warning("Notification failed (%s): %s", cfg.channel, exc)
        return False, f"通知发送失败: {exc}"
