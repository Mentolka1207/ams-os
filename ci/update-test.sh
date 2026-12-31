#!/usr/bin/env bash
# Проверка в QEMU: прежний выпуск AMS обновляется до собранного командой ams-update и возвращается обратно.
#   ci/update-test.sh <ISO прежнего выпуска>
# ISO должен быть подписан тем же ключом, что и пакеты в out/repo.
set -euo pipefail
iso=$(readlink -f "${1:?нужен ISO прежнего выпуска}")
cd "$(dirname "$(readlink -f "$0")")/.."
# shellcheck source=ci/lib.sh
. ci/lib.sh
serve_repo
export BOOT_TIMEOUT=${BOOT_TIMEOUT:-1200}
truncate -s 16G "$tmp/disk.raw"
disk=(-m 3072 -drive "if=none,id=disk,format=raw,file=$tmp/disk.raw,cache=unsafe" -device virtio-blk-pci,drive=disk,bootindex=1)

echo "Установка прежнего выпуска"
install=$(cat <<'END'
printf 'vda\nmaxim\nпароль\nпароль\nroot-pw\nroot-pw\ntest-host\nEurope/Berlin\nvda\n' | ams-install > /tmp/log 2>&1 \
    && ok "установлена $(. /etc/os-release; echo "$PRETTY_NAME")" || { cat /tmp/log; bad "установка"; }
finish
END
)
run_test update-install "$test_head$install" "${disk[@]}" \
    -drive "if=none,id=stick,format=raw,readonly=on,file=$iso" -device qemu-xhci -device usb-storage,drive=stick,bootindex=0
cp "$ovmf_vars" "$tmp/vars.fd"
boot() { run_test "$1" "$test_head$2" "${disk[@]}" -smbios "$(printf '%s\n' "$tmpfiles" | credential tmpfiles.extra)"; }

echo "Обновление"
boot update-new "$(cat <<'END'
/usr/lib/systemd/systemd-networkd-wait-online --timeout=60 || bad "сеть"
install -d -o maxim -g maxim /home/maxim/.config /home/maxim/.config/ams
echo '[{"id":1,"title":"Поезд","date":"2027-01-10","time":"08:30","remind":10}]' > /home/maxim/.config/ams/calendar.json
sha256sum /home/maxim/.config/ams/calendar.json > /home/maxim/calendar.sum
pacman -Q | sort > /home/maxim/before
echo y | ams-update > /tmp/log 2>&1 && ok "ams-update" || bad "ams-update: $(tail -n 60 /tmp/log)"
grep -E "warning|error|Предупреждение" /tmp/log | sort -u | head -n 20
[ -z "$(pacman -Qu)" ] && ok "обновлять больше нечего" || bad "осталось: $(pacman -Qu)"
finish
END
)"
echo "Новая система"
boot update-check "$(cat <<'END'
. /etc/os-release
ok "загрузилась $PRETTY_NAME, ядро $(uname -r)"
sha256sum -c /home/maxim/calendar.sum && ok "calendar.json не изменился" || bad "calendar.json"
for name in ams-desktop ams-calendar ams-calculator ams-store ams-graphics ams-flatpak ams-portal flatpak xdg-desktop-portal; do pacman -Qk $name > /dev/null || bad "нет $name"; done
# Вход в учётную запись, которая была до обновления: Flathub подключается сам, сеть для этого не нужна.
systemctl start user@1000
as_maxim() { su maxim -c "XDG_RUNTIME_DIR=/run/user/1000 ${*@Q}"; }
for _ in {1..40}; do as_maxim systemctl --user is-active --quiet ams-flathub && break; sleep 0.5; done
[ "$(as_maxim flatpak remotes --user --columns=name)" = flathub ] && ok "Flathub подключён и после обновления" || bad "Flathub: $(as_maxim systemctl --user status ams-flathub)"
as_maxim systemctl --user show-environment | grep -q "^XDG_DATA_DIRS=/home/maxim/.local/share/flatpak/exports/share:" && ok "программы Flatpak попадут в меню" || bad "окружение: $(as_maxim systemctl --user show-environment)"
[ "$(cut -d' ' -f1 /home/maxim/before | comm -23 - <(pacman -Qq | sort))" = "" ] && ok "ни один пакет не пропал" || bad "пропали пакеты"
systemctl is-active --quiet ams-store.socket ams-power.socket && ok "служба магазина ждёт просьб" || bad "ams-store.socket"
grep -q "^Server = " /etc/ams/store.conf || bad "адрес магазина"
check_units
[ "$(stat -c %a /home/maxim)" = 700 ] && [ "$(id -u maxim)" = 1000 ] && ok "домашняя папка закрыта и после обновления" || bad "права /home/maxim: $(stat -c %a /home/maxim)"
systemctl is-active --quiet ams-update-check.timer && ok "проверка обновлений включена" || bad "ams-update-check.timer"
echo y | ams-update rollback > /tmp/log 2>&1 && ok "откат" || bad "откат: $(cat /tmp/log)"
finish
END
)"
echo "После отката"
boot update-back "$(cat <<'END'
pacman -Q | sort | cmp - /home/maxim/before && ! pacman -Q flatpak 2> /dev/null && ok "после отката пакеты прежние: $(. /etc/os-release; echo "$PRETTY_NAME")" || bad "пакеты после отката"
sha256sum -c /home/maxim/calendar.sum && [ -x /usr/bin/ams-calendar ] && ok "календарь и события на месте" || bad "календарь"
check_units
finish
END
)"
