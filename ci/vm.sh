#!/usr/bin/env bash
# Запуск AMS в QEMU.
#   ci/vm.sh        консоль с входом под root, выход: poweroff или Ctrl-A X
#   ci/vm.sh test   автотест: загрузиться, проверить систему и драйверы, повторить на устройствах VMware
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
# Lenovo LOQ 15IRX10 (83JE), номера из его списка устройств, и VMware Workstation.
check_drivers <<'IDS'
pci:v000010ECd0000B852sv000017AAsd00004853bc02sc80i00 rtw89_8852be
pci:v000010ECd00008168sv000017AAsd000039DCbc02sc00i00 r8169
pci:v00008086d0000A78Bsv000017AAsd00003E3Bbc03sc00i00 i915
pci:v000010DEd00002DD8sv000017AAsd00003E3Bbc03sc00i00 nouveau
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
check_signatures
check_units
finish
END
)
run_test boot "$test_head$script" -smbios "type=11,value=io.systemd.credential:agetty.autologin=root"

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
check_units
finish
END
)
truncate -s 64M "$tmp/fusion.raw"
cp "$ovmf_vars" "$tmp/vars.fd"
args=("${args[@]/virtio-net-pci/vmxnet3}")
args=("${args[@]/virtio-blk-pci,/scsi-hd,bus=pvscsi.0,}")
args=(-device pvscsi,id=pvscsi "${args[@]}"
    -device mptsas1068,id=fusion
    -drive "if=none,id=extra,format=raw,file=$tmp/fusion.raw" -device scsi-hd,bus=fusion.0,drive=extra
    -audiodev none,id=audio -device ich9-intel-hda -device hda-duplex,audiodev=audio)
run_test boot-vmware "$test_head$vmware"
