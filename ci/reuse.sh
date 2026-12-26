#!/usr/bin/env bash
# Берёт готовые пакеты и исходники из другого дерева AMS, чтобы не собирать их второй раз.
# ci/reuse.sh ~/ams-15
# Лишнего не возьмёт: пакет подходит, только если совпал отпечаток forge. Подписи не переносятся, их делает forge repo.
set -euo pipefail
[ $# = 1 ] && [ -d "$1/out/keys" ] || { echo "Использование: ci/reuse.sh <дерево AMS с готовым out>" >&2; exit 2; }
from=$(readlink -f "$1")
cd "$(dirname "$(readlink -f "$0")")/.."
[ "$from" != "$PWD" ] || { echo "это то же самое дерево" >&2; exit 2; }
. ci/jobs.sh
keys=out/keys/$(uname -m)

cargo build --quiet --locked --release --manifest-path tools/forge/Cargo.toml
forge=tools/forge/target/release/forge

mkdir -p out/cache "$keys"
# Имя каталога в кэше это sha256 источника, готовые файлы там не меняются.
cp -a --update=none "$from/out/cache/." out/cache/

pending=$("$forge" pending)
copied=()
while IFS=$'\t' read -r name file; do
    [ -n "$name" ] && [ -f "$from/$file" ] && [ -f "$from/$keys/$name" ] || continue
    mkdir -p "${file%/*}"
    # Отпечаток последним: прерванное копирование не выдаст себя за готовый пакет.
    rm -f "$keys/$name" "$file.sig"
    cp -a "$from/$file" "$file"
    cp -a "$from/$keys/$name" "$keys/$name"
    copied+=("$name")
done <<< "$pending"

# Собранное по другому рецепту не оставляем: forge repo подписал бы и его, например ams-keyring с чужим ключом.
count=${#copied[@]}
pending=$("$forge" pending)
while IFS=$'\t' read -r name file; do
    [[ -n $name && " ${copied[*]} " = *" $name "* ]] || continue
    rm -f "$keys/$name" "$file"
    count=$((count - 1))
done <<< "$pending"

echo "Перенесено пакетов: $count"
left=$(cut -f1 <<< "$pending")
if [ -z "$left" ]; then
    echo "Собирать нечего."
else
    echo "forge build соберёт: $(tr '\n' ' ' <<< "$left")"
fi
