# Общее для ci/publish.sh и ci/publish-apps.sh. Подключается через source из корня репозитория.
# shellcheck shell=bash
# shellcheck disable=SC2154  # out задаёт тот, кто подключает файл
repo=out/repo/x86_64
server=$(sed -n 's/^Server = //p' recipes/base/ams-update/files/ams-repo.conf)
github=$(cut -d/ -f4,5 <<< "$server")
export GH_REPO=$github
GPG_TTY=$(tty) || GPG_TTY=
export GPG_TTY

fail() { printf 'ОШИБКА: %s\n' "$*" >&2; exit 1; }
step() { printf '\n== %s\n' "$*"; }
state() { gh release view "$1" --json isDraft --jq .isDraft 2> /dev/null || echo none; }
# arrived <адрес> <файл>: ждёт до 15 минут, пока по адресу не появится этот файл. Кэш GitHub иногда отдаёт прежний.
arrived() {
    local sum i
    sum=$(sha256sum < "$2")
    for i in {1..90}; do
        [ "$(curl -fsSL "$1" 2> /dev/null | sha256sum)" != "$sum" ] || return 0
        [ "$i" != 1 ] || echo "GitHub ещё отдаёт прежний ${1##*/}, жду."
        sleep 10
    done
    return 1
}
# Файлы пакетов из базы pacman и их хеши.
index() { bsdtar -xOf "$1" '*/desc' | awk '/^%FILENAME%$/ { getline file } /^%SHA256SUM%$/ { getline; print file, $0 }' | sort; }

check_published_code() {
    gh auth status > /dev/null || fail "нет входа в GitHub, запусти gh auth login"
    [ -z "$(git status --porcelain)" ] || fail "есть незакоммиченные изменения"
    git fetch --quiet "https://github.com/$github" main
    [ "$(git rev-parse HEAD)" = "$(git rev-parse FETCH_HEAD)" ] ||
        fail "здесь не тот коммит, что в main на GitHub: у пакетов не было бы опубликованных рецептов"
}

# check_versions <опубликованная база> <новая база>
check_versions() {
    local same
    same=$(comm -13 <(index "$1") <(index "$2") | cut -d' ' -f1 | grep -Fxf <(index "$1" | cut -d' ' -f1) || true)
    [ -z "$same" ] || fail "содержимое изменилось, а версия нет, подними release:"$'\n'"$same"
}

licenses() {
    local name file
    IFS=$'\t' read -r name file <<< "$1"
    mkdir "$out/licenses/$name"
    # bsdtar считает ошибкой и то, что какого-то из имён в архиве нет. Сами архивы уже сверил forge.
    bsdtar -xf "$file" -C "$out/licenses/$name" --include '*COPYING*' --include '*COPYRIGHT*' --include '*[Cc]opyright*' \
        --include '*LICEN[CS]E*' --include '*[Ll]icen[cs]e*' --include '*NOTICE*' 2> /dev/null || true
}

# publish_sources <база>: исходники её пакетов в выпуск sources, список и тексты лицензий в $out/packages.
publish_sources() {
    local package license file id name names
    local -A done=()
    mkdir -p "$out"/{packages,sources,licenses}
    : > "$out/files"
    : > "$out/packages/sources.txt"
    mapfile -t names < <(bsdtar -xOf "$1" '*/desc' | awk '/^%NAME%$/ { getline; print }')
    tools/forge/target/release/forge sources "${names[@]}" > "$out/list"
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
    # Пустой файл GitHub не принимает.
    [ -s "$out/packages/sources.txt" ] || echo "Исходники всех этих программ лежат в самом репозитории AMS." > "$out/packages/sources.txt"
    export -f licenses
    export out
    xargs -r -a "$out/files" -d '\n' -n 1 -P "$(nproc)" bash -c 'licenses "$1"' _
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
}
