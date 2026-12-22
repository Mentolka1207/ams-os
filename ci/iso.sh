#!/usr/bin/env bash
# Собирает установочный образ out/iso/ams.iso из готового репозитория.
# Он грузится через UEFI и с флешки, и с виртуального привода.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
arch=$(uname -m)
[ "$arch" = x86_64 ] || { echo "ISO пока собирается только для x86_64" >&2; exit 1; }
repo=out/repo/$arch
out=out/iso

# В репозитории могут лежать пакеты прошлых версий, на ISO нужны только те, что есть в базе.
rm -rf "$out/repo"
mkdir -p "$out/repo"
bsdtar -xOf "$repo/ams.db.tar.gz" '*/desc' | awk '/^%FILENAME%$/ { getline; print }' |
    while read -r file; do cp "$repo/$file" "$repo/$file.sig" "$out/repo/"; done
cp -L "$repo/ams.db" "$repo/ams.db.sig" "$out/repo/"

ci/image.sh iso --force build

esp=$out/esp.img
uki=$out/ams-live.efi
# Запас 4 МБ на служебные данные FAT.
size=$(($(stat -c %s "$uki") / 1048576 + 5))
rm -f "$esp"
truncate -s "$((size < 40 ? 40 : size))M" "$esp"
mkfs.vfat --invariant -F 32 -n AMS-LIVE "$esp" > /dev/null
MTOOLS_SKIP_CHECK=1 mmd -i "$esp" ::/EFI ::/EFI/BOOT
MTOOLS_SKIP_CHECK=1 mcopy -i "$esp" "$uki" ::/EFI/BOOT/BOOTX64.EFI

# Образ раздела лежит внутри ISO и отмечен в GPT как ESP: так его видят и флешка, и привод.
# boot-load-size 1: размер в этом поле не бывает больше 32 МБ, с единицей прошивка читает до конца.
root=$out/root
rm -rf "$root"
mkdir "$root"
mv "$esp" "$root/"
echo "Установочный образ AMS. Запиши его на флешку целиком, копирование файлов не поможет." > "$root/README.txt"
rm -f "$out/ams.iso"
xorriso -as mkisofs -quiet -V AMS -o "$out/ams.iso" \
    -e esp.img -no-emul-boot -boot-load-size 1 -efi-boot-part --efi-boot-image "$root"
rm -rf "$root"
(cd "$out" && sha256sum ams.iso > ams.iso.sha256)
ls -sh "$out/ams.iso"
