#!/usr/bin/env python3
"""Process raw FLUX generations into game-ready PNGs.

- assets/raw/sheet_<kind>.png : four animation frames in one row -> sliced into
  <kind>_f0..f3.png, keyed and cropped by a SHARED bounding box so every frame
  stays pixel-aligned (alignment is what makes cycle animation read cleanly).
- assets/raw/<kind>.png : single sprites -> <kind>.png keyed/trimmed/scaled.

Keying is green-dominance (the model's "pure #00FF00" is actually a mid green),
plus despill of green fringes. Run from the repo root:
    python3 scripts/process_sprites.py
"""
from PIL import Image, ImageDraw, ImageFont
import os

RAW = "assets/raw"
OUT = "assets/sprites"
FRAME_TARGET = 160   # longest side for sliced animation frames
SINGLE_TARGET = 128  # longest side for single sprites


def is_bg(r: int, g: int, b: int) -> bool:
    """Green-dominance heuristic; keeps teal robes (g~b), cyan eyes and whites."""
    return g > 90 and g > r * 1.3 and g > b * 1.3


def despill(r: int, g: int, b: int):
    if g > r and g > b:
        g = min(g, max(r, b) + 24)
    return r, g, b


def key_image(img: Image.Image) -> Image.Image:
    px = img.load()
    for y in range(img.height):
        for x in range(img.width):
            r, g, b, a = px[x, y]
            if is_bg(r, g, b):
                px[x, y] = (0, 0, 0, 0)
            else:
                px[x, y] = (*despill(r, g, b), 255)
    return img


def process_sheet(name: str) -> None:
    """name is the raw stem (sheet_<kind>.png); frames output as <kind>_f{i}."""
    img = Image.open(os.path.join(RAW, name + ".png")).convert("RGBA")
    prefix = name.replace("sheet_", "")
    frames = []
    col_w = img.width // 4
    for i in range(4):
        col = img.crop((i * col_w, 0, (i + 1) * col_w, img.height))
        frames.append(key_image(col))
    # shared bbox so frames stay aligned across the cycle
    union = None
    for f in frames:
        bb = f.getbbox()
        if bb is None:
            continue
        union = bb if union is None else (
            min(union[0], bb[0]), min(union[1], bb[1]),
            max(union[2], bb[2]), max(union[3], bb[3]),
        )
    if union is None:
        print(f"{name}: sheet empty after keying")
        return
    pad = 4
    x0, y0, x1, y1 = union
    x0, y0 = max(0, x0 - pad), max(0, y0 - pad)
    x1, y1 = min(col_w, x1 + pad), min(frames[0].height, y1 + pad)
    outs = []
    for i, f in enumerate(frames):
        crop = f.crop((x0, y0, x1, y1))
        s = FRAME_TARGET / max(crop.size)
        crop = crop.resize((max(1, round(crop.width * s)), max(1, round(crop.height * s))), Image.LANCZOS)
        p = os.path.join(OUT, f"{prefix}_f{i}.png")
        crop.save(p)
        outs.append(p)
    print(f"{prefix}: 4 frames {prefix}_f0.png..{prefix}_f3.png")


def process_tile_pair(name: str) -> None:
    """tiles_bN.png holds floor (left half) and wall (right half)."""
    img = Image.open(os.path.join(RAW, name + ".png")).convert("RGBA")
    half_w = img.width // 2
    for part, box in (("floor", (0, 0, half_w, img.height)),
                      ("wall", (half_w, 0, img.width, img.height))):
        crop = img.crop(box)
        crop = crop.resize((256, 256), Image.LANCZOS)
        crop.save(os.path.join(OUT, f"{name}_{part}.png"))
    print(f"{name}: floor+wall halves -> 256px")


def process_single(name: str) -> None:
    img = key_image(Image.open(os.path.join(RAW, name + ".png")).convert("RGBA"))
    bbox = img.getbbox()
    if bbox is None:
        print(f"{name}: empty after keying")
        return
    img = img.crop(bbox)
    pad = int(max(img.size) * 0.03) + 2
    canvas = Image.new("RGBA", (img.width + 2 * pad, img.height + 2 * pad), (0, 0, 0, 0))
    canvas.paste(img, (pad, pad))
    s = SINGLE_TARGET / max(canvas.size)
    canvas = canvas.resize((max(1, round(canvas.width * s)), max(1, round(canvas.height * s))), Image.LANCZOS)
    canvas.save(os.path.join(OUT, name + ".png"))
    print(f"{name}: {canvas.size}")


def main() -> None:
    os.makedirs(OUT, exist_ok=True)
    sheets, singles, tiles = [], [], []
    for f in sorted(os.listdir(RAW)):
        if not f.endswith(".png"):
            continue
        stem = os.path.splitext(f)[0]
        if stem.startswith("sheet_"):
            sheets.append(stem)
        elif stem.startswith("tiles_"):
            tiles.append(stem)
        else:
            singles.append(stem)
    for name in sheets:
        process_sheet(name)
    for name in tiles:
        process_tile_pair(name)
    for name in singles:
        process_single(name)

    # contact sheet: first frame of every cycle + all singles, for review
    cell = 190
    entries = [(n + " f0", os.path.join(OUT, n + "_f0.png")) for n in sheets]
    entries += [(n, os.path.join(OUT, n + ".png")) for n in singles if os.path.exists(os.path.join(OUT, n + ".png"))]
    cols = 4
    rows = (len(entries) + cols - 1) // cols
    sheet_img = Image.new("RGBA", (cell * cols, cell * rows), (30, 26, 38, 255))
    draw = ImageDraw.Draw(sheet_img)
    try:
        font = ImageFont.load_default(size=16)
    except TypeError:
        font = ImageFont.load_default()
    for i, (label, path) in enumerate(entries):
        if not os.path.exists(path):
            continue
        sp = Image.open(path)
        s = min(140 / sp.width, 140 / sp.height)
        sp = sp.resize((max(1, int(sp.width * s)), max(1, int(sp.height * s))), Image.LANCZOS)
        cx, cy = (i % cols) * cell, (i // cols) * cell
        sheet_img.paste(sp, (cx + (cell - sp.width) // 2, cy + (cell - sp.height) // 2 - 8), sp)
        draw.text((cx + 6, cy + cell - 22), label, fill=(220, 210, 230, 255), font=font)
    sheet_img.save(os.path.join(OUT, "contact_sheet.png"))
    print("contact sheet ->", os.path.join(OUT, "contact_sheet.png"))


if __name__ == "__main__":
    main()