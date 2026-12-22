#!/usr/bin/env bash
# Запуск mkosi с репозиторием AMS и ключом, которым он подписан.
# ci/image.sh <каталог с mkosi.conf> [параметры mkosi]
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
dir=$1
shift
keys=recipes/base/ams-keyring/files
trees=("../out/repo/$(uname -m):/etc/ams-repo")
for file in ams.gpg ams-trusted; do trees+=("../$keys/$file:/usr/share/pacman/keyrings/$file"); done
# Кэш mkosi хранит пакеты по имени. После пересборки под той же версией он дал бы старый файл.
rm -rf out/mkosi-packages/cache/pacman/pkg
args=()
for tree in "${trees[@]}"; do args+=(--sandbox-tree "$tree"); done
exec "${MKOSI:-mkosi}" --directory "$dir" "${args[@]}" "$@"
