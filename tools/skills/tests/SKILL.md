---
name: tests
description: Тесты проекта на FUN — unit-тесты и тестовый режим (сценарии в настоящей игре, fun.autotest), запуск на macOS без звука и без кражи фокуса, на Android-телефоне. Используй, когда нужно прогнать тесты после правки, перед коммитом, написать или починить сценарий / unit-тест, добавить экран в тестовый режим, разобрать упавший прогон, при ошибках scripts/test.sh или scripts/fun.sh test/run.
---

# Тесты: `scripts/test.sh` = `scripts/fun.sh test/run`

Полная документация — `"$(scripts/fun.sh --path)/test/README.md"` (что нужно проекту, API `fun/autotest/*`).
Сценарии, общие шаги и подготовка состояния — в проекте (где именно и какие правила — раздел про тесты в `CLAUDE.md` проекта).

## Запуск

| Что | Команда |
|---|---|
| unit | `scripts/test.sh unit` |
| быстрые сценарии / выбранные | `scripts/test.sh autotest` / `autotest name1,name2` |
| все сценарии, включая slow | `scripts/test.sh autotest all` |
| unit + быстрые — после любой правки кода | `scripts/test.sh all` |
| unit + все — перед коммитом | `scripts/test.sh full` |
| на телефоне (adb) — когда меняются визуал или поведение платформы | `scripts/test.sh android [names]` |

- Прогон сам **глушит звук** (`sound.gain = 0`) и **не забирает фокус** (окно движка открывается, фокус остаётся
  у пользователя) — ничего для этого не делай и не запускай движок тестов руками в обход скрипта.
- Долгие прогоны (`full`, `all`, android) запускай в фоне и жди уведомления, не опрашивай.
- Код выхода 0 = всё прошло. Отчёт — строки `UNIT …` / `AUTOTEST RUN|PASS|FAIL|SUMMARY`.
  Логи: `build/test/<suite>/run.log` (игра), `bob.log` (сборка), Android — `build/test/android/logcat_full.log`.
- Переменные: `TEST_TIMEOUT` (900), `TEST_WINDOW=WxH` (размер окна — для сценариев проекта, которые читают `autotest.window`), `TEXTURE_COMPRESSION=1`,
  `ANDROID_SERIAL`, `AUTOTEST_EXTRA`.

## Упал прогон

1. `FAIL <сценарий> …: <ошибка>` + traceback — место в сценарии; `timeout; monarch stack [...]` — какой экран
   был сверху. Читай `run.log` вокруг `AUTOTEST RUN <сценарий>`.
2. Нет `SUMMARY` — игра упала или зависла (лимит `TEST_TIMEOUT`): хвост `run.log` печатается.
3. Сборка — `bob.log`. Перезапусти только упавший сценарий по имени, потом весь набор.
4. Не ослабляй проверку, чтобы тест прошёл, — сначала пойми, ошибка в игре или в сценарии; сообщи пользователю.

## Написать тест

- **unit** — `tests/unit/<имя>_test.lua`, возвращает `function(t)` (`---@param t fun.autotest.unit`):
  `t.describe` / `t.test`, `t.equal`, `t.same`, `t.is_true`, `t.empty`… Новый файл — в список bootstrap-скрипта unit-тестов (`tests/tests.script`).
  Без инициализации FUN: только чистая логика и данные.
- **сценарий** — файл сценария (`---@type fun.autotest.scenario`:
  `{ name, timeout, slow, run = function(t) … end }`), строка в списке сценариев проекта (порядок = порядок запуска;
  сценарии, которые могут подвесить переход monarch, — в конец).
  - Действуй как игрок: `fun.autotest.ui` (`tap`, `swipe`, `back`, `wait_top`, `inspect`, `query`), проверки —
    `fun.autotest.expect`. Общие шаги игры — модуль шагов проекта.
  - Сценарии делят один сейв и идут в любом порядке: сам выставь нужное состояние и верни побочные эффекты.
    Покупки — `fun.autotest.fake_store` (+ `restore()`), аналитика — `fun.autotest.analytics_spy` (+ `stop()`).
  - Долгий — `slow = true` (только по имени, `all`, `full`).
- **новый экран** — в gui_script сразу после `druid.new`:
  `self.druid:new_widget(require("fun.autotest.remote_widget"), nil, nil, <id экрана>, AUTOTEST_QUERIES)`;
  данные экрана для сценариев — через `AUTOTEST_QUERIES` (имя → функция(self)).
- `require` только строковыми литералами.
- Новое или изменённое событие аналитики — проверка через `analytics_spy`.

## Менять раннер, ui, инструмент

Код в FUN (`fun/autotest/`, `tools/test/`), не в проекте. Проверить инструмент до тега:
`FUN_TOOLS=~/repositories/fun/tools scripts/test.sh unit`. Lua-модули приходят только с новой версией FUN.
