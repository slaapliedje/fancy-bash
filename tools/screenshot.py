#!/usr/bin/env python3
"""Render statusline.sh's real output to docs/screenshot.png.

Not a cropped terminal photo: this runs the actual script, parses the ANSI it
emits, and draws it with the Nerd Font. So the screenshot regenerates when the
design changes, and it can never drift into showing a bar the code won't produce.

    python3 tools/screenshot.py

Requires: pillow. Font is auto-discovered; override with GLYPH_FONT=/path.
"""
import json
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

from PIL import Image, ImageDraw, ImageFont

ROOT = Path(__file__).resolve().parent.parent
OUT = ROOT / "docs" / "screenshot.png"

# Catppuccin Mocha, matching statusline.sh.
BG = (24, 24, 37)          # mantle — the "terminal" behind the bar
FG = (205, 214, 244)       # default text
DIM = (108, 112, 134)      # the caption lines

FONT_SIZE = 26
PAD = 26
LINE_GAP = 9

# Each row: (caption, fixture, COLUMNS). The captions are part of the picture —
# a bar with no context is just decoration.
ROWS = [
    ("under 70% — silent", "typical.json", 100),
    ("70–85% — yellow hint", "ctx-hint.json", 100),
    ("above 85% — red, unmissable", "ctx-urgent.json", 100),
    ("narrow terminal — sheds segments, never context", "typical.json", 54),
]


def find_font():
    """Must be a *Mono* Nerd Font variant: the Propo/variable-width builds give
    icons a 1.5-cell advance, which would silently skew every column here."""
    if env := os.environ.get("GLYPH_FONT"):
        return env
    if shutil.which("fc-list"):
        out = subprocess.run(
            ["fc-list", "--format", "%{file}\\n"], capture_output=True, text=True
        ).stdout
        mono = [f for f in out.splitlines() if "NerdFontMono-Regular" in f.replace(" ", "")]
        if mono:
            return sorted(mono)[0]
    sys.exit("No Mono Nerd Font found. Set GLYPH_FONT=/path/to/font.otf")


SGR = re.compile(r"\x1b\[([0-9;]*)m")


def parse(text):
    """ANSI -> [(char, fg, bg, reverse)]. statusline.sh only ever emits SGR 0,
    1, 7, and truecolor 38;2/48;2 — anything else would be a bug worth seeing."""
    cells, fg, bg, rev = [], FG, None, False
    pos = 0
    for m in SGR.finditer(text):
        for ch in text[pos:m.start()]:
            cells.append((ch, fg, bg, rev))
        pos = m.end()

        codes = [int(c) for c in m.group(1).split(";") if c != ""] or [0]
        i = 0
        while i < len(codes):
            c = codes[i]
            if c == 0:
                fg, bg, rev = FG, None, False
            elif c == 7:
                rev = True
            elif c in (38, 48) and codes[i + 1 : i + 2] == [2]:
                rgb = tuple(codes[i + 2 : i + 5])
                if c == 38:
                    fg = rgb
                else:
                    bg = rgb
                i += 4
            i += 1
    for ch in text[pos:]:
        cells.append((ch, fg, bg, rev))
    return cells


def run(fixture, columns):
    """The git segment comes from a real `git status` in the directory named *inside
    the JSON* — not the process cwd. Point it at this repo, or the bar silently ships
    without a git segment and the screenshot lies about what the tool does."""
    blob = json.loads((ROOT / "fixtures" / fixture).read_text())
    blob["cwd"] = str(ROOT)
    if "workspace" in blob:
        blob["workspace"]["current_dir"] = str(ROOT)

    p = subprocess.run(
        [str(ROOT / "statusline.sh")], input=json.dumps(blob), capture_output=True,
        text=True, env={**os.environ, "COLUMNS": str(columns)},
    )
    return [parse(line) for line in p.stdout.split("\n") if line.strip()]


def main():
    font = ImageFont.truetype(find_font(), FONT_SIZE)
    cap_font = ImageFont.truetype(find_font(), 17)

    probe = Image.new("RGB", (1, 1))
    d = ImageDraw.Draw(probe)
    cw = round(d.textlength("M", font=font))
    ascent, descent = font.getmetrics()
    ch = ascent + descent

    blocks = [(cap, run(fx, cols)) for cap, fx, cols in ROWS]

    width = PAD * 2 + max(cw * max(len(l) for l in b) for _, b in blocks)
    height = PAD * 2 + sum(
        len(b) * ch + 22 + LINE_GAP * 3 for _, b in blocks
    )

    img = Image.new("RGB", (width, height), BG)
    d = ImageDraw.Draw(img)

    y = PAD
    for caption, lines in blocks:
        d.text((PAD, y), caption, font=cap_font, fill=DIM)
        y += 22 + LINE_GAP
        for cells in lines:
            for x, (c, fg, bg, rev) in enumerate(cells):
                f_, b_ = (bg or BG, fg) if rev else (fg, bg)
                px = PAD + x * cw
                if b_:
                    # +1 closes the hairline seam between adjacent cell rects that
                    # otherwise shows through as a vertical line in the powerline bar.
                    d.rectangle([px, y, px + cw + 1, y + ch], fill=b_)
                d.text((px, y), c, font=font, fill=f_)
            y += ch
        y += LINE_GAP * 2

    OUT.parent.mkdir(exist_ok=True)
    img.save(OUT)
    print(f"wrote {OUT}  ({width}x{height})")


if __name__ == "__main__":
    main()
