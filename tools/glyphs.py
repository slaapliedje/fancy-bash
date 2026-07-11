#!/usr/bin/env python3
"""Render candidate glyphs to a PNG so you can SEE them.

A codepoint being present in the font's cmap does not mean it is the picture you
expect — Nerd Font Material Design codepoints shift between versions. Two of the
icons originally picked for statusline.sh were wrong this way, and two more were
tofu. Always look before you ship an icon.

    python3 tools/glyphs.py f06a9 f035b 00b1 271a
    xdg-open /tmp/glyphs.png

Requires: pillow. Picks a Nerd Font off the system; override with GLYPH_FONT=/path.
"""
import os
import shutil
import subprocess
import sys

from PIL import Image, ImageDraw, ImageFont

OUT = "/tmp/glyphs.png"


def find_font():
    """The font that matters is whatever your *terminal* uses. We can't know that,
    so take the first Nerd Font on the system and let GLYPH_FONT override."""
    if env := os.environ.get("GLYPH_FONT"):
        return env
    if shutil.which("fc-list"):
        out = subprocess.run(
            ["fc-list", "--format", "%{file}\\n"], capture_output=True, text=True
        ).stdout
        fonts = [f for f in out.splitlines() if "NerdFont" in f.replace(" ", "")]
        if fonts:
            return sorted(fonts)[0]
    sys.exit("No Nerd Font found. Set GLYPH_FONT=/path/to/font.otf")


cps = [int(a, 16) for a in sys.argv[1:]]
if not cps:
    sys.exit(__doc__)

FONT = find_font()
print(f"font: {FONT}")

big = ImageFont.truetype(FONT, 60)
small = ImageFont.truetype(FONT, 17)

cols, cell = min(len(cps), 7), 130
rows = (len(cps) + cols - 1) // cols
img = Image.new("RGB", (cols * cell, rows * cell), "#1e1e2e")
d = ImageDraw.Draw(img)

for i, cp in enumerate(cps):
    x, y = (i % cols) * cell, (i // cols) * cell
    d.rectangle([x + 2, y + 2, x + cell - 2, y + cell - 2], outline="#45475a")
    d.text((x + cell // 2, y + 46), chr(cp), font=big, fill="#cdd6f4", anchor="mm")
    d.text((x + cell // 2, y + 102), f"U+{cp:04X}", font=small, fill="#a6adc8", anchor="mm")

img.save(OUT)
print(f"wrote {OUT}")
