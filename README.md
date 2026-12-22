# AMS

Настольная операционная система на ядре Linux, собранная с нуля. Идёт этап 1: AMS загружается в
QEMU через UEFI, получает адрес по проводной сети и ставит пакеты через pacman. Графики и установки
на диск пока нет.

## Быстрый старт

Нужен Linux, подойдёт и WSL2. Проверено на Ubuntu 24.04.

```sh
sudo apt install build-essential curl git bubblewrap libarchive-tools zstd \
    pacman-package-manager makepkg gawk bison flex texinfo gettext \
    python3 bc xz-utils file rustup \
    meson ninja-build gperf pkg-config python3-pyelftools python3-jinja2 \
    libelf-dev libssl-dev kmod cpio \
    qemu-system-x86 ovmf systemd-boot systemd-ukify btrfs-progs dosfstools mtools
rustup default stable
git clone --branch v27.1 https://github.com/systemd/mkosi ../mkosi
MKOSI=$PWD/../mkosi/bin/mkosi ci/check.sh
```

`ci/check.sh` проверяет код, собирает все пакеты, сверяет повторную сборку побайтно, собирает
загрузочный диск `out/image/ams.raw` и загружает его в QEMU.

Первый запуск собирает GCC дважды и ядро: на 2 ядрах это около полутора часов. Дальше `forge`
пересобирает только то, что изменилось. Если сборке не хватает памяти, ограничь потоки:
`FORGE_JOBS=8 ci/check.sh`.

Посмотреть на AMS самому:

```sh
ci/vm.sh        # консоль под root, выход: poweroff или Ctrl-A X
```

Внутри доступен `pacman` с пакетами из `out/repo`, например `pacman -R less`, затем
`pacman -Sy less`. Образ при этом не меняется: каждый запуск начинается с чистой системы.

Пароль root в образе закрыт: вход без пароля открывает только сама виртуальная машина. С доступом к
`/dev/kvm` всё идёт намного быстрее, для этого добавь себя в группу `kvm`.

Сверить свои пакеты с эталоном (верно, пока рецепты не менялись):

```sh
(cd out/repo/x86_64 && sha256sum -c ../../../ci/hashes-x86_64.txt)
```

## Что где лежит

| Каталог | Содержимое |
| --- | --- |
| `recipes/base/` | Рецепты пакетов системы |
| `recipes/toolchain/` | Компилятор для сборки AMS, в систему не попадает |
| `tools/forge/` | Сборщик рецептов на Rust |
| `image/` | Загрузочный диск для mkosi |
| `ci/` | Полная проверка и запуск в QEMU |
| `docs/adr/` | Принятые решения и их причины |
| `out/` | Результаты сборки, в git не попадает |

Позже появятся `shell/` (этап 4), `ai/` и `apps/` (этап 5), `server/` (этап 6).

## forge

```sh
cargo build --release --manifest-path tools/forge/Cargo.toml
tools/forge/target/release/forge check         # проверить рецепты
tools/forge/target/release/forge order zlib    # порядок сборки
tools/forge/target/release/forge build zlib    # собрать с зависимостями
tools/forge/target/release/forge build --force zlib   # пересобрать без изменений
tools/forge/target/release/forge repo          # обновить базу pacman
```

Рецепт лежит в `recipes/<группа>/<имя>/recipe.toml`:

```toml
[package]
name = "iana-etc"
version = "20260805"
release = 1
description = "Списки сетевых служб и протоколов"
license = ["MIT"]
arch = "any"               # без этой строки пакет зависит от процессора
depends = ["filesystem"]

[[source]]
url = "https://…/iana-etc-20260805.tar.gz"
sha256 = "…"               # обязателен

[build]
script = '''
cd "$name-$version"
install -Dm644 -t "$pkgdir/etc" services protocols
'''
```

Источник из git задаётся тегом и точным коммитом, верим только коммиту:

```toml
[[source]]
git = "https://github.com/systemd/systemd"
tag = "v261.6"
commit = "15e26e8432c41aa1e53730916b379aaa37bdcb06"
```

В скрипте доступны `$name`, `$version`, `$srcdir`, `$pkgdir`, `$filesdir` (каталог `files/` рядом с
рецептом), `$JOBS`, `$TARGET` (для кого собираем) и `$HOST` (где собираем). Пакету с кодом нужен
`makedepends = ["cross-gcc"]`: компилятор появится в `/tools`, зависимости в `/sysroot`. Для meson готов файл `/build/cross.ini`. Сборка идёт без сети, система хоста видна только для чтения. Журналы лежат в
`out/logs/`.

## Лицензия

Свой код AMS распространяется под MIT. Собираемые программы остаются под своими лицензиями, как и
патчи к ним: `recipes/base/glibc/files/upstream-fixes.patch` взят из LFS 13.1 и содержит код glibc
под LGPL-2.1-or-later.
