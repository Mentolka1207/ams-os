#!/usr/bin/env bash
# Запуск mkosi с репозиторием AMS.
# ci/image.sh <каталог с mkosi.conf> [параметры mkosi]
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
dir=$1
shift
repo=out/repo/$(uname -m)

# Подписи проверяем здесь, а не в mkosi: ключ ему можно отдать только через /usr песочницы, для
# этого он монтирует /usr через overlayfs, а в WSL такое монтирование запрещено.
key=$PWD/recipes/base/ams-keyring/files/ams.gpg
bsdtar -xOf "$repo/ams.db.tar.gz" '*/desc' | awk '/^%FILENAME%$/ { getline; print }' |
    while read -r file; do
        gpgv --quiet --keyring "$key" "$repo/$file.sig" "$repo/$file" 2> /dev/null ||
            { echo "неверная подпись: $file, запусти forge repo" >&2; exit 1; }
    done

# Кэш mkosi хранит пакеты по имени. После пересборки под той же версией он дал бы старый файл.
rm -rf out/mkosi-packages/cache/pacman/pkg
exec "${MKOSI:-mkosi}" --directory "$dir" --sandbox-tree "../$repo:/etc/ams-repo" "$@"
