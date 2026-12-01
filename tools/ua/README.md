# Закупка трафика (UA)

Инструменты для рекламных кабинетов. Пока — Unity Ads (User Acquisition, Ads Unified Platform Advertiser API).
Всё, что меняет кабинет (креативы, паки, назначение на кампании), — действие наружу: только после подтверждения
пользователя; сначала `--dry-run`.

## Unity Ads: `scripts/fun.sh ua/unity_ads`

```bash
scripts/fun.sh ua/unity_ads upload [--lang en,es] [--concept a,b] [--tag v2] [--endcard pair|square] [--dry-run]
scripts/fun.sh ua/unity_ads assign <кампания> [--lang …] [--concept …] [--tag …] [--dry-run]
scripts/fun.sh ua/unity_ads status        # креативы и паки: обработка, модерация, на каких кампаниях; суточный лимит
scripts/fun.sh ua/unity_ads campaigns     # кампании приложения: ID, тип, пауза, сколько паков
```

- **Креатив** — видео 9:16, видео 16:9 или end card (пара 600×800 + 800×600 либо квадрат 800×800).
  **Пак** — два видео и end card одного концепта и языка. `upload` создаёт недостающие креативы и паки,
  `assign` добавляет паки к кампании (к уже назначенным; повторы Unity игнорирует).
- Повторный запуск безопасен: креатив и пак ищутся по имени (одинаковые файлы Unity не склеивает). После
  перерендера креативов имена заняты — `--tag v2`.
- **Лимит Unity: 10 новых креативов за 24 часа на приложение** (в документации не описан), плюс 1 в секунду и
  30 за 30 минут. Набор из 4 концептов × 1 язык = 9 креативов. Упёрлись — `upload` выходит с кодом 2 и пишет время,
  когда освободится место; повторить ту же команду. `status` показывает, до какого времени лимит занят.
- После загрузки видео проходят обработку (`processing`) и модерацию (`pendingModeration` → `approved`/`rejected`).
  Кампания крутится, только когда одобрен хотя бы один пак.

### Конфиг проекта: `stores/unity_ads.json` (в git, без секретов)

```json
{
	"organization": 6872796021473,
	"app": "<UUID приложения>",
	"prefix": "mygame",
	"concepts": ["challenge", "crossword"],
	"languages": ["en", "es"],
	"creatives_dir": "dist/creatives",
	"endcard": "pair",
	"campaigns": {"mx": "<ID кампании, 24 hex>"}
}
```

- `organization` — Organization core ID (число в адресе `cloud.unity.com/organizations/<ID>/…`);
- `app` — UUID приложения из адреса `…/acquire-v2/apps/<UUID>/campaigns/…` (`campaigns` выводит кампании);
- `campaigns` — короткие имена кампаний для `assign`;
- имена файлов и объектов в Unity (по умолчанию): `video_file` `{prefix}_{concept}_{lang}_{format}.mp4`,
  `endcard_file` `endcard_{lang}_{size}.png`, `creative_name` `{prefix}_{concept}_{lang}_{format}{tag}`,
  `endcard_name` `{prefix}_endcard_{kind}_{lang}{tag}`, `pack_name` `{prefix}_{concept}_{lang}{tag}`.

### Ключ

Секрет `unity-ads:<organization>` — JSON `{"keyId": "…", "secretKey": "…"}`, переменная `UNITY_ADS_KEY_JSON`;
правила — `secrets/README.md`. Положить: `scripts/fun.sh secrets/keys set unity-ads:<organization>` (ввести JSON).

Сервисный аккаунт: cloud.unity.com → Manage organization → Service Accounts → Create → Keys → Create key;
роли организации (User Acquisition): **Advertise API Creative Packs Editor** (креативы, паки, назначение) и
**Advertise API Viewer** (списки приложений и кампаний).

### Грабли

- Организация на Unified Platform: старый Advertising Management API (`/advertise/v1`) отвечает 403
  «Organization has migrated to Unified Platform». Приложение там — UUID, кампания — 24 hex.
- `creativeInfo` в multipart — обычное поле без имени файла и первым, иначе 400 «must arrive before any file fields».
- Атрибуция (MMP) настраивается в кабинетах MMP и Unity, не здесь: ссылки Tenjin стоят в кампании (`attribution`).
