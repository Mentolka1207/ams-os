#!/usr/bin/env bash
# Запуск AMS в QEMU.
#   ci/vm.sh        консоль с входом под root, выход: poweroff или Ctrl-A X
#   ci/vm.sh test   автотест: загрузиться, проверить систему, выключиться
# Образ не меняется: каждый запуск работает на временной копии изменений.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
disk=out/image/ams.raw
[ -f "$disk" ] || { echo "нет $disk, сначала ci/check.sh" >&2; exit 1; }

find_file() { local f; for f in "$@"; do [ -f "$f" ] && { echo "$f"; return; }; done; echo "не найдена прошивка OVMF" >&2; exit 1; }
code=$(find_file /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd)
vars=$(find_file /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/edk2/x64/OVMF_VARS.4m.fd)
tmp=$(mktemp -d)
server=
trap '[ -z "$server" ] || kill "$server" 2>/dev/null; rm -rf "$tmp"' EXIT
cp "$vars" "$tmp/vars.fd"

# Репозиторий для pacman: виртуальная машина видит этот компьютер как 10.0.2.2.
repo=out/repo/$(uname -m)
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
python3 -m http.server --bind 127.0.0.1 --directory "$repo" "$port" > "$tmp/http.log" 2>&1 &
server=$!
tmpfiles="f /etc/pacman.d/vm.conf 0644 root root - [ams]\\nServer = http://10.0.2.2:$port\\n"

args=(-machine q35 -m 2048 -smp 2 -nographic -no-reboot
    -drive "if=pflash,format=raw,readonly=on,file=$code"
    -drive "if=pflash,format=raw,file=$tmp/vars.fd"
    -drive "if=none,id=disk,format=raw,snapshot=on,file=$disk"
    -device virtio-blk-pci,drive=disk,bootindex=1
    -netdev user,id=net -device virtio-net-pci,netdev=net,romfile=
    -device virtio-rng-pci
    -smbios "type=11,value=io.systemd.credential.binary:tmpfiles.extra=$(base64 -w0 <<< "$tmpfiles")")
if [ -w /dev/kvm ]; then args+=(-accel kvm -cpu host); else args+=(-accel tcg -cpu max); fi

if [ "${1:-}" != test ]; then
    # Пароль root в образе закрыт. Вход без пароля даёт только эта ВМ, через её прошивку.
    exec_args=(-smbios "type=11,value=io.systemd.credential:agetty.autologin=root")
    qemu-system-x86_64 "${args[@]}" "${exec_args[@]}"
    exit
fi

# Проверка передаётся снаружи, в образе её нет.
script=$(cat <<'END'
set -u
fail=0
ok() { echo "AMS-TEST ok: $*"; }
bad() { echo "AMS-TEST FAIL: $*"; fail=1; }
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
# Удалить пакет, скачать его заново по сети, поставить и сверить каждый файл.
pacman -R --noconfirm --noprogressbar less && [ ! -e /usr/bin/less ] \
    && pacman -Sy --noconfirm --noprogressbar less && pacman -Qkk less && less --version > /dev/null \
    && ok "pacman удаляет и ставит пакеты" || bad "pacman"
state=$(systemctl is-system-running --wait)
failed=$(systemctl --failed --no-legend --plain --no-pager)
[ -z "$failed" ] && ok "упавших служб нет, состояние $state" || bad "$failed"
[ $fail = 0 ] && echo AMS-TEST-RESULT=PASS || echo AMS-TEST-RESULT=FAIL
END
)
unit=$(cat <<END
[Unit]
Description=AMS boot test
After=multi-user.target
[Service]
Type=exec
ExecStart=/usr/bin/bash -c "echo $(base64 -w0 <<< "$script") | base64 -d | bash"
ExecStopPost=/usr/bin/systemctl poweroff --no-block
StandardOutput=tty
StandardError=tty
TTYPath=/dev/ttyS1
END
)
log=out/logs/boot.log
result=out/logs/boot-test.log
mkdir -p out/logs
rm -f "$result"
# Тест пишет во второй порт: на первом живёт приглашение входа и при старте сбрасывает его.
timeout "${BOOT_TIMEOUT:-600}" qemu-system-x86_64 "${args[@]}" \
    -serial mon:stdio -serial "file:$result" \
    -smbios "type=11,value=io.systemd.credential.binary:systemd.extra-unit.ams-test.service=$(base64 -w0 <<< "$unit")" \
    -smbios "type=11,value=io.systemd.stub.kernel-cmdline-extra=systemd.wants=ams-test.service" \
    -smbios "type=11,value=io.systemd.credential:agetty.autologin=root" \
    < /dev/null > "$log" 2>&1 || true
tr -d '\r' < "$result" | grep -a 'AMS-TEST' || true
if ! grep -aq 'AMS-TEST-RESULT=PASS' "$result"; then
    tail -n 40 "$log"
    echo "ОШИБКА: загрузка не прошла проверку, журналы $log и $result" >&2
    exit 1
fi
