#!/usr/bin/env bash
# Публикует программы магазина в выпуске apps на GitHub, оттуда их берёт «Магазин». Саму AMS для этого выпускать не нужно.
#   ci/publish-apps.sh             все программы
#   ci/publish-apps.sh ams-notes   собрать заново только эту
# Нужны закрытый ключ подписи и вход в GitHub: gh auth login. Прерванную публикацию можно запустить ещё раз.
# AMS_COPY=<каталог> оставляет в нём копию.
# AMS_NEXT=<версия> публикует программы прямо перед этим выпуском AMS: магазин в нём полон с первой минуты.
# Прежние выпуски этих программ не поставят, магазин сначала попросит обновить систему.
#
# Выпуск один и помечен как предварительный: releases/latest, откуда обновляется система, на него никогда не укажет.
# Сначала загружаются пакеты, потом база и каталог, поэтому магазин не увидит программу, которой ещё нет.
# Прежние версии остаются лежать: их могут загружать те, у кого каталог вчерашний.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
. ci/jobs.sh
# shellcheck source=ci/publish-lib.sh
. ci/publish-lib.sh
out=out/release-apps
address=$(sed -n 's/^Server = //p' recipes/base/ams-store/files/store.conf)

step "Проверка"
check_published_code
ci/apps.sh "$@"

rm -rf "$out"
mkdir -p "$out"/{packages,new}
latest=${AMS_NEXT:-$(gh api "repos/$github/releases/latest" --jq .tag_name)} || fail "на GitHub ещё нет ни одного выпуска AMS"
# Иначе программу увидели бы те, кому не на что обновиться.
while read -r name _ needs; do
    [ "$(printf '%s\n' "$needs" "${latest#v}" | sort -V | tail -n 1)" = "${latest#v}" ] ||
        fail "$name нужна AMS $needs, а опубликована ${latest#v}: сначала ci/publish.sh"
done < <(bsdtar -xOf "$repo/catalog.tar.zst" index)
published=
if [ "$(state apps)" != none ]; then
    published=$(gh release view apps --json assets --jq '.assets[] | select(.state == "uploaded") | .name')
    if grep -qx apps.db <<< "$published"; then
        curl -fsSL -o "$out/published.db" "$address/apps.db"
        check_versions "$out/published.db" "$repo/apps.db"
    fi
fi

step "Лицензии и исходники"
publish_sources "$repo/apps.db"

step "Пакеты"
index "$repo/apps.db" | while read -r file _; do
    # Пакет с этим именем уже там, а что его содержимое то же самое, проверено выше.
    if grep -qxF "$file" <<< "$published" && grep -qxF "$file.sig" <<< "$published" &&
        [ -e "$out/published.db" ] && index "$out/published.db" | grep -qF "$file "; then continue; fi
    ln "$repo/$file" "$repo/$file.sig" "$out/new/"
done
# В out/repo это ссылки, на GitHub нужны сами файлы.
cp -L "$repo"/apps.{db,files}{,.sig} "$repo"/catalog.tar.zst{,.sig} "$out/packages/"
if [ -n "${AMS_COPY:-}" ]; then
    mkdir -p "$AMS_COPY/apps"
    cp "$out"/packages/* "$AMS_COPY/apps/"
    if compgen -G "$out/new/*" > /dev/null; then cp "$out"/new/* "$AMS_COPY/apps/"; fi
    echo "Копия: $AMS_COPY/apps"
fi
if [ "$(state apps)" = none ]; then
    gh release create apps --prerelease --latest=false --target "$(git rev-parse HEAD)" --title "Магазин AMS" --notes "$(cat <<END
Программы для «Магазина» AMS, он берёт их отсюда сам. Скачивать их вручную не нужно.

- Исходники: [выпуск sources](https://github.com/$github/releases/tag/sources), соответствие пакетам в \`sources.txt\`. Рецепты: этот же репозиторий.
- Лицензии программ: \`licenses.tar.zst\`.
END
)"
fi
if compgen -G "$out/new/*" > /dev/null; then
    du -ch "$out"/new/* | tail -n 1
    gh release upload apps "$out"/new/* --clobber
fi
gh release upload apps "$out"/packages/* --clobber

step "Проверка опубликованного"
for file in apps.db catalog.tar.zst catalog.tar.zst.sig; do
    for _ in {1..10}; do
        curl -fsSL -o "$out/check" "$address/$file" && cmp -s "$out/check" "$out/packages/$file" && break
        sleep 5
    done
    cmp "$out/check" "$out/packages/$file" || fail "$address отдаёт не тот $file"
done
echo "Магазин обновлён: https://github.com/$github/releases/tag/apps"
