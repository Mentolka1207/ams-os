#!/usr/bin/env bash
# Запуск AMS в QEMU.
#   ci/vm.sh        консоль с входом под root, выход: poweroff или Ctrl-A X
#   ci/vm.sh niri   окно с рабочим столом niri под пользователем tester, пароля у него нет
#   ci/vm.sh test   автотест: загрузиться, проверить систему, рабочий стол и драйверы, повторить на устройствах VMware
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

# niri рисует только через видеокарту. В QEMU её заменяет virtio, рисует этот компьютер.
gpu=(-vga none -device virtio-vga-gl -device virtio-tablet-pci -device virtio-keyboard-pci)
# Без пользователя служба с User= не начнётся, поэтому его создаёт отдельная.
user_unit=$(cat <<'END'
[Unit]
Description=Пользователь tester для проверки
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/bin/useradd --create-home --groups audio,video,render tester
END
)
# Пользователь входит на первой консоли, как за настоящим компьютером, и запускает niri-session.
desktop_unit=$(cat <<'END'
[Unit]
Description=Рабочий стол niri для проверки
After=multi-user.target desktop-user.service
Requires=desktop-user.service
Conflicts=getty@tty1.service
[Service]
User=tester
PAMName=login
WorkingDirectory=/home/tester
Environment=XDG_SEAT=seat0 XDG_VTNR=1 XDG_SESSION_TYPE=tty SHELL=/usr/bin/bash
TTYPath=/dev/tty1
TTYReset=yes
StandardInput=tty
StandardOutput=journal
ExecStart=/usr/bin/bash -l -c niri-session
END
)
desktop_args=(-smbios "$(credential systemd.extra-unit.desktop-user.service <<< "$user_unit")"
    -smbios "$(credential systemd.extra-unit.desktop.service <<< "$desktop_unit")")

if [ "${1:-}" = niri ]; then
    # -nographic отключает окно, поэтому консоль настраиваем сами.
    for i in "${!args[@]}"; do if [ "${args[i]}" = -nographic ]; then unset "args[i]"; fi; done
    qemu-system-x86_64 "${args[@]}" "${gpu[@]}" "${desktop_args[@]}" -display gtk,gl=on -serial mon:stdio \
        -smbios "$(printf '[Unit]\nWants=desktop.service\n' | credential systemd.unit-dropin.multi-user.target)"
    exit
fi

if [ "${1:-}" != test ]; then
    # Пароль root в образе закрыт. Вход без пароля даёт только эта ВМ, через её прошивку.
    exec_args=(-smbios "type=11,value=io.systemd.credential:agetty.autologin=root")
    qemu-system-x86_64 "${args[@]}" "${exec_args[@]}"
    exit
fi

# Обычная прошивка Ubuntu не видит диски PVSCSI, для них есть отдельный пакет.
legacy=/usr/share/ovmf/OVMF.legacy.fd
if [ -f /usr/share/ovmf/OVMF.fd ] && [ ! -f "$legacy" ]; then
    echo "нет $legacy, установи его: sudo apt install ovmf-legacy" >&2
    exit 1
fi

script=$(cat <<'END'
# Видеокарт здесь нет, поэтому проверяем, что модули подходят к ядру и что переключатель выбирает нужный.
check_gpu_drivers() {
    local dir name unresolved rtx5050=pci:v000010DEd00002DD8sv000017AAsd00003E3Bbc03sc00i00
    dir=/usr/lib/modules/$(uname -r)
    zstd -qdc "$dir/symvers.zst" > /tmp/symvers
    unresolved=$(depmod -n -e -E /tmp/symvers 2>&1 > /dev/null)
    [ -z "$unresolved" ] && ok "всем модулям хватает символов ядра" || bad "$(head -n 5 <<< "$unresolved")"
    for name in amdgpu nova_core nova_drm; do
        modprobe $name && ok "модуль $name загружается" || bad "модуль $name"
    done
    # Без видеокарты официальный модуль обязан отказаться именно по этой причине.
    modprobe nvidia 2>&1 | grep -q "No such device" && ok "модуль nvidia подходит к ядру" || bad "модуль nvidia: $(dmesg | tail -n 5)"
    chosen() { modprobe --use-blacklist --show-depends "$rtx5050" | sed -n 's|.*/\([^/]*\)\.ko.*|\1|p' | tr - _ | grep -xE 'nouveau|nvidia|nova_core' | sort -u; }
    [ "$(chosen)" = nouveau ] && ok "без выбора работает nouveau" || bad "без выбора: $(chosen)"
    for name in nvidia nova nouveau; do
        ams-gpu $name > /dev/null
        case $(chosen) in $name | ${name}_core) ok "ams-gpu $name" ;; *) bad "ams-gpu $name: $(chosen)" ;; esac
    done
}
check_bluetooth() {
    # Без адаптера служба не нужна и сама не запускается.
    modprobe bluetooth && systemctl start bluetooth && busctl --no-pager status org.bluez > /dev/null \
        && ok "служба Bluetooth" || bad "служба Bluetooth: $(journalctl --no-pager -b -u bluetooth -n 10)"
}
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
# Lenovo LOQ 15IRX10 (83JE), номера из его списка устройств, и VMware Workstation.
check_drivers <<'IDS'
pci:v000010ECd0000B852sv000017AAsd00004853bc02sc80i00 rtw89_8852be
pci:v000010ECd00008168sv000017AAsd000039DCbc02sc00i00 r8169
pci:v00008086d0000A78Bsv000017AAsd00003E3Bbc03sc00i00 i915
pci:v000010DEd00002DD8sv000017AAsd00003E3Bbc03sc00i00 nouveau
pci:v000010DEd00002DD8sv000017AAsd00003E3Bbc03sc00i00 nvidia
pci:v000010DEd00002DD8sv000017AAsd00003E3Bbc03sc00i00 nova_core
pci:v00001002d00007480sv00001002sd00000000bc03sc00i00 amdgpu
pci:v00001002d000015BFsv00001002sd00000000bc03sc00i00 amdgpu
pci:v000010DEd000022ECsv000010DEsd00000000bc04sc03i00 snd_hda_intel
pci:v00008086d00007A50sv000017AAsd0000382Bbc04sc03i80 snd_sof_pci_intel_tgl
pci:v00008086d00007A4Csv000017AAsd0000380Bbc0Csc80i00 intel_lpss_pci
pci:v00008086d0000A71Dsv000017AAsd00003838bc11sc80i00 processor_thermal_device_pci
usb:v0BDAp4853d0000dcE0dsc01dp01icE0isc01ip01in00 btusb
usb:v5986p11ADd0000dcEFdsc02dp01ic0Eisc01ip00in00 uvcvideo
acpi:VPC2004: ideapad_laptop
pci:v000015ADd000007B0sv000015ADsd000007B0bc02sc00i00 vmxnet3
pci:v000015ADd00000405sv000015ADsd00000405bc03sc00i00 vmwgfx
pci:v000015ADd00000740sv000015ADsd00000740bc08sc80i00 vmw_vmci
pci:v00001274d00001371sv00001274sd00001371bc04sc01i00 snd_ens1371
IDS
check_commands
check_gpu_drivers
check_bluetooth
useradd --create-home --groups wheel tester && echo tester:пароль | chpasswd
su tester -c "sudo -S id -u" <<< пароль | grep -qx 0 && ok "sudo с паролем" || bad "sudo"
su tester -c "sudo -k -S id -u" <<< неверно | grep -qx 0 && bad "sudo принял неверный пароль" || ok "sudo отверг неверный пароль"
check_signatures
check_units
finish
END
)
run_test boot "$test_head$script" -smbios "type=11,value=io.systemd.credential:agetty.autologin=root"

echo "Рабочий стол niri"
desktop=$(cat <<'END'
[ -e /dev/dri/renderD128 ] && ok "видеокарта с ускорением" || bad "нет /dev/dri/renderD128"
systemctl start desktop.service || bad "вход на первой консоли"
uid=$(id -u tester)
as_tester() { su tester -c "cd; XDG_RUNTIME_DIR=/run/user/$uid NIRI_SOCKET=$(compgen -G "/run/user/$uid/niri.*.sock" | head -n 1) ${*@Q}"; }
wait_for() { local i; for i in {1..120}; do "$@" > /dev/null 2>&1 && return; sleep 1; done; return 1; }
wait_for as_tester niri msg version && ok "niri отвечает: $(as_tester niri msg version | tr -s '\n' ' ')" \
    || { bad "niri не запустился"; as_tester journalctl --user --no-pager -b -n 60; journalctl --no-pager -b -u desktop -n 20; }
as_tester niri msg outputs | grep -q Virtual-1 && ok "монитор найден" || bad "монитор: $(as_tester niri msg outputs)"
session=$(loginctl show-user tester --property=Display --value)
loginctl show-session "$session" | grep -qx Seat=seat0 && ok "сеанс на seat0" || bad "сеанс $session"
as_tester niri validate -c /etc/niri/config.kdl 2>&1 | grep -q "config is valid" && ok "настройки niri верны" || bad "настройки niri"
[ "$(as_tester fc-match monospace:lang=ru family)" = "DejaVu Sans Mono" ] && ok "шрифт с кириллицей" || bad "шрифт: $(as_tester fc-match monospace)"
as_tester niri msg action spawn -- foot sh -c 'echo; echo "  AMS: привет, niri!"; echo; uname -a; sleep 1000'
window() { as_tester niri msg windows | grep -q "App ID: \"$1\""; }
wait_for window foot && ok "окно терминала foot" || bad "нет окна foot: $(as_tester niri msg windows)"
as_tester niri msg action spawn -- fuzzel
layer() { as_tester niri msg layers | grep -q launcher; }
wait_for layer && ok "меню fuzzel" || bad "нет меню fuzzel: $(as_tester niri msg layers)"
sleep 10
as_tester niri msg action screenshot-screen --path /tmp/desktop.png
wait_for test -s /tmp/desktop.png && sleep 2 && ok "снимок экрана" || bad "снимок экрана"
stty -F /dev/ttyS2 raw && base64 -w0 /tmp/desktop.png > /dev/ttyS2
failed=$(as_tester systemctl --user --failed --no-legend --plain --no-pager)
[ -z "$failed" ] && ok "в сеансе упавших служб нет" || { bad "$failed"; as_tester journalctl --user --no-pager -b -n 40; }
as_tester niri msg action quit --skip-confirmation 2> /dev/null
stopped() { ! systemctl is-active --quiet desktop.service; }
wait_for stopped && ok "выход из niri" || bad "niri-session не завершился"
check_units
finish
END
)
cp "$ovmf_vars" "$tmp/vars.fd"
# Окно QEMU рисуется на виртуальном экране, настоящий не нужен.
wrapper=(env LIBGL_ALWAYS_SOFTWARE=1 xvfb-run -a -s "-screen 0 1440x1000x24")
run_test desktop "$test_head$desktop" "${gpu[@]}" "${desktop_args[@]}" -display gtk,gl=on -serial "file:$tmp/desktop.b64"
wrapper=()
# Пустой экран состоит почти из одного цвета.
python3 - "$tmp/desktop.b64" out/logs/desktop.png <<'END'
import base64, struct, sys, zlib
png = base64.b64decode(open(sys.argv[1], "rb").read())
open(sys.argv[2], "wb").write(png)
pos, data = 8, b""
while pos < len(png):
    size, kind = struct.unpack(">I4s", png[pos : pos + 8])
    if kind == b"IDAT":
        data += png[pos + 8 : pos + 8 + size]
    pos += size + 12
if len(set(zlib.decompress(data))) < 32:
    sys.exit("ОШИБКА: рабочий стол пустой, см. " + sys.argv[2])
print("Снимок рабочего стола: " + sys.argv[2])
END

echo "Устройства VMware: диск на PVSCSI и LSI Fusion MPT, сеть vmxnet3, звук HDA"
vmware=$(cat <<'END'
# Имя драйвера SCSI, к которому подключён диск sdX.
scsi_driver() { cat "/sys/class/scsi_host/$(readlink -f "/sys/block/$1" | grep -o 'host[0-9]*' | head -n 1)/proc_name"; }
root=$(lsblk -ndo PKNAME "$(findmnt -nvo SOURCE /)")
[ "$(scsi_driver "$root")" = vmw_pvscsi ] && ok "корень на PVSCSI" || bad "корень на $root"
for disk in /sys/block/sd*; do scsi_driver "${disk##*/}"; done | grep -qx mptsas && ok "диск на LSI Fusion MPT" || bad "нет диска на Fusion MPT"
/usr/lib/systemd/systemd-networkd-wait-online --timeout=60 || bad "сеть не поднялась"
card=$(sed -n '2s/\t.*//p' /proc/net/route)
[ "$(basename "$(readlink -f "/sys/class/net/$card/device/driver")")" = vmxnet3 ] \
    && curl -sSf -o /dev/null "$(sed -n 's/^Server = //p' /etc/pacman.d/vm.conf)/ams.db" \
    && ok "данные идут через vmxnet3" || bad "vmxnet3, интерфейс $card"
for _ in {1..30}; do [ -e /dev/snd/pcmC0D0p ] && break; sleep 1; done
grep -q HDA-Intel /proc/asound/cards && [ -e /dev/snd/pcmC0D0p ] && ok "звуковая карта HDA" || bad "звук: $(cat /proc/asound/cards)"
# Звук обычного пользователя: программа для ALSA, PipeWire, карта. Записанное проверит ci/vm.sh.
useradd --create-home --groups audio tester
systemctl start "user@$(id -u tester)"
as_tester() { su tester -c "XDG_RUNTIME_DIR=/run/user/$(id -u tester) ${*@Q}"; }
for _ in {1..60}; do as_tester wpctl inspect @DEFAULT_AUDIO_SINK@ 2> /dev/null | grep -q alsa_output && break; sleep 1; done
as_tester wpctl inspect @DEFAULT_AUDIO_SINK@ | grep -q alsa_output && ok "PipeWire видит карту" || { bad "PipeWire"; as_tester wpctl status; as_tester journalctl --user --no-pager -n 30; }
failed=$(as_tester systemctl --user --failed --no-legend --plain --no-pager)
[ -z "$failed" ] && ok "в сеансе пользователя упавших служб нет" || bad "$failed"
as_tester wpctl set-volume @DEFAULT_AUDIO_SINK@ 1.0
as_tester timeout 120 speaker-test -c 2 -t sine -f 440 -l 1 > /tmp/speaker 2>&1 && ok "звук проигран через PipeWire" || bad "$(tail -n 5 /tmp/speaker)"
check_units
finish
END
)
# Без wwn у диска драйвер mptsas его не находит.
truncate -s 64M "$tmp/fusion.raw"
cp "$ovmf_vars" "$tmp/vars.fd"
# В OVMF.legacy.fd код и переменные лежат одним файлом.
if [ -f "$legacy" ]; then
    cp "$legacy" "$tmp/legacy.fd"
    args=("${args[@]/#if=pflash,format=raw,readonly=on,file=*/if=pflash,format=raw,file=$tmp/legacy.fd}")
    for i in "${!args[@]}"; do
        if [ "${args[i]}" = "if=pflash,format=raw,file=$tmp/vars.fd" ]; then unset "args[i-1]" "args[i]"; fi
    done
fi
args=("${args[@]/virtio-net-pci/vmxnet3}")
args=("${args[@]/virtio-blk-pci,/scsi-hd,bus=pvscsi.0,}")
args=(-device pvscsi,id=pvscsi "${args[@]}"
    -device mptsas1068,id=fusion
    -drive "if=none,id=extra,format=raw,file=$tmp/fusion.raw" -device scsi-hd,bus=fusion.0,drive=extra,wwn=0x5000c50000000001
    -audiodev "wav,id=audio,path=$tmp/sound.wav" -device ich9-intel-hda -device hda-output,audiodev=audio)
run_test boot-vmware "$test_head$vmware"
# Всё, что виртуальная машина проиграла, QEMU записал в файл: 16 бит со знаком после заголовка в 44 байта.
python3 - "$tmp/sound.wav" <<'END'
import array, sys
data = open(sys.argv[1], "rb").read()[44:]
peak = max(map(abs, array.array("h", data[: len(data) // 2 * 2])), default=0)
if peak < 1000:
    sys.exit(f"ОШИБКА: звука в записи нет, наибольшее отклонение {peak}")
print(f"Звук записан, наибольшее отклонение {peak} из 32767")
END
