#!/usr/bin/env python3
"""Собирает каталог «Магазина» catalog.tar.zst из recipes/apps. Вызывает ci/apps.sh, подписывает тоже он.

ci/catalog.py <папка с пакетами> <файл каталога>

В архиве: catalog.json и снимки для окна магазина, index, packages и serial для службы ams-store.
Описание программы лежит рядом с её рецептом, в store/app.json, снимки там же: *.png.
"""
import io
import json
import os
import re
import subprocess
import sys
import tarfile
import time
import tomllib
from pathlib import Path

root = Path(__file__).resolve().parent.parent
repo, target = map(Path, sys.argv[1:])


def fail(text):
    sys.exit(f"ОШИБКА: {text}")


def dep_name(dep):
    return re.split("[<>=]", dep)[0]


recipes = {}
for path in sorted(root.glob("recipes/*/*/recipe.toml")):
    package = tomllib.loads(path.read_text("utf-8"))["package"]
    recipes[package["name"]] = package | {"dir": path.parent, "store": path.parent.parent.name == "apps"}

# Всё, что есть на любом компьютере с AMS: список из ams-install и зависимости.
installer = (root / "recipes/base/ams-installer/files/ams-install").read_text("utf-8")
queue = re.search(r"^packages=\((.*?)\)", installer, re.S | re.M)[1].split()
system = set()
while queue:
    name = dep_name(queue.pop())
    if name in system:
        continue
    system.add(name)
    queue += recipes[name].get("depends", [])

def archive_of(name):
    package = recipes[name]
    return next(iter(repo.glob(f"{name}-{package['version']}-{package['release']}-*.pkg.tar.zst")), None)


def libraries(name, found):
    """Пакеты магазина, которые придут вместе с программой."""
    for dep in map(dep_name, recipes[name].get("depends", [])):
        if dep not in system and dep not in found:
            found.add(dep)
            libraries(dep, found)
    return found


files = {}
apps, index, packages = [], [], []
for name, package in recipes.items():
    if not package["store"]:
        continue
    version = f"{package['version']}-{package['release']}"
    # Окно магазина сравнивает версии по числам.
    if not re.fullmatch(r"\d+(\.\d+)*-\d+", version):
        fail(f"{name}: версия {version} должна состоять из чисел и точек")
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,63}", name):
        fail(f"{name}: в имени можно только a-z, 0-9 и дефис")
    needs = None
    for dep in package.get("depends", []):
        if match := re.fullmatch(r"ams-release>=(\d+(\.\d+)*)", dep):
            needs = match[1]
        elif dep_name(dep) not in system and not recipes.get(dep_name(dep), {}).get("store"):
            fail(f"{name}: {dep} нет в установленной AMS, перенеси рецепт в recipes/apps или добавь пакет в ams-install")
    if needs is None:
        fail(f"{name}: в depends нужна строка ams-release>=<версия AMS, для которой собрана программа>")
    if archive_of(name) is None:
        fail(f"{name}: пакет {version} не собран")
    packages.append(name)
    store = package["dir"] / "store"
    # Библиотека для других программ: в базе есть, в окне не видна.
    if not (store / "app.json").exists():
        continue
    app = json.loads((store / "app.json").read_text("utf-8"))
    extra = app.keys() - {"name", "summary", "description", "news", "icon"}
    if extra or not all(isinstance(app.get(key), str) and app[key] for key in ("name", "summary", "description", "news", "icon")):
        fail(f"{name}: в app.json нужны строки name, summary, description, news и icon, лишнее: {', '.join(extra) or 'нет'}")
    if not re.fullmatch(r"[MmLlHhVvCcSsQqTtAaZz0-9 .,-]+", app["icon"]):
        fail(f"{name}: icon это путь SVG на поле 24 на 24, например M4 11l8-7 8 7")
    shots = []
    for shot in sorted(store.glob("*.png")):
        files[f"{name}/{shot.name}"] = shot.read_bytes()
        shots.append(f"{name}/{shot.name}")
    download = size = 0
    for archive in map(archive_of, [name, *libraries(name, set())]):
        if archive is None:
            fail(f"{name}: не собраны библиотеки программы")
        info = subprocess.run(["bsdtar", "-xOf", archive, ".PKGINFO"], check=True, capture_output=True, text=True).stdout
        size += int(re.search(r"^size = (\d+)$", info, re.M)[1])
        download += archive.stat().st_size
    apps.append({"id": name, **app, "version": version, "needs": needs, "download": download, "size": size, "shots": shots})
    index.append(f"{name} {version} {needs}\n")

apps.sort(key=lambda app: app["name"])
serial = int(os.environ.get("SOURCE_DATE_EPOCH", time.time()))
files["catalog.json"] = json.dumps({"apps": apps}, ensure_ascii=False, indent=1).encode()
files["index"] = "".join(index).encode()
files["packages"] = "".join(f"{name}\n" for name in packages).encode()
files["serial"] = f"{serial}\n".encode()

buffer = io.BytesIO()
with tarfile.open(fileobj=buffer, mode="w", format=tarfile.USTAR_FORMAT) as tar:
    for name in sorted({str(Path(path).parent) for path in files} - {"."}):
        entry = tarfile.TarInfo(name)
        entry.type, entry.mode, entry.mtime = tarfile.DIRTYPE, 0o755, serial
        tar.addfile(entry)
    for name, data in sorted(files.items()):
        entry = tarfile.TarInfo(name)
        entry.size, entry.mode, entry.mtime = len(data), 0o644, serial
        tar.addfile(entry, io.BytesIO(data))
subprocess.run(["zstd", "-q", "-f", "-19", "-o", target], input=buffer.getvalue(), check=True)
print(f"каталог: программ {len(apps)}, {target.stat().st_size} байт")
