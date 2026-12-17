"""Compile PNGs to baseline-aligned bitmap strips for the two native line pitches."""
from pathlib import Path
import json

from PIL import Image

ROOT = Path(__file__).resolve().parents[1]
SOURCE = ROOT / "assets/illustrations"
ASSETS = ROOT / "resourcepack/assets/typesetting"


def compile_catalog():
    catalog = json.loads((SOURCE / "catalog.json").read_text())
    textures = ASSETS / "textures/font"
    textures.mkdir(parents=True, exist_ok=True)
    providers = []
    # Bitmap glyphs add a pixel after the rightmost ink. Blank columns in
    # transparent icons and the final strip need explicit advance as well.
    spaces = {chr(0xE100 + n): n for n in range(1, 257)}
    output = {"figures": [], "icons": []}

    def strips(entry, name, pitch, ascent):
        w, h = entry["width"], entry["height"]
        if not 2 <= w <= 256 or not 1 <= h <= 80 or not 0 <= ascent <= pitch:
            raise ValueError(entry)
        with Image.open(SOURCE / entry["file"]) as src:
            bitmap = src.convert("RGBA").resize((w - 1, h), Image.Resampling.NEAREST)
        stack = Image.new("RGBA", (w, ((h + pitch - 1) // pitch) * pitch))
        stack.paste(bitmap)
        rows, chars = [], []
        for y in range(0, stack.height, pitch):
            glyph = chr(0xE300 + sum(len(p["chars"]) for p in providers) + len(chars))
            if ord(glyph) > 0xF8FF:
                raise ValueError("Illustration glyph bank exhausted")
            chars.append(glyph)
            bounds = stack.getchannel("A").crop((0, y, w, y + pitch)).getbbox()
            advance = bounds[2] + 1 if bounds else 0
            rows.append((glyph if bounds else "") + (chr(0xE100 + w - advance) if advance < w else ""))
        stack.save(textures / f"{name}.png")
        providers.append(dict(type="bitmap", file=f"typesetting:font/{name}.png",
                              height=pitch, ascent=ascent, chars=chars))
        return rows

    for i, entry in enumerate(catalog["figures"], 1):
        output["figures"].append(dict(width=entry["width"], height=entry["height"],
            wall=strips(entry, f"figure_{i}_wall", 10, 7),
            page=strips(entry, f"figure_{i}_page", 9, 7)))
    for i, entry in enumerate(catalog["icons"], 1):
        if entry["height"] > 9 or entry["height"] - entry["ascent"] > 2 or entry["ascent"] > 7:
            raise ValueError("Inline image crosses its baseline band")
        glyph, = strips(entry, f"icon_{i}", entry["height"], entry["ascent"])
        output["icons"].append(dict(width=entry["width"], glyph=glyph))
    used = {c for c in json.dumps(output, ensure_ascii=False) if c in spaces}
    if used:
        providers.append(dict(type="space", advances={c: spaces[c] for c in sorted(used)}))
    for path, data in [(ASSETS / "font/illustration.json", dict(providers=providers)),
                       (SOURCE / "glyphs.json", output)]:
        path.write_text(json.dumps(data, indent=2) + "\n")


if __name__ == "__main__":
    compile_catalog()
