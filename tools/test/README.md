# Тесты проекта на FUN

Два вида тестов, оба гоняются на macOS через Bob и dmengine (редактор не нужен):

- **unit** — чистая логика и данные, без инициализации FUN. Своя bootstrap-коллекция, раннер `fun.autotest.unit`.
- **autotest** (тестовый режим) — сценарии внутри настоящей игры после инициализации FUN: жмут кнопки и водят пальцем
  как игрок, через druid-ввод экрана (hit-test настоящий). Lua-часть — `fun/autotest/*`.

Запуск: `scripts/fun.sh test/run unit|autotest [names]|all|full|android [names]` (в проекте обычно обёртка
`scripts/test.sh` → `exec scripts/fun.sh test/run "$@"`). Код выхода 0 — всё прошло.

## Всегда при запуске

- **Звук выключен.** macOS: движку передаётся `--config=sound.gain=0`; Android: в сборку дописывается `[sound] gain = 0`.
  `runner.run` дополнительно зовёт `fun.modules.sound.set_muted("autotest", true)` (группа `master` в Defold — не
  общая шина, поэтому глушит именно `gain`). Настройки звука игрока в сейве не меняются.
- **Окно без фокуса.** `no_focus.m` собирается clang'ом в `build/test/no_focus.dylib` и подгружается в dmengine
  (`DYLD_INSERT_LIBRARIES` ставит сам perl — SIP вычищает `DYLD_*` у системных программ): окно появляется, но
  фокус остаётся у человека. Без clang — предупреждение и обычный запуск.
- **Чистое сохранение.** Перед autotest удаляется папка `~/Library/Application Support/<[saver] save_folder>`,
  на Android — файл `[saver] save_name` через `run-as`.
- **Лимит времени** на запуск движка — `TEST_TIMEOUT` (900 с по умолчанию).

## Что нужно проекту

| Файл | Зачем |
|---|---|
| `scripts/bob.sh` | запуск Bob с нужной Java (`scripts/bob.sh <аргументы bob>`); другой — `FUN_BOB` |
| `tests/unit.settings` | `[bootstrap] main_collection = /tests/tests.collectionc`, свой `[project] title`, `[saver] save_folder`, `[display] high_dpi = 0`, `custom_resources` для данных |
| `tests/tests.collection` + `tests/tests.script` | `sys.exit(t.run({ require("tests.unit.x_test"), … }) > 0 and 1 or 0)`, где `t = require("fun.autotest.unit")` |
| `tests/autotest.settings` | `[autotest] enabled = 1`, свой `[project] title`, `[saver] save_folder` + `save_name`, `[sound] gain = 0`, `[display] high_dpi = 0`, `minimum_log_level = 0` |
| `tests/android.settings` | `[android] package = <пакет>.autotest` (отдельное приложение: игра и её сейв не трогаются), свой `[saver] save_folder` |
| скрипт в главной коллекции игры | если `runner.is_enabled()`: подготовить состояние игры (выключить автопоказы окон и т.п.) и в первом `update` вызвать `runner.run(scenarios, runner.get_filter())` |
| `remote_widget` на каждом экране | в gui_script сразу после `druid.new`: `self.druid:new_widget(autotest_remote_widget, nil, nil, <id экрана monarch>, QUERIES, input_fn)`; вне тестового режима ничего не делает |

Сборки идут в `build/test/<suite>/default`, логи — `build/test/<suite>/bob.log`, `run.log`. Движок с нативными
расширениями Bob кладёт в общий `build/<arm64-osx|x86_64-osx>/dmengine`.

## Lua: `fun/autotest/`

| Модуль | Что |
|---|---|
| `runner` | `run(scenarios, filter)`: сценарии по очереди в корутинах, строки `AUTOTEST RUN/PASS/FAIL/SUMMARY`, `sys.exit(0/1)`. Фильтр: `""` — быстрые (без `slow = true`), `all` — все, иначе имена через запятую. Ошибка Lua в любом скрипте во время сценария валит сценарий. `is_enabled()`, `get_filter()` |
| сценарий | `{ name, timeout = 30, slow = nil, run = function(t) … end }`; `t.wait(сек)`, `t.wait_until(fn, timeout, msg)` |
| `ui` | `wait_screen`, `wait_top`, `wait_closed`, `wait_idle`, `tap(t, screen, node_id или vector3)`, `swipe(t, screen, points, is_drag)`, `back`, `inspect`, `text`, `query(t, screen, name)` — запросы экранам monarch |
| `remote`, `remote_widget` | связь сценария с gui_script экрана; координаты — координаты ввода (размер из `game.project`). Действия ввода — `touch`, `key_back` и druid-мультитач, как в `example/input/game.input_binding` |
| `expect` | `is_true`, `is_false`, `equal`, `not_nil` — провал = ошибка = FAIL сценария |
| `fake_store` | предсказуемые покупки через dummy IAP: `set_result(ok)`, `set_pending()`, `set_prices()`, обязательно `restore()` |
| `analytics_spy` | запись вызовов `fun.modules.analytics`: `start()`, `take_calls(method)`, `take(design_event)`, обязательно `stop()` |
| `unit` | мини-раннер unit-тестов: файл теста возвращает `function(t)`, внутри `t.describe` / `t.test`, проверки `t.equal`, `t.same`, `t.is_true`, `t.is_false`, `t.is_nil`, `t.not_nil`, `t.empty`, `t.sorted`; печатает `UNIT FAIL …`, `UNIT SUMMARY passed=N failed=M` |

`require` — только строковыми литералами, иначе Bob не включит модуль в сборку.

## Android

`test/run android [names]` собирает arm64 APK тестового режима (`autotest.settings` + `android.settings` + фильтр
сценариев и выключенный звук — аргументы движку на устройство не передать), ставит `adb install -r`, удаляет сейв,
запускает и читает `AUTOTEST` из logcat (`build/test/android/logcat.log`, полный — `logcat_full.log`).
MIUI: первую установку подтвердить на телефоне («Установка через USB»). `ANDROID_SERIAL` — выбор устройства,
`AUTOTEST_EXTRA` — доп. строки `[autotest]`.
