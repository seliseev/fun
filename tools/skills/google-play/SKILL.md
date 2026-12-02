---
name: google-play
description: Страница игры и покупки в Google Play для проектов на FUN — тексты листинга, скриншоты, иконка, feature graphic, новый язык страницы (например es-419), внутриигровые товары и их цены. Используй, когда нужно сверить или залить страницу в Play, добавить язык, обновить скриншоты, завести или проверить товары в Play Console, при ошибках инструментов store/gp_*.
---

# Google Play: `scripts/fun.sh store/gp_listing`, `store/gp_products`

Полная документация — `"$(scripts/fun.sh --path)/store/README.md"`, раздел «Google Play». Прочитай перед
работой, если делаешь больше, чем сверку.

## Порядок работы

1. **Сверка** (ничего не меняет): `scripts/fun.sh store/gp_listing`, `scripts/fun.sh store/gp_products`.
2. Показать пользователю, что отличается.
3. **Заливка — только после его подтверждения**, это действие наружу и уходит на проверку Google:
   `… --apply` (можно `--lang <язык>`, `--only texts|screenshots|icon|graphic`).
4. Повторная сверка — убедиться, что всё совпадает.

## Данные проекта — `stores/googleplay/`

- `listing/<язык>/title.txt` (≤30), `short_description.txt` (≤80), `full_description.txt` (≤4000).
  Новый язык страницы = новая папка с тремя файлами **и** `whatsnew/whatsnew-<язык>` (без него `gp_listing` падает). Испанский: `es-ES` (Испания) и `es-419` (Латинская Америка) —
  разные языки Play.
- `screenshots/<язык>/<N>_<имя>.png`, 2–8 шт.; папка может называться коротким кодом (`ru`), только если такой
  язык в `listing` один (у испанского — полные имена).
- `icon.png` 512×512 с альфой, `feature_graphic.png` 1024×500 без альфы — общие на все языки.
- `whatsnew/whatsnew-<язык>` — на каждый язык из `listing/`, уходит со сборкой, не этим инструментом. Перед релизом
  обновить все; проверка в проекте — `stores/googleplay/check_release.sh` (если есть).
- Тексты — только правда об игре (сверять с кодом и документацией): в игре есть реклама и покупки.

## Покупки — `store/gp_products`

Сверяет товары из `assets/targets.json` (`googleplay.iapservice.products`) и `assets/gamedata.json`
(`iapservice.lots`) с Play Console. `--apply` создаёт недостающие, `--sync-prices` приводит цены к `usd_price`.
Существующие товары без `--sync-prices` не трогает.

## Ключ

Секрет `google-play:<пакет>` (навык `secrets`). «Нет ключа» → `scripts/fun.sh secrets/keys check`; ключ кладёт
пользователь сам. «The caller does not have permission» — у сервисного аккаунта нет прав в Play Console
(или они ещё не применились).
