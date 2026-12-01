"""Общее для скриптов RuStore (rs_*.py): пакет, ключ API, токен, запросы к RuStore Public API, черновик версии.

Запуск - из корня проекта игры через обёртку: scripts/fun.sh store/<скрипт> (см. tools/README.md в FUN).
Пакет - [android] package из overlay stores/rustore.project (если стор собирается под своим пакетом),
иначе из game.project; у скриптов можно переопределить через --package.
Документация API: https://www.rustore.ru/help/work-with-rustore-api/

Ключ API создаёт владелец или администратор в RuStore Консоли: Компания (или приложение) → API RuStore →
Создать ключ, с доступом к приложению и методам публикации. Консоль один раз показывает приватный ключ
(base64, PKCS#8) и даёт ID ключа. Скрипты ищут ключ по порядку:
  1. переменные RUSTORE_KEY_ID и RUSTORE_PRIVATE_KEY (так в CI);
  2. переменная RUSTORE_KEY_JSON - путь к JSON или сам JSON {"keyId": "...", "privateKey": "..."};
  3. файл rustore-keys.json в корне проекта (держать в .gitignore);
  4. Связка ключей macOS, запись rustore:<пакет> с тем же JSON. Положить один раз:
       security add-generic-password -U -s "rustore:<пакет>" -a "$USER" \\
         -w '{"keyId": "<ID ключа>", "privateKey": "<приватный ключ>"}'
Ключ скрипты не печатают.

Хост API - public-api-m.rustore.ru (RUSTORE_API_HOST - другой). Его сертификат выдан Russian Trusted Sub CA,
которого нет в системных хранилищах: сертификаты Минцифры лежат рядом (certs/russian_trusted_ca.pem) и
добавляются к стандартным только для запросов к RuStore.

Зависимости: python3 + requests, подпись - системный openssl.
"""

import base64
import configparser
import datetime
import hashlib
import json
import os
import subprocess
import sys
import tempfile
import textwrap
import time

import requests

# Корень проекта игры: FUN_PROJECT_ROOT (ставит scripts/fun.sh) или текущая папка
ROOT = os.path.abspath(os.environ.get("FUN_PROJECT_ROOT") or os.getcwd())
STORE_DIR = os.path.join(ROOT, "stores", "rustore")
HOST = os.environ.get("RUSTORE_API_HOST", "https://public-api-m.rustore.ru").rstrip("/")
KEY_FILE = os.path.join(ROOT, "rustore-keys.json")
CA_FILE = os.path.join(os.path.dirname(os.path.abspath(__file__)), "certs", "russian_trusted_ca.pem")
# Токен живёт 900 с - обновляем заранее
TOKEN_REFRESH_SECONDS = 600


def get_package():
    """[android] package сборки RuStore: из overlay stores/rustore.project, если он задаёт свой пакет,
    иначе из game.project"""
    if not os.path.isfile(os.path.join(ROOT, "game.project")):
        sys.exit(f"Нет game.project в {ROOT}: запускайте из корня проекта (scripts/fun.sh)")
    for name in (os.path.join("stores", "rustore.project"), "game.project"):
        path = os.path.join(ROOT, name)
        if not os.path.isfile(path):
            continue
        config = configparser.ConfigParser(strict=False, interpolation=None, inline_comment_prefixes=None)
        config.read(path, encoding="utf-8")
        package = config.get("android", "package", fallback="").strip()
        if package:
            return package
    sys.exit("Нет [android] package ни в stores/rustore.project, ни в game.project")


def load_keychain_value(service):
    """Значение из Связки ключей macOS или пустая строка. security печатает пароль в hex, если в нем не только ASCII."""
    try:
        result = subprocess.run(["security", "find-generic-password", "-s", service, "-w"],
                                capture_output=True, text=True)
    except FileNotFoundError:
        return ""
    value = result.stdout.strip() if result.returncode == 0 else ""
    if value and not value.startswith("{"):
        try:
            value = bytes.fromhex(value).decode("utf-8")
        except ValueError:
            pass
    return value


def load_key(package):
    """{"keyId", "privateKey"}"""
    key_id = os.environ.get("RUSTORE_KEY_ID", "").strip()
    private_key = os.environ.get("RUSTORE_PRIVATE_KEY", "").strip()
    if key_id and private_key:
        return {"keyId": key_id, "privateKey": private_key}

    value = os.environ.get("RUSTORE_KEY_JSON", "").strip()
    if not value and os.path.isfile(KEY_FILE):
        value = KEY_FILE
    service = f"rustore:{package}"
    if not value:
        value = load_keychain_value(service)
    if not value:
        sys.exit("Нет ключа RuStore API: ни RUSTORE_KEY_ID + RUSTORE_PRIVATE_KEY, ни RUSTORE_KEY_JSON, "
                 f"ни {os.path.relpath(KEY_FILE, ROOT)}, ни записи {service} в Связке ключей "
                 "(см. tools/store/rs_common.py в FUN)")
    if not value.startswith("{"):
        with open(os.path.expanduser(value), encoding="utf-8") as fh:
            value = fh.read()
    key = json.loads(value)
    if not key.get("keyId") or not key.get("privateKey"):
        sys.exit("В ключе RuStore нужны поля keyId и privateKey")
    return {"keyId": str(key["keyId"]).strip(), "privateKey": key["privateKey"].strip()}


def sign(private_key, message):
    """SHA512withRSA (PKCS#1 v1.5) системным openssl; ключ - base64 PKCS#8 из консоли (или PEM)"""
    if "BEGIN" in private_key:
        pem = private_key
    else:
        body = "".join(private_key.split())
        pem = "-----BEGIN PRIVATE KEY-----\n" + "\n".join(textwrap.wrap(body, 64)) + "\n-----END PRIVATE KEY-----\n"
    fd, key_path = tempfile.mkstemp(suffix=".pem")
    try:
        os.chmod(key_path, 0o600)
        with os.fdopen(fd, "w") as fh:
            fh.write(pem)
        result = subprocess.run(["openssl", "dgst", "-sha512", "-sign", key_path], input=message.encode(),
                                capture_output=True)
    finally:
        os.remove(key_path)
    if result.returncode != 0:
        sys.exit("Не удалось подписать запрос ключом RuStore (неверный формат приватного ключа?)")
    return base64.b64encode(result.stdout).decode()


def get_ca_bundle():
    """Стандартные корневые сертификаты (certifi из requests) + сертификаты Минцифры"""
    path = os.path.join(tempfile.gettempdir(), "fun_rustore_ca.pem")
    with open(requests.certs.where(), encoding="utf-8") as fh:
        bundle = fh.read()
    with open(CA_FILE, encoding="utf-8") as fh:
        bundle += "\n" + fh.read()
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(bundle)
    return path


class RuStoreApi:
    """Запросы к RuStore Public API. Ответ - конверт {code, message, body}; возвращается body."""

    def __init__(self, package, key):
        self.package = package
        self.key = key
        self.session = requests.Session()
        self.session.verify = get_ca_bundle()
        self.token_time = 0
        self.app_base = f"/public/v1/application/{package}"

    def authorize(self):
        timestamp = datetime.datetime.now(datetime.timezone.utc).isoformat(timespec="milliseconds")
        body = {
            "keyId": self.key["keyId"],
            "timestamp": timestamp,
            "signature": sign(self.key["privateKey"], self.key["keyId"] + timestamp),
        }
        response = self.session.post(HOST + "/public/auth/", json=body, timeout=30)
        if response.status_code != 200:
            sys.exit(f"Не удалось получить токен RuStore: {response.status_code} {response.text}")
        self.session.headers["Public-Token"] = response.json()["body"]["jwe"]
        self.token_time = time.time()

    def request(self, method, path, **kwargs):
        if time.time() - self.token_time > TOKEN_REFRESH_SECONDS:
            self.authorize()
        response = self.session.request(method, HOST + path, timeout=kwargs.pop("timeout", 60), **kwargs)
        if response.status_code >= 400:
            raise RuntimeError(f"{method} {path}: {response.status_code} {response.text}")
        if not response.text:
            return None
        data = response.json()
        if isinstance(data, dict) and data.get("code") not in (None, "OK"):
            raise RuntimeError(f"{method} {path}: {data.get('code')} {data.get('message')}")
        return data.get("body") if isinstance(data, dict) else data

    def upload(self, path, file_path, params=None):
        with open(file_path, "rb") as fh:
            return self.request("POST", path, params=params, timeout=600,
                                files={"file": (os.path.basename(file_path), fh)})

    def download(self, url):
        response = self.session.get(url, timeout=120)
        response.raise_for_status()
        return response.content

    # --- версии

    def list_versions(self, statuses=None):
        params = {"size": 100, "page": 0}
        if statuses:
            params["versionStatuses"] = ",".join(statuses)
        versions = []
        while True:
            body = self.request("GET", f"{self.app_base}/version", params=params) or {}
            versions += body.get("content", [])
            if params["page"] + 1 >= body.get("totalPages", 0):
                return versions
            params["page"] += 1

    def get_version(self, version_id):
        return self.request("GET", f"/public/v2/application/{self.package}/version/{version_id}")

    def create_draft(self, fields):
        return self.request("POST", f"{self.app_base}/version", json=fields)

    def update_draft(self, version_id, fields):
        self.request("PATCH", f"/public/v2/application/{self.package}/version/{version_id}", json=fields)

    def delete_draft(self, version_id):
        self.request("DELETE", f"{self.app_base}/version/{version_id}")

    def find_draft(self):
        drafts = self.list_versions(["DRAFT"])
        return drafts[0]["versionId"] if drafts else None

    def find_active(self):
        active = self.list_versions(["ACTIVE"])
        return active[0]["versionId"] if active else None

    def get_or_create_draft(self, fields=None):
        """(versionId, создан ли новый). Новый черновик копирует поля активной версии."""
        version_id = self.find_draft()
        if version_id:
            return version_id, False
        return self.create_draft(fields or {}), True

    # --- файлы черновика

    def upload_apk(self, version_id, apk_path):
        return self.upload(f"{self.app_base}/version/{version_id}/apk", apk_path,
                           params={"isMainApk": "true", "servicesType": "Unknown"})

    def upload_icon(self, version_id, path):
        return self.upload(f"{self.app_base}/version/{version_id}/image/icon", path)

    def list_screenshots(self, version_id):
        base = f"/public/v2/application/{self.package}/version/{version_id}/image/screenshot"
        params = {"size": 100, "page": 0}
        shots = []
        while True:
            body = self.request("GET", base, params=params) or {}
            shots += body.get("content", [])
            if params["page"] + 1 >= body.get("totalPages", 0):
                return sorted(shots, key=lambda shot: (shot.get("type", ""), shot.get("ordinal", 0)))
            params["page"] += 1

    def delete_screenshot(self, version_id, screenshot_id):
        self.request("DELETE", f"/public/v2/application/{self.package}/version/{version_id}/image/screenshot/{screenshot_id}")

    def upload_screenshot(self, version_id, orientation, ordinal, path, shot_type="SCREENSHOT"):
        return self.upload(f"/public/v2/application/{self.package}/version/{version_id}/image/screenshot/"
                           f"{orientation}/{ordinal}/{shot_type}", path)

    # --- модерация и публикация

    def commit(self, version_id, priority=0):
        self.request("POST", f"{self.app_base}/version/{version_id}/commit", params={"priorityUpdate": priority})

    def publish(self, version_id):
        self.request("POST", f"{self.app_base}/version/{version_id}/publish")

    # --- приложение и каталог товаров

    def get_app_id(self):
        body = self.request("GET", "/public/v1/application", params={"appPackage": self.package, "pageSize": 10}) or {}
        for app in body.get("content", []):
            if app.get("packageName") == self.package:
                return app["appId"]
        sys.exit(f"Приложение {self.package} не найдено в RuStore Консоли (или у ключа нет к нему доступа)")

    def list_catalog(self, app_id, product_type):
        """Товары каталога: body = {totalElementsCount, elementsCount, elements[], continuationToken}.
        continuationToken приходит и на последней странице - останавливаемся по totalElementsCount / пустой странице."""
        params = {"productType": product_type, "limit": 500}
        products = []
        while True:
            body = self.request("GET", f"/public/applications/{app_id}/catalog/products", params=params) or {}
            page = body.get("elements") or []
            products += page
            token = body.get("continuationToken")
            if not page or not token or len(products) >= body.get("totalElementsCount", 0):
                return products
            params["continuationToken"] = token


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def sha256_file(path):
    with open(path, "rb") as fh:
        return sha256_bytes(fh.read())


def load_store_config():
    """stores/rustore/store.json: настройки страницы, которых нет в текстах (категории, возраст, пути картинок)"""
    path = os.path.join(STORE_DIR, "store.json")
    if not os.path.isfile(path):
        sys.exit(f"Нет {os.path.relpath(path, ROOT)} (см. store/README.md в FUN, раздел RuStore)")
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)
