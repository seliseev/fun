#!/usr/bin/env python3
"""Страница игры в RuStore: тексты, категории, возраст, иконка и скриншоты - сверка с локальными файлами и заливка.

В RuStore страница меняется только вместе с версией: всё заливается в черновик версии (если черновика нет -
он создаётся из активной версии), а игроки увидят изменения после модерации этого черновика. Сборку в черновик
и отправку на модерацию делает rs_release (он же сначала заливает страницу этим скриптом).
API работает, только когда у приложения уже есть активная версия: первую публикацию делают в консоли вручную.

Данные проекта - stores/rustore/:
  listing/ru-RU/title.txt              название, до 50 символов
  listing/ru-RU/short_description.txt  краткое описание, до 80
  listing/ru-RU/full_description.txt   полное описание, до 4000
  store.json                           {"appType": "GAMES", "categories": ["word", "puzzle"], "ageLegal": "0+",
                                        "icon": "<путь к PNG 512x512>", "screenshots": "<папка кадров>"}
Пути в store.json - от корня проекта (можно взять картинки Google Play). Кадры - <номер>_<имя>.png по порядку,
3-10 шт., одной ориентации, 9:16 или 16:9, стороны 320-3840 px, до 5 МБ. Иконка - PNG 512x512, до 3 МБ.
У RuStore один язык страницы (русский).

Сверка - с черновиком, если он есть, иначе с активной версией. Картинки сравниваются по sha256 скачанных
из RuStore файлов. Без --apply в RuStore ничего не меняется.

Ключ API и пакет - см. tools/store/rs_common.py в FUN.

Примеры:
  scripts/fun.sh store/rs_listing                       # сверка
  scripts/fun.sh store/rs_listing --apply               # залить отличающееся в черновик
  scripts/fun.sh store/rs_listing --apply --only texts  # только тексты (или icon, screenshots)
"""

import argparse
import glob
import os
import sys

from rs_common import (ROOT, STORE_DIR, RuStoreApi, get_package, load_key, load_store_config, sha256_bytes,
                       sha256_file)

LANGUAGE = "ru-RU"
PARTS = ("texts", "icon", "screenshots")
# Поле версии в API -> файл и лимит RuStore
TEXT_FIELDS = {
    "appName": ("title.txt", 50),
    "shortDescription": ("short_description.txt", 80),
    "fullDescription": ("full_description.txt", 4000),
}
# Поля страницы из store.json
CONFIG_FIELDS = ("appType", "categories", "ageLegal")
AGE_VALUES = ("0+", "6+", "12+", "16+", "18+")
ICON_SIZE = (512, 512)
ICON_MAX_BYTES = 3 * 1024 * 1024
SHOT_MAX_BYTES = 5 * 1024 * 1024
SHOT_SIDES = (320, 3840)
MIN_SHOTS = 3
MAX_SHOTS = 10


def normalize_text(text):
    return (text or "").replace("\r\n", "\n").strip()


def png_size(path):
    """(ширина, высота) по заголовку IHDR; None, если это не PNG"""
    with open(path, "rb") as fh:
        header = fh.read(24)
    if header[:8] != b"\x89PNG\r\n\x1a\n":
        return None
    return int.from_bytes(header[16:20], "big"), int.from_bytes(header[20:24], "big")


def project_path(path):
    return os.path.join(ROOT, path)


def load_texts(errors):
    folder = os.path.join(STORE_DIR, "listing", LANGUAGE)
    texts = {}
    for field, (name, limit) in TEXT_FIELDS.items():
        path = os.path.join(folder, name)
        if not os.path.isfile(path):
            errors.append(f"нет файла {os.path.relpath(path, ROOT)}")
            continue
        with open(path, encoding="utf-8") as fh:
            text = normalize_text(fh.read())
        if not text:
            errors.append(f"пустой {name}")
        elif len(text) > limit:
            errors.append(f"{name} - {len(text)} символов, RuStore принимает до {limit}")
        texts[field] = text
    return texts


def check_config(config, errors):
    fields = {field: config[field] for field in CONFIG_FIELDS if field in config}
    if fields.get("appType") not in (None, "GAMES", "MAIN"):
        errors.append("store.json: appType - GAMES или MAIN")
    if "categories" in fields and not (isinstance(fields["categories"], list) and 1 <= len(fields["categories"]) <= 2):
        errors.append("store.json: categories - список из 1-2 категорий (для игр: word, puzzle, casual, ...)")
    if fields.get("ageLegal") not in (None,) + AGE_VALUES:
        errors.append(f"store.json: ageLegal - одно из {', '.join(AGE_VALUES)}")
    return fields


def load_icon(config, errors):
    if not config.get("icon"):
        errors.append("store.json: нет icon")
        return None
    path = project_path(config["icon"])
    if not os.path.isfile(path):
        errors.append(f"иконка: нет файла {config['icon']}")
        return None
    size = png_size(path)
    if size != ICON_SIZE:
        errors.append(f"иконка {config['icon']}: нужен PNG 512x512" + (f", а она {size[0]}x{size[1]}" if size else ""))
    if os.path.getsize(path) > ICON_MAX_BYTES:
        errors.append(f"иконка {config['icon']}: больше 3 МБ")
    return path


def load_shots(config, errors):
    """(кадры по порядку, ориентация PORTRAIT/LANDSCAPE)"""
    if not config.get("screenshots"):
        errors.append("store.json: нет screenshots (папка кадров)")
        return [], None
    folder = project_path(config["screenshots"])
    files = glob.glob(os.path.join(folder, "[0-9]*_*.png"))
    shots = sorted(files, key=lambda path: int(os.path.basename(path).split("_", 1)[0]))
    if not MIN_SHOTS <= len(shots) <= MAX_SHOTS:
        errors.append(f"кадры {config['screenshots']}: {len(shots)} шт., RuStore принимает {MIN_SHOTS}-{MAX_SHOTS}")
    orientations = set()
    for path in shots:
        name = os.path.relpath(path, ROOT)
        size = png_size(path)
        if not size:
            errors.append(f"{name}: не PNG")
            continue
        width, height = size
        if width * 16 == height * 9:
            orientations.add("PORTRAIT")
        elif width * 9 == height * 16:
            orientations.add("LANDSCAPE")
        else:
            errors.append(f"{name}: {width}x{height}, нужно 9:16 или 16:9")
        if not all(SHOT_SIDES[0] <= side <= SHOT_SIDES[1] for side in size):
            errors.append(f"{name}: стороны должны быть {SHOT_SIDES[0]}-{SHOT_SIDES[1]} px")
        if os.path.getsize(path) > SHOT_MAX_BYTES:
            errors.append(f"{name}: больше 5 МБ")
    if len(orientations) > 1:
        errors.append(f"кадры {config['screenshots']}: разные ориентации, RuStore принимает одну")
    return shots, (orientations.pop() if len(orientations) == 1 else None)


def load_local(parts):
    """Локальные данные страницы; при ошибках - выход со списком"""
    errors = []
    config = load_store_config()
    local = {
        "texts": load_texts(errors) if "texts" in parts else None,
        "config": check_config(config, errors) if "texts" in parts else None,
        "icon": load_icon(config, errors) if "icon" in parts else None,
        "shots": None,
        "orientation": None,
    }
    if "screenshots" in parts:
        local["shots"], local["orientation"] = load_shots(config, errors)
    if errors:
        sys.exit("Не хватает данных для страницы в RuStore:\n  " + "\n  ".join(errors))
    return local


def get_remote_shots(api, version_id, version):
    """Кадры версии: [{id, fileUrl, ordinal}] (только телефонные SCREENSHOT)"""
    try:
        shots = api.list_screenshots(version_id)
    except RuntimeError:
        shots = [item for item in version.get("fileUids", []) if "SCREENSHOT" in str(item.get("type", ""))]
    return [shot for shot in shots if shot.get("type", "SCREENSHOT") == "SCREENSHOT"]


def remote_hash(api, url):
    return sha256_bytes(api.download(url)) if url else None


def diff_listing(api, version_id, local):
    """Что отличается от версии version_id: {texts: {поле: значение}, icon: bool, shots: bool}"""
    version = api.get_version(version_id) or {}
    diff = {"texts": {}, "icon": False, "shots": False, "remote_shots": []}

    if local["texts"] is not None:
        for field, text in local["texts"].items():
            if normalize_text(version.get(field)) != text:
                diff["texts"][field] = text
        for field, value in local["config"].items():
            remote = version.get(field)
            if field == "categories":
                remote = sorted(remote or [])
                value_cmp = sorted(value)
            else:
                value_cmp = value
            if remote != value_cmp:
                diff["texts"][field] = value

    if local["icon"]:
        diff["icon"] = remote_hash(api, version.get("iconUrl")) != sha256_file(local["icon"])

    if local["shots"] is not None:
        remote_shots = get_remote_shots(api, version_id, version)
        diff["remote_shots"] = remote_shots
        remote = [remote_hash(api, shot.get("fileUrl")) for shot in remote_shots]
        diff["shots"] = remote != [sha256_file(path) for path in local["shots"]]
    return diff


def print_diff(diff, local):
    if local["texts"] is not None:
        print("\nТексты и настройки:\n")
        fields = list(TEXT_FIELDS) + list(local["config"])
        for field in fields:
            name = TEXT_FIELDS[field][0] if field in TEXT_FIELDS else f"store.json {field}"
            print(("  ОТЛИЧАЕТСЯ " if field in diff["texts"] else "  совпадает  ") + name)
    if local["icon"]:
        print("\nИконка:\n\n  " + ("ОТЛИЧАЕТСЯ " if diff["icon"] else "совпадает  ") + os.path.relpath(local["icon"], ROOT))
    if local["shots"] is not None:
        print("\nСкриншоты:\n\n  " + ("ОТЛИЧАЕТСЯ " if diff["shots"] else "совпадает  ")
              + f"в RuStore {len(diff['remote_shots'])} шт., локально {len(local['shots'])}")


def count_changes(diff):
    return len(diff["texts"]) + int(diff["icon"]) + int(diff["shots"])


def apply_listing(api, version_id, local, diff):
    """Залить отличающееся в черновик version_id"""
    if diff["texts"]:
        api.update_draft(version_id, diff["texts"])
        print("  тексты     " + ", ".join(diff["texts"]))
    if diff["icon"]:
        api.upload_icon(version_id, local["icon"])
        print("  иконка     " + os.path.relpath(local["icon"], ROOT))
    if diff["shots"]:
        # Черновик мог быть создан только что: берём его текущие кадры, а не сравнённой версии
        for shot in get_remote_shots(api, version_id, api.get_version(version_id) or {}):
            if shot.get("id"):
                api.delete_screenshot(version_id, shot["id"])
        for ordinal, path in enumerate(local["shots"]):
            api.upload_screenshot(version_id, local["orientation"], ordinal, path)
        print(f"  скриншоты  {len(local['shots'])} шт.")


def sync_listing(api, parts, is_apply, version_id=None):
    """Сверить и (is_apply) залить страницу. version_id - черновик (rs_release), иначе найдём или создадим.
    Возвращает id черновика (или None без --apply и без черновика)."""
    local = load_local(parts)
    draft_id = version_id or api.find_draft()
    compare_id = draft_id or api.find_active()
    if not compare_id:
        sys.exit("У приложения нет ни черновика, ни активной версии: первую версию опубликуйте в RuStore Консоли")
    print("Сверка с " + ("черновиком" if draft_id else "активной версией") + f" {compare_id}")
    diff = diff_listing(api, compare_id, local)
    print_diff(diff, local)

    changes = count_changes(diff)
    if not changes:
        print("\nСтраница совпадает")
        return draft_id
    if not is_apply:
        print(f"\nОтличается {changes}. Залить в черновик: scripts/fun.sh store/rs_listing --apply")
        return draft_id
    if not draft_id:
        draft_id, _ = api.get_or_create_draft()
        print(f"\nСоздан черновик {draft_id}")
    print("\nЗаливаю в черновик:")
    apply_listing(api, draft_id, local, diff)
    return draft_id


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--apply", action="store_true", help="залить отличающееся в черновик (без флага - только сверка)")
    parser.add_argument("--only", choices=PARTS, help="только одна часть страницы (по умолчанию - всё)")
    parser.add_argument("--package", help="пакет приложения (по умолчанию - [android] package из game.project)")
    args = parser.parse_args()
    parts = [args.only] if args.only else list(PARTS)

    package = args.package or get_package()
    load_local(parts)  # ошибки в файлах - до запросов к RuStore
    api = RuStoreApi(package, load_key(package))
    print(f"Пакет {package}")
    draft_id = sync_listing(api, parts, args.apply)
    if args.apply and draft_id:
        print(f"\nИзменения в черновике {draft_id}. Игроки увидят их после модерации версии: "
              "scripts/fun.sh store/rs_release --apk <файл> --submit")


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as error:
        sys.exit(f"Ошибка RuStore API: {error}")
