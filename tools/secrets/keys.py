"""Секреты проекта: проверить, положить в Связку ключей, выдать файлом сборке, переложить в GitHub Secrets.

  scripts/fun.sh secrets/keys check                    что есть и чего нет (по fun_secrets.json), без значений
  scripts/fun.sh secrets/keys set <имя>                ввести значение (скрыто) и положить в Связку ключей
  scripts/fun.sh secrets/keys set <имя> --file <путь>  взять из файла (бинарный - сохранится в base64)
  scripts/fun.sh secrets/keys file <имя> <путь>        записать значение в файл (0600) - для сборки; бинарный декодируется
  scripts/fun.sh secrets/keys ci-sync [имя ...]        переложить секреты из Связки ключей в GitHub Secrets (gh)
  scripts/fun.sh secrets/keys delete <имя>             удалить из Связки ключей

Имена и переменные - в fun_secrets.json проекта; правила - tools/secrets/README.md в FUN.
Значения никогда не печатаются.
"""

import argparse
import base64
import getpass
import os
import subprocess
import sys

from secrets_common import (MANIFEST, ROOT, get, get_bytes, keychain_delete, keychain_has, keychain_set,
                            load_manifest)


def describe(name, meta):
    return meta.get("about", "") + (f" ({meta['used_by']})" if meta.get("used_by") else "")


def gh_secret_names():
    """Имена секретов репозитория в GitHub или None, если gh недоступен"""
    try:
        result = subprocess.run(["gh", "secret", "list", "--json", "name", "--jq", ".[].name"], cwd=ROOT,
                                capture_output=True, text=True)
    except FileNotFoundError:
        return None
    return set(result.stdout.split()) if result.returncode == 0 else None


def cmd_check(args):
    manifest = load_manifest()
    if not manifest:
        sys.exit(f"Нет {os.path.relpath(MANIFEST, ROOT)} - манифеста секретов проекта (см. tools/secrets/README.md в FUN)")
    gh = gh_secret_names()
    missing = 0
    for name, meta in manifest.items():
        env = meta.get("env")
        local = keychain_has(name)
        in_env = bool(env and os.environ.get(env))
        github = meta.get("github", [env] if env else [])
        ci = "-" if not github else "?" if gh is None else ("да" if all(g in gh for g in github) else "НЕТ")
        if not (local or in_env):
            missing += 1
        print(f"{'ок ' if local or in_env else 'НЕТ'}  {name}")
        print(f"     Связка ключей: {'да' if local else 'нет'}   переменная {env or '-'}: {'да' if in_env else 'нет'}"
              f"   GitHub Secrets: {ci}")
        if meta.get("about"):
            print(f"     {describe(name, meta)}")
    if gh is None:
        print("\nGitHub Secrets не проверены: нет gh или нет доступа к репозиторию")
    sys.exit(1 if missing else 0)


def cmd_set(args):
    meta = load_manifest().get(args.name, {})
    if args.file:
        with open(args.file, "rb") as fh:
            data = fh.read()
        value = base64.b64encode(data).decode() if meta.get("binary") else data.decode("utf-8").strip()
    elif meta.get("binary"):
        sys.exit(f"{args.name} - файл: передайте --file <путь>")
    elif sys.stdin.isatty():
        value = getpass.getpass(f"{args.name}: ").strip()
    else:
        value = sys.stdin.read().strip()
    if not value:
        sys.exit("Пустое значение - ничего не записано")
    keychain_set(args.name, value)
    print(f"{args.name}: записано в Связку ключей" + ("" if meta else " (в fun_secrets.json такого имени нет)"))


def cmd_file(args):
    meta = load_manifest().get(args.name, {})
    data = get_bytes(args.name) if meta.get("binary") else get(args.name).encode("utf-8")
    if not data:
        env = meta.get("env")
        sys.exit(f"Нет секрета {args.name}: ни переменной {env or '-'}, ни записи в Связке ключей "
                 f"(scripts/fun.sh secrets/keys set {args.name})")
    fd = os.open(args.path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "wb") as fh:
        fh.write(data)


def cmd_ci_sync(args):
    manifest = load_manifest()
    names = args.names or [n for n, m in manifest.items() if m.get("env") and m.get("github", [m["env"]])]
    for name in names:
        meta = manifest.get(name, {})
        env = meta.get("env")
        if not env:
            sys.exit(f"{name}: в fun_secrets.json нет env - не знаю имя секрета в GitHub")
        if meta.get("github", [env]) != [env]:
            print(f"{name}: в GitHub лежит как {', '.join(meta['github'])} - перенесите вручную (gh secret set)")
            continue
        value = get(name)
        if not value:
            sys.exit(f"{name}: нет значения ни в {env}, ни в Связке ключей")
        subprocess.run(["gh", "secret", "set", env], input=value, text=True, cwd=ROOT, check=True,
                       capture_output=True)
        print(f"{name} -> GitHub Secrets {env}")


def cmd_delete(args):
    print(f"{args.name}: {'удалено' if keychain_delete(args.name) else 'в Связке ключей нет'}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("check").set_defaults(func=cmd_check)
    p = sub.add_parser("set")
    p.add_argument("name")
    p.add_argument("--file")
    p.set_defaults(func=cmd_set)
    p = sub.add_parser("file")
    p.add_argument("name")
    p.add_argument("path")
    p.set_defaults(func=cmd_file)
    p = sub.add_parser("ci-sync")
    p.add_argument("names", nargs="*")
    p.set_defaults(func=cmd_ci_sync)
    p = sub.add_parser("delete")
    p.add_argument("name")
    p.set_defaults(func=cmd_delete)
    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
