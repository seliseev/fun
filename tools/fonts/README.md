# Шрифты: `fonts/fix`, `fonts/glyphs`

Шрифты игры в Defold — `.font` поверх TTF; глифы растеризует Bob при сборке, результат —
`_generated_<имя TTF>_<hash>.glyph_bankc` в выводе Bob (по одному на каждый `.font`).

| Инструмент | Что делает |
|---|---|
| `scripts/fun.sh fonts/fix` | склеивает перекрывающиеся контуры в TTF (на месте) |
| `scripts/fun.sh fonts/glyphs` | рисует глифы из glyph bank в PNG — так, как их растеризовал Defold |

Python-пакеты (`fonttools`, `skia-pathops`, `numpy`, `pillow`) ставятся сами при первом запуске в общий venv
`~/.cache/fun/fonts-venv` (другой путь — `FUN_FONTS_VENV`). Нужен только `python3` с модулем `venv` и сеть в первый раз.

## Перекрывающиеся контуры

Статические шрифты, нарезанные из variable-версии (Inter и многие другие), рисуют часть букв несколькими
перекрывающимися контурами: N, A, K, R, W, 4, Ж, Д, Ы, Ю и сотни других глифов. Defold строит глиф по контурам,
и на стыке внутри буквы остаётся тонкая светлая засечка. Чем жирнее и крупнее начертание, тем она заметнее;
в шрифте с обводкой засечка видна цветом обводки.

Лечится в самом TTF: `fonts/fix` склеивает контуры через fontTools `removeOverlaps` (бэкенд skia-pathops).
Форма букв не меняется.

```bash
scripts/fun.sh fonts/fix --check                    # сверка: в каких TTF есть перекрытия (код 1, если есть)
scripts/fun.sh fonts/fix                            # исправить все TTF, на которые ссылаются assets/**/*.font
scripts/fun.sh fonts/fix assets/fonts/X/New.ttf     # только указанные
scripts/fun.sh fonts/fix --fonts 'ui/**/*.font'     # .font лежат не в assets/ (glob от корня проекта)
```

- Перекрытие ищется по площади глифа (при склейке она уменьшается); файл перезаписывается, только если что-то
  поменялось, — повторный запуск ничего не делает.
- Только TrueType-контуры (`glyf`); OTF с CFF пропускается с сообщением.
- Шрифты вендоренных библиотек (`druid/fonts/…`) по умолчанию не трогаются — они вне `assets/`.

## Проверить глифы

Bob не замечает замену TTF при неизменном `.font` и оставляет старый glyph bank. После `fonts/fix` удали
сгенерированные банки (или собери в чистый `--output`) и пересобери проект:

```bash
rm -f build/<вывод>/default/_generated_*.glyph_bankc build/<вывод>/default/assets/fonts/*.fontc
# сборка проекта для хоста (Bob)
scripts/fun.sh fonts/glyphs Inter-Black                       # все банки этого TTF → build/fonts/*.png
scripts/fun.sh fonts/glyphs Inter-Black /tmp/g.png "AKNRЖДЫ"  # один банк, свои буквы
scripts/fun.sh fonts/glyphs build/mac/default/_generated_Inter-Black_<hash>.glyph_bankc
```

- По имени TTF берутся банки из самой свежей сборки в `build/`. Несколько банков = несколько `.font` на одном TTF
  (размер, обводка); с явным PNG нужен путь к одному банку.
- Буквы по умолчанию — `NAKRW4ЖДЫЮ`. Букв, которых нет в банке (не входят в `characters` `.font`), — список в выводе.
- PNG: белые буквы на чёрном (канал заливки), ×2. На чистом шрифте буквы сплошные, без тонких линий внутри;
  проверяй жирные и крупные начертания.

## Новый шрифт или начертание

1. TTF в папку шрифтов проекта, `.font` по образцу соседних.
2. `scripts/fun.sh fonts/fix <новый.ttf>`.
3. Удалить старые банки, пересобрать, `scripts/fun.sh fonts/glyphs <имя TTF>`, посмотреть PNG.
4. Закоммитить TTF вместе с `.font`.
