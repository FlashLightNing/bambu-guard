from __future__ import annotations

import logging
from typing import Any

import httpx

logger = logging.getLogger("bambuguard.cloud")

CLOUD_ENDPOINTS: dict[str, dict[str, str]] = {
    "cn": {
        "api_base": "https://api.bambulab.cn",
        "mqtt_host": "cn.mqtt.bambulab.com",
    },
    "global": {
        "api_base": "https://api.bambulab.com",
        "mqtt_host": "us.mqtt.bambulab.com",
    },
}

DEFAULT_HEADERS = {
    "User-Agent": "bambu_network_agent/01.09.05.01",
    "Accept": "application/json",
    "Content-Type": "application/json",
}


def get_cloud_endpoints(region: str) -> dict[str, str]:
    return CLOUD_ENDPOINTS.get(region, CLOUD_ENDPOINTS["cn"])


def map_cloud_model(product_name: str = "", model_name: str = "") -> str:
    combined = f"{product_name} {model_name}".upper()
    if "A1 MINI" in combined or "N1" in combined:
        return "a1_mini"
    if "A1" in combined or "N2S" in combined:
        return "a1"
    if "P1S" in combined or "C12" in combined:
        return "p1s"
    if "P1P" in combined or "C11" in combined:
        return "p1p"
    if "X1E" in combined or "C13" in combined:
        return "x1e"
    if "X1" in combined or "BL-P001" in combined:
        return "x1c"
    if "H2D" in combined or "O1D" in combined:
        return "h2d"
    return "a1"


def _extract_error(resp: httpx.Response, fallback: str) -> str:
    try:
        data = resp.json()
        if isinstance(data, dict):
            code = data.get("code")
            if resp.status_code == 400 and code == 1:
                return "验证码已过期，请重新获取"
            if resp.status_code == 400 and code == 2:
                return "验证码错误，请重新输入"
            msg = data.get("error") or data.get("message") or data.get("msg")
            if msg:
                return str(msg)
    except Exception:
        pass
    return f"{fallback} (HTTP {resp.status_code})"


async def send_login_code(region: str, account: str) -> tuple[bool, str]:
    """Send SMS or email verification code for Bambu Lab `codeLogin`."""
    acc = account.strip()
    if not acc:
        return False, "请输入绑定的手机号或邮箱"
    api_base = get_cloud_endpoints(region)["api_base"]
    is_email = "@" in acc
    path = "/v1/user-service/user/sendemail/code" if is_email else "/v1/user-service/user/sendsmscode"
    payload = {
        "email" if is_email else "phone": acc,
        "type": "codeLogin",
    }
    try:
        async with httpx.AsyncClient(headers=DEFAULT_HEADERS, timeout=20.0) as client:
            resp = await client.post(f"{api_base}{path}", json=payload)
            if resp.status_code in (200, 204):
                try:
                    data = resp.json()
                    if isinstance(data, dict) and data.get("code") not in (None, 0):
                        return False, _extract_error(resp, "发送验证码失败")
                except Exception:
                    pass
                return True, "验证码已发送至邮箱，请查收" if is_email else "短信验证码已发送，请查收手机"
            return False, _extract_error(resp, "发送验证码失败")
    except Exception as exc:
        logger.warning("Bambu cloud send code failed: %s", exc)
        return False, f"请求拓竹云失败: {exc}"


async def verify_login_code(region: str, account: str, code: str) -> tuple[bool, dict[str, Any], str]:
    """Verify SMS/email code and return token, uid, and bound printers."""
    acc = account.strip()
    c = code.strip()
    if not acc or not c:
        return False, {}, "请填写账号和验证码"

    api_base = get_cloud_endpoints(region)["api_base"]
    try:
        async with httpx.AsyncClient(headers=DEFAULT_HEADERS, timeout=20.0) as client:
            resp = await client.post(
                f"{api_base}/v1/user-service/user/login",
                json={"account": acc, "code": c},
            )
            if resp.status_code != 200:
                return False, {}, _extract_error(resp, "验证码登录失败")

            data = resp.json()
            token = str(data.get("accessToken") or "").strip()
            if not token:
                return False, {}, _extract_error(resp, "登录成功但未返回 accessToken")

            uid = await _fetch_uid(client, api_base, token)
            devices = await _fetch_devices(client, api_base, token)
            return (
                True,
                {
                    "access_token": token,
                    "uid": uid,
                    "account": acc,
                    "region": region,
                    "devices": devices,
                },
                f"登录成功，发现 {len(devices)} 台绑定打印机",
            )
    except Exception as exc:
        logger.warning("Bambu cloud verify login failed: %s", exc)
        return False, {}, f"登录异常: {exc}"


async def fetch_cloud_devices(region: str, token: str) -> tuple[bool, str, list[dict[str, Any]], str]:
    """Fetch bound printers and UID using an existing Bambu Cloud token."""
    tk = token.strip()
    if not tk:
        return False, "", [], "尚未登录拓竹账号"
    api_base = get_cloud_endpoints(region)["api_base"]
    try:
        async with httpx.AsyncClient(headers=DEFAULT_HEADERS, timeout=20.0) as client:
            uid = await _fetch_uid(client, api_base, tk)
            devices = await _fetch_devices(client, api_base, tk)
            return True, uid, devices, f"已同步 {len(devices)} 台绑定打印机"
    except httpx.HTTPStatusError as exc:
        if exc.response.status_code in (401, 403):
            return False, "", [], "拓竹账号登录已过期，请重新验证登录"
        return False, "", [], f"获取设备列表失败 (HTTP {exc.response.status_code})"
    except Exception as exc:
        return False, "", [], f"获取设备列表失败: {exc}"


async def _fetch_uid(client: httpx.AsyncClient, api_base: str, token: str) -> str:
    resp = await client.get(
        f"{api_base}/v1/design-user-service/my/preference",
        headers={"Authorization": f"Bearer {token}"},
    )
    resp.raise_for_status()
    data = resp.json()
    uid = data.get("uid")
    if uid is None:
        return ""
    return str(int(uid)) if isinstance(uid, (int, float)) else str(uid).strip()


async def _fetch_devices(client: httpx.AsyncClient, api_base: str, token: str) -> list[dict[str, Any]]:
    resp = await client.get(
        f"{api_base}/v1/iot-service/api/user/bind",
        headers={"Authorization": f"Bearer {token}"},
    )
    resp.raise_for_status()
    data = resp.json()
    raw_list = data.get("devices") or []
    out: list[dict[str, Any]] = []
    for item in raw_list:
        if not isinstance(item, dict):
            continue
        sn = str(item.get("dev_id") or "").strip()
        if not sn:
            continue
        name = str(item.get("name") or f"Bambu ({sn[-6:]})").strip()
        product = str(item.get("dev_product_name") or "").strip()
        model_code = str(item.get("dev_model_name") or item.get("dev_model") or "").strip()
        access_code = str(item.get("dev_access_code") or "").strip()
        out.append(
            {
                "serial_number": sn,
                "name": name,
                "model": map_cloud_model(product, model_code),
                "product_name": product or model_code,
                "access_code": access_code,
                "online": bool(item.get("online", False)),
                "print_status": str(item.get("print_status") or ""),
            }
        )
    return out
