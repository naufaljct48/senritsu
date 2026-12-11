"""Compose docs/screenshots/preview.png from the app screenshots (Pillow only)."""
import os
from PIL import Image, ImageDraw

DIR = "docs/screenshots"
NAMES = ["player", "lyrics", "immersive", "search", "artist"]
W, RADIUS, GAP, MARGIN = 360, 34, 28, 14
_w, _h = Image.open(f"{DIR}/{NAMES[0]}.png").size
H = round(W * _h / _w)
SS = 4  # supersample factor for antialiased shapes
OUTLINE = (128, 128, 128, 90)


def rounded(img):
    img = img.convert("RGBA").resize((W, H), Image.LANCZOS)
    mask = Image.new("L", (W * SS, H * SS), 0)
    ImageDraw.Draw(mask).rounded_rectangle((0, 0, W * SS - 1, H * SS - 1), RADIUS * SS, fill=255)
    img.putalpha(mask.resize((W, H), Image.LANCZOS))
    ring = Image.new("RGBA", (W * SS, H * SS), (0, 0, 0, 0))
    ImageDraw.Draw(ring).rounded_rectangle(
        (0, 0, W * SS - 1, H * SS - 1), RADIUS * SS, outline=OUTLINE, width=2 * SS)
    img.alpha_composite(ring.resize((W, H), Image.LANCZOS))
    return img


canvas = Image.new("RGBA", (MARGIN * 2 + W * len(NAMES) + GAP * (len(NAMES) - 1), MARGIN * 2 + H), (0, 0, 0, 0))
for i, name in enumerate(NAMES):
    canvas.alpha_composite(rounded(Image.open(f"{DIR}/{name}.png")), (MARGIN + i * (W + GAP), MARGIN))

out = f"{DIR}/preview.png"
canvas.save(out, optimize=True)
print(f"{out}: {canvas.width}x{canvas.height}, {os.path.getsize(out) / 1024:.0f} KB")
