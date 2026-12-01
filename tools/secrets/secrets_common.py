"""Секреты проектов на FUN: где лежат, как их читают инструменты. Правила - tools/secrets/README.md.

Секрет - то, что даёт права: ключи API сторов и рекламных сетей, ключ подписи и пароль к нему.
Где он лежит:
  - на маке - Связка ключей macOS, запись <сервис>:<область> (google-play:com.fun.game, android-keystore:com.fun.game);
  - в CI - переменная окружения из GitHub Secrets (имя - в манифесте проекта);
  - в файлах репозитория - никогда.
Порядок поиска одинаковый для всех инструментов: переменная окружения, потом Связка ключей.

Манифест проекта fun_secrets.json (в git, только имена, без значений):
  {
    "android-keystore:com.fun.game": {
      "env": "ANDROID_KEYSTORE_BASE64",   # переменная окружения (CI) и имя секрета в GitHub
      "binary": true,                       # файл: в Связке ключей и в переменной - base64
      "about": "ключ подписи (upload key)", # что это, откуда взять
      "used_by": "scripts/build.sh"
    },
    "rustore:com.fun.game": {
      "env": "RUSTORE_KEY_JSON",
      "github": ["RUSTORE_KEY_ID", "RUSTORE_PRIVATE_KEY"]   # имена в GitHub, если не совпадают с env ([] - не нужен в CI)
    }
  }

Значения секретов инструменты не печатают.
"""

import base64
import json
import os
import subprocess
import sys

ROOT = os.path.abspath(os.environ.get("FUN_PROJECT_ROOT") or os.getcwd())
MANIFEST = os.path.join(ROOT, "fun_secrets.json")


def load_manifest():
    """{имя: описание} из fun_secrets.json проекта (пустой, если файла нет)"""
    if not os.path.isfile(MANIFEST):
        return {}
    with open(MANIFEST, encoding="utf-8") as fh:
        return json.load(fh)


def keychain_get(name):
    """Значение записи Связки ключей или пустая строка. security печатает значение в hex, если в нём не только ASCII"""
    try:
        result = subprocess.run(["security", "find-generic-password", "-s", name, "-w"], capture_output=True, text=True)
    except FileNotFoundError:
        return ""
    value = result.stdout.rstrip("\n") if result.returncode == 0 else ""
    if value and all(c in "0123456789abcdef" for c in value) and len(value) % 2 == 0:
        try:
            decoded = bytes.fromhex(value).decode("utf-8")
        except ValueError:
            return value
        # security отдаёт hex, если в значении есть не-ASCII или управляющие символы (перевод строки в JSON);
        # значение из одних hex-символов без таких символов - само значение
        if any(ord(c) > 126 or ord(c) < 32 for c in decoded):
            return decoded
    return value


def keychain_set(name, value):
    """Записать (или заменить) запись Связки ключей. Значение уходит аргументом security: только на своём маке"""
    subprocess.run(["security", "add-generic-password", "-U", "-s", name, "-a", os.environ.get("USER", "fun"),
                    "-w", value], check=True, capture_output=True)


def keychain_delete(name):
    return subprocess.run(["security", "delete-generic-password", "-s", name], capture_output=True).returncode == 0


def keychain_has(name):
    try:
        return subprocess.run(["security", "find-generic-password", "-s", name], capture_output=True).returncode == 0
    except FileNotFoundError:
        return False


def get(name, env=None):
    """Значение секрета: переменная окружения env (или из манифеста), потом Связка ключей; пустая строка - нет.
    Бинарный секрет возвращается как есть - base64"""
    if env is None:
        env = load_manifest().get(name, {}).get("env")
    if env:
        value = os.environ.get(env, "").strip()
        if value:
            return value
    return keychain_get(name)


def get_bytes(name, env=None):
    """Бинарный секрет (файл): base64 из переменной или Связки ключей -> байты; b"" - нет"""
    value = get(name, env)
    return base64.b64decode("".join(value.split())) if value else b""


def require(name, env=None, hint=""):
    """get(), а если секрета нет - выход с подсказкой, как его положить"""
    value = get(name, env)
    if not value:
        where = f"переменной {env} или " if env else ""
        sys.exit(f"Нет секрета {name}: нет ни {where}записи в Связке ключей.\n"
                 f"Положить: scripts/fun.sh secrets/keys set {name}" + (f"\n{hint}" if hint else ""))
    return value


def parse_json(value, name):
    """Секрет-JSON: сам JSON или путь к файлу с ним (только из переменной окружения). Значение в ошибки не попадает"""
    if not value.lstrip().startswith("{"):
        path = os.path.expanduser(value)
        if len(path) > 1024 or not os.path.isfile(path):
            sys.exit(f"{name}: значение не JSON и не путь к существующему файлу (само значение не показываю)")
        with open(path, encoding="utf-8") as fh:
            value = fh.read()
    try:
        return json.loads(value)
    except ValueError:
        sys.exit(f"{name}: значение не разбирается как JSON (само значение не показываю)")


def legacy_file_warning(path, name):
    """Старый способ - файл с ключом в проекте: работает, но просит перенести в Связку ключей"""
    rel = os.path.relpath(path, ROOT)
    print(f"Внимание: ключ взят из файла {rel}. Перенесите его в Связку ключей и удалите файл:\n"
          f"  scripts/fun.sh secrets/keys set {name} --file {rel}", file=sys.stderr)
