# Материалы для сторов

Как готовить и заливать всё, что видит игрок на странице игры в сторе. Сторы: Google Play и RuStore.

Всё, что меняет страницу в Play, — действие наружу: заливать только после подтверждения пользователя.
Сначала запускать без `--apply`: скрипты только сверяют и ничего не меняют.

## Google Play

Пакет приложения скрипты берут из `game.project` (`[android] package`), имя игры для текстов — оттуда же
(`[project] title`).

```
stores/googleplay/
  listing/<язык>/title.txt              название, до 30 символов
  listing/<язык>/short_description.txt  краткое описание, до 80
  listing/<язык>/full_description.txt   полное описание, до 4000
  screenshots/<язык>/<N>_<имя>.png      скриншоты телефона, от 2 до 8, порядок по N
  icon.png                              иконка, PNG 512x512 с альфа-каналом, до 1 МБ
  feature_graphic.png                   PNG 1024x500 без альфа-канала, до 1 МБ
  whatsnew/whatsnew-<язык>              «Что нового» для релиза
```

`<язык>` — язык страницы в Play (`en-US`, `ru-RU`, …). Папки `listing` задают, какие языки есть у страницы.
Папку скриншотов можно назвать коротким кодом (`ru`), если такой язык в `listing` один.

### Тексты

Пишутся вручную, у каждого языка все три файла. Описывать только то, что реально есть в игре (сверять с кодом
и документацией проекта), без обещаний будущих функций. Новый язык = папка `listing/<язык>` с тремя файлами и `whatsnew/whatsnew-<язык>`
(без него `gp_listing` падает: язык страницы без своего «Что нового» получил бы чужой текст).

### Скриншоты, иконка и feature graphic

Делаются любым способом, важны только формат и имена файлов выше. Скриншоты — из самой игры, без текста
поверх интерфейса, подписи — над кадром. Иконка — та же, что у приложения (`[android]` иконки в `game.project`), в 512x512; углы Play скругляет сам.
Feature graphic без мелкого текста: Play обрезает её на части экранов. Иконка и feature graphic — одни на все языки.
Если в проекте есть свои инструменты (например, `tools/store_shots/`), смотреть их описание в начале скриптов.

### Заливка страницы: `scripts/fun.sh store/gp_listing`

```bash
scripts/fun.sh store/gp_listing                         # сверка: что отличается от Play
scripts/fun.sh store/gp_listing --apply                 # залить отличающееся
scripts/fun.sh store/gp_listing --apply --only texts    # только тексты (screenshots, icon, graphic)
scripts/fun.sh store/gp_listing --apply --lang ru-RU    # один язык
scripts/fun.sh store/gp_listing --apply --no-review     # если Play не отправляет изменения на проверку сам
```

- До запросов в Play проверяет файлы и останавливается со списком ошибок: нет файла, пустой текст,
  превышен лимит, не то число кадров, кадры без текстов своего языка, у иконки или feature graphic
  не тот размер, альфа-канал или вес.
- Меняет только то, что отличается: тексты — по полям, скриншоты — весь набор языка, сравнение по sha256.
- Языка нет на странице — добавляет его. Без своих кадров язык показывает кадры языка по умолчанию.
- Иконку и feature graphic заливает в язык страницы по умолчанию, остальные показывают их. Если у языка
  своя, другая, — заменяет.
- Всё уходит одной правкой (edit) и попадает на проверку Google.

### «Что нового»

`whatsnew/whatsnew-<язык>` на каждый язык страницы из `listing/`, до 500 символов. Обновлять все перед каждым релизом; загружается вместе со сборкой
(в CI или вручную в Play Console).

### Внутриигровые покупки: `scripts/fun.sh store/gp_products`

Сверяет товары, нужные игре (`assets/targets.json` → `googleplay.iapservice.products`,
`assets/gamedata.json` → `iapservice.lots`), с Play Console. `--apply` создаёт недостающие,
`--sync-prices` приводит цены к `usd_price`. Существующие товары не меняет.

### Ключ доступа

Сервисный аккаунт в Play Console (Users and permissions) с правом «Управление страницей приложения»; для покупок
ещё «Просмотр информации о приложении» и «Просмотр финансовых данных». Права применяются не сразу.

JSON-ключ — секрет `google-play:<пакет>` (правила — `secrets/README.md`): переменная
`GOOGLE_PLAY_SERVICE_ACCOUNT_JSON` (путь к JSON или сам JSON, так в CI), иначе Связка ключей macOS.
Положить: `scripts/fun.sh secrets/keys set google-play:<пакет> --file <ключ>.json`, файл потом удалить.
Старый `gp-keys.json` в корне проекта ещё читается — с предупреждением.

Ключ не печатать, не коммитить и не просить. Песочница агента может не видеть Связку ключей —
тогда запускать скрипт без песочницы.

### Подключение к проекту

Скрипты живут в FUN (`tools/store/`) и запускаются из корня проекта через `scripts/fun.sh` — той же версии,
что FUN в `game.project` (см. `tools/README.md` в FUN). В проекте лежат только данные: `stores/googleplay/`
и `gp-keys.json` (в `.gitignore`). Зависимости: python3 + `requests`, `openssl`.

## RuStore

RuStore Public API (https://www.rustore.ru/help/work-with-rustore-api/). Страница игры в RuStore меняется только
вместе с версией: всё заливается в черновик версии и видно игрокам после его модерации. API работает, только когда
у приложения уже есть активная версия — **первую публикацию делают в RuStore Консоли вручную**. Пакет — `[android]
package` из `stores/rustore.project` (если у сборки RuStore свой пакет), иначе из `game.project`.

```
stores/rustore/
  listing/ru-RU/title.txt              название, до 50 символов
  listing/ru-RU/short_description.txt  краткое описание, до 80
  listing/ru-RU/full_description.txt   полное описание, до 4000
  whatsnew/whatsnew-ru-RU              «Что нового», до 5000
  store.json                           appType (GAMES), categories (1-2: word, puzzle, casual, …), ageLegal (0+, 6+,
                                       12+, 16+, 18+), icon (путь к PNG 512x512), screenshots (папка кадров)
```

Пути в `store.json` — от корня проекта, можно указать картинки Google Play. Кадры — `<номер>_<имя>.png`, 3–10 шт.,
одной ориентации, 9:16 или 16:9, стороны 320–3840 px, до 5 МБ. Язык страницы один — русский.

### Страница: `scripts/fun.sh store/rs_listing`

```bash
scripts/fun.sh store/rs_listing                        # сверка с черновиком (или активной версией)
scripts/fun.sh store/rs_listing --apply                # залить отличающееся в черновик (создаст его при нужде)
scripts/fun.sh store/rs_listing --apply --only texts   # только тексты и store.json (или icon, screenshots)
```

Картинки сравниваются по sha256 скачанных из RuStore файлов.

### Версия: `scripts/fun.sh store/rs_release`

```bash
scripts/fun.sh store/rs_release --status                       # версии и статусы
scripts/fun.sh store/rs_release --apk dist/<файл>.apk          # черновик: страница, «Что нового», APK
scripts/fun.sh store/rs_release --apk dist/<файл>.apk --submit # + отправить на модерацию
scripts/fun.sh store/rs_release --publish                      # опубликовать прошедшую модерацию версию
```

Черновик всегда собирается из локальных файлов: если в нём уже есть сборка, он удаляется и создаётся заново (новый
черновик RuStore копирует поля активной версии). После модерации версия ждёт `--publish` (`--publish-type MANUAL`,
по умолчанию) или публикуется сама (`INSTANTLY`). `--priority 0-5` — приоритет обновления. versionCode должен быть
больше, чем у активной версии.

### Покупки: `scripts/fun.sh store/rs_products`

Каталог товаров RuStore API отдаёт только на чтение: скрипт сверяет товары игры (`assets/targets.json` →
`rustore.iapservice.products` и `rustore.iap.non_consumable_products`, `assets/gamedata.json` → `iapservice.lots`)
с консолью и печатает, что завести или исправить вручную (Монетизация → Товары): код, тип, название, описание,
цену-ориентир в рублях (`usd_price` × `--rub-rate`, по умолчанию 90, вверх до …9 ₽). Код выхода 1, если чего-то
не хватает.

### Ключ RuStore API

Создаёт владелец или администратор: RuStore Консоль → Компания (или приложение) → API RuStore → Создать ключ,
с доступом к приложению и нужным методам (публикация, каталог товаров). Методы, добавленные в API позже, в старый
ключ не попадают. Консоль один раз показывает приватный ключ (base64 PKCS#8) и ID ключа.

Ключ — секрет `rustore:<пакет>` (правила — `secrets/README.md`), по порядку:

1. `RUSTORE_KEY_ID` + `RUSTORE_PRIVATE_KEY` (так в CI);
2. `RUSTORE_KEY_JSON` — путь к JSON или сам JSON `{"keyId": "...", "privateKey": "..."}`;
3. Связка ключей macOS, запись `rustore:<пакет>` с тем же JSON:
   `scripts/fun.sh secrets/keys set rustore:<пакет>` (ввести JSON) или `--file <файл>.json`.

Старый `rustore-keys.json` в корне проекта ещё читается — с предупреждением.

Хост — `public-api-m.rustore.ru` (`RUSTORE_API_HOST` — другой). Его сертификат выдан Russian Trusted Sub CA:
сертификаты Минцифры лежат в `tools/store/certs/` и добавляются к стандартным только для запросов к RuStore
(Sub CA действует до 06.03.2027 — потом обновить файл с https://gu-st.ru/content/lending/).

Ключ не печатать, не коммитить и не просить.

