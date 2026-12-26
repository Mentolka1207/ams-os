#!/usr/bin/env bash
# Полная проверка: код forge, сборка пакетов, повторяемость, эталонные суммы, образ, загрузка в QEMU.
# Запуск из любого каталога: ci/check.sh. Нужен mkosi 27, путь можно задать в MKOSI.
# AMS_OLD_ISO=<ISO прежнего выпуска> проверяет и обновление с него, см. ci/update-test.sh.
# Первый запуск собирает компилятор и идёт долго, дальше forge берёт готовые пакеты.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
. ci/jobs.sh
arch=$(uname -m)
repo=out/repo/$arch
image=out/image/ams

# Если ключ подписи защищён паролем, gpg спросит его в этом терминале.
GPG_TTY=$(tty) || GPG_TTY=
export GPG_TTY

step() { printf '\n== %s\n' "$*"; }
fail() { printf 'ОШИБКА: %s\n' "$*" >&2; exit 1; }

step "Код forge"
manifest=tools/forge/Cargo.toml
cargo fmt --manifest-path "$manifest" --check
cargo clippy --quiet --locked --manifest-path "$manifest" --all-targets -- -D warnings
cargo test --quiet --locked --manifest-path "$manifest"
cargo build --quiet --locked --release --manifest-path "$manifest"
forge=tools/forge/target/release/forge

step "Рецепты"
[ -s recipes/base/ams-keyring/files/ams.gpg ] || fail "нет ключа подписи пакетов, сначала запусти ci/key.sh"
"$forge" check
"$forge" build

step "Повторяемость: сборка с другим umask должна совпасть байт в байт"
# Быстрые пакеты. Полная пересборка glibc и GCC: forge build --force <имя>.
quick=(filesystem ams-release iana-etc zlib readline bash)
sums() { local p; for p in "${quick[@]}"; do (cd "$repo" && sha256sum -- "$p"-[0-9]*.pkg.tar.zst); done; }
first=$(sums)
(umask 077 && "$forge" build --force "${quick[@]}" > /dev/null)
second=$(sums)
[ "$first" = "$second" ] || { diff <(echo "$first") <(echo "$second") || true; fail "пакеты отличаются"; }
echo "$second"

step "Репозиторий и каталог магазина"
ci/apps.sh

step "Эталонные суммы"
# Не сверяются ams-keyring (в нём свой ключ) и nvidia-open (сборка пока не повторяется побайтно).
reference=ci/hashes-$arch.txt
if [ -f "$reference" ]; then
    names=$({ bsdtar -xOf "$repo/ams.db" '*/desc'; bsdtar -xOf "$repo/apps.db" '*/desc'; } | awk '/^%FILENAME%$/ { getline; print }' \
        | grep -vE '^(ams-keyring|nvidia-open)-[0-9]' | LC_ALL=C sort -u)
    [ "$(wc -l <<< "$names")" -gt 100 ] || fail "в базе репозитория подозрительно мало пакетов"
    # shellcheck disable=SC2086  # в именах пакетов нет пробелов
    (cd "$repo" && sha256sum -- $names) > out/hashes.txt
    diff "$reference" out/hashes.txt || fail "суммы не совпали (< эталон, > сборка). Если пакеты менялись намеренно: cp out/hashes.txt $reference"
    echo "  совпали: $(wc -l < out/hashes.txt)"
else
    echo "  для $arch эталона нет"
fi

step "Образ"
ci/image.sh image --format directory --bootable no --force build
grep -qx 'ID=ams' "$image/usr/lib/os-release" || fail "в образе не тот os-release"
[ "$(readlink "$image/bin")" = usr/bin ] || fail "/bin не ссылка на usr/bin"
[ ! -e "$image/tools" ] || fail "инструменты сборки попали в образ"
# В образе должны быть только пакеты, для которых есть рецепт.
for dir in "$image"/var/lib/pacman/local/*/; do
    name=$(awk '/^%NAME%$/ { getline; print }' "$dir/desc")
    find recipes -path "*/$name/recipe.toml" | grep -q . || fail "чужой пакет: $name"
    echo "  $name"
done

step "Компилятор: каждый файл собран нашим GCC"
count=0
while IFS= read -r -d '' file; do
    comment=$(readelf -p .comment "$file" 2>/dev/null | grep -o 'GCC: .*' || true)
    [ -n "$comment" ] || continue
    count=$((count + 1))
    if grep -vq '^GCC: (GNU) 16\.2\.0$' <<< "$comment"; then
        fail "$file собран чужим компилятором: $comment"
    fi
done < <(find "$image/usr" -type f -print0)
[ "$count" -gt 100 ] || fail "проверено подозрительно мало файлов: $count"
echo "  проверено файлов: $count"

step "Программы AMS работают без X11"
# Только прямые зависимости: через EGL из Mesa библиотеки X11 загружаются у всех, но без сервера X11 они не нужны.
count=0
while IFS= read -r file; do
    needed=$(readelf -d "$file" 2> /dev/null | grep NEEDED) || continue
    count=$((count + 1))
    found=$(grep -oE 'libX[^]]*|libxcb[^]]*' <<< "$needed" | tr '\n' ' ') || true
    [ -z "$found" ] || fail "$file требует X11: $found"
done < <(find "$image"/usr/{bin/{ams-*,niri,quickshell,qs,foot,fuzzel},lib/{ams-*,qt6,libQt6*}} -type f)
[ "$count" -gt 20 ] || fail "проверено подозрительно мало программ: $count"
echo "  проверено файлов: $count"

step "Запуск внутри образа"
bwrap --ro-bind "$image" / --proc /proc --dev /dev --tmpfs /tmp --unshare-all \
    --uid 0 --gid 0 --clearenv --setenv PATH /usr/bin --setenv LC_ALL C.UTF-8 \
    /usr/bin/bash -euc '
        . /etc/os-release
        echo "  $PRETTY_NAME, bash $BASH_VERSION, пользователь $(id -un)"
        # Любая программа, которой не хватает библиотеки, выдаст not found.
        for f in /usr/bin/*; do
            out=$(ldd "$f" 2>/dev/null || true)
            case $out in *"not found"*) echo "$f: $out"; exit 1 ;; esac
        done
        text=привет; [ "${#text}" = 6 ] || { echo "UTF-8 не работает"; exit 1; }
        echo "  сортировка: $(printf "б\nа\n" | sort | tr "\n" " ")"
        echo "  $(/usr/lib/libc.so.6 | head -n 1)"
    '

step "Подключение к Wi-Fi на подставной службе iwd"
dbus-run-session -- python3 ci/net-test.py /usr/lib/ams-shell/ams-net \
    bwrap --ro-bind "$image" / --proc /proc --dev /dev --bind /tmp /tmp

step "Сопряжение Bluetooth на подставной службе BlueZ"
dbus-run-session -- python3 ci/bt-test.py /usr/lib/ams-shell/ams-bt \
    bwrap --ro-bind "$image" / --proc /proc --dev /dev --bind /tmp /tmp

step "Загрузочный диск"
ci/image.sh image --force build
ls -sh out/image/ams.raw

step "Загрузка в QEMU"
ci/vm.sh test

step "Установочный ISO"
ci/iso.sh

step "Установка с ISO в QEMU"
ci/iso-test.sh

if [ -n "${AMS_OLD_ISO:-}" ]; then
    step "Обновление с прежнего выпуска в QEMU"
    ci/update-test.sh "$AMS_OLD_ISO"
fi

printf '\nВсё прошло.\n'
