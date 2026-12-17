"""Общее для инструментов fonts/*: корень проекта и Python-окружение с нужными пакетами.

Пакеты (fontTools, skia-pathops, numpy, pillow) ставятся один раз в общий venv ~/.cache/fun/fonts-venv
(FUN_FONTS_VENV - другой путь); если в текущем python3 их нет, инструмент перезапускает себя этим venv.
"""

import os
import subprocess
import sys

ROOT = os.path.abspath(os.environ.get("FUN_PROJECT_ROOT") or os.getcwd())
VENV = os.path.expanduser(os.environ.get("FUN_FONTS_VENV") or "~/.cache/fun/fonts-venv")
PACKAGES = ["fonttools", "skia-pathops", "numpy", "pillow"]


def ensure_packages(*modules):
    """Импортирует modules; если чего-то нет - создаёт venv, ставит PACKAGES и перезапускает скрипт в нём."""
    try:
        for name in modules:
            __import__(name)
        return
    except ImportError:
        pass
    python = os.path.join(VENV, "bin", "python")
    if os.path.realpath(sys.prefix) != os.path.realpath(VENV):
        if not os.path.isfile(python):
            subprocess.check_call([sys.executable, "-m", "venv", VENV])
        os.execv(python, [python, *sys.argv])
    # Уже в venv, но пакетов нет: ставим и перезапускаемся один раз
    if os.environ.get("FUN_FONTS_INSTALLED"):
        sys.exit(f"В {VENV} не импортируются {', '.join(modules)}: удали папку и запусти снова")
    print(f"Ставлю {', '.join(PACKAGES)} в {VENV} (один раз)…", file=sys.stderr)
    subprocess.check_call([python, "-m", "pip", "install", "-q", "--disable-pip-version-check", *PACKAGES])
    os.environ["FUN_FONTS_INSTALLED"] = "1"
    os.execv(python, [python, *sys.argv])


def rel(path):
    """Путь от корня проекта (файлы вне проекта - как есть)"""
    r = os.path.relpath(path, ROOT)
    return path if r.startswith("..") else r
