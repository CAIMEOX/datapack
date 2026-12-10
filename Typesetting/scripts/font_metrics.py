"""Regenerate FontMetrics.lean from local Java 26.3 assets (requires Pillow).

Pass the client JAR, the 26.3 asset index, and the assets/objects directory.
The shipped font_corpus.txt extends the plain-text Latin and punctuation repertoire.
The generator also checks the shared advance for the supported Han ranges.
Optionally pass a client measurement report with --audit to verify the table.
The normal build uses the checked-in table and needs neither Pillow nor game assets.
"""

from argparse import ArgumentParser
from hashlib import sha1
from io import BytesIO
import json
from pathlib import Path
from zipfile import ZipFile

from PIL import Image


def main():
    parser = ArgumentParser(description=__doc__)
    parser.add_argument("client", type=Path)
    parser.add_argument("asset_index", type=Path)
    parser.add_argument("objects", type=Path)
    parser.add_argument("--audit", type=Path, help="Optional font-alignment.json measurement report")
    args = parser.parse_args()
    scripts = Path(__file__).resolve().parent
    example = scripts.parent
    lock = json.loads((example / "minecraft-26.3.lock.json").read_text())
    audit = json.loads(args.audit.read_text()) if args.audit else None
    if audit is not None:
        assert audit["minecraft"] == lock["minecraftVersion"] == "26.3"
        assert audit["japaneseGlyphVariants"] is False
    # These are the client and asset-index hashes in Mojang's locked 26.3 metadata.
    assert sha1(args.client.read_bytes()).hexdigest() == "e877b6a07acd633fb3bb475002175cec036e7b87"
    index_data = args.asset_index.read_bytes()
    assert sha1(index_data).hexdigest() == "5f17bbc481450244cde803db58ecfc9c7fae2bc1"
    index = json.loads(index_data)["objects"]
    chars = set("".join((scripts / "font_corpus.txt").read_text(encoding="utf-8").splitlines()))
    chars.update(chr(cp) for cp in range(32, 127))
    chars.update(chr(cp) for cp in range(0xA1, 0x100) if chr(cp).isalpha())
    chars.update("ŒœŠšŽžŸ‐‑–—‘’“”…«»·，。！？、：；（）《》「」『』【】〈〉〔〕［］｛｝")
    # These tested Unifont ranges share the same 16-pixel-wide cell and have
    # no earlier bitmap override. The runtime represents them as one width class.
    han = set(range(0x3400, 0x4DC0)) | set(range(0x4E00, 0xA000))

    def asset(name):
        digest = index[name]["hash"]
        data = (args.objects / digest[:2] / digest).read_bytes()
        assert sha1(data).hexdigest() == digest
        return data

    with ZipFile(args.client) as client:
        def providers(name):
            return json.loads(client.read(f"assets/minecraft/font/{name}.json"))["providers"]

        # The client's bundled Unifont definition is an empty fallback. Its indexed
        # asset supplies the actual definitions at the higher resource priority.
        assert providers("include/unifont") == []
        assert [(p["id"], p.get("filter", {})) for p in providers("default")] == [
            ("minecraft:include/space", {}),
            ("minecraft:include/default", {"uniform": False}),
            ("minecraft:include/unifont", {}),
        ]
        assert [p["id"] for p in providers("uniform")] == [
            "minecraft:include/space", "minecraft:include/unifont"
        ]
        space = providers("include/space")[0]["advances"][" "] * 2
        bitmap = {}
        for provider in providers("include/default"):
            path = provider["file"].removeprefix("minecraft:")
            alpha = Image.open(BytesIO(client.read("assets/minecraft/textures/" + path)))
            alpha = alpha.convert("RGBA").getchannel("A")
            rows = provider["chars"]
            assert not any(ord(ch) in han for row in rows for ch in row)
            width, height = alpha.width // len(rows[0]), alpha.height // len(rows)
            for row, glyphs in enumerate(rows):
                for col, glyph in enumerate(glyphs):
                    if glyph not in chars or glyph in bitmap:
                        continue
                    x, y = col * width, row * height
                    ink = alpha.crop((x, y, x + width, y + height)).getbbox()
                    ink_width = ink[2] if ink else 0
                    scaled = ink_width * provider.get("height", 8)
                    bitmap[glyph] = 2 * ((2 * scaled + height) // (2 * height) + 1)

    unifont = json.loads(asset("minecraft/font/include/unifont.json"))["providers"]
    regular, = [p for p in unifont if p.get("filter", {}).get("jp") is not True]
    path = regular["hex_file"].removeprefix("minecraft:")
    unihex = {}
    seen_han = set()
    with ZipFile(BytesIO(asset("minecraft/" + path))) as archive:
        for name in archive.namelist():
            if not name.endswith(".hex"):
                continue
            for row in archive.read(name).decode("ascii").splitlines():
                codepoint, raster = row.split(":")
                if int(codepoint, 16) in han:
                    seen_han.add(int(codepoint, 16))
                glyph = chr(int(codepoint, 16))
                if glyph not in chars or glyph == " ":
                    continue
                row_length = len(raster) // 16
                columns = 0
                for offset in range(0, len(raster), row_length):
                    columns |= int(raster[offset:offset + row_length], 16)
                width = row_length * 4
                left = width - columns.bit_length()
                right = width - (columns & -columns).bit_length()
                for override in regular["size_overrides"]:
                    if override["from"] <= glyph <= override["to"]:
                        left, right = override["left"], override["right"]
                        break
                unihex[glyph] = 2 * ((right - left + 1) // 2 + 1)
    assert seen_han == han
    assert any(ord(r["from"]) <= min(han) and ord(r["to"]) >= max(han)
               and r["left"] == 0 and r["right"] == 15 for r in regular["size_overrides"])

    advance = {}
    for glyph in sorted(chars):
        if glyph == " ":
            advance[glyph] = (space, 2, space, 2)
        else:
            if glyph not in unihex:
                parser.error(f"No uniform font metrics for U+{ord(glyph):04X} {glyph!r}")
            uniform = unihex[glyph]
            advance[glyph] = (bitmap.get(glyph, uniform), 2 if glyph in bitmap else 1, uniform, 1)
    if audit is not None:
        for profile, measurement in audit["measured"].items():
            for style, measured in measurement["advance2"].items():
                for glyph, width in measured.items():
                    n, b, u, ub = advance[glyph]
                    actual = (u + (ub if style.endswith("b") else 0)
                              if profile == "forced" or style.startswith("u")
                              else n + (b if style.endswith("b") else 0))
                    assert actual == width, (profile, style, glyph, actual, width)

    lines = [
        "module", "", "namespace Typesetting.FontMetrics", "",
        "-- Generated by scripts/font_metrics.py from Minecraft Java 26.3.",
        "-- Normal advance, normal bold increment, uniform advance, uniform bold increment.",
        "@[expose] public def repertoire : String := " + json.dumps("".join(sorted(chars)), ensure_ascii=False),
        "",
        "@[expose] public def glyph (ch : Char) : Option (Nat × Nat × Nat × Nat) :=",
        "  match ch with",
    ]
    for glyph, values in advance.items():
        literal = "\\" + glyph if glyph in "'\\" else glyph
        lines.append(f"  | '{literal}' => some {values}")
    lines += ["  | _ => none", "", "end Typesetting.FontMetrics", ""]
    (example / "Typesetting/FontMetrics.lean").write_text("\n".join(lines), encoding="utf-8")


if __name__ == "__main__":
    main()
