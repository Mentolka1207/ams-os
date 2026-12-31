#!/usr/bin/env bash
# Поднимает release у пакетов, содержимое которых изменилось после последнего выпуска, а версия нет: pacman сравнивает
# только версии. Потом пересобирает их и повторяет, пока таких не останется. Ключ подписи не нужен.
#   ci/bump.sh           исправить рецепты и пересобрать
#   ci/bump.sh --check   только назвать такие пакеты, с ошибкой, если они есть
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
. ci/jobs.sh
# shellcheck source=ci/publish-lib.sh
. ci/publish-lib.sh
store=$(sed -n 's/^Server = //p' recipes/base/ams-store/files/store.conf)
cargo build --quiet --locked --release --manifest-path tools/forge/Cargo.toml
forge=tools/forge/target/release/forge
work=out/bump
mkdir -p "$work"
curl -fsSL --max-time 60 -o "$work/ams.db" "$server/ams.db" -o "$work/apps.db" "$store/apps.db"
{ index "$work/ams.db"; index "$work/apps.db"; } > "$work/published"

# Имена пакетов, которые опубликованы под этой же версией с другим содержимым.
changed() {
    local name version file sum
    while read -r name version; do
        # В проверочных деревьях ключ одноразовый, его пакет всегда другой.
        if [ "$name" = ams-keyring ] && git ls-files -v recipes/base/ams-keyring/files | grep -q '^S'; then continue; fi
        for file in "$name-$version-any.pkg.tar.zst" "$name-$version-x86_64.pkg.tar.zst"; do
            sum=$(awk -v file="$file" '$1 == file { print $2 }' "$work/published")
            [ -n "$sum" ] && [ -f "$repo/$file" ] || continue
            [ "$(sha256sum < "$repo/$file" | cut -d' ' -f1)" = "$sum" ] || echo "$name"
        done
    done < <("$forge" order)
}

for _ in 1 2 3 4 5; do
    "$forge" build > "$work/log" || { tail -n 30 "$work/log"; exit 1; }
    names=$(changed)
    [ -n "$names" ] || { echo "У всех изменённых пакетов новые версии."; exit; }
    [ "${1:-}" != --check ] || fail "содержимое изменилось, а версия нет, запусти ci/bump.sh:"$'\n'"$names"
    for name in $names; do
        recipe=$(echo recipes/*/"$name"/recipe.toml)
        old=$(sed -n 's/^release = //p' "$recipe")
        sed -i "0,/^release = .*/s//release = $((old + 1))/" "$recipe"
        echo "$name: release $old -> $((old + 1))"
    done
done
fail "пакеты меняются при каждой сборке: $names"
