#!/usr/bin/env python3
"""Process raw FLUX sprites into game-ready PNGs.

Pipeline: green-dominance chroma key -> despill -> auto-trim -> pad ->
downscale to TARGET px longest side. Also builds a contact sheet for review.
Run from the repo root:  python3 scripts/process_sprites.py
"""
from PIL import Image, ImageDraw, ImageFont
import os

RAW = "assets/raw"
OUT = "assets/sprites"
TARGET = 128

NAMES = sorted(
    os.path.splitext(f)[0] for f in os.listdir(RAW) if f.endswith(".png")
)


def is_bg(r: int, g: int, b: int) -> bool:
    """Green-dominance heuristic: the model's backdrop is a mid green, not #00FF00.

    Requires g to dominate BOTH r and b, so teal robes (g~b), cyan eyes (g~b)
    and white highlights (r~g~b) survive keying.
    """
    return g > 90 and g > r * 1.3 and g > b * 1.3


def despill(r: int, g: int, b: int):
    """Kill green fringing on kept edge pixels."""
    if g > r and g > b:
        g = min(g, max(r, b) + 24)
    return r, g, b


def main() -> None:
    os.makedirs(OUT, exist_ok=True)
    for name in NAMES:
        path = os.path.join(RAW, name + ".png")
        img = Image.open(path).convert("RGBA")
        px = img.load()
        w, h = img.size
        for y in range(h):
            for x in range(w):
                r, g, b, a = px[x, y]
                if is_bg(r, g, b):
                    px[x, y] = (0, 0, 0, 0)
                else:
                    px[x, y] = (*despill(r, g, b), 255)
        bbox = img.getbbox()
        if bbox is None:
            print(f"{name}: EMPTY after keying — check prompt/background")
            continue
        img = img.crop(bbox)
        pad = int(max(img.size) * 0.03) + 2
        canvas = Image.new("RGBA", (img.width + 2 * pad, img.height + 2 * pad), (0, 0, 0, 0))
        canvas.paste(img, (pad, pad))
        scale = TARGET / max(canvas.size)
        canvas = canvas.resize(
            (max(1, round(canvas.width * scale)), max(1, round(canvas.height * scale))),
            Image.LANCZOS,
        )
        out_path = os.path.join(OUT, name + ".png")
        canvas.save(out_path)
        print(f"{name}: {canvas.size} -> {out_path}")

    # contact sheet for review (one image to eyeball them all)
    cell = 200
    sheet = Image.new("RGBA", (cell * 4, cell * 2), (30, 26, 38, 255))
    draw = ImageDraw.Draw(sheet)
    try:
        font = ImageFont.load_default(size=18)
    except TypeError:
        font = ImageFont.load_default()
    for i, name in enumerate(NAMES):
        p = os.path.join(OUT, name + ".png")
        if not os.path.exists(p):
            continue
        sp = Image.open(p)
        s = min(150 / sp.width, 150 / sp.height)
        sp = sp.resize((max(1, int(sp.width * s)), max(1, int(sp.height * s))), Image.LANCZOS)
        cx, cy = (i % 4) * cell, (i // 4) * cell
        sheet.paste(sp, (cx + (cell - sp.width) // 2, cy + (cell - sp.height) // 2 - 10), sp)
        draw.text((cx + 8, cy + cell - 26), name, fill=(220, 210, 230, 255), font=font)
    sheet_path = os.path.join(OUT, "contact_sheet.png")
    sheet.save(sheet_path)
    print("contact sheet ->", sheet_path)


if __name__ == "__main__":
    main()