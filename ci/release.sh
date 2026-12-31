#!/usr/bin/env bash
# Выпускает AMS целиком: подпись, ISO и его проверка, магазин, система, ISO на GitHub. Прерванный запуск можно повторить.
#   ci/release.sh                      номер берётся из ams-release, коммит из main на GitHub
#   AMS_READY=<дерево> ci/release.sh   готовые пакеты взять оттуда, см. ci/reuse.sh
# Копии ISO и пакетов ложатся в AMS_COPY, без него в out/copy. Пароль ключа спросит GPG, сценарий его не видит.
# Пока ISO не собран и не проверен в QEMU, на GitHub ничего не уходит.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
. ci/jobs.sh
# shellcheck source=ci/publish-lib.sh
. ci/publish-lib.sh
copy=${AMS_COPY:-$PWD/out/copy}
version=$(sed -n 's/^version = "\(.*\)"/\1/p' recipes/base/ams-release/recipe.toml)
tag=v$version
iso=ams-$version.iso
store=$(sed -n 's/^Server = //p' recipes/base/ams-store/files/store.conf)
keyring=$PWD/recipes/base/ams-keyring/files/ams.gpg
mkdir -p "$copy" out/iso

step "AMS $version: подготовка"
check_published_code
commit=$(git rev-parse HEAD)
[ -s "docs/releases/$tag.md" ] || fail "нет описания выпуска docs/releases/$tag.md"
[ "$(df --output=avail -B1G . | tail -n 1)" -ge 15 ] || fail "нужно 15 ГБ свободного места"
[ "$(df --output=avail -B1G "$copy" | tail -n 1)" -ge 5 ] || fail "на диске с $copy нужно 5 ГБ"
[ -z "${AMS_READY:-}" ] || ci/reuse.sh "$AMS_READY"
cargo build --quiet --locked --release --manifest-path tools/forge/Cargo.toml
tools/forge/target/release/forge build > out/build.log || { tail -n 30 out/build.log; fail "сборка не удалась"; }
(cd "$repo" && sha256sum --quiet -c ../../../ci/hashes-x86_64.txt) || fail "пакеты не те, что проверены"
echo "Все пакеты те же, что прошли проверку."
released=
[ "$(state "$tag")" != false ] || released=1
[ -n "$released" ] || ci/bump.sh --check

if [ "$(cat out/iso/tested 2> /dev/null)" = "$commit" ] && [ -f out/iso/ams.iso ]; then
    step "ISO уже собран и проверен"
else
    step "Подпись пакетов: здесь GPG спросит пароль"
    ci/apps.sh
    step "Сборка ISO"
    : > out/iso/tested
    ci/iso.sh > out/iso.log 2>&1 || { tail -n 30 out/iso.log; fail "ISO не собран"; }
    step "Проверка ISO в QEMU: установка, обновление, откат"
    ci/iso-test.sh > out/iso-test.log 2>&1 || { tail -n 30 out/iso-test.log; fail "ISO не прошёл проверку, на GitHub ничего не отправлено"; }
    echo "$commit" > out/iso/tested
    echo "ISO прошёл проверку."
fi
cp out/iso/ams.iso "$copy/$iso"
(cd "$copy" && sha256sum "$iso" > "$iso.sha256" && cat "$iso.sha256")
# Подпись тем же ключом, что у пакетов: по ней видно, что образ настоящий, а не только целый.
if ! gpgv --quiet --keyring "$keyring" "$copy/$iso.sig" "$copy/$iso" 2> /dev/null; then
    key=$(head -n 1 recipes/base/ams-keyring/files/ams-trusted | cut -d: -f1)
    GNUPGHOME=${AMS_KEYS:-$HOME/.local/share/ams-keys} \
        gpg --quiet --yes --local-user "$key" --detach-sign --output "$copy/$iso.sig" "$copy/$iso"
fi

# В выпуске apps уже лежат эти же программы, подписанные ключом AMS. Смотрим сам выпуск, мимо кэша.
apps_published() (
    dir=out/published-apps
    mkdir -p "$dir"
    gh release download apps --dir "$dir" --clobber --pattern 'apps.db*' --pattern 'catalog.tar.zst*' > /dev/null 2>&1 || exit 1
    for file in apps.db catalog.tar.zst; do
        gpgv --quiet --keyring "$keyring" "$dir/$file.sig" "$dir/$file" 2> /dev/null || exit 1
    done
    # Сам каталог при каждой сборке получает новый номер, поэтому сравниваем список программ.
    cmp -s <(index "$dir/apps.db") <(index "$repo/apps.db") &&
        cmp -s <(bsdtar -xOf "$dir/catalog.tar.zst" index) <(bsdtar -xOf "$repo/catalog.tar.zst" index)
)
if [ -n "$released" ]; then
    step "Магазин и система $tag уже опубликованы"
else
    # Магазин первым: обновившиеся сразу найдут в нём программы.
    step "Программы магазина"
    if apps_published; then
        echo "Уже опубликованы, второй раз не загружаю."
        for file in apps.db apps.db.sig catalog.tar.zst catalog.tar.zst.sig; do
            arrived "$store/$file" "out/published-apps/$file" || fail "GitHub так и отдаёт прежний $file, запусти ещё раз позже"
        done
    else
        AMS_COPY=$copy/packages AMS_NEXT=$version ci/publish-apps.sh
    fi
    step "Система $tag"
    AMS_COPY=$copy/packages ci/publish.sh
fi
arrived "$server/ams.db" "$copy/packages/$tag/ams.db" || fail "GitHub ещё отдаёт прежнюю систему, запусти ещё раз позже"

step "ISO в выпуск $tag"
published=$(gh release download "$tag" --pattern "$iso" --output - 2> /dev/null | sha256sum | cut -d' ' -f1) || true
if [ "$published" != "$(cut -d' ' -f1 "$copy/$iso.sha256")" ]; then
    gh release upload "$tag" "$copy/$iso" --clobber
fi
gh release upload "$tag" "$copy/$iso.sha256" "$copy/$iso.sig" --clobber
for file in "$iso" "$iso.sha256" "$iso.sig"; do
    arrived "https://github.com/$github/releases/download/$tag/$file" "$copy/$file" || fail "с GitHub скачивается не тот $file, запусти ещё раз"
done

printf '\nГотово. AMS %s: https://github.com/%s/releases/tag/%s\nISO: %s\n' "$version" "$github" "$tag" "$copy/$iso"
