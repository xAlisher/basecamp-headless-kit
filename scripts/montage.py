#!/usr/bin/env python3
"""Put shots on one sheet at their real relative widths:

  montage.py [--cols N] [--crop X,Y,W,H] [--zoom Z] out.png a.png b.png ...

  --cols N         N shots a row (default: all in one row)
  --crop X,Y,W,H   only this part of every shot, in the shot's own pixels
  --zoom Z         enlarge every shot (or its crop) Z times: small text, edges, icons

A sheet wider than 2400 px is scaled down to that; the scale it ended up at is printed, because
small text on a heavily scaled sheet can't be judged. Use more rows (--cols) or a crop then.
"""
import argparse
from PIL import Image

GAP, WIDEST = 24, 2400

def crop_box(text):
    try:
        x, y, w, h = (int(v) for v in text.split(","))
    except ValueError:
        raise argparse.ArgumentTypeError("needs four whole numbers: X,Y,W,H")
    if x < 0 or y < 0 or w < 1 or h < 1:
        raise argparse.ArgumentTypeError("X and Y can't be negative, W and H must be at least 1")
    return x, y, x + w, y + h

p = argparse.ArgumentParser(description="Put shots on one sheet at their real relative widths.")
p.add_argument("--cols", type=int, default=0, metavar="N")
p.add_argument("--crop", type=crop_box, metavar="X,Y,W,H")
p.add_argument("--zoom", type=float, default=1.0, metavar="Z")
p.add_argument("out")
p.add_argument("shots", nargs="+")
a = p.parse_args()
if a.cols < 0 or a.zoom <= 0:
    p.error("--cols and --zoom must be positive")

ims = []
for f in a.shots:
    im = Image.open(f).convert("RGB")
    if a.crop:
        if a.crop[2] > im.width or a.crop[3] > im.height:
            p.error(f"--crop reaches outside {f} ({im.width}x{im.height})")
        im = im.crop(a.crop)
    if a.zoom != 1:
        im = im.resize((max(1, round(im.width * a.zoom)), max(1, round(im.height * a.zoom))), Image.LANCZOS)
    ims.append(im)

cols = a.cols or len(ims)
rows = [ims[i:i + cols] for i in range(0, len(ims), cols)]
width = max(sum(i.width for i in r) + GAP * (len(r) - 1) for r in rows)
height = sum(max(i.height for i in r) for r in rows) + GAP * (len(rows) - 1)
canvas = Image.new("RGB", (width, height), (255, 255, 255))
y = 0
for r in rows:
    x = 0
    for im in r:
        canvas.paste(im, (x, y))
        x += im.width + GAP
    y += max(i.height for i in r) + GAP
scale = min(1.0, WIDEST / canvas.width)
if scale < 1:
    canvas = canvas.resize((int(canvas.width * scale), int(canvas.height * scale)))
canvas.save(a.out)
print(f"{a.out} ({len(ims)} shots, {len(rows)} row(s), at {scale:.0%})")
