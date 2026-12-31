#!/usr/bin/env bash
# Проверка установочного образа в QEMU, как на ноутбуке с одной флешкой:
# 1. ISO записан на USB-флешку, рядом внутренний NVMe с Windows. AMS ставится на ту же флешку.
# 2. Диск Windows не изменился ни на байт, флешка загружается, система работает.
# 3. Установленная система обновляется, прежняя загружается из меню, откат её возвращает.
# 4. Тот же ISO грузится и с виртуального привода.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
iso=out/iso/ams.iso
[ -f "$iso" ] || { echo "нет $iso, сначала ci/iso.sh" >&2; exit 1; }
# shellcheck source=ci/lib.sh
. ci/lib.sh
serve_repo
export BOOT_TIMEOUT=${BOOT_TIMEOUT:-1200}
fail() { printf 'ОШИБКА: %s\n' "$*" >&2; exit 1; }

# Флешка на 16 ГБ и диск, размеченный как у Windows: ESP с её загрузчиком, MSR и раздел NTFS.
work=out/iso/test
rm -rf "$work"
mkdir -p "$work"
stick=$work/stick.raw
windows=$work/windows.raw
cp --sparse=always "$iso" "$stick"
truncate -s 16G "$stick"
truncate -s 9G "$windows"
sfdisk --quiet "$windows" <<END
label: gpt
start=1MiB, size=100MiB, type=uefi
size=16MiB, type=e3c9e316-0b5c-4db8-817d-f92df00215ae
type=ebd0a0a2-b9e5-4433-87c0-68b6b72699c7
END
mkfs.vfat --offset 2048 -F 32 "$windows" $((100 * 1024)) > /dev/null
MTOOLS_SKIP_CHECK=1 mmd -i "$windows@@1M" ::/EFI ::/EFI/Microsoft ::/EFI/Microsoft/Boot
printf '\xeb\x52\x90NTFS    ' | dd of="$windows" bs=1M seek=117 conv=notrunc status=none
before=$(sha256sum < "$windows")

usb=(-device qemu-xhci,id=xhci
    -drive "if=none,id=stick,format=raw,file=$stick"
    -device usb-storage,bus=xhci.0,drive=stick,removable=on,bootindex=1
    -drive "if=none,id=windows,format=raw,file=$windows"
    -device nvme,serial=windows,drive=windows)

echo "Установка на флешку, с которой загружен образ"
install=$(cat <<'END'
systemctl is-active --quiet ams-keyring.service && ok "ключи pacman готовы" || bad "ams-keyring.service"
findmnt -no FSTYPE / | grep -qxE 'rootfs|tmpfs' && ok "живая система в памяти" || bad "корень $(findmnt -no FSTYPE /)"
console_on_screen
modinfo rtw89_8852be > /dev/null && [ -e /usr/lib/firmware/rtw89/rtw8852b_fw-1.bin.zst ] && ok "драйвер Wi-Fi и прошивка на месте" || bad "нет драйвера Wi-Fi"
systemctl is-active --quiet iwd && ok "служба iwd" || bad "iwd"
printf 'nvme0n1\n' | ams-install > /tmp/refused 2>&1
grep -q 'nvme0n1 .*нельзя: на нём Windows' /tmp/refused && grep -q '^Выбери одно из: sda$' /tmp/refused \
    && ok "диск с Windows выбрать нельзя" || { cat /tmp/refused; bad "диск с Windows"; }
printf 'sda\nmaxim\nпароль\nпароль\nroot-pw\nroot-pw\ntest-host\nEurope/Berlin\nno\n' | ams-install > /tmp/cancelled 2>&1
grep -q 'диск не изменён' /tmp/cancelled && [ -z "$(lsblk -nro LABEL /dev/sda | grep ams-root)" ] \
    && ok "без подтверждения ничего не стирается" || bad "отмена"
# Часы спешат на два часа и возвращаются назад, как только установщик создал свой ключ.
systemctl stop systemd-timesyncd
date -s '+2 hours' > /dev/null
(until compgen -G '/tmp/tmp.*/gnupg/private-keys-v1.d/*.key' > /dev/null; do sleep 0.05; done
    date -s '-2 hours' > /dev/null; touch /tmp/clock-back) &
if printf 'sda\nmaxim\nпароль\nпароль\nroot-pw\nroot-pw\ntest-host\nEurope/Berlin\nsda\n' | ams-install > /tmp/log 2>&1
then ok "установка закончена"; else cat /tmp/log; bad "установка"; fi
[ -e /tmp/clock-back ] && ok "скачок часов во время установки не помешал" || bad "часы не переводились"
check_units
finish
END
)
run_test iso-install "$test_head$install" -m 3072 "${usb[@]}"
[ "$(sha256sum < "$windows")" = "$before" ] || fail "диск с Windows изменился"
echo "Диск с Windows не изменился"

echo "Первая загрузка установленной системы"
cp "$ovmf_vars" "$tmp/vars.fd"
installed=$(cat <<'END'
[ "$(findmnt -no FSROOT /)" = /@ ] && [ "$(findmnt -no FSROOT /home)" = /@home ] && ok "корень и /home в своих подтомах" || bad "$(findmnt -nl)"
[ "$(lsblk -ndo TRAN "/dev/$(lsblk -ndo PKNAME "$(findmnt -nvo SOURCE /)")")" = usb ] && ok "корень на USB" || bad "корень не на USB"
[ "$(cat /proc/sys/kernel/hostname)" = test-host ] && ok "имя компьютера" || bad "имя $(cat /proc/sys/kernel/hostname)"
[ "$(date +%Z)" = CET ] || [ "$(date +%Z)" = CEST ] && ok "часовой пояс" || bad "пояс $(date +%Z)"
grep -q LOCAL /etc/adjtime && ok "часы как у Windows" || bad "adjtime"
[ "$(passwd -S maxim | cut -d' ' -f2)" = P ] && [ "$(passwd -S root | cut -d' ' -f2)" = P ] && ok "пароли заданы" || bad "пароли"
id -nG maxim | grep -qw wheel && id -nG maxim | grep -qw audio && [ "$(stat -c %U /home/maxim)" = maxim ] && ok "пользователь maxim" || bad "пользователь"
# su берёт пароль только с терминала, его даёт script. Пауза нужна, чтобы su успел спросить.
login_with() { (sleep 5; echo "$1"; sleep 5) | su -s /usr/bin/bash nobody -c "script -qec 'su maxim -c id' /dev/null" | grep -q 'uid=.*maxim'; }
login_with пароль && ok "вход по паролю" || bad "вход по паролю"
login_with неверно && bad "неверный пароль принят" || ok "неверный пароль отвергнут"
systemctl is-active --quiet ams-power.socket && ok "служба кнопок питания" || bad "ams-power.socket"
systemctl is-active --quiet iwd systemd-networkd systemd-resolved && ok "службы сети" || bad "службы сети"
console_on_screen
/usr/lib/systemd/systemd-networkd-wait-online --timeout=60 && ok "сеть" || bad "сеть"
check_commands
check_signatures
check_security maxim пароль
for file in rtw89/rtw8852b_fw-1.bin rtl_bt/rtl8852bu_fw.bin rtl_bt/rtl8852bu_config.bin intel/sof/sof-rpl-s.ri intel/sof-tplg/sof-hda-generic-2ch.tplg; do
    [ -s "/usr/lib/firmware/$file.zst" ] && ok "прошивка $file" || bad "нет прошивки $file"
done
# Без видеокарты установщик её пакеты не ставит, поэтому ставим сами.
for name in linux-firmware-nvidia linux-firmware-amdgpu nvidia-open nvidia-utils; do
    pacman -Q $name 2> /dev/null && bad "лишний пакет $name"
done
pacman -S --noconfirm --noprogressbar linux-firmware-nvidia && zstd -tq /usr/lib/firmware/nvidia/gb207/gsp/{gsp,fmc,bootloader}-570.144.bin.zst \
    && ok "прошивка RTX 5050" || bad "прошивка RTX 5050"
pacman -S --noconfirm --noprogressbar linux-firmware-amdgpu nvidia-utils && ams-gpu nvidia \
    && nvidia-smi | grep -q "couldn't communicate with the NVIDIA driver" && ok "драйвер NVIDIA и прошивки AMD" || bad "драйвер NVIDIA или прошивки AMD"
missing=$(ldd /usr/lib/lib{EGL_nvidia.so.0,GLESv2_nvidia.so.2,{GLX_nvidia.so.0,nvidia-{eglcore,glsi,glvkspirv,rtcore,present}.so.*},nvidia-egl-{gbm,wayland2}.so.1} /usr/lib/gbm/nvidia-drm_gbm.so | grep "not found")
[ -z "$missing" ] && ok "библиотеки NVIDIA для рабочего стола" || bad "$missing"
command -v niri-session > /dev/null && su maxim -c "niri validate -c /etc/niri/config.kdl" && ok "niri установлен" || bad "niri"
# Видеокарты с ускорением здесь нет, поэтому вход обязан стать текстовым.
[ "$(systemctl is-enabled greetd)" = enabled ] && ok "экран входа включён" || bad "greetd: $(systemctl is-enabled greetd)"
for _ in {1..60}; do pgrep -x agreety > /dev/null && break; sleep 1; done
pgrep -x agreety > /dev/null && ok "без ускорения вход текстовый" || bad "вход: $(journalctl --no-pager -b -u greetd -n 20)"
rm -f /efi/loader/entries/*.conf
pacman -S --noconfirm --noprogressbar linux && ls /efi/loader/entries/*.conf > /dev/null && ok "pacman обновляет ядро в загрузчике" || bad "ядро не попало в загрузчик"
check_units
finish
END
)
# Рядом с Windows часы компьютера идут по местному времени.
run_test iso-installed "$test_head$installed" -m 2048 "${usb[@]}" \
    -rtc "base=$(TZ=Europe/Berlin date +%Y-%m-%dT%H:%M:%S)" \
    -smbios "$(printf '%s\n' "$tmpfiles" | credential tmpfiles.extra)"

# Обновление и откат. Пакеты в репозитории те же, поэтому установленные выдаём за старые: правим их версию
# в базе pacman. Между запусками прошивка помнит выбор строки в меню загрузки, vars.fd остаётся прежним.
boot_installed() { run_test "$1" "$test_head$2" -m 2048 "${usb[@]}" -smbios "$(printf '%s\n' "$tmpfiles" | credential tmpfiles.extra)"; }

echo "Обновление"
boot_installed iso-update "$(cat <<'END'
/usr/lib/systemd/systemd-networkd-wait-online --timeout=60 || bad "сеть"
ams-update < /dev/null | grep -q "Обновлений нет" && ok "обновлять нечего" || bad "лишние обновления: $(pacman -Qu)"
ams-update rollback < /dev/null && bad "откат без сохранённой системы" || ok "без обновления откатывать нечего"
older less
older linux
systemctl start ams-update-check && grep -q "^available [0-9]" /run/ams-update.state && [ "$(pacman -Q less)" = "less 0-1" ] && ok "проверка находит обновление: $(cat /run/ams-update.state)" || bad "проверка: $(journalctl --no-pager -b -u ams-update-check)"
echo n | ams-update | grep -q "ничего не изменено" && [ ! -e /efi/ams-previous ] && ok "от обновления можно отказаться" || bad "отказ"
echo сеть > /home/maxim/file
echo старое > /etc/ams-test
echo y | ams-update && [ -z "$(pacman -Qu)" ] && pacman -Qk less linux && [ "$(pacman -Q less)" != "less 0-1" ] && ok "ams-update обновил пакеты и ядро" || bad "ams-update"
echo новое > /etc/ams-test
echo новое > /home/maxim/file
bootctl --json=short list | grep -q '"id":"ams-previous.conf"' && ok "прежняя система есть в меню загрузки" || bad "меню загрузки"
bootctl set-oneshot ams-previous.conf || bad "bootctl set-oneshot"
finish
END
)"

echo "Прежняя система из меню загрузки и откат"
boot_installed iso-previous "$(cat <<'END'
[ "$(findmnt -no FSROOT /)" = /@previous ] && [ "$(findmnt -no FSROOT /home)" = /@home ] && ok "загрузилась прежняя система" || bad "корень $(findmnt -no FSROOT /)"
[ "$(cat /etc/ams-test)" = старое ] && [ "$(pacman -Q less)" = "less 0-1" ] && ok "программы и настройки прежние" || bad "$(cat /etc/ams-test) $(pacman -Q less)"
echo y | ams-update && bad "обновилась прежняя система" || ok "прежнюю систему обновлять нельзя"
check_units
echo y | ams-update rollback && ok "откат" || bad "откат"
finish
END
)"

echo "После отката"
boot_installed iso-rollback "$(cat <<'END'
[ "$(findmnt -no FSROOT /)" = /@ ] && ok "по умолчанию грузится обычная система" || bad "корень $(findmnt -no FSROOT /)"
[ "$(cat /etc/ams-test)" = старое ] && [ "$(pacman -Q less)" = "less 0-1" ] && ok "программы и настройки прежние" || bad "$(cat /etc/ams-test) $(pacman -Q less)"
[ "$(cat /home/maxim/file)" = новое ] && ok "файлы в /home не тронуты" || bad "/home: $(cat /home/maxim/file)"
grep -q 'subvol=@ ' /etc/fstab && ! grep -q previous /etc/fstab /etc/kernel/cmdline /proc/cmdline && ok "следов отката в настройках нет" || bad "$(cat /etc/fstab)"
/usr/lib/systemd/systemd-networkd-wait-online --timeout=60 || bad "сеть"
systemctl start ams-update.service && [ -z "$(pacman -Qu)" ] && grep -q "^done " /run/ams-update.state && ok "после отката обновление ставится снова, служба без вопросов" || bad "повторное обновление: $(cat /run/ams-update.state; journalctl --no-pager -b -u ams-update -n 30)"
systemctl start ams-update-check && grep -q "^done " /run/ams-update.state && ok "до перезагрузки панель помнит об обновлении" || bad "$(cat /run/ams-update.state)"
# Откат без перезагрузки в прежнюю систему.
echo y | ams-update rollback && [ "$(findmnt -no FSROOT /)" = /@failed ] && ok "откат из работающей системы" || bad "откат из работающей системы"
echo y | ams-update && bad "обновление до перезагрузки" || ok "после отката нужна перезагрузка"
check_units
finish
END
)"
boot_installed iso-rollback-live '[ "$(findmnt -no FSROOT /)" = /@ ] && [ "$(pacman -Q less)" = "less 0-1" ] && ok "откат действует после перезагрузки" || bad "корень $(findmnt -no FSROOT /)"; check_units; finish'

echo "Загрузка ISO с виртуального привода"
cp "$ovmf_vars" "$tmp/vars.fd"
run_test iso-cdrom "$test_head"'ok "ISO загрузился с привода"; check_units; finish' -m 3072 -cdrom "$iso"
rm -rf "$work"
