"""Рисует глифы так, как их растеризовал Defold (glyph bank из вывода Bob), в PNG - проверить шрифт без запуска
игры: засечки от перекрывающихся контуров (fonts/fix), обрезанные или пропавшие буквы.

  scripts/fun.sh fonts/glyphs Inter-Black                       все glyph bank этого TTF в выводе Bob → PNG
  scripts/fun.sh fonts/glyphs Inter-Black /tmp/g.png "AKNRЖДЫ"  свой файл и буквы
  scripts/fun.sh fonts/glyphs build/mac/default/_generated_Inter-Black_<hash>.glyph_bankc

Glyph bank Bob кладёт рядом с остальным выводом (build/<…>/default/) с именем _generated_<имя TTF>_<hash>.glyph_bankc,
по одному на каждый .font (разные размер/обводка - разный hash). По имени TTF берутся банки из самой свежей сборки
в build/; PNG по умолчанию - build/fonts/<банк>.png. Вывод: белые буквы на чёрном (канал заливки), ×2.

Формат (dmFontDDF.GlyphBank): glyph_data - склейка глифов, у каждого 1 байт сжатия (0 - нет, 1 - deflate) и пиксели,
каждая строка хранится разностями соседних значений (восстанавливаются накопленной суммой по модулю 256).
"""

import argparse
import glob
import os
import struct
import sys
import zlib

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fonts_common import ROOT, ensure_packages, rel  # noqa: E402

ensure_packages("numpy", "PIL")

import numpy as np  # noqa: E402
from PIL import Image  # noqa: E402

SCALE = 2
# Буквы, которые в статических шрифтах из variable-версии чаще всего собраны из перекрывающихся контуров
DEFAULT_CHARS = "NAKRW4ЖДЫЮ"


def varint(b, i):
    result = shift = 0
    while True:
        c = b[i]
        i += 1
        result |= (c & 0x7F) << shift
        shift += 7
        if c < 0x80:
            return result, i


def parse(b):
    """Protobuf wire format -> {field: [values]} (без схемы)"""
    i, out = 0, {}
    while i < len(b):
        key, i = varint(b, i)
        field, wire = key >> 3, key & 7
        if wire == 0:
            value, i = varint(b, i)
        elif wire == 2:
            n, i = varint(b, i)
            value, i = b[i:i + n], i + n
        elif wire == 5:
            value, i = struct.unpack("<f", b[i:i + 4])[0], i + 4
        else:
            value, i = b[i:i + 8], i + 8
        out.setdefault(field, []).append(value)
    return out


def signed(v):
    return v - (1 << 64) if v >= (1 << 63) else v


def glyph_image(bank, glyph, padding, channels):
    ascent, descent = glyph[5][0], signed(glyph[6][0])
    offset, size = glyph[9][0], glyph[10][0]
    raw = bank[4][0][offset:offset + size]
    pixels = raw[1:] if raw[0] == 0 else zlib.decompress(raw[1:])
    h = ascent + descent + 2 * padding
    w = len(pixels) // channels // h
    a = np.frombuffer(pixels[:w * h * channels], dtype=np.uint8).reshape(h, w, channels)[:, :, 0]
    return np.cumsum(a.astype(np.int64), axis=1) % 256


def find_banks(name):
    """Glyph bank TTF name из самой свежей сборки в build/"""
    found = glob.glob(os.path.join(ROOT, "build", "**", f"_generated_{name}_*.glyph_bankc"), recursive=True)
    if not found:
        sys.exit(f"Нет _generated_{name}_*.glyph_bankc в build/: собери проект (Bob) или передай путь к банку")
    newest = os.path.dirname(max(found, key=os.path.getmtime))
    return sorted(p for p in found if os.path.dirname(p) == newest)


def render(path, out_path, chars):
    with open(path, "rb") as fh:
        bank = parse(fh.read())
    padding, channels = bank.get(2, [0])[0], bank.get(3, [1])[0]
    by_char = {}
    for g in bank[1]:
        glyph = parse(g)
        by_char[chr(glyph[1][0])] = glyph
    missing = "".join(c for c in chars if c not in by_char)
    images = [glyph_image(bank, by_char[c], padding, channels) for c in chars if c in by_char]
    if not images:
        print(f"  {rel(path)}: нет ни одной буквы из «{chars}»")
        return
    height = max(im.shape[0] for im in images)
    sheet = np.zeros((height, sum(im.shape[1] for im in images)), dtype=np.uint8)
    x = 0
    for im in images:
        sheet[:im.shape[0], x:x + im.shape[1]] = im
        x += im.shape[1]
    os.makedirs(os.path.dirname(os.path.abspath(out_path)), exist_ok=True)
    img = Image.fromarray(sheet)
    img.resize((img.width * SCALE, img.height * SCALE), Image.NEAREST).save(out_path)
    note = f"; нет в шрифте: «{missing}»" if missing else ""
    print(f"  {rel(os.path.abspath(out_path))}: {len(images)} глифов из {rel(path)}{note}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("bank", help="путь к .glyph_bankc или имя TTF без расширения (Inter-Black)")
    parser.add_argument("out", nargs="?", help="PNG (по умолчанию build/fonts/<банк>.png)")
    parser.add_argument("chars", nargs="?", default=DEFAULT_CHARS, help=f"буквы (по умолчанию {DEFAULT_CHARS})")
    args = parser.parse_args()

    banks = [os.path.abspath(args.bank)] if os.path.isfile(args.bank) else find_banks(args.bank)
    if args.out and len(banks) > 1:
        sys.exit("Банков несколько:\n  " + "\n  ".join(rel(p) for p in banks) + "\nпередай путь к одному из них")
    for path in banks:
        out = args.out or os.path.join(ROOT, "build", "fonts", os.path.basename(path).replace(".glyph_bankc", ".png"))
        render(path, out, args.chars)


if __name__ == "__main__":
    main()
