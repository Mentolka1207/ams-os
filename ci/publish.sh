#!/usr/bin/env bash
# Публикует пакеты AMS в GitHub Releases, оттуда их берёт ams-update. Номер выпуска: version в ams-release.
# Нужны закрытый ключ подписи и вход в GitHub: gh auth login. Прерванную публикацию можно запустить ещё раз.
# AMS_COPY=<каталог> оставляет в нём копию выпуска.
#
# Пакеты каждого выпуска лежат отдельно. Сначала это черновик, адрес releases/latest переходит на него целиком,
# когда загружено всё: база, подписи и пакеты всегда от одного выпуска.
# Исходники лежат рядом, в выпуске sources: этого требуют GPL и похожие лицензии. Он помечен как предварительный,
# чтобы releases/latest никогда на него не указывал.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
. ci/jobs.sh
# shellcheck source=ci/publish-lib.sh
. ci/publish-lib.sh
out=out/release
tag=v$(sed -n 's/^version = "\(.*\)"/\1/p' recipes/base/ams-release/recipe.toml)

step "Проверка"
check_published_code
[ "$(state "$tag")" != false ] || fail "выпуск $tag уже опубликован, подними version в ams-release"

cargo build --quiet --locked --release --manifest-path tools/forge/Cargo.toml
forge=tools/forge/target/release/forge
"$forge" build > /dev/null
"$forge" repo

rm -rf "$out"
mkdir -p "$out"/{packages,sources,licenses}
# pacman не заметит новое содержимое под старой версией, поэтому такие пакеты не выпускаем.
if gh api "repos/$github/releases/latest" > /dev/null 2>&1; then
    curl -fsSL -o "$out/published.db" "$server/ams.db"
    check_versions "$out/published.db" "$repo/ams.db"
fi

step "Лицензии и исходники"
publish_sources "$repo/ams.db"

step "Пакеты"
index "$repo/ams.db" | while read -r file _; do
    ln "$repo/$file" "$repo/$file.sig" "$out/packages/"
done
# В out/repo это ссылки, на GitHub нужны сами файлы.
cp -L "$repo"/ams.{db,files}{,.sig} "$out/packages/"
if [ -n "${AMS_COPY:-}" ]; then
    mkdir -p "$AMS_COPY/$tag"
    cp "$out"/packages/* "$AMS_COPY/$tag/"
    echo "Копия выпуска: $AMS_COPY/$tag"
fi
if [ "$(state "$tag")" = none ]; then
    gh release create "$tag" --draft --target "$(git rev-parse HEAD)" --title "AMS ${tag#v}" --notes "$(cat <<END
$(cat "docs/releases/$tag.md" 2> /dev/null)

Пакеты AMS. Установленная система берёт их отсюда командой \`sudo ams-update\`.

- Исходники: [выпуск sources](https://github.com/$github/releases/tag/sources), соответствие пакетам в \`sources.txt\`. Рецепты и патчи: этот же репозиторий на теге $tag.
- Лицензии программ: \`licenses.tar.zst\`.
- \`nvidia-utils\` содержит файлы NVIDIA без изменений, на них действует NVIDIA Driver License Agreement. Её текст лежит в пакете.
END
)"
fi
du -ch "$out"/packages/* | tail -n 1
gh release upload "$tag" "$out"/packages/* --clobber
gh release edit "$tag" --draft=false --latest

step "Проверка опубликованного"
for _ in {1..10}; do
    curl -fsSL -o "$out/check.db" "$server/ams.db" && cmp -s "$out/check.db" "$out/packages/ams.db" && break
    sleep 5
done
cmp "$out/check.db" "$out/packages/ams.db" || fail "$server отдаёт не ту базу"
echo "Выпуск $tag опубликован: https://github.com/$github/releases/tag/$tag"
