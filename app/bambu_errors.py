from __future__ import annotations

from typing import Any

# Common Bambu Lab device error / HMS suffix & module translations.
# Device `print_error` is formatted as XXXX-XXXX (8 hex digits).
# HMS entries carry `attr` (module/instance) and `code` (severity/error).
_EXACT_CODES: dict[str, str] = {
    "0700-8011": "AMS 1 号槽位耗材用尽 / 断料",
    "0701-8011": "AMS 2 号槽位耗材用尽 / 断料",
    "0702-8011": "AMS 3 号槽位耗材用尽 / 断料",
    "0703-8011": "AMS 4 号槽位耗材用尽 / 断料",
    "07FF-8011": "AMS 耗材用尽 / 断料",
    "1200-8011": "耗材用尽 / 断料检测触发",
    "0300-4006": "喷头疑似堵头 / 挤出异常",
    "0300-8016": "喷头堵头或挤出阻力过大",
    "0300-4005": "耗材切刀卡住 / 切料失败",
    "0300-0100": "热床温度异常",
    "0300-0200": "喷嘴温度异常（加热或测温故障）",
    "0300-0300": "热床加热异常",
    "0300-0400": "喷嘴温度失控保护",
    "0300-0500": "腔温 / 主板温度异常",
    "0300-0600": "喷嘴温度传感器异常",
    "0300-0700": "部件冷却风扇转速异常",
    "0300-0800": "热端散热风扇转速异常",
    "0300-0900": "辅助冷却风扇转速异常",
    "0300-0A00": "Z 轴归零 / 运动异常",
    "0300-0B00": "X/Y 轴归零 / 电机异常",
    "0300-0C00": "自动热床调平失败",
    "0300-4000": "打印机检测到运动或限位异常",
    "0300-4002": "自动调平或回零异常",
    "0300-4003": "喷嘴未正确安装或松动",
}

_SUFFIX_HINTS: dict[str, str] = {
    "8011": "耗材用尽 / 断料",
    "8010": "AMS 进料阻力过大 / 料盘缠绕卡住",
    "8007": "挤出失败 / 耗材卡在挤出机",
    "8006": "AMS 退料失败 / 耗材卡住",
    "8005": "AMS 进料失败",
    "8004": "AMS 拉料超时",
    "8008": "AMS 供料通道阻塞",
    "8009": "切刀未回位或切料失败",
    "8014": "耗材缠绕 / 阻力异常",
    "8015": "耗材打滑 / 挤出异常",
    "8016": "喷头堵头 / 无法正常挤出",
    "4006": "喷头堵头 / 挤出异常",
    "4005": "耗材切刀异常",
}

_MODULE_HINTS: dict[str, str] = {
    "0300": "打印核心 / 温控与运动异常",
    "0500": "系统通信 / 控制板异常",
    "0700": "AMS 供料系统异常",
    "0701": "AMS 2 号槽异常",
    "0702": "AMS 3 号槽异常",
    "0703": "AMS 4 号槽异常",
    "0C00": "激光雷达 / 视觉传感器异常",
    "1200": "耗材通道 / 挤出异常",
    "1201": "挤出机 1 异常",
    "1202": "挤出机 2 异常",
}

_HMS_LEVEL_LABEL: dict[int, str] = {
    1: "致命",
    2: "严重",
    3: "警告",
    4: "提示",
}

# Non-hardware firmware security rejections that should not trigger hardware fault alerts.
_IGNORED_HMS_CODES: set[str] = {
    "0500-0500-0001-0007",  # MQTT Command verification failed (firmware security gate)
}


def format_print_error_code(err_int: int) -> str:
    hex_str = f"{err_int & 0xFFFFFFFF:08X}"
    return f"{hex_str[:4]}-{hex_str[4:]}"


def format_hms_code(attr: int, code: int) -> str:
    a = f"{attr & 0xFFFFFFFF:08X}"
    c = f"{code & 0xFFFFFFFF:08X}"
    return f"{a[:4]}-{a[4:]}-{c[:4]}-{c[4:]}"


def describe_error_code(code_str: str) -> str:
    upper = code_str.upper()
    if upper in _EXACT_CODES:
        return _EXACT_CODES[upper]
    parts = upper.split("-")
    if len(parts) >= 2:
        short_pair = f"{parts[0]}-{parts[1]}"
        if short_pair in _EXACT_CODES:
            return _EXACT_CODES[short_pair]
        # For HMS XXXX-XXXX-XXXX-XXXX, module is parts[0], subcode is parts[1] or parts[3]
        for candidate in (parts[-1], parts[1]):
            if candidate in _SUFFIX_HINTS:
                return _SUFFIX_HINTS[candidate]
        if parts[0] in _MODULE_HINTS:
            return _MODULE_HINTS[parts[0]]
    return "打印机硬件异常"


def parse_printer_errors(print_error: Any, hms_list: Any) -> list[dict[str, Any]]:
    """Extract deduplicated actionable printer errors (print_error + severe HMS alerts)."""
    results: list[dict[str, Any]] = []
    seen: set[str] = set()

    try:
        err_int = int(print_error or 0)
    except Exception:
        err_int = 0

    if err_int != 0:
        code_str = format_print_error_code(err_int)
        seen.add(code_str)
        results.append(
            {
                "code": code_str,
                "title": describe_error_code(code_str),
                "level": 2,
                "level_label": "故障",
                "source": "print_error",
            }
        )

    if isinstance(hms_list, list):
        for item in hms_list:
            if not isinstance(item, dict):
                continue
            try:
                attr = int(item.get("attr") or 0)
                code = int(item.get("code") or 0)
            except Exception:
                continue
            if attr == 0 and code == 0:
                continue
            # Bambu HMS severity lives in high 16 bits of `code`:
            # 1=Fatal, 2=Serious, 3=Common, 4=Info.
            # Only surface Fatal (1) and Serious (2) to avoid transient Common/Info noise.
            severity = (code >> 16) & 0xFFFF
            if severity not in (1, 2):
                continue
            hms_str = format_hms_code(attr, code)
            if hms_str in _IGNORED_HMS_CODES or hms_str in seen:
                continue
            seen.add(hms_str)
            results.append(
                {
                    "code": hms_str,
                    "title": describe_error_code(hms_str),
                    "level": severity,
                    "level_label": _HMS_LEVEL_LABEL.get(severity, "警告"),
                    "source": "hms",
                }
            )

    return results
