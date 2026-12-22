#!/usr/bin/env bash
# Запуск AMS в QEMU.
#   ci/vm.sh        консоль с входом под root, выход: poweroff или Ctrl-A X
#   ci/vm.sh test   автотест: загрузиться, проверить систему, выключиться
# Образ не меняется: каждый запуск работает на временной копии изменений.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
disk=out/image/ams.raw
[ -f "$disk" ] || { echo "нет $disk, сначала ci/check.sh" >&2; exit 1; }

# shellcheck source=ci/lib.sh
. ci/lib.sh
serve_repo
args+=(-m 2048
    -drive "if=none,id=disk,format=raw,snapshot=on,file=$disk"
    -device virtio-blk-pci,drive=disk,bootindex=1
    -smbios "$(printf '%s\n' "$tmpfiles" | credential tmpfiles.extra)")

if [ "${1:-}" != test ]; then
    # Пароль root в образе закрыт. Вход без пароля даёт только эта ВМ, через её прошивку.
    exec_args=(-smbios "type=11,value=io.systemd.credential:agetty.autologin=root")
    qemu-system-x86_64 "${args[@]}" "${exec_args[@]}"
    exit
fi

script=$(cat <<'END'
. /etc/os-release
[ "$ID" = ams ] && ok "$PRETTY_NAME" || bad "ID=$ID"
case $(uname -r) in 7.4*-ams) ok "ядро $(uname -r)" ;; *) bad "ядро $(uname -r)" ;; esac
[ "$(findmnt -no FSTYPE /)" = btrfs ] && ok "корень на btrfs" || bad "корень $(findmnt -no FSTYPE /)"
[ -d /sys/firmware/efi ] && ok "загрузка через UEFI" || bad "не UEFI"
[ "$(cat /proc/1/comm)" = systemd ] && ok "PID 1 systemd" || bad "PID 1 $(cat /proc/1/comm)"
busctl --no-pager status org.freedesktop.login1 > /dev/null && ok "D-Bus и logind" || bad "D-Bus или logind"
dmesg | grep "landlock: Up and running" > /dev/null && ok "Landlock включён" || bad "нет Landlock"
/usr/lib/systemd/systemd-networkd-wait-online --timeout=60 && ok "сеть: $(networkctl status --no-pager | sed -n 's/^ *Address: *//p')" || bad "сеть не поднялась"
[ "$(readlink -f /etc/resolv.conf)" = /run/systemd/resolve/stub-resolv.conf ] && ok "DNS через systemd-resolved" || bad "resolv.conf: $(readlink -f /etc/resolv.conf)"
# Вход на консоли идёт параллельно с проверкой, поэтому ждём.
for _ in {1..60}; do systemctl is-active --quiet user@0.service && break; sleep 1; done
systemctl is-active --quiet user@0.service && ok "сеанс пользователя через PAM" || bad "нет user@0.service"
su -s /usr/bin/bash nobody -c 'grep -q "^nobody:" /etc/passwd' && ok "su через PAM" || bad "su"
free -m | grep -q '^Mem:' && ok "free: $(free -m | sed -n 's/^Mem: *\([0-9]*\).*/\1/p') МБ" || bad "free"
check_signatures
check_units
finish
END
)
run_test boot "$test_head$script" -smbios "type=11,value=io.systemd.credential:agetty.autologin=root"
