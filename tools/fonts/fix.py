"""Склеивает перекрывающиеся контуры в TTF шрифтов игры - убирает светлые засечки внутри букв.

Статические шрифты, нарезанные из variable-версии (Inter и многие другие), рисуют часть букв несколькими
перекрывающимися контурами (N, A, K, R, W, 4, Ж, Д, Ы, Ю…). Defold строит глиф по контурам, и на стыке
внутри буквы видна тонкая светлая засечка - сильнее на жирных и крупных начертаниях, в шрифте с обводкой -
цветом обводки. Контуры склеиваются fontTools removeOverlaps (бэкенд skia-pathops), форма букв не меняется.

  scripts/fun.sh fonts/fix                        все TTF, на которые ссылаются assets/**/*.font
  scripts/fun.sh fonts/fix assets/fonts/X/A.ttf   только указанные TTF
  scripts/fun.sh fonts/fix --fonts 'ui/**/*.font' другие .font (glob от корня проекта)
  scripts/fun.sh fonts/fix --check                только сверка: в каких TTF есть перекрытия (код 1, если есть)

Файлы перезаписываются на месте; повторный запуск безвреден. Пакеты ставятся сами (fonts_common.py).
"""

import argparse
import glob
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from fonts_common import ROOT, ensure_packages, rel  # noqa: E402

ensure_packages("fontTools", "pathops")

from fontTools.pens.areaPen import AreaPen  # noqa: E402
from fontTools.ttLib import TTFont  # noqa: E402
from fontTools.ttLib.removeOverlaps import removeOverlaps  # noqa: E402

DEFAULT_FONTS = "assets/**/*.font"


def used_ttfs(pattern):
    """TTF из поля font: всех .font по glob-шаблону (пути в .font - от корня проекта)"""
    paths = set()
    for font_file in glob.glob(os.path.join(ROOT, pattern), recursive=True):
        with open(font_file, encoding="utf-8") as fh:
            m = re.search(r'^font:\s*"([^"]+)"', fh.read(), re.M)
        if m and m.group(1).lower().endswith((".ttf", ".otf")):
            paths.add(os.path.join(ROOT, m.group(1).lstrip("/")))
    return sorted(paths)


def areas(font):
    """Площадь каждого глифа. Перекрытие считается дважды, поэтому после склейки площадь уменьшается;
    у чистого глифа не меняется (точки removeOverlaps может переставить - их не сравниваем)."""
    glyph_set = font.getGlyphSet()
    result = {}
    for name in font.getGlyphOrder():
        pen = AreaPen(glyph_set)
        glyph_set[name].draw(pen)
        result[name] = pen.value
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("paths", nargs="*", help="TTF (по умолчанию - все, на которые ссылаются .font)")
    parser.add_argument("--fonts", default=DEFAULT_FONTS, help=f"glob .font от корня проекта ({DEFAULT_FONTS})")
    parser.add_argument("--check", action="store_true", help="только сверка, без записи")
    args = parser.parse_args()

    paths = [os.path.abspath(p) for p in args.paths] or used_ttfs(args.fonts)
    if not paths:
        sys.exit(f"Нет TTF: ни одного .font по шаблону {args.fonts}")
    dirty = 0
    for path in paths:
        font = TTFont(path)
        if "glyf" not in font:
            print(f"  пропуск   {rel(path)} (нет TrueType-контуров: CFF/OTF не обрабатывается)")
            continue
        before = areas(font)
        removeOverlaps(font)
        after = areas(font)
        changed = sum(1 for name, area in before.items() if abs(area - after[name]) > max(1.0, abs(area) * 1e-3))
        if not changed:
            print(f"  чистый    {rel(path)}")
            continue
        dirty += 1
        if args.check:
            print(f"  ПЕРЕКРЫТИЯ {rel(path)}: {changed} глифов")
            continue
        font.save(path)
        print(f"  исправлен {rel(path)}: {changed} глифов")
    if args.check and dirty:
        sys.exit(1)


if __name__ == "__main__":
    main()
