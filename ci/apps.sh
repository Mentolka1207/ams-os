#!/usr/bin/env bash
# Собирает программы магазина: проверки, пакеты, подпись, каталог. Публикует их ci/publish-apps.sh.
#   ci/apps.sh             все программы из recipes/apps
#   ci/apps.sh ams-notes   только эту, остальные должны быть уже собраны
# Результат лежит в out/repo рядом с пакетами системы: база apps и catalog.tar.zst с подписью.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
. ci/jobs.sh
repo=out/repo/$(uname -m)
export GNUPGHOME=${AMS_KEYS:-$HOME/.local/share/ams-keys}
GPG_TTY=$(tty) || GPG_TTY=
export GPG_TTY

cargo build --quiet --locked --release --manifest-path tools/forge/Cargo.toml
forge=tools/forge/target/release/forge
if [ $# = 0 ]; then
    for dir in recipes/apps/*/; do set -- "$@" "$(basename "$dir")"; done
fi
"$forge" build "$@" | grep -v '^без изменений' || true
"$forge" repo
rm -f "$repo"/catalog.tar.zst{,.sig}
python3 -I ci/catalog.py "$repo" "$repo/catalog.tar.zst"
key=$(head -n 1 recipes/base/ams-keyring/files/ams-trusted | cut -d: -f1)
gpg --quiet --local-user "$key" --detach-sign --output "$repo/catalog.tar.zst.sig" "$repo/catalog.tar.zst"
