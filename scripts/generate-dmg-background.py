#!/usr/bin/env python3
"""Generate Knot's DMG installer background (640x420).

Finder draws icon-view background pictures at their native point size, so the
artwork must match the 640x420 DMG window. It is drawn at 2x and downsampled
for crisp text: a soft cool gradient, subtle brand header, and a blue drag
arrow between the app icon and Applications. Icon positions used by
scripts/build-dmg.sh line up with this image.
"""
from __future__ import annotations

import math
from pathlib import Path

from PIL import Image, ImageDraw, ImageFilter, ImageFont

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "scripts" / "dmg-background.png"
WIDTH, HEIGHT = 1280, 840

CHINESE_FONT = "/System/Library/Fonts/Hiragino Sans GB.ttc"
LATIN_FONT = "/System/Library/Fonts/Avenir Next.ttc"
FALLBACK_FONT = "/System/Library/Fonts/SFNS.ttf"


def font(path: str, size: int, index: int = 0) -> ImageFont.FreeTypeFont:
    try:
        return ImageFont.truetype(path, size, index=index)
    except OSError:
        for fallback in (FALLBACK_FONT, "/System/Library/Fonts/Helvetica.ttc"):
            try:
                return ImageFont.truetype(fallback, size)
            except OSError:
                continue
    return ImageFont.load_default()


def lerp(a: tuple[int, int, int], b: tuple[int, int, int], t: float) -> tuple[int, int, int]:
    return tuple(round(a[i] + (b[i] - a[i]) * t) for i in range(3))


def draw_centered(draw: ImageDraw.ImageDraw, text: str, y: int, fnt: ImageFont.FreeTypeFont, fill: tuple[int, int, int]) -> None:
    box = draw.textbbox((0, 0), text, font=fnt)
    width = box[2] - box[0]
    draw.text(((WIDTH - width) / 2, y), text, font=fnt, fill=fill)


def make_background() -> None:
    image = Image.new("RGB", (WIDTH, HEIGHT))
    pixels = image.load()
    top_left = (248, 251, 255)
    bottom_right = (226, 237, 255)
    for y in range(HEIGHT):
        for x in range(WIDTH):
            t = (x / WIDTH * 0.55 + y / HEIGHT * 0.45)
            pixels[x, y] = lerp(top_left, bottom_right, t)

    # Soft ambient colour blobs.
    glow = Image.new("RGBA", (WIDTH, HEIGHT), (0, 0, 0, 0))
    gd = ImageDraw.Draw(glow)
    gd.ellipse((-90, -220, 430, 260), fill=(38, 91, 246, 34))
    gd.ellipse((900, 560, 1450, 1080), fill=(152, 72, 237, 28))
    gd.ellipse((860, -200, 1320, 240), fill=(0, 179, 186, 22))
    glow = glow.filter(ImageFilter.GaussianBlur(120))
    image = Image.alpha_composite(image.convert("RGBA"), glow).convert("RGB")

    draw = ImageDraw.Draw(image, "RGBA")

    # Subtle corner dots / grid texture.
    for row in range(7):
        for col in range(11):
            if col > 4 and col < 6:
                continue
            cx = 64 + col * 116
            cy = 586 + (row - 3) ** 2 * 8
            if 0 < cx < WIDTH and 0 < cy < HEIGHT:
                draw.ellipse((cx - 2, cy - 2, cx + 2, cy + 2), fill=(93, 126, 190, 18))

    # Brand header.
    draw_centered(draw, "KNOT", 92, font(LATIN_FONT, 24, index=2), (38, 91, 246))
    draw_centered(draw, "安装 Knot", 142, font(CHINESE_FONT, 58, index=0), (17, 24, 39))
    draw_centered(
        draw,
        "Native Git client for macOS",
        230,
        font(LATIN_FONT, 25, index=0),
        (88, 101, 125),
    )

    # Drag arrow between the two Finder icons (centres at x=340 / 940, y=410).
    arrow_y = 410
    start_x, end_x = 512, 766
    glow_layer = Image.new("RGBA", (WIDTH, HEIGHT), (0, 0, 0, 0))
    gdraw = ImageDraw.Draw(glow_layer)
    gdraw.line((start_x, arrow_y, end_x, arrow_y), fill=(38, 91, 246, 48), width=42)
    gdraw.polygon(
        [(end_x - 6, arrow_y - 44), (end_x - 6, arrow_y + 44), (end_x + 66, arrow_y)],
        fill=(38, 91, 246, 48),
    )
    glow_layer = glow_layer.filter(ImageFilter.GaussianBlur(18))
    image = Image.alpha_composite(image.convert("RGBA"), glow_layer).convert("RGB")
    draw = ImageDraw.Draw(image, "RGBA")

    # Gradient arrow body.
    steps = 80
    for step in range(steps):
        x0 = start_x + (end_x - start_x) * step / steps
        x1 = start_x + (end_x - start_x) * (step + 1) / steps
        colour = lerp((38, 91, 246), (91, 140, 255), step / steps)
        draw.line((x0, arrow_y, x1, arrow_y), fill=colour, width=14)
    draw.ellipse((start_x - 7, arrow_y - 7, start_x + 7, arrow_y + 7), fill=(38, 91, 246))
    draw.polygon(
        [(end_x - 8, arrow_y - 27), (end_x - 8, arrow_y + 27), (end_x + 36, arrow_y)],
        fill=(91, 140, 255),
    )

    # Footer instructions.
    draw_centered(
        draw,
        "将 Knot 拖入「应用程序」文件夹即可安装",
        594,
        font(CHINESE_FONT, 29, index=0),
        (31, 41, 55),
    )
    draw_centered(
        draw,
        "Drag Knot into Applications to install",
        648,
        font(LATIN_FONT, 22, index=0),
        (107, 119, 139),
    )

    logical = image.resize((WIDTH // 2, HEIGHT // 2), Image.LANCZOS)
    logical.save(OUT, format="PNG", optimize=True)
    print(f"Wrote {OUT} ({logical.width}x{logical.height})")


if __name__ == "__main__":
    make_background()
