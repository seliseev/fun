"""Поставить навыки FUN для Claude Code в проект: tools/skills/<навык>/ -> <проект>/.claude/skills/<навык>/.

  scripts/fun.sh skills/install            все навыки этой версии FUN
  scripts/fun.sh skills/install secrets    только указанные
  scripts/fun.sh skills/install --check    только сверка: какие навыки устарели или отсутствуют

Навыки в проекте - копии: не править их там, а менять в FUN (tools/skills/) и ставить заново после
обновления версии FUN. В начало SKILL.md копии дописывается пометка об источнике.
"""

import argparse
import os
import shutil
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.abspath(os.environ.get("FUN_PROJECT_ROOT") or os.getcwd())
TARGET = os.path.join(ROOT, ".claude", "skills")
MARK = "<!-- Копия навыка из FUN (tools/skills/{name}). Не править здесь: scripts/fun.sh skills/install -->\n"


def available():
    return sorted(n for n in os.listdir(HERE) if os.path.isfile(os.path.join(HERE, n, "SKILL.md")))


def rendered(name):
    """Файлы навыка для проекта: {относительный путь: содержимое}"""
    files = {}
    src = os.path.join(HERE, name)
    for base, _, names in os.walk(src):
        for file_name in names:
            path = os.path.join(base, file_name)
            rel = os.path.relpath(path, src)
            with open(path, "rb") as fh:
                data = fh.read()
            if rel == "SKILL.md":
                # Пометка - после frontmatter, чтобы Claude Code читал заголовок навыка
                text = data.decode("utf-8")
                end = text.find("\n---", 3)
                cut = text.index("\n", end + 1) + 1 if text.startswith("---") and end > 0 else 0
                data = (text[:cut] + MARK.format(name=name) + text[cut:]).encode("utf-8")
            files[rel] = data
    return files


def is_current(name):
    for rel, data in rendered(name).items():
        path = os.path.join(TARGET, name, rel)
        if not os.path.isfile(path):
            return False
        with open(path, "rb") as fh:
            if fh.read() != data:
                return False
    return True


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("names", nargs="*", help="навыки (по умолчанию - все)")
    parser.add_argument("--check", action="store_true", help="только сверка")
    args = parser.parse_args()

    names = args.names or available()
    unknown = [n for n in names if n not in available()]
    if unknown:
        sys.exit(f"Нет навыков: {', '.join(unknown)}. Есть: {', '.join(available())}")

    stale = 0
    for name in names:
        if is_current(name):
            print(f"  актуален  {name}")
            continue
        stale += 1
        if args.check:
            print(f"  УСТАРЕЛ   {name}")
            continue
        dst = os.path.join(TARGET, name)
        shutil.rmtree(dst, ignore_errors=True)
        for rel, data in rendered(name).items():
            path = os.path.join(dst, rel)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "wb") as fh:
                fh.write(data)
        print(f"  поставлен {name} -> {os.path.relpath(dst, ROOT)}")
    if args.check and stale:
        sys.exit(1)


if __name__ == "__main__":
    main()
