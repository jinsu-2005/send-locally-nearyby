#!/usr/bin/env python3
"""Generate crisp multi-platform app icons, adaptive Android icons, Windows .ico, and splash assets
from a single 1024x1024 master icon."""

from __future__ import annotations

import shutil
import sys
from pathlib import Path
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "app"
MASTER = APP / "assets" / "brand" / "app_icon_master.png"


def rounded_mask(size: int, radius_ratio: float = 0.22) -> Image.Image:
    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    r = int(size * radius_ratio)
    draw.rounded_rectangle([0, 0, size - 1, size - 1], radius=r, fill=255)
    return mask


def make_squircle_rgba(img: Image.Image, size: int, radius_ratio: float = 0.22) -> Image.Image:
    resized = img.resize((size, size), Image.Resampling.LANCZOS).convert("RGBA")
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    out.paste(resized, (0, 0), rounded_mask(size, radius_ratio))
    return out


def main() -> None:
    if len(sys.argv) > 1:
        src = Path(sys.argv[1])
        MASTER.parent.mkdir(parents=True, exist_ok=True)
        Image.open(src).convert("RGBA").resize((1024, 1024), Image.Resampling.LANCZOS).save(MASTER)

    if not MASTER.exists():
        raise FileNotFoundError(f"Master icon not found: {MASTER}")

    base = Image.open(MASTER).convert("RGBA")

    # 1. Flutter UI asset (512x512 rounded squircle + Windows tray .ico)
    ui_icon = make_squircle_rgba(base, 512, 0.24)
    ui_icon.save(APP / "assets" / "brand" / "app_icon.png")

    tray_base = make_squircle_rgba(base, 256, 0.22)
    tray_base.save(
        APP / "assets" / "brand" / "tray_icon.ico",
        format="ICO",
        sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64)],
    )

    # 2. Windows executable icon
    win_ico = APP / "windows" / "runner" / "resources" / "app_icon.ico"
    win_ico.parent.mkdir(parents=True, exist_ok=True)
    tray_base.save(
        win_ico,
        format="ICO",
        sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
    )

    # 3. Android mipmap launcher + adaptive foreground + splash logo
    android_res = APP / "android" / "app" / "src" / "main" / "res"
    android_legacy = {
        "mipmap-mdpi": 48,
        "mipmap-hdpi": 72,
        "mipmap-xhdpi": 96,
        "mipmap-xxhdpi": 144,
        "mipmap-xxxhdpi": 192,
    }
    for folder, px in android_legacy.items():
        d = android_res / folder
        d.mkdir(parents=True, exist_ok=True)
        make_squircle_rgba(base, px, 0.22).save(d / "ic_launcher.png")

    android_fg = {
        "mipmap-mdpi": 108,
        "mipmap-hdpi": 162,
        "mipmap-xhdpi": 216,
        "mipmap-xxhdpi": 324,
        "mipmap-xxxhdpi": 432,
    }
    for folder, px in android_fg.items():
        d = android_res / folder
        d.mkdir(parents=True, exist_ok=True)
        # Adaptive icon canvas with comfortable safe-zone scale (~78%)
        canvas = Image.new("RGBA", (px, px), (8, 12, 20, 255))
        inner = int(px * 0.78)
        scaled = base.resize((inner, inner), Image.Resampling.LANCZOS)
        off = (px - inner) // 2
        canvas.paste(scaled, (off, off), scaled)
        canvas.save(d / "ic_launcher_foreground.png")

    anydpi = android_res / "mipmap-anydpi-v26"
    anydpi.mkdir(parents=True, exist_ok=True)
    (anydpi / "ic_launcher.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@color/ic_launcher_background"/>
    <foreground android:drawable="@mipmap/ic_launcher_foreground"/>
</adaptive-icon>
""",
        encoding="utf-8",
    )

    values_dir = android_res / "values"
    values_dir.mkdir(parents=True, exist_ok=True)
    (values_dir / "colors.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">#080C14</color>
    <color name="splash_background">#080C14</color>
</resources>
""",
        encoding="utf-8",
    )

    nodpi = android_res / "drawable-nodpi"
    nodpi.mkdir(parents=True, exist_ok=True)
    make_squircle_rgba(base, 240, 0.24).save(nodpi / "splash_logo.png")

    # 4. Keep macOS & iOS AppIcon sets in sync too (full-bleed opaque squares as Apple requires)
    apple_opaque = base.convert("RGB")
    ios_set = APP / "ios" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
    if ios_set.exists():
        for png in ios_set.glob("*.png"):
            try:
                with Image.open(png) as cur:
                    sz = cur.size
                apple_opaque.resize(sz, Image.Resampling.LANCZOS).save(png)
            except Exception:
                pass

    macos_set = APP / "macos" / "Runner" / "Assets.xcassets" / "AppIcon.appiconset"
    if macos_set.exists():
        for png in macos_set.glob("*.png"):
            try:
                with Image.open(png) as cur:
                    sz = cur.size
                make_squircle_rgba(base, sz[0], 0.22).save(png)
            except Exception:
                pass

    print("Generated all Prism app icons for Android, Windows, macOS, iOS, and Flutter assets.")


if __name__ == "__main__":
    main()
