#!/usr/bin/env python3
"""Версия игры в RuStore: APK в черновик версии, «Что нового», страница, отправка на модерацию, публикация.

Порядок (--apk):
  1. Черновик версии: если в нём уже есть сборка - он удаляется и создаётся заново (черновик всегда собирается
     из локальных файлов); новый черновик RuStore копирует поля активной версии.
  2. Страница - как rs_listing --apply (тексты, категории, иконка, скриншоты); --no-listing - пропустить.
  3. «Что нового» - stores/rustore/whatsnew/whatsnew-ru-RU (до 5000 символов), тип публикации.
  4. Загрузка APK (основной, без HMS).
  5. --submit - отправка на модерацию. После модерации версия публикуется сама (--publish-type INSTANTLY)
     или ждёт ручной публикации (MANUAL, по умолчанию): scripts/fun.sh store/rs_release --publish.

API работает, только когда у приложения уже есть активная версия: первую публикацию делают в консоли вручную.
versionCode новой сборки должен быть больше, чем у активной версии.
Ключ API и пакет - см. tools/store/rs_common.py в FUN.

Примеры:
  scripts/fun.sh store/rs_release --status                          # версии и их статусы
  scripts/fun.sh store/rs_release --apk dist/worldcode_rustore_release_1.3.0.apk            # черновик
  scripts/fun.sh store/rs_release --apk dist/worldcode_rustore_release_1.3.0.apk --submit   # + модерация
  scripts/fun.sh store/rs_release --publish                         # опубликовать прошедшую модерацию версию
"""

import argparse
import os
import sys

from rs_common import ROOT, STORE_DIR, RuStoreApi, get_package, load_key
from rs_listing import PARTS, load_local, normalize_text, sync_listing

WHATSNEW_FILE = os.path.join(STORE_DIR, "whatsnew", "whatsnew-ru-RU")
WHATSNEW_MAX = 5000
PUBLISH_TYPES = ("MANUAL", "INSTANTLY")
READY_STATUS = "READY_FOR_PUBLICATION"


def load_whatsnew():
    if not os.path.isfile(WHATSNEW_FILE):
        sys.exit(f"Нет {os.path.relpath(WHATSNEW_FILE, ROOT)}")
    with open(WHATSNEW_FILE, encoding="utf-8") as fh:
        text = normalize_text(fh.read())
    if not text or len(text) > WHATSNEW_MAX:
        sys.exit(f"{os.path.relpath(WHATSNEW_FILE, ROOT)}: нужно 1-{WHATSNEW_MAX} символов, сейчас {len(text)}")
    return text


def print_status(api):
    versions = api.list_versions()
    if not versions:
        print("Версий нет")
        return
    print(f"{'id':>10}  {'версия':<12} {'код':>6}  {'статус':<24} публикация")
    for version in versions:
        print(f"{version.get('versionId', ''):>10}  {str(version.get('versionName') or ''):<12} "
              f"{str(version.get('versionCode') or ''):>6}  {version.get('versionStatus', ''):<24} "
              f"{version.get('publishType') or ''}")


def publish(api):
    ready = [version for version in api.list_versions([READY_STATUS])]
    if not ready:
        sys.exit(f"Нет версий в статусе {READY_STATUS} (прошедших модерацию и ждущих ручной публикации)")
    for version in ready:
        api.publish(version["versionId"])
        print(f"Опубликована версия {version.get('versionName')} ({version['versionId']})")


def prepare_draft(api):
    """Черновик без сборки: существующий без APK или новый"""
    draft_id = api.find_draft()
    if draft_id:
        packages = (api.get_version(draft_id) or {}).get("packages") or []
        if not packages:
            print(f"Черновик {draft_id}")
            return draft_id
        print(f"В черновике {draft_id} уже есть сборка ({', '.join(str(p.get('fileName')) for p in packages)}) - "
              "удаляю и создаю заново")
        api.delete_draft(draft_id)
    draft_id = api.create_draft({})
    print(f"Создан черновик {draft_id}")
    return draft_id


def release(api, args):
    apk = os.path.abspath(args.apk)
    if not os.path.isfile(apk) or not apk.endswith(".apk"):
        sys.exit(f"Нет APK {args.apk}")
    whatsnew = load_whatsnew()
    if not args.no_listing:
        load_local(list(PARTS))  # ошибки в файлах страницы - до изменений в RuStore

    draft_id = prepare_draft(api)
    if not args.no_listing:
        sync_listing(api, list(PARTS), True, draft_id)
    api.update_draft(draft_id, {"whatsNew": whatsnew, "publishType": args.publish_type})
    print(f"\n«Что нового» и тип публикации {args.publish_type} записаны")

    print(f"Загружаю {os.path.relpath(apk, ROOT) if apk.startswith(ROOT) else apk} "
          f"({os.path.getsize(apk) // (1024 * 1024)} МБ)...")
    api.upload_apk(draft_id, apk)
    print("APK загружен")

    if not args.submit:
        print(f"\nЧерновик {draft_id} готов. Отправить на модерацию: тот же вызов с --submit или в RuStore Консоли")
        return
    api.commit(draft_id, args.priority)
    print(f"\nЧерновик {draft_id} отправлен на модерацию" + (
        ". После модерации опубликовать: scripts/fun.sh store/rs_release --publish"
        if args.publish_type == "MANUAL" else ", после неё опубликуется сам"))


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--apk", help="APK для новой версии")
    action.add_argument("--status", action="store_true", help="показать версии и их статусы")
    action.add_argument("--publish", action="store_true", help="опубликовать версии, ждущие ручной публикации")
    parser.add_argument("--submit", action="store_true", help="отправить черновик на модерацию")
    parser.add_argument("--publish-type", choices=PUBLISH_TYPES, default="MANUAL",
                        help="после модерации: MANUAL - ждать --publish (по умолчанию), INSTANTLY - сразу")
    parser.add_argument("--priority", type=int, choices=range(0, 6), default=0,
                        help="приоритет обновления 0-5 (5 - срочное), по умолчанию 0")
    parser.add_argument("--no-listing", action="store_true", help="не трогать страницу (тексты, картинки)")
    parser.add_argument("--package", help="пакет приложения (по умолчанию - [android] package из game.project)")
    args = parser.parse_args()

    package = args.package or get_package()
    api = RuStoreApi(package, load_key(package))
    print(f"Пакет {package}")
    if args.status:
        print_status(api)
    elif args.publish:
        publish(api)
    else:
        release(api, args)


if __name__ == "__main__":
    try:
        main()
    except RuntimeError as error:
        sys.exit(f"Ошибка RuStore API: {error}")
