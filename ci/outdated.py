#!/usr/bin/env python3
"""Показывает, какие программы AMS отстали от свежих версий: ci/outdated.py

Свежие версии берутся из баз Arch Linux: там почти все наши программы под теми же именами, и обновляют их быстро.
Сами пакеты Arch не используются. По базе уязвимостей Debian отмечаются те, где отставание опасно: их обновлять первыми.
Код возврата 1, если есть опасные.
"""
import concurrent.futures
import gzip
import io
import json
import re
import subprocess
import sys
import tarfile
import tomllib
import urllib.request
from pathlib import Path

MIRROR = "https://geo.mirror.pkgbuild.com/{0}/os/x86_64/{0}.db"
# Имя у нас: имя в Arch.
NAMES = {
    "dejavu-fonts": "ttf-dejavu",
    "gcc-libs": "libgcc",
    "libe2p": "e2fsprogs",
    "xkbcomp": "xorg-xkbcomp",
    "xwayland": "xorg-xwayland",
}
CVES = "https://security-tracker.debian.org/tracker/data/json"
# Имя у нас: имя исходного пакета в Debian.
DEBIAN = {
    "glib2": "glib2.0",
    "gnupg": "gnupg2",
    "gnutls": "gnutls28",
    "libcap": "libcap2",
    "libpng": "libpng1.6",
    "libtasn1": "libtasn1-6",
    "libusb": "libusb-1.0",
    "libxfont2": "libxfont",
    "lua": "lua5.4",
    "python": "python3.14",
    "xz": "xz-utils",
    "zstd": "libzstd",
}
# Ветки с долгой поддержкой: исправления выходят в них самих, поэтому и сравнивать надо с ними.
LTS = {"openssl": ("https://github.com/openssl/openssl.git", "openssl-3.5.")}
# Свои пакеты или свой счёт версий: сравнивать не с чем.
SKIP = {"filesystem", "ca-certificates"}


def load(repo):
    with urllib.request.urlopen(MIRROR.format(repo), timeout=60) as reply:
        data = reply.read()
    found = {}
    with tarfile.open(fileobj=io.BytesIO(data)) as archive:
        for member in archive:
            if member.name.endswith("/desc"):
                text = archive.extractfile(member).read().decode()
                fields = dict(re.findall(r"%(NAME|VERSION)%\n(.*)", text))
                found[fields["NAME"]] = re.sub(r"^\d+:|-[^-]*$", "", fields["VERSION"])
    return found


def newest(repo, prefix):
    reply = subprocess.run(["git", "ls-remote", "--tags", repo, prefix + "*"], capture_output=True, text=True, check=True)
    start = prefix.rstrip("0123456789.")
    tags = re.findall(re.escape("refs/tags/" + start) + r"([\d.]+)$", reply.stdout, re.M)
    return max(tags, key=lambda tag: [int(part) for part in tag.split(".")])


def older(ours, theirs):
    reply = subprocess.run(["vercmp", ours, theirs], capture_output=True, text=True, check=True)
    return int(reply.stdout) < 0


def load_cves():
    request = urllib.request.Request(CVES, headers={"Accept-Encoding": "gzip"})
    with urllib.request.urlopen(request, timeout=60) as reply:
        data = reply.read()
        if reply.headers.get("Content-Encoding") == "gzip":
            data = gzip.decompress(data)
    return json.loads(data)


def holes(cves, name, version, fresh):
    """Уязвимости, исправленные после нашей версии, но не позже свежей: иначе это другая ветка со своими исправлениями."""
    found = []
    for cve, about in cves.get(DEBIAN.get(name, name), {}).items():
        fixed = about.get("releases", {}).get("sid", {}).get("fixed_version", "0")
        fixed = re.sub(r"^\d+:|[-+~].*$", "", fixed)
        if fixed[:1].isdigit() and fixed != "0" and older(version, fixed) and not older(fresh, fixed):
            found.append(cve)
    return sorted(found)


def main():
    with concurrent.futures.ThreadPoolExecutor() as pool:
        cves = pool.submit(load_cves)
        core, extra = pool.map(load, ["core", "extra"])
        cves = cves.result()
    fresh = {**extra, **core}
    old, unknown = [], []
    for path in sorted(Path(__file__).resolve().parent.parent.glob("recipes/*/*/recipe.toml")):
        package = tomllib.loads(path.read_text())["package"]
        name, ours = package["name"], package["version"]
        if name in SKIP or name.startswith(("ams-", "test-")):
            continue
        theirs = newest(*LTS[name]) if name in LTS else fresh.get(NAMES.get(name, name))
        if theirs is None:
            unknown.append(name)
            continue
        # Там к версии бывает приписан номер сборки из git, а p2 у sudo пишется через точку.
        theirs = re.sub(r"(\+(r\d+\+)?g?[0-9a-f]+|\.r\d+\.g[0-9a-f]+|\.arch\d+)$", "", theirs)
        theirs = re.sub(r"\.(p\d+)$", r"\1", theirs)
        if older(ours, theirs):
            old.append((name, ours, theirs, holes(cves, name, ours, theirs)))
    old.sort(key=lambda row: not row[3])
    for name, ours, theirs, found in old:
        print(f"{name}: {ours}, есть {theirs}" + (f", УЯЗВИМОСТИ: {' '.join(found)}" if found else ""))
    dangerous = sum(bool(row[3]) for row in old)
    print(f"Отстали: {len(old)}, из них опасно: {dangerous}. Проверять самому, в Arch их нет: {', '.join(unknown)}")
    return bool(dangerous)


if __name__ == "__main__":
    sys.exit(main())
