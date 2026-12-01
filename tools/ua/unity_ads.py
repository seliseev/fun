"""Unity Ads (User Acquisition): загрузка видеокреативов, креатив-паки, назначение на кампании, статусы.

  scripts/fun.sh ua/unity_ads upload [--lang en,ru] [--concept a,b] [--tag v2] [--endcard pair|square] [--dry-run]
  scripts/fun.sh ua/unity_ads assign <кампания> [--lang …] [--concept …] [--tag …] [--dry-run]
  scripts/fun.sh ua/unity_ads status                 креативы и паки проекта: обработка, модерация, кампании
  scripts/fun.sh ua/unity_ads campaigns              кампании приложения: ID, тип, пауза, паки

<кампания> - ID (24 hex) или имя из "campaigns" в конфиге.

Пак = видео 9:16 + видео 16:9 + end card (пара 600x800 + 800x600 или квадрат 800x800) одного концепта и языка.
Повторный запуск безопасен: креатив или пак с тем же именем уже есть - берётся существующий (одинаковые файлы
Unity не склеивает), назначение добавляет паки к уже назначенным. После перерендера - --tag (новые имена).
Лимит Unity (в документации не описан): 10 новых креативов за 24 часа на приложение, плюс 1 в секунду и 30 за
30 минут. Упёрлись - upload выходит с кодом 2 и пишет, когда освободится; ту же команду повторить позже.

Конфиг проекта - stores/unity_ads.json (в git, без секретов), см. ua/README.md в FUN.
Ключ - секрет unity-ads:<organization> (JSON {"keyId", "secretKey"}), переменная UNITY_ADS_KEY_JSON;
правила - secrets/README.md. API: https://docs.unity.com/en-us/oas-unified-platform-advertiser-public/1.0.0
"""

import argparse
import base64
import datetime
import json
import os
import sys
import time

import requests

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "secrets"))
import secrets_common  # noqa: E402

ROOT = os.path.abspath(os.environ.get("FUN_PROJECT_ROOT") or os.getcwd())
CONFIG = os.path.join(ROOT, "stores", "unity_ads.json")
API = "https://services.api.unity.com/ads/advertiser/public/v1"
KEY_ENV = "UNITY_ADS_KEY_JSON"
DEFAULTS = {
    "creatives_dir": "dist/creatives",
    # Имена файлов в creatives_dir и креативов/паков в Unity
    "video_file": "{prefix}_{concept}_{lang}_{format}.mp4",
    "endcard_file": "endcard_{lang}_{size}.png",
    "creative_name": "{prefix}_{concept}_{lang}_{format}{tag}",
    "endcard_name": "{prefix}_endcard_{kind}_{lang}{tag}",
    "pack_name": "{prefix}_{concept}_{lang}{tag}",
    "endcard": "pair",
    "campaigns": {},
}
# Пауза между запросами на запись: Unity принимает 1 креатив в секунду
WRITE_INTERVAL = 1.5
MAX_RETRIES = 6
PAGE = 100
DAILY_LIMIT = 10


def load_config():
    if not os.path.isfile(CONFIG):
        sys.exit(f"Нет {os.path.relpath(CONFIG, ROOT)} - конфига Unity Ads проекта (см. ua/README.md в FUN)")
    with open(CONFIG, encoding="utf-8") as fh:
        config = {**DEFAULTS, **json.load(fh)}
    for field in ("organization", "app", "prefix", "concepts", "languages"):
        if not config.get(field):
            sys.exit(f"{os.path.relpath(CONFIG, ROOT)}: не задано {field}")
    return config


class Api:
    def __init__(self, config):
        name = f"unity-ads:{config['organization']}"
        key = secrets_common.parse_json(secrets_common.require(name, KEY_ENV), name)
        if not key.get("keyId") or not key.get("secretKey"):
            sys.exit(f"{name}: в ключе нужны поля keyId и secretKey")
        token = base64.b64encode(f"{key['keyId']}:{key['secretKey']}".encode()).decode()
        self.session = requests.Session()
        self.session.headers["Authorization"] = f"Basic {token}"
        self.org_url = f"{API}/organizations/{config['organization']}"
        self.app_url = f"{self.org_url}/applications/{config['app']}"
        self.last_write = 0.0

    def request(self, method, url, **kwargs):
        for attempt in range(MAX_RETRIES + 1):
            if method != "GET":
                wait = self.last_write + WRITE_INTERVAL - time.time()
                if wait > 0:
                    time.sleep(wait)
                self.last_write = time.time()
            response = self.session.request(method, url, timeout=600, **kwargs)
            if response.status_code in (429, 500, 502, 503, 504) and attempt < MAX_RETRIES:
                delay = int(response.headers.get("retry-after") or 0) or 5 * 2 ** attempt
                print(f"   {response.status_code}, повтор через {delay} с")
                time.sleep(delay)
                continue
            if not response.ok:
                raise ApiError(method, url.replace(API, ""), response)
            return response.json() if response.text else None
        raise AssertionError("unreachable")

    def list_all(self, url):
        """Креативы отвечают {items, meta: {total}}, паки - {results, total}, кампании - {items}"""
        out = []
        offset = 0
        while True:
            page = self.request("GET", url, params={"offset": offset, "limit": PAGE})
            items = page.get("items", page.get("results", []))
            out.extend(items)
            total = (page.get("meta") or {}).get("total", page.get("total", len(out)))
            if len(out) >= total or not items:
                return out
            offset += PAGE


class ApiError(Exception):
    def __init__(self, method, path, response):
        self.status = response.status_code
        self.text = response.text
        super().__init__(f"{method} {path} -> {response.status_code}: {response.text[:500]}")

    @property
    def is_daily_limit(self):
        return "upload limit exceeded" in self.text.lower()


# ---------- креативы и паки ----------

def names(config, concept, lang, tag, fmt=""):
    values = {"prefix": config["prefix"], "concept": concept, "lang": lang, "tag": f"_{tag}" if tag else "",
              "format": fmt}
    return values


def creative_file(config, template, **values):
    path = os.path.join(ROOT, config["creatives_dir"], template.format(prefix=config["prefix"], **values))
    if not os.path.isfile(path):
        sys.exit(f"Нет файла {os.path.relpath(path, ROOT)} - сначала соберите креативы")
    return path


def endcard_parts(config, lang, kind):
    if kind == "square":
        return [("squareEndCardFile", "squareEndCard", creative_file(config, config["endcard_file"], lang=lang, size="800x800"))]
    return [
        ("portraitEndCardFile", "portraitEndCard", creative_file(config, config["endcard_file"], lang=lang, size="600x800")),
        ("landscapeEndCardFile", "landscapeEndCard", creative_file(config, config["endcard_file"], lang=lang, size="800x600")),
    ]


def ensure_creative(api, state, name, lang, parts, dry):
    """parts: [(поле файла, ключ в creativeInfo, путь)]"""
    existing = next((c for c in state["creatives"] if c["name"] == name), None)
    if existing:
        print(f"   креатив {name}: уже есть {existing['id']} ({existing['status']})")
        return existing["id"]
    if dry:
        print(f"   [dry] креатив {name} ({lang}): {' + '.join(os.path.basename(p[2]) for p in parts)}")
        return f"dry:{name}"
    info = {"name": name, "language": lang}
    for _, info_key, path in parts:
        info[info_key] = {"fileName": os.path.basename(path)}
    # creativeInfo - обычное поле (без имени файла) и обязательно первым: иначе Unity считает его файлом
    files = [("creativeInfo", (None, json.dumps(info), "application/json"))]
    handles = []
    try:
        for field, _, path in parts:
            handle = open(path, "rb")
            handles.append(handle)
            mime = "video/mp4" if path.endswith(".mp4") else "image/png"
            files.append((field, (os.path.basename(path), handle, mime)))
        creative = api.request("POST", f"{api.app_url}/creatives", files=files)
    finally:
        for handle in handles:
            handle.close()
    state["creatives"].append(creative)
    print(f"   креатив {name}: {creative['id']} ({creative.get('type')}, {creative.get('status')})")
    return creative["id"]


def ensure_pack(api, state, name, creative_ids, dry):
    existing = next((p for p in state["packs"] if p["name"] == name), None)
    if existing:
        if sorted(existing["creativeIds"]) != sorted(creative_ids):
            sys.exit(f"Пак «{name}» уже есть с другими креативами ({existing['id']}): запустите с --tag <новый>")
        print(f"   пак {name}: уже есть {existing['id']} ({existing.get('moderationStatus')})")
        return existing["id"]
    if dry:
        print(f"   [dry] пак {name}: {len(creative_ids)} креатива")
        return f"dry:{name}"
    pack = api.request("POST", f"{api.app_url}/creative-packs", json={"name": name, "creativeIds": creative_ids,
                                                                      "type": "video"})
    state["packs"].append(pack)
    print(f"   пак {name}: создан {pack['id']}")
    return pack["id"]


def limit_frees_at(state):
    """Когда освободится место под новый креатив: самый ранний из последних DAILY_LIMIT + 24 часа"""
    created = sorted(c["createdAt"] for c in state["creatives"] if c.get("createdAt"))[-DAILY_LIMIT:]
    if len(created) < DAILY_LIMIT:
        return None
    first = datetime.datetime.fromisoformat(created[0].replace("Z", "+00:00"))
    return (first + datetime.timedelta(days=1)).astimezone()


def selection(config, args):
    langs = args.lang.split(",") if args.lang else config["languages"]
    concepts = args.concept.split(",") if args.concept else config["concepts"]
    for value, allowed, what in ((langs, config["languages"], "языка"), (concepts, config["concepts"], "концепта")):
        unknown = [v for v in value if v not in allowed]
        if unknown:
            sys.exit(f"Нет {what} {', '.join(unknown)} в {os.path.relpath(CONFIG, ROOT)}: {', '.join(allowed)}")
    return langs, concepts


def resolve_campaign(config, value):
    return config["campaigns"].get(value, value)


def load_state(api):
    return {"creatives": api.list_all(f"{api.app_url}/creatives"),
            "packs": api.list_all(f"{api.app_url}/creative-packs")}


def cmd_upload(config, api, args):
    langs, concepts = selection(config, args)
    kind = args.endcard or config["endcard"]
    tag = args.tag
    state = load_state(api)
    try:
        for lang in langs:
            print(f"== {lang}: end card ({kind})")
            endcard_name = config["endcard_name"].format(prefix=config["prefix"], kind=kind, lang=lang,
                                                         tag=f"_{tag}" if tag else "")
            endcard_id = ensure_creative(api, state, endcard_name, lang, endcard_parts(config, lang, kind), args.dry_run)
            for concept in concepts:
                print(f"== {concept} {lang}")
                video_ids = []
                for fmt in ("portrait", "landscape"):
                    values = names(config, concept, lang, tag, fmt)
                    path = creative_file(config, config["video_file"], **{k: v for k, v in values.items() if k != "prefix"})
                    video_ids.append(ensure_creative(api, state, config["creative_name"].format(**values), lang,
                                                     [("videoFile", "video", path)], args.dry_run))
                ensure_pack(api, state, config["pack_name"].format(**names(config, concept, lang, tag)),
                            [*video_ids, endcard_id], args.dry_run)
    except ApiError as error:
        if not error.is_daily_limit:
            raise
        frees = limit_frees_at(state)
        when = frees.strftime("%d.%m %H:%M") if frees else "через сутки"
        print(f"== суточный лимит Unity: {DAILY_LIMIT} новых креативов за 24 часа. Повторите ту же команду после {when}")
        sys.exit(2)
    print("== готово. Креативы проходят обработку и модерацию: scripts/fun.sh ua/unity_ads status")


def cmd_assign(config, api, args):
    langs, concepts = selection(config, args)
    campaign = resolve_campaign(config, args.campaign)
    state = load_state(api)
    wanted = [config["pack_name"].format(**names(config, c, l, args.tag)) for l in langs for c in concepts]
    packs = {p["name"]: p for p in state["packs"]}
    missing = [n for n in wanted if n not in packs]
    if missing:
        sys.exit(f"Нет паков: {', '.join(missing)} - сначала upload")
    ids = [packs[n]["id"] for n in wanted]
    if args.dry_run:
        print(f"[dry] назначить на {campaign}: {', '.join(wanted)}")
        return
    result = api.request("PATCH", f"{api.app_url}/campaigns/{campaign}/assign-creative-pack",
                         json={"creativePackIds": ids})
    print(f"== кампания {campaign}: +{len(ids)} ({', '.join(wanted)}); всего паков {len(result['creativePackIds'])}")


def cmd_status(config, api, args):
    state = load_state(api)
    prefix = config["prefix"] + "_"
    for c in sorted((c for c in state["creatives"] if c["name"].startswith(prefix)), key=lambda c: c["name"]):
        print(f"{c['status']:<18} {str(c.get('type')):<16} {c['name']}  {c['id']}")
    names_by_id = {v: k for k, v in config["campaigns"].items()}
    for p in sorted((p for p in state["packs"] if p["name"].startswith(prefix)), key=lambda p: p["name"]):
        campaigns = ", ".join(names_by_id.get(c, c) for c in p.get("assignedCampaignIds") or []) or "-"
        print(f"pack {str(p.get('moderationStatus')):<13} {p['name']}  {p['id']}  кампании: {campaigns}")
    frees = limit_frees_at(state)
    if frees and frees > datetime.datetime.now().astimezone():
        print(f"\nСуточный лимит занят до {frees.strftime('%d.%m %H:%M')}")


def cmd_campaigns(config, api, args):
    names_by_id = {v: k for k, v in config["campaigns"].items()}
    # Список кампаний паки не отдаёт: считаем по assignedCampaignIds самих паков
    packs = {}
    for p in api.list_all(f"{api.app_url}/creative-packs"):
        for campaign_id in p.get("assignedCampaignIds") or []:
            packs[campaign_id] = packs.get(campaign_id, 0) + 1
    for c in api.list_all(f"{api.org_url}/campaigns"):
        if c.get("applicationId") != config["app"]:
            continue
        kind = c.get("optimizationType", "")
        if kind == "roas":
            kind = f"roas {c.get('roasType')} {c.get('postInstallWindow')}"
        alias = f" [{names_by_id[c['id']]}]" if c["id"] in names_by_id else ""
        print(f"{c['id']}  {'пауза ' if c.get('paused') else 'идёт  '} {kind:<22} паков {packs.get(c['id'], 0)}"
              f"  {c['name']}{alias}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    for name in ("upload", "assign"):
        p = sub.add_parser(name)
        if name == "assign":
            p.add_argument("campaign", help="ID кампании или имя из campaigns в конфиге")
        p.add_argument("--lang", help="языки через запятую (по умолчанию - все из конфига)")
        p.add_argument("--concept", help="концепты через запятую (по умолчанию - все)")
        p.add_argument("--tag", help="суффикс имён креативов и паков (после перерендера)")
        p.add_argument("--dry-run", action="store_true", help="только показать, без записи в Unity")
        if name == "upload":
            p.add_argument("--endcard", choices=["pair", "square"])
    sub.add_parser("status")
    sub.add_parser("campaigns")
    args = parser.parse_args()

    config = load_config()
    api = Api(config)
    {"upload": cmd_upload, "assign": cmd_assign, "status": cmd_status, "campaigns": cmd_campaigns}[args.command](
        config, api, args)


if __name__ == "__main__":
    main()
