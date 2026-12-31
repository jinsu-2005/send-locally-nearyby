#!/usr/bin/env python3
"""Generate crisp multi-platform Orbit Aperture icons, transparent in-app emblem,
adaptive Android icons (soft-white #F8FAFC light preset), Windows .ico, and splash assets."""

from __future__ import annotations

import math
import sys
from pathlib import Path
from PIL import Image, ImageDraw

ROOT = Path(__file__).resolve().parent.parent
APP = ROOT / "app"
MASTER = APP / "assets" / "brand" / "app_icon_master.png"
LIGHT_BG = (248, 250, 252, 255)  # #F8FAFC soft light-theme preset


def extract_transparent_emblem(img: Image.Image) -> Image.Image:
    """Extract the vibrant emblem onto a 100% transparent background with smooth anti-aliased edges."""
    rgba = img.convert("RGBA")
    w, h = rgba.size
    src = rgba.load()

    # Sample the 4 corners to get the exact background RGB
    corners = [src[4, 4][:3], src[w - 5, 4][:3], src[4, h - 5][:3], src[w - 5, h - 5][:3]]
    bg_r = sum(c[0] for c in corners) / 4.0
    bg_g = sum(c[1] for c in corners) / 4.0
    bg_b = sum(c[2] for c in corners) / 4.0

    out = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    dst = out.load()

    # Smooth feather ramp between background-close pixels and full emblem pixels
    low_thresh = 16.0
    high_thresh = 72.0

    for y in range(h):
        for x in range(w):
            r, g, b, a = src[x, y]
            if a == 0:
                continue
            dist = math.sqrt((r - bg_r) ** 2 + (g - bg_g) ** 2 + (b - bg_b) ** 2)
            if dist <= low_thresh:
                dst[x, y] = (0, 0, 0, 0)
            elif dist >= high_thresh:
                dst[x, y] = (r, g, b, 255)
            else:
                alpha_f = (dist - low_thresh) / (high_thresh - low_thresh)
                # Un-premultiply slight light-background tint on edge pixels to eliminate any white halo
                nr = int(max(0, min(255, (r - bg_r * (1.0 - alpha_f)) / max(alpha_f, 0.15))))
                ng = int(max(0, min(255, (g - bg_g * (1.0 - alpha_f)) / max(alpha_f, 0.15))))
                nb = int(max(0, min(255, (b - bg_b * (1.0 - alpha_f)) / max(alpha_f, 0.15))))
                dst[x, y] = (nr, ng, nb, int(round(alpha_f * 255)))

    # Tight-crop to emblem bounding box and re-center in a clean square with 10% margin
    bbox = out.getbbox()
    if bbox:
        cropped = out.crop(bbox)
        cw, ch = cropped.size
        side = max(cw, ch)
        pad = int(side * 0.10)
        canvas = Image.new("RGBA", (side + pad * 2, side + pad * 2), (0, 0, 0, 0))
        canvas.paste(cropped, (pad + (side - cw) // 2, pad + (side - ch) // 2), cropped)
        return canvas.resize((1024, 1024), Image.Resampling.LANCZOS)
    return out


def rounded_mask(size: int, radius_ratio: float = 0.22) -> Image.Image:
    mask = Image.new("L", (size, size), 0)
    draw = ImageDraw.Draw(mask)
    r = int(size * radius_ratio)
    draw.rounded_rectangle([0, 0, size - 1, size - 1], radius=r, fill=255)
    return mask


def compose_on_light_squircle(emblem: Image.Image, size: int, scale: float = 0.78) -> Image.Image:
    bg = Image.new("RGBA", (size, size), LIGHT_BG)
    inner = int(size * scale)
    fg = emblem.resize((inner, inner), Image.Resampling.LANCZOS)
    off = (size - inner) // 2
    bg.paste(fg, (off, off), fg)
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    out.paste(bg, (0, 0), rounded_mask(size, 0.22))
    return out


def main() -> None:
    if len(sys.argv) > 1:
        src = Path(sys.argv[1])
        MASTER.parent.mkdir(parents=True, exist_ok=True)
        Image.open(src).convert("RGBA").resize((1024, 1024), Image.Resampling.LANCZOS).save(MASTER)

    if not MASTER.exists():
        raise FileNotFoundError(f"Master icon not found: {MASTER}")

    base = Image.open(MASTER).convert("RGBA")
    emblem = extract_transparent_emblem(base)

    # 1. Transparent in-app Flutter emblem PNG (disappears into BOTH light & dark themes!)
    emblem.resize((512, 512), Image.Resampling.LANCZOS).save(APP / "assets" / "brand" / "app_icon.png")

    # 2. Windows tray & executable .ico (crisp transparent Orbit Aperture mark — looks razor sharp on any taskbar!)
    tray_img = emblem.resize((256, 256), Image.Resampling.LANCZOS)
    tray_img.save(
        APP / "assets" / "brand" / "tray_icon.ico",
        format="ICO",
        sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64)],
    )

    win_ico = APP / "windows" / "runner" / "resources" / "app_icon.ico"
    win_ico.parent.mkdir(parents=True, exist_ok=True)
    # Windows app exe icon uses light-theme rounded squircle for Desktop/Start Menu polish
    win_launcher = compose_on_light_squircle(emblem, 256, 0.80)
    win_launcher.save(
        win_ico,
        format="ICO",
        sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
    )

    # 3. Android mipmap launcher (light preset #F8FAFC) + transparent adaptive foreground + transparent splash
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
        compose_on_light_squircle(emblem, px, 0.78).save(d / "ic_launcher.png")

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
        # Transparent adaptive foreground inside safe zone (64%) over #F8FAFC background
        canvas = Image.new("RGBA", (px, px), (0, 0, 0, 0))
        inner = int(px * 0.64)
        scaled = emblem.resize((inner, inner), Image.Resampling.LANCZOS)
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
    <color name="ic_launcher_background">#F8FAFC</color>
    <color name="splash_background">#F2F6FC</color>
</resources>
""",
        encoding="utf-8",
    )

    values_night = android_res / "values-night"
    values_night.mkdir(parents=True, exist_ok=True)
    (values_night / "colors.xml").write_text(
        """<?xml version="1.0" encoding="utf-8"?>
<resources>
    <color name="ic_launcher_background">#F8FAFC</color>
    <color name="splash_background">#070B14</color>
</resources>
""",
        encoding="utf-8",
    )

    nodpi = android_res / "drawable-nodpi"
    nodpi.mkdir(parents=True, exist_ok=True)
    emblem.resize((220, 220), Image.Resampling.LANCZOS).save(nodpi / "splash_logo.png")

    # 4. macOS & iOS AppIcons (clean light preset #F8FAFC)
    apple_canvas = Image.new("RGBA", (1024, 1024), LIGHT_BG)
    inner_a = int(1024 * 0.78)
    fg_a = emblem.resize((inner_a, inner_a), Image.Resampling.LANCZOS)
    off_a = (1024 - inner_a) // 2
    apple_canvas.paste(fg_a, (off_a, off_a), fg_a)
    apple_opaque = apple_canvas.convert("RGB")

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
                compose_on_light_squircle(emblem, sz[0], 0.78).save(png)
            except Exception:
                pass

    print("Generated transparent Orbit Aperture icons for all platforms!")


if __name__ == "__main__":
    main()
