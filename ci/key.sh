#!/usr/bin/env bash
# Создаёт ключ подписи пакетов. Запускается один раз на машине, где собираются пакеты.
# Закрытый ключ остаётся в $AMS_KEYS (по умолчанию ~/.local/share/ams-keys) и в git не попадает.
# Открытый ключ ложится в рецепт ams-keyring, его нужно закоммитить.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
export GNUPGHOME=${AMS_KEYS:-$HOME/.local/share/ams-keys}
GPG_TTY=$(tty) || GPG_TTY=
export GPG_TTY
files=recipes/base/ams-keyring/files

fingerprint() { gpg --batch --with-colons --list-secret-keys 2>/dev/null | awk -F: '$1 == "fpr" { print $10; exit }'; }

mkdir -p "$GNUPGHOME"
chmod 700 "$GNUPGHOME"
if [ -z "$(fingerprint)" ]; then
    if [ -s "$files/ams.gpg" ] && [ "${1:-}" != --replace ]; then
        echo "В рецепте уже есть открытый ключ, а закрытого в $GNUPGHOME нет." >&2
        echo "Верни закрытый ключ из копии. Новый ключ вместо старого: ci/key.sh --replace" >&2
        exit 1
    fi
    # AMS_KEY_UNPROTECTED=1 для одноразовых ключей в автоматической проверке.
    if [ -n "${AMS_KEY_UNPROTECTED:-}" ]; then protect=(--batch --pinentry-mode loopback --passphrase ''); else protect=(); fi
    gpg --quiet "${protect[@]}" --quick-generate-key 'AMS packages' ed25519 sign never
fi
key=$(fingerprint)
gpg --quiet --export --export-options export-minimal "$key" > "$files/ams.gpg"
echo "$key:4:" > "$files/ams-trusted"
cat <<END
Ключ: $key
Закрытая часть: $GNUPGHOME
Сделай её копию вне этого компьютера: без неё нельзя выпустить обновления, которые примет AMS.
END
