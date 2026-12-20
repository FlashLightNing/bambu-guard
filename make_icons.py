#!/usr/bin/env python3
"""Generate crisp BambuGuard app icons (PNG / ICO / macOS ICNS) aligned with mobile icon."""
from __future__ import annotations

import subprocess
import sys
from pathlib import Path
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent
ASSETS = ROOT / "assets"
ASSETS.mkdir(parents=True, exist_ok=True)
STATIC_DIR = ROOT / "app" / "static"

MASTER_CANDIDATES = [
    ASSETS / "icon_source.png",
    ROOT / "mobile" / "assets" / "app_icon.png",
]


def _load_master() -> Image.Image:
    for p in MASTER_CANDIDATES:
        if p.exists():
            return Image.open(p).convert("RGBA")
    raise FileNotFoundError("Missing master icon at assets/icon_source.png")


def render_icon(size: int, master: Image.Image) -> Image.Image:
    """Render macOS/Windows desktop icon with standard safe inset and smooth squircle-like radius."""
    # Oversample 2x for crisp anti-aliased rounded corners
    scale = 2 if size <= 512 else 1
    work_sz = size * scale
    pad = int(round(work_sz * 0.085))
    inner = work_sz - pad * 2
    radius = int(round(inner * 0.225))

    resized = master.resize((inner, inner), Image.Resampling.LANCZOS)
    mask = Image.new("L", (inner, inner), 0)
    ImageDraw.Draw(mask).rounded_rectangle(
        (0, 0, inner - 1, inner - 1),
        radius=radius,
        fill=255,
    )

    canvas = Image.new("RGBA", (work_sz, work_sz), (0, 0, 0, 0))
    canvas.paste(resized, (pad, pad), mask)

    if scale != 1:
        canvas = canvas.resize((size, size), Image.Resampling.LANCZOS)
    return canvas


def main() -> None:
    master = _load_master()
    base = render_icon(1024, master)
    base.save(ASSETS / "icon.png")
    base.save(
        ASSETS / "icon.ico",
        format="ICO",
        sizes=[(256, 256), (128, 128), (64, 64), (32, 32), (16, 16)],
    )

    if STATIC_DIR.exists():
        render_icon(128, master).save(STATIC_DIR / "favicon.png")

    if sys.platform == "darwin":
        iconset = ASSETS / "BambuGuard.iconset"
        iconset.mkdir(exist_ok=True)
        for old in iconset.glob("*"):
            old.unlink()
        for sz in (16, 32, 128, 256, 512):
            render_icon(sz, master).save(iconset / f"icon_{sz}x{sz}.png")
            render_icon(sz * 2, master).save(iconset / f"icon_{sz}x{sz}@2x.png")
        subprocess.run(
            ["iconutil", "-c", "icns", str(iconset), "-o", str(ASSETS / "icon.icns")],
            check=True,
        )
        for f in iconset.glob("*"):
            f.unlink()
        iconset.rmdir()
    print("Generated icons in", ASSETS)


if __name__ == "__main__":
    main()
