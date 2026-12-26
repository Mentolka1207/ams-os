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
repo=out/repo/x86_64
out=out/release
server=$(sed -n 's/^Server = //p' recipes/base/ams-update/files/ams-repo.conf)
github=$(cut -d/ -f4,5 <<< "$server")
tag=v$(sed -n 's/^version = "\(.*\)"/\1/p' recipes/base/ams-release/recipe.toml)
export GH_REPO=$github
GPG_TTY=$(tty) || GPG_TTY=
export GPG_TTY

fail() { printf 'ОШИБКА: %s\n' "$*" >&2; exit 1; }
step() { printf '\n== %s\n' "$*"; }
state() { gh release view "$1" --json isDraft --jq .isDraft 2> /dev/null || echo none; }
# Файлы пакетов из базы pacman и их хеши.
index() { bsdtar -xOf "$1" '*/desc' | awk '/^%FILENAME%$/ { getline file } /^%SHA256SUM%$/ { getline; print file, $0 }' | sort; }

step "Проверка"
gh auth status > /dev/null || fail "нет входа в GitHub, запусти gh auth login"
[ -z "$(git status --porcelain)" ] || fail "есть незакоммиченные изменения"
git fetch --quiet "https://github.com/$github" main
[ "$(git rev-parse HEAD)" = "$(git rev-parse FETCH_HEAD)" ] ||
    fail "здесь не тот коммит, что в main на GitHub: у пакетов не было бы опубликованных рецептов"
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
    index "$out/published.db" > "$out/published"
    same=$(index "$repo/ams.db" | comm -13 "$out/published" - | cut -d' ' -f1 |
        grep -Fxf <(cut -d' ' -f1 "$out/published") || true)
    [ -z "$same" ] || fail "содержимое изменилось, а версия нет, подними release:"$'\n'"$same"
fi

step "Лицензии и исходники"
"$forge" sources > "$out/list"
declare -A done=()
while IFS=$'\t' read -r package license file; do
    # Прошивки и файлы NVIDIA: исходников у них нет, лицензии лежат в самих пакетах.
    if [[ $license = LicenseRef-* ]]; then continue; fi
    id=$(basename "$(dirname "$file")")
    name=${id:0:10}-$(basename "$file")
    # Прочие знаки, например ~, GitHub заменил бы сам, и имена разошлись бы с sources.txt.
    name=${name//[^A-Za-z0-9._+-]/_}
    case $name in *.tar) name+=.zst ;; esac
    printf '%s\t%s\t%s\n' "$package" "$license" "$name" >> "$out/packages/sources.txt"
    if [ -n "${done[$name]:-}" ]; then continue; fi
    done[$name]=1
    printf '%s\t%s\n' "$name" "$file" >> "$out/files"
done < "$out/list"
licenses() {
    local name file
    IFS=$'\t' read -r name file <<< "$1"
    mkdir "$out/licenses/$name"
    # bsdtar считает ошибкой и то, что какого-то из имён в архиве нет. Сами архивы уже сверил forge.
    bsdtar -xf "$file" -C "$out/licenses/$name" --include '*COPYING*' --include '*COPYRIGHT*' --include '*[Cc]opyright*' \
        --include '*LICEN[CS]E*' --include '*[Ll]icen[cs]e*' --include '*NOTICE*' 2> /dev/null || true
}
export -f licenses
export out
xargs -a "$out/files" -d '\n' -n 1 -P "$(nproc)" bash -c 'licenses "$1"' _
bsdtar -cf - -C "$out" licenses | zstd -q -10 -T0 -o "$out/packages/licenses.tar.zst"

if [ "$(state sources)" = none ]; then
    gh release create sources --prerelease --target main --title "Исходники" \
        --notes "Исходники программ из пакетов AMS без изменений. Какой файл к какому пакету относится, написано в sources.txt каждого выпуска. Рецепты и патчи лежат в самом репозитории."
fi
gh release view sources --json assets --jq '.assets[] | select(.state == "uploaded") | .name' | sort > "$out/uploaded"
while IFS=$'\t' read -r name file; do
    if grep -qxF "$name" "$out/uploaded"; then continue; fi
    case $name in
        *.tar.zst) if [[ $file = *.tar ]]; then zstd -q -T0 -12 "$file" -o "$out/sources/$name"; else ln -s "$file" "$out/sources/$name"; fi ;;
        *) ln -s "$file" "$out/sources/$name" ;;
    esac
done < "$out/files"
if compgen -G "$out/sources/*" > /dev/null; then
    du -Lch "$out"/sources/* | tail -n 1
    gh release upload sources "$out"/sources/* --clobber
fi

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
