#!/usr/bin/env bash
# Запуск AMS в QEMU.
#   ci/vm.sh        консоль с входом под root, выход: poweroff или Ctrl-A X
#   ci/vm.sh niri   окно с экраном входа и рабочим столом, пароль пользователя tester пишется в терминал
#   ci/vm.sh test   автотест: все части, по нескольку машин сразу, сколько позволит память.
#                   Упавшая часть не мешает остальным. Одну часть запускает
#                   ci/vm.sh test и её имя: boot, desktop, power (кнопки питания),
#                   devices (яркость, батарея и Bluetooth на имитации), apps (файлы и настройки), store (магазин),
#                   graphics (Vulkan и выбор видеокарты), wine (программы Windows),
#                   theme (темы), panel (пространства, история уведомлений, трей),
#                   screens (два экрана), x11 (программы X11), kitty (терминал), vmware,
#                   portal (выбор файлов и тема для программ в песочнице)
#                   или flatpak (Flatpak и раздел Flathub в магазине, на своём хранилище)
#                   Отдельно от всех частей запускается flathub: настоящий Flathub и Brave, нужна сеть
# Образ не меняется: каждый запуск работает на временной копии изменений.
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")/.."
disk=out/image/ams.raw
[ -f "$disk" ] || { echo "нет $disk, сначала ci/check.sh" >&2; exit 1; }

if [ "${1:-}" = test ] && { [ $# != 2 ] || [ "$2" = --failed ]; }; then
    # Машине нужно 2 ГБ и немного самому QEMU. Больше трёх сразу мешают друг другу: рисует процессор.
    most=$(($(awk '/^MemAvailable/ { print $2 }' /proc/meminfo) / 2300000))
    [ "$most" -le $(($(nproc) / 4)) ] || most=$(($(nproc) / 4))
    [ "$most" -le 3 ] || most=3
    [ "$most" -ge 1 ] || most=1
    echo "Машин сразу: $most"
    mkdir -p out/logs
    trap 'trap - INT TERM; kill 0' INT TERM
    parts=(desktop devices panel apps store graphics wine power boot theme screens x11 kitty vmware portal flatpak)
    if [ "${2:-}" = --failed ]; then
        # Те, что не прошли в прошлый раз или до них не дошло. Перед выпуском всё равно нужен полный ci/check.sh.
        rest=()
        for part in "${parts[@]}"; do [ -e "out/logs/part-$part.ok" ] || rest+=("$part"); done
        [ "${#rest[@]}" != 0 ] || { echo "Прошли все части."; exit; }
        parts=("${rest[@]}")
    elif [ $# -gt 2 ]; then
        parts=("${@:2}")
    fi
    echo "Части: ${parts[*]}"
    for part in "${parts[@]}"; do
        rm -f "out/logs/part-$part.ok"
        while [ "$(jobs -rp | wc -l)" -ge "$most" ]; do wait -n || true; done
        { ci/vm.sh test "$part" > "out/logs/part-$part.log" 2>&1 && touch "out/logs/part-$part.ok"; } &
    done
    wait
    failed=()
    for part in "${parts[@]}"; do
        printf '\n-- %s\n' "$part"
        cat "out/logs/part-$part.log"
        [ -e "out/logs/part-$part.ok" ] || failed+=("$part")
    done
    [ "${#failed[@]}" = 0 ] || { echo "ОШИБКА: не прошли части: ${failed[*]}" >&2; exit 1; }
    exit
fi

# shellcheck source=ci/lib.sh
. ci/lib.sh
serve_repo
# Brave ставится при первом входе и скачал бы полтора гигабайта в каждой проверке. Он нужен только в части flathub.
[ "${2:-}" = flathub ] || tmpfiles+=$'\n'"f+ /etc/ams/no-browser 0644 root root -"
args+=(-m 2048
    -drive "if=none,id=disk,format=raw,snapshot=on,file=$disk"
    -device virtio-blk-pci,drive=disk,bootindex=1
    -smbios "$(printf '%s\n' "$tmpfiles" | credential tmpfiles.extra)")

# niri рисует только через видеокарту. В QEMU её заменяет virtio, рисует этот компьютер.
gpu=(-vga none -device virtio-vga-gl -device virtio-tablet-pci -device virtio-keyboard-pci)
# Пользователь для входа. Экран входа читает список пользователей при запуске, поэтому tester нужен раньше.
desktop_password=amsпароль
user_unit=$(cat <<END
[Unit]
Description=Пользователь tester для проверки
[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/bin/useradd --create-home --groups audio,video,render tester
ExecStart=/usr/bin/bash -c "echo tester:$desktop_password | chpasswd"
END
)
desktop_args=(-smbios "$(credential systemd.extra-unit.desktop-user.service <<< "$user_unit")"
    -smbios "$(printf '[Unit]\nWants=desktop-user.service\nAfter=desktop-user.service\n' | credential systemd.unit-dropin.greetd.service)")

if [ "${1:-}" = niri ]; then
    # -nographic отключает окно, поэтому консоль настраиваем сами.
    for i in "${!args[@]}"; do if [ "${args[i]}" = -nographic ]; then unset "args[i]"; fi; done
    echo "Пользователь tester, пароль $desktop_password (Win+Пробел переключает раскладку)"
    qemu-system-x86_64 "${args[@]}" "${gpu[@]}" "${desktop_args[@]}" -display gtk,gl=on -serial mon:stdio
    exit
fi

if [ "${1:-}" != test ]; then
    # Пароль root в образе закрыт. Вход без пароля даёт только эта ВМ, через её прошивку.
    exec_args=(-smbios "type=11,value=io.systemd.credential:agetty.autologin=root")
    qemu-system-x86_64 "${args[@]}" "${exec_args[@]}"
    exit
fi

part=$2
case $part in boot | desktop | power | devices | apps | store | graphics | wine | theme | panel | screens | x11 | kitty | vmware | portal | flatpak | flathub) ;; *) echo "нет такой части: $part" >&2; exit 1 ;; esac
wants() { [ "$part" = "$1" ]; }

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
# Видеокарты с ускорением здесь нет, поэтому вход обязан стать текстовым.
for _ in {1..60}; do pgrep -x agreety > /dev/null && break; sleep 1; done
pgrep -x agreety > /dev/null && ok "без ускорения вход текстовый" || bad "вход: $(journalctl --no-pager -b -u greetd -n 20)"
check_units
finish
END
)
if wants boot; then
    run_test boot "$test_head$script" -smbios "type=11,value=io.systemd.credential:agetty.autologin=root"
fi

desktop_head=$(cat <<'END'
# Клавиатура и снимки экрана снаружи, см. ci/screen.py.
stty -F /dev/ttyS2 raw -echo
exec 3<> /dev/ttyS2
ask() { local reply; echo "$*" >&3; read -r -t 60 reply <&3 && [ "$reply" = ok ] || bad "$*: ${reply:-нет ответа}"; }
wait_for() { local i; for i in {1..240}; do "$@" > /dev/null 2>&1 && return; sleep 0.25; done; return 1; }
# Команда в сеансе пользователя: as <имя> <команда...>
as() {
    local user=$1 uid socket
    shift
    uid=$(id -u "$user")
    socket=$(ls -t /run/user/$uid/niri.*.sock 2> /dev/null | head -n 1)
    su -s /usr/bin/bash "$user" -c "cd; XDG_RUNTIME_DIR=/run/user/$uid WAYLAND_DISPLAY=$(sed 's/^niri\.\(.*\)\.[0-9]*\.sock$/\1/' <<< "${socket##*/}") NIRI_SOCKET=$socket ${*@Q}"
}
as_tester() { as tester "$@"; }
layer() { as "$1" niri msg layers | grep -q "Namespace: \"$2\""; }
no_layer() { ! layer "$@"; }
# Щелчок мышью в точку экрана. Отрицательный x считается от правого края.
click() {
    local x=$1 y=$2 command=${3:-click} w h
    read -r w h < <(as_tester niri msg --json focused-output | sed 's/.*"logical":{[^}]*"width":\([0-9]*\),"height":\([0-9]*\).*/\1 \2/')
    [ "$x" -ge 0 ] || x=$((x + w))
    [ "$y" -ge 0 ] || y=$((y + h))
    ask $command $((x * 32767 / w)) $((y * 32767 / h))
}
# Перетаскивание: drag <x> <y> <x> <y> <имя снимка> [клавиша]
drag() {
    local w h
    read -r w h < <(as_tester niri msg --json focused-output | sed 's/.*"logical":{[^}]*"width":\([0-9]*\),"height":\([0-9]*\).*/\1 \2/')
    ask drag $(($1 * 32767 / w)) $(($2 * 32767 / h)) $(($3 * 32767 / w)) $(($4 * 32767 / h)) "$5" "${6:--}"
}
shell_state() { as_tester quickshell -p /usr/share/ams-shell/shell.qml ipc call shell state; }
shell() { shell_state | grep -q "$1"; }
session() { loginctl show-user tester --property=Display --value 2> /dev/null; }
session_has() { loginctl show-session "$(session)" | grep -qx "$1"; }
type_password() { ask type ams; ask keys meta_l+spc; ask type gfhjkm; ask keys meta_l+spc; ask keys ret; }
unlocked() { session_has LockedHint=no && ! as_tester systemctl --user is-active --quiet ams-lock; }
lock_log() {
    systemctl --machine=tester@ --user --no-pager show ams-lock ams-lockd -p Id,ActiveState,SubState,MainPID,Result
    loginctl list-sessions --no-legend
    journalctl --no-pager -b -o short-precise --since -70s | grep -vE 'kernel|mod.rt|pam_unix|su\[' | tail -n 60
}
lock_pid() { as_tester systemctl --user show ams-lock --property=MainPID --value; }
check_qml() {
    local complaints
    complaints=$(journalctl --no-pager -b -o cat _COMM=quickshell | grep -iE 'TypeError|ReferenceError|is not a type|Unable to assign|Cannot|shader|binding loop' | grep -v 'нет.jpg\|нет-такого' | sort -u | head -n 20)
    [ -z "$complaints" ] && ok "оболочка работает без ошибок QML" || bad "ошибки QML: $complaints"
}
greeter_uid=$(id -u greeter)
greeter_ready() { wait_for test -e /run/user/$greeter_uid/ams-greeter-ready && sleep 1; }
END
)
desktop=$(cat <<'END'
[ -e /dev/dri/renderD128 ] && ok "видеокарта с ускорением" || bad "нет /dev/dri/renderD128"
greeter_ready && ok "экран входа нарисован" \
    || bad "экран входа: $(journalctl --no-pager -b -n 60 SYSLOG_IDENTIFIER=ams-greeter + _SYSTEMD_UNIT=greetd.service)"
ask shot greeter
ask colors 1000
ask type wrong
ask keys ret
sleep 4
[ -z "$(session)" ] && layer greeter ams-greeter && ok "неверный пароль не пускает" || bad "неверный пароль: $(loginctl)"
ask shot greeter-error
ask sees ff8b8b 200
type_password
wait_for as_tester niri msg version && ok "вход по паролю, niri отвечает: $(as_tester niri msg version | tr -s '\n' ' ')" \
    || { bad "сеанс не начался"; journalctl --no-pager -b -n 40 SYSLOG_IDENTIFIER=ams-greeter + _SYSTEMD_UNIT=greetd.service; journalctl --no-pager -b _UID=$(id -u tester) -n 60; }
session_has Seat=seat0 && session_has Type=wayland && ok "сеанс Wayland на seat0" || bad "сеанс $(loginctl show-session "$(session)")"
no_greeter() { ! pgrep -u greeter > /dev/null; }
wait_for no_greeter && ok "экран входа завершился" || bad "процессы greeter: $(pgrep -a -u greeter)"

as_tester niri msg outputs | grep -q Virtual-1 && ok "монитор найден" || bad "монитор: $(as_tester niri msg outputs)"
as_tester niri validate -c /etc/niri/config.kdl 2>&1 | grep -q "config is valid" && ok "настройки niri верны" || bad "настройки niri"
niri validate -c /etc/greetd/niri.kdl 2>&1 | grep -q "config is valid" && ok "настройки экрана входа верны" || bad "настройки экрана входа"
[ "$(as_tester fc-match monospace:lang=ru family)" = "DejaVu Sans Mono" ] && ok "шрифт с кириллицей" || bad "шрифт: $(as_tester fc-match monospace)"
wait_for layer tester ams-panel && wait_for layer tester ams-wallpaper && ok "панель и обои" \
    || bad "слои: $(as_tester niri msg layers) $(journalctl --no-pager -b -n 40 _SYSTEMD_USER_UNIT=ams-shell.service)"
wait_for shell '"layout":"EN"' && ok "панель знает раскладку" || bad "панель: $(shell_state)"
wait_for shell '"network":"ethernet"' && ok "панель видит сеть" || bad "сеть на панели"
sleep 1
ask shot desktop-empty
ask colors 1000
# Свои обои: ровная картинка узнаётся по цвету. Настройка действует сразу, папку для неё создаёт сама служба.
echo '<svg xmlns="http://www.w3.org/2000/svg" width="16" height="16"><path fill="#00aa55" d="M0 0h16v16H0z"/></svg>' > /home/tester/own.svg
wallpaper() { echo "{ \"wallpaper\": \"$1\" }" > /home/tester/.config/ams/shell.json; sleep 2; }
wallpaper /home/tester/own.svg
ask sees 00aa55 100000
wallpaper /home/tester/нет.jpg
ask colors 1000
echo "{}" > /home/tester/.config/ams/shell.json
ask keys meta_l+spc
wait_for shell '"layout":"RU"' && ok "Win+Пробел меняет раскладку на панели" || bad "раскладка на панели"
ask keys meta_l+spc
wait_for shell '"layout":"EN"' || bad "раскладка не вернулась"

wait_for shell '"volume":[0-9]' && ok "панель видит звук" || bad "звук: $(as_tester wpctl status)"
as_tester wpctl set-volume @DEFAULT_AUDIO_SINK@ 0.35
wait_for shell '"volume":35' && ok "громкость на панели" || bad "громкость на панели"
as_tester wpctl set-mute @DEFAULT_AUDIO_SINK@ 1
wait_for shell '"muted":true' && ok "выключенный звук на панели" || bad "выключенный звук"
as_tester wpctl set-mute @DEFAULT_AUDIO_SINK@ 0
for name in network audio calendar power; do
    as_tester quickshell -p /usr/share/ams-shell/shell.qml ipc call shell toggle $name
    wait_for layer tester ams-flyout && ok "окно $name открывается" || bad "окно $name"
    sleep 1
    ask shot flyout-$name
    ask keys esc
    wait_for no_layer tester ams-flyout && ok "окно $name закрывается по Esc" || bad "окно $name не закрылось"
done

click -75 18
wait_for layer tester ams-flyout && ok "щелчок по звуку открывает окно" || bad "щелчок по звуку"
sleep 1
click -130 102
wait_for shell '"volume":7' && ok "ползунок меняет громкость" || bad "ползунок: $(as_tester wpctl get-volume @DEFAULT_AUDIO_SINK@)"
click 100 300
wait_for no_layer tester ams-flyout && ok "щелчок мимо закрывает окно" || bad "щелчок мимо окна"
click -141 18
wait_for layer tester ams-flyout && ok "щелчок по сети открывает окно" || bad "щелчок по сети"
ask keys esc
wait_for no_layer tester ams-flyout || bad "окно сети не закрылось"

# Календарь: щелчок по часам, листание клавишами и щелчком по стрелке, при новом открытии снова текущий месяц.
months=(Январь Февраль Март Апрель Май Июнь Июль Август Сентябрь Октябрь Ноябрь Декабрь)
month() { local n=$(($(date +%Y) * 12 + 10#$(date +%m) - 1 + $1)); echo "\"calendar\":\"${months[n % 12]} $((n / 12))\""; }
screen_width=$(as_tester niri msg --json focused-output | sed 's/.*"logical":{[^}]*"width":\([0-9]*\).*/\1/')
click $((screen_width / 2)) 18
wait_for layer tester ams-flyout && wait_for shell "$(month 0)" && ok "щелчок по часам открывает календарь" || bad "календарь: $(shell_state)"
sleep 1
ask keys left
wait_for shell "$(month -1)" && ok "клавиша влево: прошлый месяц" || bad "прошлый месяц: $(shell_state)"
ask keys right
ask keys right
wait_for shell "$(month 1)" && ok "клавиша вправо: следующий месяц" || bad "следующий месяц: $(shell_state)"
click $((screen_width / 2 + 136)) 74
wait_for shell "$(month 2)" && ok "стрелка листает месяц" || bad "стрелка: $(shell_state)"
ask shot flyout-calendar-next
ask keys esc
wait_for no_layer tester ams-flyout && wait_for shell "$(month 0)" && ok "календарь вернулся к текущему месяцу" || bad "календарь: $(shell_state)"

# Программа «Календарь»: из окна под часами, ошибка во времени, добавление с клавиатуры, напоминание, изменение, удаление.
opened() { as_tester niri msg windows | grep -q "App ID: \"$1\""; }
closed() { ! opened "$1"; }
folder=/home/tester/.config/ams
events=$folder/calendar.json
# Отметка о напоминании лежит отдельно, файл событий панель не трогает.
notified() { layer tester ams-notifications && grep -q '"1":' $folder/reminders.json && grep -q '"reminded": *false' $events; }
dismiss() { sleep 1; click -28 64; wait_for no_layer tester ams-notifications || bad "напоминание не закрылось"; }
# event <дата> <время>: файл с одним событием, о котором ещё не напоминали. Таким его писала AMS 0.12.
event() { echo "[{ \"id\": 1, \"date\": \"$1\", \"time\": \"$2\", \"title\": \"Поезд\", \"remind\": 0, \"reminded\": false }]" > $events; chown tester: $events; }
click $((screen_width / 2)) 18
wait_for layer tester ams-flyout
sleep 1
ask keys ret
wait_for opened ams-calendar && wait_for no_layer tester ams-flyout && ok "месяц под часами открывает календарь" || bad "календарь: $(as_tester niri msg windows)"
sleep 1.5
ask shot calendar-empty
at=$(date -d '+5 minutes' +%H:%M)
ask keys ret
ask type 99
ask keys tab
ask type doctor
ask keys ret
sleep 1
ask shot calendar-error
[ ! -s $events ] && ok "неверное время не принято" || bad "неверное время: $(cat $events)"
ask keys ctrl+a
ask type "${at/:/}"
ask keys ret
wait_for shell "\"events\":\\[\"$at doctor\"\\]" && grep -q '"title": "doctor"' $events && ok "событие добавлено, панель его видит" || bad "событие: $(shell_state) $(cat $events)"
wait_for notified && ok "напоминание за 10 минут" || bad "напоминание: $(cat $events $folder/reminders.json)"
sleep 1
ask shot calendar-event
dismiss
# Из поля времени назад в список событий, там стрелка выбирает событие.
ask keys shift+tab
ask keys down
sleep 1
ask shot calendar-edit
for key in tab tab ctrl+a; do ask keys $key; done
ask type dentist
ask keys ret
wait_for grep -q '"title": "dentist"' $events && ! grep -q doctor $events && ok "событие изменено" || bad "изменение: $(cat $events)"
sleep 1
no_layer tester ams-notifications && ok "о новом названии второй раз не напоминает" || bad "лишнее напоминание"
as_tester niri msg action close-window
wait_for closed ams-calendar || bad "календарь не закрылся"
due=$(date -d '+1 minute' '+%F %H:%M')
event $due
sleep 2
no_layer tester ams-notifications && ok "раньше времени напоминания нет" || bad "напоминание раньше времени"
{ wait_for notified || wait_for notified; } && late=$(($(date +%s) - $(date -d "$due" +%s))) && [ $late -ge -1 ] && [ $late -lt 10 ] && ok "напоминание вовремя, календарь закрыт" || bad "напоминание в $(date +%T): $(cat $events $folder/reminders.json)"
ask shot reminder
dismiss
as_tester systemctl --user restart ams-shell
wait_for layer tester ams-panel
sleep 3
no_layer tester ams-notifications && ok "после перезапуска панель не повторяет напоминание" || bad "повторное напоминание: $(cat $folder/reminders.json)"
# В 0.12 и 0.13 отметка стояла в самом событии, а reminders.json не было.
as_tester systemctl --user stop ams-shell
rm $folder/reminders.json
event $(date -d yesterday +%F) 10:00
sed -i 's/"reminded": *false/"reminded": true/' $events
as_tester systemctl --user start ams-shell
wait_for layer tester ams-panel
sleep 3
grep -q '"reminded": true' $events && no_layer tester ams-notifications && ok "о том, о чём напомнила 0.13, молчит" || bad "напоминание после обновления: $(cat $events)"
as_tester systemctl --user stop ams-shell
event $(date -d yesterday +%F) 10:00
as_tester systemctl --user start ams-shell
wait_for layer tester ams-panel
wait_for notified && ok "о пропущенном напоминает после включения" || bad "пропущенное: $(cat $events)"
dismiss
event $(date +%F) 23:59
as_tester niri msg action spawn -- ams-calendar
wait_for opened ams-calendar || bad "календарь не открылся"
sleep 1.5
ask keys ret
ask keys shift+tab
ask keys down
sleep 0.5
ask keys delete
sleep 0.5
ask shot calendar-delete
ask keys shift+tab
ask keys ret
wait_for shell '"events":\[\]' && ! grep -q Поезд $events && ok "событие удаляется после вопроса" || bad "удаление: $(cat $events)"
echo '[{ сломано' > $events
sleep 1
ask shot calendar-broken
ask keys ret
ask type 10
ask keys tab
ask type lost
ask keys ret
sleep 1
[ "$(cat $events)" = '[{ сломано' ] && ok "испорченный файл событий не перезаписан" || bad "испорченный файл: $(cat $events)"
as_tester niri msg action close-window
wait_for closed ams-calendar || bad "календарь не закрылся"
rm $events

# Калькулятор. Примеры счёта проверяет сборка его пакета, здесь окно с настоящими клавишами в обеих раскладках.
# Ответ виден через буфер обмена: Ctrl+C в калькуляторе, вставка в окне foot, которое пишет строки в файл.
calculator() { opened ams-calculator; }
no_calculator() { closed ams-calculator; }
window() { as_tester niri msg --json windows | grep -o "{\"id\":[0-9]*,\"title\":[^{]*\"app_id\":\"$1\"" | grep -o '[0-9]*' | head -n 1; }
as_tester niri msg action spawn -- foot -a paste sh -c 'while read -r line; do echo "$line" >> /tmp/answers; done'
wait_for opened paste || bad "нет окна foot"
answer() {
    ask keys ctrl+c
    sleep 0.3
    as_tester niri msg action focus-window --id "$(window paste)"
    sleep 0.3
    ask keys ctrl+shift+v
    ask keys ret
    sleep 0.3
    as_tester niri msg action focus-window --id "$(window ams-calculator)"
    sleep 0.3
    [ "$(tail -n 1 /tmp/answers)" = "$1" ]
}
sleep 1
click -181 18
wait_for calculator && wait_for shell '"calculator":true' && ok "кнопка открывает калькулятор" || bad "калькулятор: $(as_tester niri msg windows)"
as_tester niri msg windows | grep -A3 'Title: "Калькулятор"' | grep -q "Is floating: yes" && ok "калькулятор поверх окон" || bad "калькулятор: $(as_tester niri msg windows)"
sleep 1.5
ask type 7/2
sleep 0.5
ask shot calculator
ask keys ret
answer 3,5 && ok "набор с клавиатуры, Enter считает" || bad "Enter: $(cat /tmp/answers)"
ask keys meta_l+spc
for key in 9 kp_divide 2 kp_enter; do ask keys $key; done
answer 4,5 && ok "цифровой блок и Ctrl+C в русской раскладке" || bad "цифровой блок: $(cat /tmp/answers)"
ask keys meta_l+spc
for key in backspace 5 slash 0 ret; do ask keys $key; done
sleep 0.5
ask shot calculator-error
answer "5÷0" && ok "деление на ноль оставляет выражение" || bad "деление на ноль: $(cat /tmp/answers)"
ask keys delete
ask type 200
ask keys kp_add
ask type 10
ask keys shift+5
ask keys ret
answer 220 && ok "проценты" || bad "проценты: $(cat /tmp/answers)"
# Прошлые вычисления: 220, 4,5 и 3,5.
ask keys ctrl+h
ask keys down
ask keys down
sleep 0.5
ask shot calculator-history
ask keys ret
answer 3,5 && ok "прошлый ответ возвращается" || bad "прошлые вычисления: $(cat /tmp/answers)"
ask keys delete
ask shot calculator-keys
ask keys esc
wait_for no_calculator && ok "калькулятор закрывается по Esc" || bad "калькулятор не закрылся"
$(sed -n 's/^Exec=/as_tester niri msg action spawn -- /p' /usr/share/applications/ams-calculator.desktop)
wait_for calculator && ok "калькулятор из меню программ" || bad "калькулятор из меню"
sleep 1
ask keys meta_l+q
wait_for no_calculator && wait_for shell '"calculator":false' && ok "Win+Q закрывает калькулятор" || bad "Win+Q: $(shell_state)"
click -181 18
wait_for calculator && ok "после Win+Q калькулятор открывается снова" || bad "калькулятор больше не открывается"
wait_for shell '"calculator":true'
click -181 18
wait_for no_calculator || bad "кнопка не закрыла калькулятор"
as_tester niri msg action focus-window --id "$(window paste)"
ask keys meta_l+q
wait_for closed paste || bad "foot не закрылся"

notify() {
    as_tester busctl --user -- call org.freedesktop.Notifications /org/freedesktop/Notifications org.freedesktop.Notifications \
        Notify susssasa{sv}i "Проверка" 0 "" "$1" "$2" 4 default "Открыть" ok "Хорошо" "${@:4}" "$3"
}
notify "Сборка закончена" "Все пакеты на месте. <b>Разметка</b> остаётся текстом." 5000 0 | grep -q "^u [0-9]" && ok "уведомление принято" || bad "уведомление не принято"
as_tester busctl --user call org.freedesktop.Notifications /org/freedesktop/Notifications org.freedesktop.Notifications GetServerInformation | grep -q quickshell \
    && ok "служба уведомлений" || bad "служба уведомлений"
wait_for layer tester ams-notifications && ok "уведомление на экране" || bad "уведомления нет"

as_tester niri msg action spawn -- foot sh -c 'echo; echo "  AMS: привет, niri!"; echo; uname -a; sleep 1000'
window() { as_tester niri msg windows | grep -q "App ID: \"$1\""; }
wait_for window foot && ok "окно терминала foot" || bad "нет окна foot: $(as_tester niri msg windows)"
sleep 1
ask shot desktop
wait_for no_layer tester ams-notifications && ok "уведомление закрылось само" || bad "уведомление осталось"
for button in "-316 150" "-28 64"; do
    notify "Сборка закончена" "Все пакеты на месте. <b>Разметка</b> остаётся текстом." 60000 0 > /dev/null
    wait_for layer tester ams-notifications
    sleep 1
    click $button
    wait_for no_layer tester ams-notifications && ok "щелчок $button закрывает уведомление" || bad "щелчок $button по уведомлению"
done
ask keys meta_l+d
wait_for layer tester launcher && ok "меню fuzzel" || bad "нет меню fuzzel: $(as_tester niri msg layers)"
ask keys esc

ask keys meta_l+alt+l
wait_for session_has LockedHint=yes && ok "Win+Alt+L блокирует экран" || bad "блокировка: $(lock_log)"
sleep 1
ask shot lock
ask colors 1000
ask type wrong
ask keys ret
sleep 4
session_has LockedHint=yes && ok "неверный пароль не снимает блокировку" || bad "неверный пароль снял блокировку"
ask shot lock-error
ask sees ff8b8b 200
old=$(lock_pid)
[ "$old" != 0 ] && kill -KILL "$old"
new_lock() { local pid; pid=$(lock_pid); [ "$pid" != 0 ] && [ "$pid" != "$old" ] && session_has LockedHint=yes; }
wait_for new_lock && ok "после падения блокировка вернулась" || bad "после падения блокировки нет"
sleep 1
ask shot lock-restarted
type_password
wait_for unlocked && ok "верный пароль снимает блокировку" || bad "блокировка не снялась: $(journalctl --no-pager -b -n 40 _SYSTEMD_USER_UNIT=ams-lock.service)"
systemctl start ams-lock-sleep.service && session_has LockedHint=yes && ok "перед сном экран закрывается" || bad "блокировка перед сном: $(lock_log)"
[ "$(systemctl is-enabled ams-lock-sleep)" = enabled ] || bad "ams-lock-sleep выключена"
sleep 1
type_password
wait_for unlocked && ok "после сна пароль подходит" || bad "после сна блокировка не снялась"

# Блокировка без действий. Минута здесь длится 3 секунды, остальное как у пользователя, который задал своё время.
sed -i 's/modelData \* 60/modelData * 3/' /usr/share/ams-shell/shell.qml
as_tester systemctl --user restart ams-shell
wait_for layer tester ams-panel
for minutes in 1 2; do
    echo "{ \"lockAfterMinutes\": $minutes }" > /home/tester/.config/ams/shell.json
    sleep $((minutes * 3 + 3))
    session_has LockedHint=yes && ok "сам блокируется, время $minutes" || bad "сам не блокируется, время $minutes"
    type_password
    wait_for unlocked || bad "после простоя блокировка не снялась"
done
echo '{ "lockAfterMinutes": 0 }' > /home/tester/.config/ams/shell.json
sleep 8
session_has LockedHint=no && ok "0 отключает блокировку без действий" || bad "0 не отключает блокировку"

failed=$(as_tester systemctl --user --failed --no-legend --plain --no-pager)
[ -z "$failed" ] && ok "в сеансе упавших служб нет" || { bad "$failed"; journalctl --no-pager -b _UID=$(id -u tester) -n 40; }
check_qml
rm -f /run/user/$greeter_uid/ams-greeter-ready
as_tester niri msg action quit --skip-confirmation 2> /dev/null
wait_for test -e /run/user/$greeter_uid/ams-greeter-ready && ok "после выхода возвращается экран входа" || bad "экран входа не вернулся"
check_units
finish
END
)
# Кнопки питания. Выключение ненадолго задерживает systemd-inhibit, чтобы проверка успела записать результат:
# сама машина выключается и после неё, поэтому важно увидеть, что начала это именно кнопка.
power=$(cat <<'END'
greeter_ready || bad "нет экрана входа"
type_password
wait_for layer tester ams-panel && ok "вход" || bad "сеанс не начался"
sleep 1
stopping() { busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager PreparingForShutdown | grep -q true; }
helper_log() { journalctl --no-pager -b -o cat -t ams-power; }

su -s /usr/bin/bash nobody -c "curl -s --http0.9 -m 5 --unix-socket /run/ams-power.sock http://localhost/" > /dev/null
wait_for eval 'helper_log | grep -q "отказ: пользователь 65534"' && ok "чужому пользователю отказано" || bad "отказ: $(helper_log)"

systemd-inhibit --what=shutdown --mode=block --who=проверка --why=проверка sleep 1000 &
blocker=$!
sleep 1
click -26 18
wait_for layer tester ams-flyout && ok "щелчок открывает окно питания" || bad "окно питания"
sleep 1
click -138 $row
wait_for eval 'helper_log | grep -q "$method: "' && ! stopping && ok "запрет другой программы действует" || bad "запрет: $(helper_log)"
wait_for shell '"powerError":"Не получилось' && ok "панель объясняет отказ" || bad "отказ на панели: $(shell_state)"
ask shot power-refused
kill $(pgrep -P $blocker) $blocker
sleep 1

systemd-inhibit --what=shutdown --mode=delay --who=проверка --why=проверка sleep 1000 &
sleep 1
stopping && bad "выключение началось раньше щелчка"
click -138 $row
wait_for stopping && helper_log | grep -q "$method по просьбе пользователя $(id -u tester)" && ok "кнопка сработала: $method" || bad "кнопка: $(helper_log)"
finish
END
)

# Яркость, батарея и Bluetooth: ядру их даёт recipes/toolchain/test-devices, остальное настоящее.
devices=$(cat <<'END'
toggle() { as_tester quickshell -p /usr/share/ams-shell/shell.qml ipc call shell toggle "$1"; sleep 1; }
close_flyout() { ask keys esc; wait_for no_layer tester ams-flyout || bad "окно не закрылось"; }
greeter_ready || bad "нет экрана входа"
type_password
wait_for layer tester ams-panel && ok "вход" || bad "сеанс не начался"
wait_for shell '"backlight":null,"battery":null,"bluetooth":null' && ok "без устройств лишних кнопок нет" || bad "панель: $(shell_state)"
dir=/run/devices
mkdir $dir
tar -C $dir -xf /dev/disk/by-id/virtio-test-devices || bad "нет диска с имитацией"
modprobe bluetooth

insmod $dir/ams_test_backlight.ko
raw() { cat /sys/class/backlight/ams_test/brightness; }
raw_is() { [ "$(raw)" = "$1" ]; }
wait_for shell '"backlight":100' && ok "панель нашла экран с яркостью" || bad "яркость: $(shell_state)"
press() { echo "$1" > /sys/module/ams_test_backlight/parameters/press; }
sleep 1
press 224
wait_for raw_is 890 && wait_for shell '"backlight":95' && ok "клавиша Fn убавляет яркость" || bad "клавиша темнее: $(raw) $(journalctl --no-pager -b -n 20 _UID=$(id -u tester))"
press 225
wait_for raw_is 937 && wait_for shell '"backlight":100' && ok "клавиша Fn прибавляет яркость" || bad "клавиша ярче: $(raw)"
echo 300 > /sys/class/backlight/ams_test/brightness
wait_for shell '"backlight":32' && ok "чужое изменение яркости видно" || bad "чужое изменение: $(shell_state)"
toggle backlight
click -130 102
wait_for shell '"backlight":7' && [ "$(raw)" -gt 650 ] && ok "ползунок меняет яркость" || bad "ползунок: $(raw) $(shell_state)"
click -303 102
wait_for shell '"backlight":1,' && raw_is 9 && ok "до полной темноты не доходит" || bad "наименьшая яркость: $(raw)"
click -130 102
ask shot flyout-backlight
close_flyout
su -s /usr/bin/bash nobody -c "/usr/lib/ams-shell/ams-backlight -5" 2>&1 | grep -q . && ok "чужому пользователю яркость не меняют" || bad "яркость поменял nobody"

# У экрана всего десять ступеней: каждое нажатие должно менять яркость, до самого низа.
rmmod ams_test_backlight
wait_for shell '"backlight":null' && ok "отключённый экран с панели пропал" || bad "яркость осталась: $(shell_state)"
insmod $dir/ams_test_backlight.ko steps=10
wait_for shell '"backlight":100' || bad "второй экран: $(shell_state)"
sleep 1
levels=
for want in 9 8 7 6 5 4 3 2 1; do press 224; wait_for raw_is $want || break; levels+=$want; done
[ "$levels" = 987654321 ] && ok "грубая яркость убавляется до конца" || bad "грубая яркость застряла: $levels, $(raw)"
press 225
wait_for raw_is 2 && wait_for shell '"backlight":20' && ok "и прибавляется" || bad "грубая яркость вверх: $(raw)"
rmmod ams_test_backlight
insmod $dir/ams_test_backlight.ko
wait_for shell '"backlight":100' || bad "третий экран: $(shell_state)"

battery() { echo "$2" > /sys/module/test_power/parameters/battery_$1; }
insmod $dir/test_power.ko ac_online=off battery_status=discharging battery_capacity=64 battery_voltage=15000000 battery_current=1000000
wait_for shell '"battery":"64% Работает от батареи' && ok "панель видит батарею: $(shell_state | grep -o '"battery":"[^"]*"')" || bad "батарея: $(shell_state) $(upower -d)"
wait_for shell '"battery":"64% Работает от батареи. Хватит на 3 ч' && ok "время до разряда" || bad "время: $(upower -d)"
toggle battery
ask shot flyout-battery
close_flyout
echo on > /sys/module/test_power/parameters/ac_online
battery status charging
wait_for shell 'Заряжается. До полного заряда 1 ч' && ok "время до полного заряда: $(shell_state | grep -o '"battery":"[^"]*"')" || bad "зарядка: $(shell_state) $(upower -d)"
toggle battery
ask shot flyout-battery-charging
close_flyout
battery status not-charging
wait_for shell '"battery":"64% От сети, не заряжается' && ok "зарядка приостановлена" || bad "без зарядки: $(shell_state)"
battery capacity 100
battery status full
wait_for shell '"battery":"100% Заряжена полностью' && ok "батарея полная" || bad "полная: $(shell_state)"
no_layer tester ams-notifications || bad "лишнее предупреждение"
echo off > /sys/module/test_power/parameters/ac_online
battery capacity 15
battery status discharging
wait_for shell '"battery":"15%' && wait_for layer tester ams-notifications && ok "предупреждение о разряде" || bad "предупреждение: $(shell_state)"
sleep 1
ask shot battery-low
battery capacity 4
wait_for shell '"battery":"4%' || bad "4%: $(shell_state)"
sleep 1
ask shot battery-critical
echo on > /sys/module/test_power/parameters/ac_online
battery capacity 80
battery status charging
wait_for shell '"battery":"80% Заряжается' || bad "80%: $(shell_state)"
wait_for no_layer tester ams-notifications && ok "с зарядкой предупреждение пропадает" || bad "предупреждение осталось"

# Два адаптера слышат друг друга: hci0 у панели, hci1 изображает наушники с кнопкой «да».
insmod $dir/hci_vhci.ko
$dir/btvirt -l2 > /run/btvirt.log 2>&1 &
wait_for test -e /sys/class/bluetooth/hci1 || bad "нет адаптеров: $(cat /run/btvirt.log)"
wait_for shell '"bluetooth":"bluetooth"' && ok "адаптер появился на панели" || bad "Bluetooth: $(shell_state) $(journalctl --no-pager -b -u bluetooth -n 20)"
mkfifo /run/peer
bluetoothctl --agent DisplayYesNo < /run/peer > /run/peer.log 2>&1 &
exec 4> /run/peer
sleep 1
second=$(busctl get-property org.bluez /org/bluez/hci1 org.bluez.Adapter1 Address | cut -d'"' -f2)
for line in "select $second" "system-alias Наушники" "default-agent" "pairable on" "discoverable on"; do echo "$line" >&4; sleep 0.5; done
toggle bluetooth
wait_for shell '"bluetoothDevices":\["Наушники"' && ok "поиск нашёл устройство" || bad "поиск: $(shell_state) $(cat /run/peer.log)"
sleep 1
ask shot flyout-bluetooth
property() { busctl get-property org.bluez "/org/bluez/hci0/dev_${second//:/_}" org.bluez.Device1 "$1" 2>&1; }
paired() { [ "$(property Paired)" = "b $1" ]; }
click -200 177
wait_for shell '"bluetoothQuestion":"confirm [0-9]' && ok "код для сверки показан" || bad "сопряжение: $(shell_state)"
code=$(shell_state | sed 's/.*"confirm \([0-9]*\)".*/\1/')
wait_for grep -q "Confirm passkey $code" /run/peer.log && ok "на втором устройстве тот же код $code" || bad "код второго: $(tail -n 5 /run/peer.log)"
echo yes >&4
sleep 1
ask shot flyout-bluetooth-confirm
click -318 282
wait_for paired true && ok "устройство сопряжено" || bad "сопряжение: $(property Paired) $(shell_state)"
wait_for shell '"bluetoothQuestion":null' || bad "вопрос остался: $(shell_state)"
sleep 6
ask shot flyout-bluetooth-paired

systemctl restart bluetooth
wait_for shell '"bluetoothDevices":\["Наушники"' && ok "перезапуск bluetoothd панель пережила" || bad "после перезапуска: $(shell_state)"
press 247
wait_for shell '"bluetoothBlocked":true' && ok "режим «в самолёте» виден" || bad "rfkill: $(shell_state)"
sleep 1
ask shot flyout-bluetooth-blocked
press 247
wait_for shell '"bluetooth":"bluetooth"' && ok "после режима «в самолёте» Bluetooth включается сам" || bad "после rfkill: $(shell_state)"
click -200 106
wait_for shell '"bluetooth":"bluetooth-off"' && ok "Bluetooth выключается с панели" || bad "выключение: $(shell_state)"
sleep 1
click -200 106
wait_for shell '"bluetooth":"bluetooth"' && ok "Bluetooth включается с панели" || bad "включение: $(shell_state)"
sleep 1
ask shot flyout-bluetooth-again
# О режиме «в самолёте» при выключенном адаптере BlueZ не сообщает, панель узнаёт о нём от ядра.
click -200 106
wait_for shell '"bluetooth":"bluetooth-off"' || bad "второе выключение: $(shell_state)"
rfkill block bluetooth
wait_for shell '"bluetoothBlocked":true' && ok "режим «в самолёте» виден и при выключенном Bluetooth" || bad "блокировка: $(shell_state)"
rfkill unblock bluetooth
wait_for shell '"bluetoothBlocked":false' && ok "и его конец тоже" || bad "разблокировка: $(shell_state)"
sleep 1
shell '"bluetooth":"bluetooth"' || click -200 106
wait_for shell '"bluetooth":"bluetooth"' || bad "включение после блокировки: $(shell_state)"
sleep 1
click -42 152
sleep 1
ask shot flyout-bluetooth-forget
click -42 152
forgotten() { ! paired true; }
wait_for forgotten && ok "устройство забыто" || bad "забыть: $(property Paired) $(shell_state)"
close_flyout
check_qml

# При 2% UPower даёт 20 секунд и просит logind выключить компьютер. Задержка нужна, чтобы успеть это записать.
systemd-inhibit --what=shutdown --mode=delay --who=test --why=test sleep 100 &
preparing() { busctl get-property org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager PreparingForShutdown | grep -q true; }
echo off > /sys/module/test_power/parameters/ac_online
battery capacity 2
battery status discharging
wait_for shell '"battery":"2% Работает от батареи' || bad "2%: $(shell_state)"
wait_for preparing && ok "при 2% компьютер выключается сам" || bad "при 2%: $(upower -d) $(journalctl --no-pager -b -u upower -n 20)"
finish
END
)

apps=$(cat <<'END'
# Файловый менеджер и настройки. Сначала с клавиатуры, потом главное мышью.
greeter_ready
type_password
wait_for as_tester niri msg version && wait_for layer tester ams-panel || bad "сеанс не начался"
sleep 1
home=/home/tester
as_tester mkdir -p Картинки/Отпуск Документы "Заметки 2" "Заметки 10" .config/ams
base64 -d <<< iVBORw0KGgoAAAANSUhEUgAAAKAAAABaCAIAAACwpMoFAAAAoElEQVR42u3RAQ0AAAjDsJvEJCrvA5pMwZrs6HIWABZgARZgARZgAQYswAIswAIswAIMWIAFWIAFWIAFWIABC7AAC7AAC7AAAxZgARZgARZgAQYswAIswAIswAIswIAFWIAFWIAFWIABC7AAC7AAC7AAA7YAsAALsAALsAALMGABFmABFmABFmDAAizAAizAAizAAgxYgAVYgAVYgAX4VwXk0AsJGXnWCAAAAABJRU5ErkJggg== > $home/Картинки/wall.png
echo привет > $home/readme.txt
chown -R tester:tester $home
start() { as_tester niri msg action spawn -- "$@"; }
opened() { as_tester niri msg windows | grep -q "App ID: \"$1\""; }
closed() { ! opened "$1"; }
titled() { as_tester niri msg windows | grep -q "Title: \"$1\""; }
close() { as_tester niri msg action close-window; wait_for closed "$1" || bad "$1 не закрывается"; }

ask keys meta_l+e
wait_for opened ams-files && ok "Win+E открывает файлы" || bad "файлы: $(journalctl --no-pager -b -n 40 _UID=$(id -u tester))"
as_tester niri msg action maximize-column
sleep 1
ask shot files
# Папки сверху, «Заметки 2» раньше «Заметки 10»: пятая папка это Картинки, шестая строка readme.txt. «Загрузки» AMS создаёт при первом входе.
ask keys end
ask keys ctrl+c
sleep 0.5
ask keys home
ask keys ret
wait_for titled Документы && ok "Enter открывает папку" || bad "окна: $(as_tester niri msg windows)"
ask keys ctrl+v
wait_for test -e $home/Документы/readme.txt && ok "копирование между папками" || bad "копирование: $(ls -R $home)"
ask keys ctrl+v
sleep 1
ask shot files-conflict
ask keys esc
sleep 0.5
[ "$(ls $home/Документы)" = readme.txt ] && ok "вопрос о занятом имени, Esc ничего не меняет" || bad "занятое имя: $(ls $home/Документы)"
# Сочетания работают и в русской раскладке: вырезать и вставить уровнем выше.
echo важное > $home/Документы/note.txt; chown tester: $home/Документы/note.txt
sleep 1
ask keys home
ask keys meta_l+spc
sleep 0.5
ask keys ctrl+x
sleep 0.5
ask keys backspace
wait_for titled tester || bad "Backspace не поднял на уровень выше"
sleep 0.5
ask keys ctrl+v
wait_for test -e $home/note.txt && [ ! -e $home/Документы/note.txt ] && ok "перенос в русской раскладке" || bad "перенос: $(ls -R $home)"
ask keys meta_l+spc
sleep 1
ask keys f2
sleep 0.5
ask type list
ask keys ret
wait_for test -e $home/list.txt && ok "новое имя сохраняет расширение" || bad "имя: $(ls $home)"
sleep 1
ask keys ret
wait_for opened kitty && ok "текст открывается в nano" || bad "текст: $(as_tester niri msg windows)"
sleep 1
ask shot files-text
ask keys ctrl+x
wait_for closed kitty || bad "nano не закрылся"
sleep 0.5
ask keys delete
wait_for test -e $home/.local/share/Trash/files/list.txt && [ ! -e $home/list.txt ] && ok "Del убирает в корзину" || bad "корзина: $(ls -R $home)"
# Меню клавиши Menu то же, что у правой кнопки мыши. В корзине первый пункт «Вернуть».
sleep 1
ask keys end
ask keys compose
sleep 1
ask shot files-menu
ask keys esc
sleep 0.5
click 90 286
wait_for titled Корзина && ok "щелчок слева открывает корзину" || bad "корзина: $(as_tester niri msg windows)"
sleep 1
click 300 172
sleep 0.5
ask keys compose
sleep 1
ask shot files-trash
click 330 149
wait_for test -e $home/list.txt && ok "файл вернулся из корзины" || bad "возврат: $(ls -R $home)"
sleep 1
ask shot files-trash-empty
ask keys ctrl+l
sleep 0.5
ask keys ctrl+a
ask type /etc
ask keys ret
wait_for titled etc && ok "переход по набранному пути" || bad "путь: $(as_tester niri msg windows)"
ask keys ctrl+shift+n
sleep 0.5
ask keys ret
sleep 1
ask shot files-denied
ask sees 121b2c 1000
ask keys esc
close ams-files

# Мышь: двойной щелчок открывает папку, меню правой кнопки относится к строке под ней, а не к выделенной.
start ams-files
wait_for opened ams-files
as_tester niri msg action maximize-column
sleep 1
click 300 284 double
wait_for titled Картинки && ok "двойной щелчок открывает папку" || bad "двойной щелчок: $(as_tester niri msg windows)"
sleep 0.5
click 300 172
click 300 200 rclick
sleep 1
ask shot files-rclick
ask keys esc
click 42 108
wait_for titled tester && ok "кнопка «Назад»" || bad "назад: $(as_tester niri msg windows)"
close ams-files

# Перетаскивание мышью. Файлы идут после пяти папок.
rm -f $home/*.txt $home/Документы/*
for name in one two; do echo $name > $home/$name.txt; done
echo three > $home/Документы/three.txt
chown -R tester: $home/*.txt $home/Документы
start ams-files
wait_for opened ams-files
as_tester niri msg action maximize-column
sleep 1
drag 300 312 300 228 drag-folder
wait_for test -e "$home/Заметки 2/one.txt" && [ ! -e $home/one.txt ] && ok "файл перетаскивается в папку" || bad "в папку: $(ls -R $home)"
sleep 1
drag 300 312 90 230 drag-place ctrl
wait_for test -e $home/Картинки/two.txt && [ -e $home/two.txt ] && ok "с Ctrl файл копируется, место слева принимает файлы" || bad "копия: $(ls -R $home)"
rm -f $home/Картинки/two.txt
# Два отдельных окна рядом: из правого в пустое место левого. На малом экране помещаются только с мелким масштабом.
output=$(as_tester niri msg --json focused-output | grep -o '"name":"[^"]*"' | head -n 1 | cut -d'"' -f4)
as_tester niri msg output "$output" scale 0.5
sleep 1
as_tester niri msg action maximize-column
start ams-files $home/Документы
wait_for titled Документы
sleep 1.5
drag 600 168 130 700 drag-windows
wait_for test -e $home/three.txt && [ ! -e $home/Документы/three.txt ] && ok "файл перетаскивается в другое окно" || bad "в другое окно: $(ls -R $home)"
sleep 1
as_tester niri msg action focus-column-right
as_tester niri msg action close-window
sleep 1
as_tester niri msg output "$output" scale auto
as_tester niri msg action maximize-column
sleep 1
# Щелчок по одной из выделенных строк оставляет только её, а тянутся все.
click 300 312
ask keys shift+down
sleep 0.5
drag 300 312 90 286 drag-trash
wait_for test -e $home/.local/share/Trash/files/two.txt && [ -e $home/.local/share/Trash/files/three.txt ] && [ -z "$(ls $home/*.txt)" ] \
    && ok "выделенные файлы перетаскиваются в корзину" || bad "в корзину: $(ls -R $home)"
echo one > $home/one.txt; echo two > $home/two.txt
sleep 1
click 300 312
ask keys shift+down
sleep 0.5
click 300 312
sleep 0.5
ask keys delete
wait_for test -e $home/.local/share/Trash/files/one.txt && sleep 1 && [ -e $home/two.txt ] && ok "щелчок по выделенной строке снимает выделение с других" || bad "выделение: $(ls -R $home)"
# В свою же папку и на себя файлы не падают.
drag 300 312 300 400 drag-nowhere
sleep 1
[ -e $home/two.txt ] && [ "$(ls $home/*.txt)" = $home/two.txt ] && ok "отпустить на месте ничего не меняет" || bad "на месте: $(ls $home)"
close ams-files

# Другой диск: /tmp лежит в памяти.
as_tester mkdir /tmp/far
as_tester touch /tmp/far/copy.txt /tmp/far/move.txt
start ams-files /tmp/far
wait_for titled far
as_tester niri msg action maximize-column
sleep 1
drag 300 172 90 174 drag-disk
wait_for test -e $home/Документы/copy.txt && [ -e /tmp/far/copy.txt ] && ok "на другой диск файл копируется" || bad "другой диск: $(ls $home/Документы /tmp/far)"
sleep 1
drag 300 200 90 174 drag-shift shift
wait_for test -e $home/Документы/move.txt && wait_for test ! -e /tmp/far/move.txt && ok "с Shift файл переносится" || bad "перенос: $(ls $home/Документы /tmp/far)"
close ams-files

start ams-files $home/Картинки/wall.png
wait_for titled Картинки || bad "папка с картинкой не открылась"
sleep 1
ask keys ret
wait_for titled wall.png && ok "картинка открывается" || bad "картинка: $(as_tester niri msg windows)"
sleep 1
ask shot picture
ask sees 00aa55 5000
ask keys esc
close ams-files

# Меню программ, название набрано по-русски.
ask keys meta_l+d
sleep 1
ask keys meta_l+spc
sleep 0.5
ask type yfcnhjqrb
sleep 0.5
ask shot menu
ask keys ret
ask keys meta_l+spc
wait_for opened ams-settings && ok "настройки открываются из меню программ" || bad "настройки: $(journalctl --no-pager -b -n 40 _UID=$(id -u tester))"
as_tester niri msg action maximize-column
sleep 1
ask shot settings
settings=$home/.config/ams/shell.json
# Смена раскладки не нажимает выделенную кнопку.
ask keys tab
ask keys meta_l+spc
ask keys meta_l+spc
sleep 1
ask shot settings-focus
ask keys ret
sleep 1.5
ask keys down
ask shot settings-picker
ask keys ret
wait_for grep -q '"wallpaper": "/home/tester/Картинки/wall.png"' $settings && ok "обои записаны" || bad "обои: $(cat $settings)"
sleep 1
ask shot settings-wallpaper
for _ in 1 2 3; do ask keys tab; done
ask keys down
wait_for grep -q '"lockAfterMinutes": 15' $settings && grep -q wall.png $settings && ok "время блокировки записано" || bad "блокировка: $(cat $settings)"
sleep 1
ask shot settings-lock
# То же мышью: список, пункт, ещё раз, потом стандартные обои и снова картинка.
click 146 471
sleep 1
ask shot settings-list
click 120 436
wait_for grep -q '"lockAfterMinutes": 0' $settings || bad "«Никогда»: $(cat $settings)"
sleep 0.5
click 146 471
sleep 1
click 120 268
wait_for grep -q '"lockAfterMinutes": 5' $settings && ok "время блокировки меняется мышью" || bad "блокировка мышью: $(cat $settings)"
sleep 1
ask shot settings-mouse
click 325 322
wait_for eval '! grep -q wall.png $settings' && ok "стандартные обои возвращаются" || bad "сброс обоев: $(cat $settings)"
sleep 1
ask shot settings-reset
click 140 322
sleep 1.5
click 200 229
sleep 0.5
click 545 464
wait_for grep -q wall.png $settings && grep -q '"lockAfterMinutes": 5' $settings && ok "обои выбираются мышью" || bad "обои мышью: $(cat $settings)"
close ams-settings
sleep 2
ask shot settings-desktop
ask sees 00aa55 100000
echo '{ сломано' > $settings
start ams-settings
wait_for opened ams-settings
sleep 2
ask shot settings-broken
# Красный на стекле: светлее, чем в самой теме.
ask sees f7afb2 100
[ "$(cat $settings)" = '{ сломано' ] && ok "испорченные настройки не перезаписаны" || bad "настройки: $(cat $settings)"
close ams-settings
echo "{}" > $settings
finish
END
)

# Темы: выбор в «Настройках», своя тема, испорченный файл. Окна и панель меняют цвета без перезапуска.
theme=$(cat <<'END'
greeter_ready
type_password
wait_for as_tester niri msg version && wait_for layer tester ams-panel || bad "сеанс не начался"
sleep 1
config=/home/tester/.config/ams
start() { as_tester niri msg action spawn -- "$@"; }
opened() { as_tester niri msg windows | grep -q "App ID: \"$1\""; }
night() { wait_for shell "\"night\":\"$1\""; }
ams_theme() { as_tester ams-theme "$@"; }
[ ! -e $config/colors/niri.kdl ] && [ ! -e $config/colors/fuzzel.ini ] && night "#0b1220" && ok "без выбора работает тёмная тема, цвета niri не трогаются" || bad "без выбора: $(ls -R $config) $(shell_state)"
start ams-files
wait_for opened ams-files
start ams-settings
wait_for opened ams-settings || bad "настройки не открылись"
sleep 1.5
ask shot theme-dark
# Стекло включено сразу, а выключается в настройках. Дальше части с точными цветами, для них окна плотные.
wait_for shell '"glass":"0.74 ' && ok "панель стеклянная, плотность и цвета как в ColorTheme.Glass" || bad "стекло: $(shell_state)"
for _ in 1 2 3 4 5; do ask keys tab; done
ask keys spc
wait_for grep -q '"glass": false' $config/shell.json && wait_for shell '"glass":null' && ok "стеклянные окна выключаются" || bad "выключатель стекла: $(cat $config/shell.json) $(shell_state)"
sleep 1.5
ask shot theme-opaque
ask sees 0b1220 20000
for _ in 1 2; do ask keys shift+tab; done
ask keys down
wait_for grep -q '"theme": "light"' $config/shell.json && night "#f6f8fb" && ok "светлая тема выбрана в настройках, панель сменила цвета" || bad "светлая: $(cat $config/shell.json) $(shell_state)"
wait_for grep -q 0b62a8 $config/colors/niri.kdl && wait_for grep -q f6f8fbff $config/colors/fuzzel.ini && ok "цвета для niri и fuzzel записаны" || bad "цвета: $(ls -R $config)"
sleep 1.5
ask shot theme-light
# Оба окна открыты до смены темы, фон у них теперь светлый.
ask sees f6f8fb 20000
ask sees 0b62a8 300
as_tester niri validate -c /etc/niri/config.kdl 2>&1 | grep -q "config is valid" && ok "niri принимает файл с цветами" || bad "niri: $(as_tester niri validate -c /etc/niri/config.kdl 2>&1)"
for name in network audio calendar power; do
    as_tester quickshell -p /usr/share/ams-shell/shell.qml ipc call shell toggle $name
    wait_for layer tester ams-flyout || bad "окно $name"
    sleep 1
    ask shot theme-light-$name
    ask keys esc
    wait_for no_layer tester ams-flyout
done
as_tester busctl --user -- call org.freedesktop.Notifications /org/freedesktop/Notifications org.freedesktop.Notifications \
    Notify susssasa{sv}i "Проверка" 0 "" "Сборка закончена" "Все пакеты на месте." 4 default "Открыть" ok "Хорошо" 0 9000 > /dev/null
ask keys meta_l+d
wait_for layer tester launcher
sleep 1
ask shot theme-light-menu
ask keys esc
# Большой экран, около 1280 на 800, как у ноутбука: снимки обеих тем и редактор с закреплённым образцом.
output=$(as_tester niri msg --json focused-output | grep -o '"name":"[^"]*"' | head -n 1 | cut -d'"' -f4)
big() { as_tester niri msg output "$output" custom-mode 1280x800@60; as_tester niri msg output "$output" scale 1; sleep 1.5; }
small() { as_tester niri msg output "$output" mode auto; as_tester niri msg output "$output" scale auto; sleep 1.5; }
# Экран блокировки остаётся тёмным.
as_tester systemctl --user start ams-lock
wait_for session_has LockedHint=yes
sleep 1
ask shot theme-light-lock
# Рамка поля пароля тёмной темы.
ask sees 7fc8ff 600
type_password
wait_for unlocked || bad "блокировка не снялась"

# Своя тема: копия светлой, другой фон, сохранение.
sleep 1
ask keys tab
ask keys ret
sleep 1
ask shot theme-name
ask keys ctrl+a
ask type mine
ask keys ret
wait_for test -s $config/themes/mine.json && wait_for grep -q '"theme": "mine"' $config/shell.json && ok "копия темы создана и выбрана" || bad "копия: $(ls -R $config)"
sleep 1
for _ in 1 2 3; do ask keys tab; done
ask keys ctrl+a
ask type 16202
sleep 0.5
ask shot theme-editor-error
ask type f
sleep 0.5
ask shot theme-editor-contrast
ask keys ctrl+a
ask type ffe9c9
ask keys shift+tab
ask keys spc
sleep 1
ask shot theme-editor
big
as_tester niri msg outputs | grep -q "Logical size: 1280x800" && ok "экран 1280 на 800" || bad "размер экрана: $(as_tester niri msg outputs)"
ask shot theme-editor-big
small
ask shot theme-editor-small
night "#f6f8fb" && ok "до сохранения тема прежняя" || bad "до сохранения: $(shell_state)"
ask keys tab
ask keys ret
wait_for grep -q '"night": "#ffe9c9"' $config/themes/mine.json && night "#ffe9c9" && ok "своя тема сохранена, панель её показывает" || bad "сохранение: $(cat $config/themes/mine.json)"
sleep 1
ask shot theme-own
ask sees ffe9c9 12000
as_tester systemctl --user restart ams-shell
sleep 1
night "#ffe9c9" && ok "после перезапуска панели тема та же" || bad "после перезапуска: $(shell_state)"

# Файл с ошибкой: тёмная тема, причина в «Настройках». Исправленный файл принимается сразу.
cp $config/themes/mine.json /tmp/good.json
sed -i 's/#ffe9c9/жёлтый/' $config/themes/mine.json
night "#0b1220" && ok "вместо темы с ошибкой тёмная" || bad "тема с ошибкой: $(shell_state)"
wait_for test ! -e $config/colors/niri.kdl || bad "цвета niri остались от темы с ошибкой"
sleep 1
ask shot theme-broken
ask sees 0b1220 12000
cat /tmp/good.json > $config/themes/mine.json
night "#ffe9c9" && ok "исправленная тема вернулась" || bad "исправленная: $(shell_state)"
ams_theme нет 2>&1 | grep -q "не поменялась" && grep -q '"theme": "mine"' $config/shell.json && ok "ams-theme не выбирает тему, которой нет" || bad "ams-theme: $(ams_theme нет 2>&1)"
ams_theme | grep -q "^\* mine" && ok "ams-theme показывает список" || bad "список: $(ams_theme 2>&1)"
ams_theme dark && night "#0b1220" && ok "ams-theme меняет тему" || bad "ams-theme dark: $(shell_state)"
# Снимки рабочего стола в обеих темах.
big
as_tester mkdir -p /home/tester/{Документы,Загрузки,Картинки,Музыка}
as_tester niri msg action focus-column-left
for id in dark light; do
    ams_theme $id
    sleep 1.5
    ask shot desk-$id
    as_tester quickshell -p /usr/share/ams-shell/shell.qml ipc call shell toggle calendar
    sleep 1
    ask shot desk-$id-calendar
    ask keys esc
    # По очереди: фокус у того, кто открылся последним, Esc нужен калькулятору.
    start ams-calendar
    wait_for opened ams-calendar
    sleep 0.5
    start ams-calculator
    wait_for opened ams-calculator
    sleep 1.5
    ask shot desk-$id-programs
    ask keys esc
    wait_for eval '! opened ams-calculator' || bad "калькулятор не закрылся"
    pkill -x -f "/usr/lib/ams-calendar/ams-calendar"
    wait_for eval '! opened ams-calendar' || bad "календарь не закрылся: $(as_tester niri msg windows)"
    as_tester niri msg action focus-column-first
    ask keys meta_l+d
    sleep 1
    ask shot desk-$id-menu
    ask keys esc
done
check_qml
finish
END
)

# Рабочие пространства, история уведомлений и трей. Значок в трее даёт recipes/toolchain/test-tray.
panel=$(cat <<'END'
install -d /usr/share/icons/hicolor/scalable/apps /run/icons
square() { echo "<svg xmlns='http://www.w3.org/2000/svg' viewBox='0 0 24 24'><path fill='#$1' d='M0 0h24v24H0z'/></svg>" > "$2"; }
square d400d4 /usr/share/icons/hicolor/scalable/apps/ams-test.svg
square d4d400 /run/icons/ams-own.svg
greeter_ready
type_password
wait_for as_tester niri msg version && wait_for layer tester ams-panel || bad "сеанс не начался"
sleep 1
workspaces() { shell "\"workspaces\":\[\"Virtual-1: $1\""; }
scroll() {
    local w h
    read -r w h < <(as_tester niri msg --json focused-output | sed 's/.*"logical":{[^}]*"width":\([0-9]*\),"height":\([0-9]*\).*/\1 \2/')
    local x=$1; [ "$x" -ge 0 ] || x=$((x + w))
    ask scroll $((x * 32767 / w)) $(($2 * 32767 / h)) $3
}
foot() { as_tester niri msg action spawn -- foot -a "$1"; wait_for eval "as_tester niri msg windows | grep -q 'App ID: \"$1\"'" || bad "нет окна $1"; }

wait_for workspaces '\[1\]' && ok "пространства на панели" || bad "пространства: $(shell_state)"
foot first
wait_for workspaces '\[1\] 2' && ok "под окном появилось пустое пространство" || bad "пространства: $(shell_state)"
click 54 18
wait_for workspaces '1 \[2\]' && ok "щелчок открывает пространство" || bad "щелчок: $(shell_state)"
foot second
wait_for workspaces '1 \[2\] 3' || bad "третье пространство: $(shell_state)"
scroll 54 18 up
wait_for workspaces '\[1\] 2 3' && ok "колесо вверх: предыдущее" || bad "колесо вверх: $(shell_state)"
scroll 54 18 up
sleep 1
workspaces '\[1\] 2 3' && ok "дальше первого колесо не идёт" || bad "колесо на краю: $(shell_state)"
scroll 54 18 down
wait_for workspaces '1 \[2\] 3' && ok "колесо вниз: следующее" || bad "колесо вниз: $(shell_state)"
ask keys meta_l+1
wait_for workspaces '\[1\] 2 3' && ok "Win+1 видно на панели" || bad "Win+1: $(shell_state)"
second=$(as_tester niri msg --json windows | grep -o '"id":[0-9]*,"title":[^}]*"app_id":"second"' | sed 's/"id":\([0-9]*\).*/\1/')
as_tester niri msg action set-window-urgent --id "$second"
wait_for workspaces '\[1\] 2! 3' && ok "срочное окно отмечает пространство" || bad "срочное: $second $(shell_state)"
sleep 1
ask shot panel-workspaces
ask sees ffb86b 200
click 54 18
wait_for workspaces '1 \[2\] 3' && ok "отметка снимается, когда пространство открыли" || bad "отметка: $(shell_state)"

# История уведомлений.
history=/run/user/$(id -u tester)/ams/notifications.json
# notify <какое заменить> <заголовок> <текст> <время> [число подсказок и сами подсказки]
notify() {
    as_tester busctl --user -- call org.freedesktop.Notifications /org/freedesktop/Notifications org.freedesktop.Notifications \
        Notify susssasa{sv}i "Проверка" "$1" "" "$2" "$3" 2 ok "Хорошо" "${@:5}" "$4" | cut -d' ' -f2
}
unread() { shell "\"unread\":$1[,}]"; }
first=$(notify 0 "Первое" "Текст первого" 60000 0)
wait_for unread 1 && ok "непрочитанное посчитано" || bad "непрочитанное: $(shell_state)"
notify "$first" "Первое исправлено" "Новый текст" 60000 0 > /dev/null
wait_for shell '"history":\["Проверка|Первое исправлено|Новый текст"\]' && unread 1 && ok "изменённое уведомление осталось одной записью" || bad "замена: $(shell_state)"
notify 0 "Мимолётное" "" 2000 1 transient b true > /dev/null
notify 0 "Второе" "Закроется само" 1500 0 > /dev/null
wait_for unread 2 && sleep 3 && ! shell Мимолётное && ok "transient в историю не попадает" || bad "transient: $(shell_state)"
ask shot panel-bell
click -257 18
wait_for layer tester ams-flyout && wait_for unread 0 && ok "колокольчик открывает историю, непрочитанных нет" || bad "история: $(shell_state)"
wait_for no_layer tester ams-notifications && ok "карточки не закрывают историю" || bad "карточки поверх истории"
sleep 1
ask shot panel-history
ask keys esc
wait_for layer tester ams-notifications && ok "незакрытое уведомление вернулось" || bad "карточка пропала"
[ "$(stat -c '%U %a' "$(dirname $history)")" = "tester 700" ] && grep -q "Второе" $history && ok "история в памяти, только для владельца" || bad "файл: $(ls -la "$(dirname $history)")"
as_tester systemctl --user restart ams-shell
wait_for layer tester ams-panel
wait_for shell '"history":\["Проверка|Второе|Закроется само","Проверка|Первое исправлено|Новый текст"\]' && ok "история пережила перезапуск панели" || bad "после перезапуска: $(shell_state)"
sleep 1
click -257 18
wait_for layer tester ams-flyout
sleep 1
# Крестик первой записи: окно в 8 от края, поле 16, крестик 30 на 28 в 4 от угла.
click -43 119
wait_for shell '"history":\["Проверка|Первое исправлено|Новый текст"\]' && ok "одна запись удаляется" || { ask shot panel-history-remove; bad "удаление: $(shell_state)"; }
click -75 74
wait_for shell '"history":\[\]' && ok "«Очистить всё»" || { ask shot panel-history-clear; bad "очистка: $(shell_state)"; }
sleep 1
ask shot panel-history-empty
ask keys esc
for i in $(seq 1 103); do notify 0 "Номер $i" "" 1000 0; done > /dev/null
wait_for shell '"history":\["Проверка|Номер 103|"' && [ "$(shell_state | grep -o 'Номер' | wc -l)" = 100 ] && ok "хранятся последние 100" || bad "записей $(shell_state | grep -o 'Номер' | wc -l)"
click -262 18
wait_for layer tester ams-flyout
sleep 1
ask shot panel-history-full
click -262 74
ask keys esc
sleep 1

# Трей.
tray=/run/tray
mkdir -p $tray
tar -C $tray -xf /dev/disk/by-id/virtio-test-devices || bad "нет диска с test-tray"
spawn_tray() { as_tester bash -c "setsid $tray/test-tray $* >> /tmp/$1.log 2>&1 &"; }
heard() { wait_for grep -qx "$1 $2" /tmp/$1.log; }
spawn_tray green
wait_for shell '"tray":\["green"\]' && ok "значок появился в трее" || bad "трей: $(shell_state) $(cat /tmp/green.log)"
sleep 1
ask sees 00aa55 250
ask shot panel-tray
click -293 18
heard green Activate && ok "левая кнопка открывает программу" || bad "Activate: $(cat /tmp/green.log)"
click -293 18 mclick
heard green SecondaryActivate && ok "средняя кнопка" || bad "SecondaryActivate: $(cat /tmp/green.log)"
scroll -293 18 up
heard green "Scroll + vertical" && ok "колесо получает программа" || bad "Scroll: $(cat /tmp/green.log)"
name=$(as_tester busctl --user list | grep -o 'org.kde.StatusNotifierItem-[0-9]*-1' | head -n 1)
as_tester busctl --user call "$name" /StatusNotifierItem org.kde.StatusNotifierItem Change
sleep 1
ask sees aa00ff 200
ask shot panel-tray-changed
click -293 18 rclick
wait_for shell '"trayMenu":1' && wait_for layer tester ams-flyout && ok "правая кнопка открывает меню" || bad "меню: $(shell_state)"
sleep 1
ask shot panel-tray-menu
# Строки меню: 32 на пункт, 9 на черту. «Режим» третий.
click -293 $((44 + 16 + 14 + 10 + 32 + 9 + 16))
wait_for shell '"trayMenu":2' && ok "вложенное меню открывается" || bad "вложенное меню: $(shell_state)"
sleep 1
ask shot panel-tray-submenu
click -293 $((44 + 16 + 14 + 10 + 36 + 10 + 32 + 16))
heard green "menu 32" && wait_for no_layer tester ams-flyout && ok "пункт вложенного меню выбран" || bad "пункт: $(cat /tmp/green.log)"
click -293 18 rclick
wait_for shell '"trayMenu":1'
sleep 1
pkill -KILL -f "test-tray green"
wait_for shell '"tray":\[\]' && wait_for no_layer tester ams-flyout && ok "упавшая программа убрала значок и меню" || bad "после падения: $(shell_state)"
spawn_tray named ams-test
wait_for shell '"tray":\["named"\]'
sleep 1
ask sees d400d4 200
pkill -f "test-tray named"
wait_for shell '"tray":\[\]'
spawn_tray own ams-own /run/icons
wait_for shell '"tray":\["own"\]'
sleep 1
ask sees d4d400 200
pkill -f "test-tray own"
wait_for shell '"tray":\[\]'
spawn_tray stray нет-такого /run/icons
wait_for shell '"tray":\["stray"\]'
sleep 1
ask shot panel-tray-letter
pkill -f "test-tray stray"
wait_for shell '"tray":\[\]'
spawn_tray lost нет-такого-значка
wait_for shell '"tray":\["lost"\]'
for i in 2 3 4 5 6 7 8; do spawn_tray "app$i"; done
eight() { [ "$(shell_state | grep -o '"tray":\[[^]]*\]' | tr ',' '\n' | wc -l)" = 8 ]; }
wait_for eight && ok "восемь значков" || bad "трей: $(shell_state)"
sleep 1
ask shot panel-tray-many
click -297 18
wait_for layer tester ams-flyout && ok "лишние значки под стрелкой" || bad "стрелка: $(shell_state)"
sleep 1
ask shot panel-tray-more
ask keys esc
# На обычном экране помещаются шесть, остальные два под стрелкой, и меню у них тоже открывается.
output=$(as_tester niri msg --json focused-output | grep -o '"name":"[^"]*"' | head -n 1 | cut -d'"' -f4)
as_tester niri msg output "$output" custom-mode 1280x800@60
as_tester niri msg output "$output" scale 1
sleep 2
as_tester niri msg outputs | grep -q "Logical size: 1280x800" && ok "экран 1280 на 800" || bad "размер экрана: $(as_tester niri msg outputs)"
ask shot panel-wide
# Шесть зелёных значков, три дали бы около 300 точек: окно QEMU сжимает большой экран.
ask sees 00aa55 500
click -297 18
wait_for layer tester ams-flyout || bad "стрелка на широком экране"
sleep 1
ask shot panel-wide-more
click -373 74 rclick
wait_for shell '"trayMenu":1' && ok "меню значка под стрелкой" || bad "меню под стрелкой: $(shell_state)"
sleep 1
ask shot panel-wide-menu
ask keys esc
wait_for no_layer tester ams-flyout
as_tester niri msg output "$output" mode auto
as_tester niri msg output "$output" scale auto
sleep 1
pkill -f test-tray
wait_for shell '"tray":\[\]' || bad "значки остались: $(shell_state)"

# Новый сеанс начинается с пустой истории, даже если пользователь остался в системе.
notify 0 "Старый сеанс" "" 60000 0 > /dev/null
wait_for grep -q "Старый сеанс" $history || bad "нет записи перед выходом"
loginctl enable-linger tester
check_qml
rm -f /run/user/$greeter_uid/ams-greeter-ready
as_tester niri msg action quit --skip-confirmation 2> /dev/null
greeter_ready && type_password
wait_for as_tester niri msg version && wait_for layer tester ams-panel || bad "второй вход"
rewritten() { grep -q '"entries":\[\]' $history && ! grep -q "Старый сеанс" $history; }
wait_for shell '"history":\[\]' && wait_for rewritten && ok "после выхода история пуста" || bad "после выхода: $(shell_state)"
finish
END
)

# Терминал Kitty: окно Wayland, ввод, буфер обмена, цвета темы.
kitty=$(cat <<'END'
greeter_ready
type_password
wait_for as_tester niri msg version && wait_for layer tester ams-panel || bad "сеанс не начался"
sleep 1
opened() { as_tester niri msg windows | grep -q "App ID: \"$1\""; }
closed() { ! opened "$1"; }
errors() { journalctl --no-pager -b -n 40 _UID=$(id -u tester); }
ask keys meta_l+t
wait_for opened kitty && ok "Win+T открывает Kitty" || bad "Kitty: $(errors)"
as_tester niri msg action maximize-column
sleep 2
! pgrep -x Xwayland > /dev/null && ok "Kitty работает через Wayland" || bad "Kitty запустил Xwayland"
grep -q libgallium /proc/$(pgrep -x kitty | head -n 1)/maps && ok "рисует через mesa" || bad "mesa: $(grep -o '/usr/lib/.*' /proc/$(pgrep -x kitty | head -n 1)/maps | sort -u)"
# Набирать длинные команды в машине долго, поэтому они лежат в файлах.
echo 'while read -r line; do echo "$line" >> /tmp/lines; done' > /tmp/in
echo 'printf "\033]52;c;%s\a" "$(printf okay | base64)"' > /tmp/clip
echo 'clear; infocmp > /dev/null && echo $TERM > /tmp/term; kitten --version >> /tmp/term
for i in 1 2 3 4 5 6 7; do printf "\033[3${i}mцвет $i \033[9${i}mяркий\033[0m\n"; done' > /tmp/colors
ask type "sh /tmp/clip"
ask keys ret
ask type "sh /tmp/in"
ask keys ret
sleep 0.5
ask type hello
ask keys ret
ask keys meta_l+spc
ask type ghbdtn
ask keys ret
ask keys ctrl+shift+v
ask keys ret
wait_for grep -qx okay /tmp/lines && ok "буфер обмена в русской раскладке" || bad "буфер обмена: $(cat /tmp/lines)"
ask keys ctrl+c
ask keys meta_l+spc
grep -qx hello /tmp/lines && grep -qx привет /tmp/lines && ok "английский и русский ввод" || bad "ввод: $(cat /tmp/lines)"
ask type "sh /tmp/colors"
ask keys ret
wait_for grep -q "^kitten " /tmp/term && grep -qx xterm-kitty /tmp/term && ok "описание терминала и kitten" || bad "терминал: $(cat /tmp/term)"
sleep 1
ask shot kitty-dark
ask sees 0b1220 100000
as_tester ams-theme light
sleep 1.5
ask shot kitty-light
ask sees f6f8fb 100000 && opened kitty && ok "открытый Kitty меняет цвета вместе с темой" || bad "цвета Kitty"
as_tester ams-theme dark
sleep 1.5
ask sees 0b1220 100000
ask type "nano /tmp/k5"
ask keys ret
sleep 1
ask type text
ask keys ctrl+s
ask keys ctrl+x
wait_for grep -qx text /tmp/k5 && ok "nano" || bad "nano: $(cat /tmp/k5)"
sleep 0.5
ask keys ctrl+d
wait_for closed kitty && ok "Ctrl+D закрывает окно" || bad "Kitty не закрылся"
check_qml
finish
END
)

# Два экрана рядом: у каждого своя панель и свои пространства.
screens=$(cat <<'END'
greeter_ready
type_password
wait_for as_tester niri msg version && wait_for layer tester ams-panel || bad "сеанс не начался"
sleep 1
both() { shell "\"workspaces\":\[\"Virtual-1: $1\",\"Virtual-2: $2\"\]"; }
wait_for both '\[1\]' '\[1\]' && ok "панель на обоих экранах, пространства раздельно" || bad "два экрана: $(shell_state)"
# Мышь ходит по обоим экранам сразу. on <экран> <x> <y> [команда]
on() {
    local x=$2 left total height
    left=$(as_tester niri msg outputs | grep -A20 "($1)" | sed -n 's/.*Logical position: \([0-9]*\),.*/\1/p' | head -n 1)
    total=$(as_tester niri msg outputs | sed -n 's/.*Logical size: \([0-9]*\)x.*/\1/p' | awk '{ s += $1 } END { print s }')
    height=$(as_tester niri msg outputs | sed -n 's/.*Logical size: [0-9]*x\([0-9]*\).*/\1/p' | sort -n | tail -n 1)
    ask ${4:-click} $(((left + x) * 32767 / total)) $(($3 * 32767 / height))
}
as_tester niri msg action focus-monitor Virtual-2
as_tester niri msg action spawn -- foot
wait_for both '\[1\]' '\[1\] 2' && ok "окно на втором экране не меняет первый" || bad "окно: $(shell_state)"
on Virtual-2 54 18
wait_for both '\[1\]' '1 \[2\]' && ok "щелчок на втором экране переключает только его" || bad "щелчок: $(shell_state)"
ask keys meta_l+1
wait_for both '\[1\]' '\[1\] 2' && ok "Win+1 на втором экране" || bad "Win+1: $(shell_state)"
# История открывается на том экране, где нажали.
as_tester quickshell -p /usr/share/ams-shell/shell.qml ipc call shell toggle notifications
wait_for layer tester ams-flyout && ok "окно панели открыто на одном экране" || bad "окно панели"
[ "$(as_tester niri msg layers | grep -c 'Namespace: "ams-flyout"')" = 1 ] || bad "окон: $(as_tester niri msg layers)"
ask keys esc
card=$(ls -d /sys/class/drm/card*-Virtual-2 | head -n 1)
echo off > "$card/status"; udevadm trigger --subsystem-match=drm
wait_for shell '"workspaces":\["Virtual-1: [^,]*"\]' && layer tester ams-panel && ok "экран отключили, его окна перешли на первый: $(shell_state | grep -o '"workspaces":[^]]*')" || bad "отключение: $(shell_state)"
echo on > "$card/status"; udevadm trigger --subsystem-match=drm
wait_for shell 'Virtual-2: ' && ok "экран вернулся" || bad "возврат экрана: $(shell_state)"
check_qml
finish
END
)

# Программы X11: Xwayland внутри niri. Окно даёт recipes/toolchain/test-x11.
x11=$(cat <<'END'
greeter_ready
niri validate -c /etc/greetd/niri.kdl > /dev/null 2>&1 || bad "настройки экрана входа"
[ -z "$(ls /tmp/.X11-unix 2> /dev/null)" ] && ok "до входа сервера X11 нет" || bad "X11 до входа: $(ls /tmp/.X11-unix)"
mkdir -p /run/x11 /home/tester/.local/share/applications
tar -C /run/x11 -xf /dev/disk/by-id/virtio-test-devices || bad "нет диска с test-x11"
cat > /home/tester/.local/share/applications/test-x11.desktop <<'DESKTOP'
[Desktop Entry]
Type=Application
Name=Zx11
Exec=sh -c "exec /run/x11/test-x11 >> /tmp/x11.log 2>&1"
DESKTOP
chown -R tester: /home/tester/.local
type_password
wait_for as_tester niri msg version && wait_for layer tester ams-panel || bad "сеанс не начался"
sleep 1
no_server() { ! pgrep -x "Xwayland|xwayland-satell" > /dev/null; }
heard() { wait_for grep -qx "$*" /tmp/x11.log; }
opened() { as_tester niri msg windows | grep -q "App ID: \"$1\""; }
closed() { ! opened "$1"; }
no_server && ok "без программ X11 сервер не запущен" || bad "лишний сервер: $(pgrep -a -i xwayland)"
journalctl --no-pager -b -o cat _COMM=niri | grep -q "listening on X11 socket" || bad "niri не ждёт программ X11: $(journalctl --no-pager -b -o cat _COMM=niri | tail -n 20)"
# Из меню, а не напрямую: так видно, что DISPLAY доходит до программ.
ask keys meta_l+d
wait_for layer tester launcher || bad "меню не открылось"
ask type zx11
sleep 1
ask keys ret
wait_for opened test-x11 && ok "программа X11 открылась из меню" || bad "окно X11: $(cat /tmp/x11.log) $(journalctl --no-pager -b -n 40 _UID=$(id -u tester))"
pgrep -x Xwayland > /dev/null && ok "Xwayland запустился сам" || bad "нет Xwayland"
wait_for grep -q "^renderer .* direct 1$" /tmp/x11.log && ok "GLX: $(grep renderer /tmp/x11.log)" || bad "GLX: $(cat /tmp/x11.log)"
# Xwayland рисует через видеокарту, если держит её открытой. Иначе работает его программная замена.
ls -l /proc/$(pgrep -x Xwayland)/fd | grep -q /dev/dri/renderD && ok "Xwayland рисует через видеокарту" || bad "Xwayland без видеокарты: $(ls -l /proc/$(pgrep -x Xwayland)/fd)"
sleep 1
ask shot x11
ask sees 00aa55 20000
ask type hello
ask keys ret
heard text hello && ok "английский ввод" || bad "английский ввод: $(cat /tmp/x11.log)"
ask keys meta_l+spc
ask type ghbdtn
ask keys ret
ask keys meta_l+spc
heard text привет && ok "русский ввод" || bad "русский ввод: $(cat /tmp/x11.log)"
# Буфер обмена в обе стороны. Со стороны Wayland его держит foot.
ask keys f2
sleep 1
as_tester niri msg action spawn -- foot -a paste sh -c 'read -r line; echo "$line" > /tmp/from-x11; printf "\033]52;c;%s\a" "$(printf "Из Wayland" | base64)"; sleep 600'
wait_for opened paste || bad "нет окна foot"
sleep 1
ask keys ctrl+shift+v
sleep 1
ask keys ret
wait_for grep -qx "Из X11" /tmp/from-x11 && ok "буфер обмена: из X11 в Wayland" || bad "из X11: $(cat /tmp/from-x11)"
sleep 1
as_tester niri msg action focus-column-left
sleep 1
ask keys f3
heard pasted Из Wayland && ok "буфер обмена: из Wayland в X11" || bad "из Wayland: $(cat /tmp/x11.log)"
ask keys meta_l+q
wait_for closed test-x11 && ok "Win+Q закрывает окно X11" || bad "окно X11 не закрылось"
# Падение сервера не трогает рабочий стол, следующая программа поднимает его снова.
pkill -KILL -x Xwayland
wait_for no_server || bad "сервер остался: $(pgrep -a -i xwayland)"
layer tester ams-panel || bad "панель пропала вместе с Xwayland"
as_tester niri msg action spawn -- /run/x11/test-x11
wait_for opened test-x11 && ok "после падения Xwayland программы X11 снова открываются" || bad "второй запуск: $(journalctl --no-pager -b -n 30 _COMM=niri)"
check_qml
finish
END
)

# Магазин. Настоящий каталог лежит рядом с пакетами, поддельный и новые версии создаются прямо в машине.
store=$(cat <<'END'
greeter_ready
type_password
wait_for as_tester niri msg version && wait_for layer tester ams-panel || bad "сеанс не начался"
sleep 1
opened() { as_tester niri msg windows | grep -q "App ID: \"$1\""; }
closed() { ! opened "$1"; }
start() { as_tester niri msg action spawn -- "$@"; }
installed() { pacman -Q "$1" > /dev/null 2>&1; }
removed() { ! installed "$1"; }
version() { [ "$(pacman -Q "$1" 2> /dev/null)" = "$1 $2" ]; }
store_log() { journalctl --no-pager -b -o cat -t ams-store -n 30; }
# says <что сделать> <часть ответа>: просьба без окна, от пользователя tester.
says() { as_tester ams-store $1 > /tmp/answer 2>&1; grep -qF "$2" /tmp/answer; }
fine() { as_tester ams-store "$@" > /tmp/answer 2>&1; }
server() { echo "Server = $1" > /etc/ams/store.conf; }
real=$(sed -n 's/^Server = //p' /etc/ams/store.conf)

# Кто может просить.
su -s /usr/bin/bash nobody -c "curl -s --http0.9 -m 5 --unix-socket /run/ams-store.sock http://localhost/" | grep -q "только тот, кто вошёл" \
    && ok "тому, кто не за компьютером, отказано" || bad "чужой: $(store_log)"
says "refresh" "только администратор" && ok "не администратору отказано" || bad "не wheel: $(cat /tmp/answer)"
usermod -aG wheel tester
/usr/lib/systemd/systemd-networkd-wait-online --timeout=60 || bad "сеть"

# Обновление с панели. Диск здесь без подтомов ams-install, поэтому служба обязана отказаться и ничего не менять.
systemctl start ams-update-check
shell '"update":""' && ok "нет обновлений, нет и кнопки" || bad "панель: $(shell_state)"
older less
systemctl start ams-update-check
wait_for shell '"update":"available [0-9]' && ok "панель узнала об обновлении" || bad "обновление: $(cat /run/ams-update.state) $(shell_state)"
as_tester quickshell -p /usr/share/ams-shell/shell.qml ipc call shell toggle update
wait_for layer tester ams-flyout || bad "окно обновления"
sleep 1
ask shot update-available
click -168 162
wait_for shell '"update":"failed ' && [ "$(pacman -Q less)" = "less 0-1" ] && ok "кнопка запускает службу, без отката она отказывается" || bad "кнопка: $(cat /run/ams-update.state) $(store_log)"
sleep 1
shell '"updateError":""' || bad "панель: $(shell_state)"
ask shot update-failed
# Удачное обновление проверяет ci/iso-test.sh, здесь только то, что при нём видно.
for line in "running Загружаю пакеты" "done $(sed -n 's/^VERSION_ID=//p' /etc/os-release)"; do
    echo "$line" > /run/ams-update.state
    wait_for shell "\"update\":\"$line\"" || bad "панель: $(shell_state)"
    sleep 1
    ask shot "update-${line%% *}"
done
ask keys esc
pacman -S --noconfirm --noprogressbar less > /dev/null
rm -f /run/ams-update.state
systemctl reset-failed ams-update.service

# Без сети и без каталога.
server http://10.0.2.2:1
start ams-store
wait_for opened ams-store && ok "магазин открывается" || bad "магазин: $(journalctl --no-pager -b -n 40 _UID=$(id -u tester))"
as_tester niri msg action maximize-column
sleep 3
ask shot store-offline
says "refresh" "Нет связи с магазином" && ok "без сети понятная ошибка" || bad "без сети: $(cat /tmp/answer)"
says "install ams-calendar" "Каталог ещё не загружен" || bad "без каталога: $(cat /tmp/answer)"
server "$real"
for _ in 1 2 3; do ask keys tab; done
fine refresh && ok "каталог загружен, подпись верна" || bad "каталог: $(cat /tmp/answer) $(store_log)"
as_tester niri msg action close-window
wait_for closed ams-store
start ams-store
wait_for opened ams-store
as_tester niri msg action maximize-column
sleep 3
ask shot store-list

# Удаление и установка из окна. Калькулятор в списке второй.
ask keys down
ask keys ret
sleep 1.5
ask shot store-page
echo '[]' > /home/tester/.config/ams/calendar.json
ask keys tab
ask keys tab
ask keys ret
sleep 1
ask shot store-remove
ask keys shift+tab
ask keys ret
wait_for removed ams-calculator && [ ! -e /usr/bin/ams-calculator ] && ok "калькулятор удалён из окна" || bad "удаление: $(store_log)"
sleep 1.5
ask shot store-removed
as_tester niri msg action close-window
wait_for closed ams-store
click -181 18
wait_for opened ams-store && ok "кнопка удалённого калькулятора открывает магазин" || bad "кнопка панели: $(as_tester niri msg windows)"
sleep 3
ask shot store-from-panel
ask keys tab
ask keys ret
wait_for installed ams-calculator && pacman -Qk ams-calculator && ok "калькулятор поставлен из окна" || bad "установка: $(store_log)"
sleep 2
ask shot store-installed
as_tester niri msg action close-window
wait_for closed ams-store
click -181 18
wait_for opened ams-calculator && ok "кнопка снова открывает калькулятор" || bad "калькулятор: $(as_tester niri msg windows)"
ask keys esc
wait_for closed ams-calculator
fine remove ams-calendar && removed ams-calendar && [ -e /home/tester/.config/ams/calendar.json ] && ok "календарь удалён, события остались" || bad "календарь: $(cat /tmp/answer)"
as_tester quickshell -p /usr/share/ams-shell/shell.qml ipc call shell toggle calendar
sleep 1.5
ask shot store-flyout
ask keys ret
wait_for opened ams-store && ok "Enter в месяце под часами открывает магазин" || bad "окно календаря: $(as_tester niri msg windows)"
as_tester niri msg action close-window
wait_for closed ams-store
fine install ams-calendar && installed ams-calendar && ok "календарь поставлен снова" || bad "календарь: $(cat /tmp/answer)"
[ -z "$(pacman -Qu)" ] && ok "ams-update после магазина обновлять нечего" || bad "pacman -Qu: $(pacman -Qu)"

# Чужие имена.
for name in less linux ams-store; do says "remove $name" "Такой программы в магазине нет" && installed $name || bad "remove $name: $(cat /tmp/answer)"; done
for request in "install ../x" "install -Syu" "install a;id" "install A" "install $(printf 'a%.0s' {1..65})" "remove" "install ams-calendar less"; do
    says "$request" "Непонятная просьба" || bad "$request: $(cat /tmp/answer)"
done
ok "служба отвергает чужие имена и лишние слова"
flock /run/ams-update.lock sleep 4 &
sleep 0.5
says "remove ams-calendar" "Сейчас обновляется система" && installed ams-calendar && ok "во время ams-update магазин ждёт" || bad "замок: $(cat /tmp/answer)"
wait

# Свой каталог. Его ключ система сначала не знает.
made=/srv/store
keys=/srv/keys
mkdir -p $made $keys
chmod 700 $keys
export GNUPGHOME=$keys
gpg --batch --quiet --passphrase "" --quick-gen-key "Store test <store@test>" ed25519 sign never
gpg --batch --quiet --passphrase "" --quick-gen-key "Stranger <stranger@test>" ed25519 sign never
sign() { rm -f "$2.sig"; gpg --batch --quiet --local-user "$1" --detach-sign --output "$2.sig" "$2"; }
# package <имя> <версия> <чей ключ> [зависимости]
package() {
    local dir name=$1 version=$2 key=$3 file=$made/$1-$2-any.pkg.tar.zst
    shift 3
    dir=$(mktemp -d)
    mkdir -p $dir/usr/share/applications
    printf '[Desktop Entry]\nType=Application\nName=%s\nExec=foot -a %s\n' $name $name > $dir/usr/share/applications/$name.desktop
    printf '%s = %s\n' pkgname $name pkgbase $name pkgver $version pkgdesc проверка builddate 1 size 4096 arch any > $dir/.PKGINFO
    [ $# = 0 ] || printf 'depend = %s\n' "$@" >> $dir/.PKGINFO
    bsdtar -C $dir -cf - .PKGINFO usr | zstd -q -f -o $file
    sign $key $file
    repo-add --quiet --sign --key "$(gpg --list-keys --with-colons store@test | awk -F: '/^fpr/ { print $10; exit }')" $made/apps.db.tar.gz $file > /dev/null 2>&1
    rm -rf $dir
}
# catalog <номер> <программа версия AMS>…
catalog() {
    local dir list= name version needs
    dir=$(mktemp -d)
    echo $1 > $dir/serial
    printf 'ams-hello\nams-hello-lib\nams-future\nams-liar\nams-stranger\n' > $dir/packages
    shift
    printf '%s\n' "$@" > $dir/index
    while read -r name version needs; do
        list+=${list:+,}"{\"id\":\"$name\",\"name\":\"$name\",\"summary\":\"Программа для проверки\",\"description\":\"Описание\",\"news\":\"Новое\",\"icon\":\"M4 4h16v16H4z\",\"version\":\"$version\",\"needs\":\"$needs\",\"download\":1000,\"size\":4096,\"shots\":[]}"
    done < $dir/index
    echo "{\"apps\":[$list]}" > $dir/catalog.json
    bsdtar -C $dir -cf - . | zstd -q -f -o $made/catalog.tar.zst
    sign store@test $made/catalog.tar.zst
    rm -rf $dir
}
release=$(sed -n 's/^VERSION_ID=//p' /etc/os-release)
soon=$(($(date +%s) + 1000))
package ams-hello-lib 1-1 store@test
package ams-hello 1-1 store@test "ams-release>=$release" ams-hello-lib
package ams-liar 1-1 store@test "ams-release>=99"
package ams-stranger 1-1 stranger@test
catalog $soon "ams-hello 1-1 $release" "ams-future 1-1 99.1" "ams-liar 1-1 $release" "ams-stranger 1-1 $release"
chmod -R a+rX $made
server file://$made
says refresh "Подпись каталога не совпала" && fine install ams-calculator || ok "каталог с чужой подписью не принят"
grep -q ams-calendar /var/lib/ams-store/catalog/index && ok "прежний каталог остался" || bad "каталог пропал"
unset GNUPGHOME
gpg --homedir $keys --export store@test > /srv/store.gpg
pacman-key --add /srv/store.gpg > /dev/null 2>&1 && pacman-key --lsign-key store@test > /dev/null 2>&1 || bad "ключ для проверки"
export GNUPGHOME=$keys
fine refresh && ok "каталог со своей подписью принят" || bad "свой каталог: $(cat /tmp/answer) $(store_log)"
gpg --list-keys --with-colons store@test | awk -F: '/^fpr/ { print $10; exit }' > /usr/share/pacman/keyrings/ams-revoked
says refresh "отозванным ключом" && ok "каталог с отозванным ключом не принят" || bad "отозванный ключ: $(cat /tmp/answer) $(store_log)"
echo 0000000000000000000000000000000000000000 > /usr/share/pacman/keyrings/ams-revoked
fine refresh && ok "чужой отзыв каталогу не мешает" || bad "после отзыва: $(cat /tmp/answer) $(store_log)"
rm /usr/share/pacman/keyrings/ams-revoked
fine install ams-hello && installed ams-hello-lib && ok "программа ставится вместе с библиотекой" || bad "ams-hello: $(cat /tmp/answer) $(store_log)"
says "install ams-future" "Нужна AMS 99.1 или новее" && ok "сначала просит обновить систему" || bad "ams-future: $(cat /tmp/answer)"
says "install ams-liar" "Программе нужна более новая AMS" && removed ams-liar && ok "то же, если каталог ошибся" || bad "ams-liar: $(cat /tmp/answer) $(store_log)"
says "install ams-stranger" "Подпись не совпала" && removed ams-stranger && ok "пакет с чужой подписью не ставится" || bad "ams-stranger: $(cat /tmp/answer) $(store_log)"

# Новая версия видна в окне, обновляет её кнопка.
package ams-hello 2-1 store@test "ams-release>=$release" ams-hello-lib
catalog $((soon + 1)) "ams-hello 2-1 $release" "ams-future 1-1 99.1"
chmod -R a+rX $made
start ams-store ams-hello
wait_for opened ams-store
as_tester niri msg action maximize-column
sleep 3
ask shot store-update
ask keys tab
ask keys tab
ask keys ret
wait_for version ams-hello 2-1 && ok "обновление из окна" || bad "обновление: $(pacman -Q ams-hello) $(store_log)"
sleep 2
ask keys tab
ask keys ret
wait_for opened ams-hello && ok "кнопка «Открыть»" || bad "открыть: $(as_tester niri msg windows)"
as_tester niri msg action close-window
wait_for closed ams-hello
as_tester niri msg action close-window
wait_for closed ams-store
catalog $soon "ams-hello 1-1 $release"
says refresh "старый каталог" && ok "старый каталог не принят" || bad "старый каталог: $(cat /tmp/answer)"
fine remove ams-hello && removed ams-hello && removed ams-hello-lib && ok "библиотека уходит вместе с программой" || bad "удаление: $(pacman -Q | grep hello) $(cat /tmp/answer)"
[ -z "$(ls -A /var/cache/ams-store)" ] && [ "$(ls /var/lib/ams-store)" = catalog ] && ok "лишних файлов не осталось" || bad "остались: $(ls /var/cache/ams-store /var/lib/ams-store)"
check_qml
check_units
finish
END
)

# Vulkan и две видеокарты. Рисует lavapipe из recipes/toolchain/test-vulkan, карты это два virtio.
# OpenGL в QEMU бывает только у одной, поэтому у «мощной» проверяются выбор и переменные, а не само рисование.
graphics=$(cat <<'END'
greeter_ready
type_password
wait_for as_tester niri msg version && wait_for layer tester ams-panel || bad "сеанс не начался"
sleep 1
mkdir -p /var/tmp/vulkan
ln -s /var/tmp/vulkan /run/vulkan
tar -C /var/tmp/vulkan -xf /dev/disk/by-id/virtio-test-devices || bad "нет диска с test-vulkan"
opened() { as_tester niri msg windows | grep -q "App ID: \"$1\""; }
closed() { ! opened "$1"; }
start() { as_tester niri msg action spawn -- "$@"; }
errors() { journalctl --no-pager -b -n 30 _UID=$(id -u tester); }

# Две видеокарты: экономной из одинаковых считается главная.
[ -e /dev/dri/renderD129 ] || bad "второй видеокарты нет: $(ls /dev/dri)"
as_tester ams-gpu cards > /tmp/cards
[ "$(wc -l < /tmp/cards)" = 2 ] && grep -q "$(printf '\tpower\tvirtio')" /tmp/cards && ok "ams-gpu cards: $(tr '\t\n' '  ' < /tmp/cards)" || bad "карты: $(cat /tmp/cards)"
address=$(awk '$2 == "power" { print $1 }' /tmp/cards)
[ "$(cat /sys/bus/pci/devices/$address/boot_vga 2> /dev/null)" != 1 ] || bad "мощной считается главная карта"
prime="DRI_PRIME=pci-$(tr ':.' '__' <<< "$address")"
nodes=$(ls -d /sys/bus/pci/devices/$address/{,virtio*/}drm/{renderD*,card*/card*-*} 2> /dev/null)
power=$(sed -n 's|.*/\(renderD[0-9]*\)$|\1|p' <<< "$nodes")
# Второй экран мешал бы снимкам: окна открывались бы и на нём.
as_tester niri msg output "$(sed -n 's|.*/card[0-9]*-||p' <<< "$nodes")" off
sleep 1

# Драйверы Mesa здесь не найдут своих карт, но загрузиться обязаны.
missing=$(ldd /usr/lib/libvulkan_{intel,radeon}.so /usr/lib/libVkLayer_MESA_device_select.so | grep "not found")
[ -z "$missing" ] && ok "драйверам Vulkan хватает библиотек" || bad "$missing"
as_tester env VK_LOADER_DEBUG=driver,error vulkaninfo --summary > /tmp/vulkan 2>&1
! grep -iE "failed to (load|open)|undefined symbol|cannot open shared" /tmp/vulkan && grep -q libvulkan_radeon /tmp/vulkan && ok "загрузчик Vulkan видит драйверы" || bad "загрузчик: $(head -n 40 /tmp/vulkan)"
lavapipe=(env VK_DRIVER_FILES=/run/vulkan/lvp.json LD_LIBRARY_PATH=/run/vulkan/lib)
as_tester "${lavapipe[@]}" vulkaninfo --summary > /tmp/vulkan 2>&1
grep -q "deviceName *= llvmpipe" /tmp/vulkan && ok "vulkaninfo: $(sed -n 's/.*apiVersion *= *//p' /tmp/vulkan | head -n 1)" || bad "vulkaninfo: $(tail -n 30 /tmp/vulkan)"
start "${lavapipe[@]}" /run/vulkan/vkcube --wsi wayland
wait_for eval "as_tester niri msg windows | grep -qi cube" || bad "куб: $(as_tester niri msg windows) $(errors)"
sleep 3
ask shot vulkan-cube
ask colors 1000
pgrep -x vkcube > /dev/null && ok "Vulkan рисует в окне Wayland" || bad "куб упал: $(errors)"
pkill -x vkcube
as_tester test -r /dev/ntsync -a -w /dev/ntsync && ok "NTSYNC доступен пользователю" || bad "ntsync: $(ls -l /dev/ntsync)"

# Узел, на котором рисует программа, и её переменные.
uses() { ls -l /proc/$(pgrep -x "$1" | head -n 1)/fd | grep -q "$power"; }
told() { tr '\0' '\n' < /proc/$(pgrep -x "$1" | head -n 1)/environ | grep -qx "$prime"; }
start kitty
wait_for opened kitty
sleep 1
! told kitty && ! uses kitty && ok "без просьбы программа рисует на экономной" || bad "kitty: $(ls -l /proc/$(pgrep -x kitty | head -n 1)/fd | grep dri)"
pkill -x kitty; wait_for closed kitty
start ams-gpu run kitty
wait_for opened kitty
sleep 1
told kitty && ok "ams-gpu run просит мощную видеокарту" || bad "ams-gpu run: $(errors)"
ask shot graphics-run
pkill -x kitty; wait_for closed kitty

# «Запустить на мощной» из меню.
ask keys meta_l+d
sleep 1
ask type gpu
sleep 0.5
ask shot graphics-menu
ask keys ret
sleep 1.5
ask type kitty
sleep 0.5
ask shot graphics-menu-programs
ask keys ret
wait_for opened kitty && sleep 1 && told kitty && ok "меню запускает на мощной видеокарте" || bad "меню: $(errors)"
pkill -x kitty; wait_for closed kitty

# Выбор в настройках действует на запуск из обычного меню.
start ams-settings
wait_for opened ams-settings
as_tester niri msg action maximize-column
sleep 2
# Последний в окне список: «Авто», «Экономная», «Мощная».
ask keys shift+tab
ask keys down
ask keys down
choice=/home/tester/.config/ams/graphics
wait_for grep -q "^power " $choice 2> /dev/null || bad "выбор не записан: $(cat $choice)"
sleep 0.5
ask shot graphics-settings
pkill -x ams-settings; wait_for closed ams-settings
sed -i 's/^power .*/power kitty/' $choice
ask keys meta_l+d
sleep 1
ask type kitty
sleep 0.5
ask keys ret
wait_for opened kitty && sleep 1 && told kitty && ok "выбор из настроек действует в обычном меню" || bad "выбор: $(cat $choice) $(errors)"
finish
END
)

# Программы Windows: Wine из магазина, Direct3D через lavapipe. Сами программы собирает recipes/toolchain/test-wine.
wine=$(cat <<'END'
usermod -aG wheel tester
greeter_ready
type_password
wait_for as_tester niri msg version && wait_for layer tester ams-panel || bad "сеанс не начался"
sleep 1
mkdir -p /var/tmp/vulkan
ln -s /var/tmp/vulkan /run/vulkan
tar -C /var/tmp/vulkan -xf /dev/disk/by-id/virtio-test-devices || bad "нет диска с test-wine"
home=/home/tester
install -o tester -g tester /run/vulkan/test{64,32}.exe $home
/usr/lib/systemd/systemd-networkd-wait-online --timeout=60 || bad "сеть"
errors() { journalctl --no-pager -b -n 40 _UID=$(id -u tester); }
as_tester ams-store refresh && as_tester ams-store install wine > /tmp/answer 2>&1 && ok "Wine ставится из магазина" || bad "Wine: $(cat /tmp/answer) $(journalctl --no-pager -b -t ams-store -n 30)"
missing=$(find /usr/lib/wine/x86_64-unix -type f -exec ldd {} + 2> /dev/null | grep "not found" | grep -vE "(ntdll|win32u)\.so" | sort -u)
[ -z "$missing" ] && ok "Wine хватает библиотек" || bad "$missing"

# Без Vulkan. Окно с вопросом о Mono проверке не нужно.
# DISPLAY нужен и первому запуску: рабочий стол Wine, начатый без экрана, оставил бы без окон и следующие программы.
export_wine=(env DISPLAY=:0 WINEDEBUG=-all "WINEDLLOVERRIDES=mscoree,mshtml=")
SECONDS=0
as_tester "${export_wine[@]}" wine $home/test64.exe hello 'Z:\tmp\hello64' > /tmp/wine 2>&1
grep -q "hello 64" /tmp/hello64 && ok "программа на 64 бита, первый запуск $SECONDS с" || bad "64 бита: $(tail -n 30 /tmp/wine)"
as_tester "${export_wine[@]}" wine $home/test32.exe hello 'Z:\tmp\hello32' > /tmp/wine 2>&1
grep -q "hello 32" /tmp/hello32 && ok "программа на 32 бита" || bad "32 бита: $(tail -n 30 /tmp/wine)"
[ "$(cat /run/user/$(id -u tester)/ams-wine-vulkan)" = no ] && ! cmp -s /usr/lib/dxvk/x64/d3d11.dll $home/.wine/drive_c/windows/system32/d3d11.dll \
    && ok "без Vulkan 1.3 DXVK не включается" || bad "DXVK без Vulkan"
rm /run/user/$(id -u tester)/ams-wine-vulkan

vulkan=(env DISPLAY=:0 "WINEDLLOVERRIDES=mscoree,mshtml=" VK_DRIVER_FILES=/run/vulkan/lvp.json LD_LIBRARY_PATH=/run/vulkan/lib)
for bits in 64 32; do
    as_tester niri msg action spawn -- "${vulkan[@]}" wine $home/test$bits.exe d3d11 "Z:\\tmp\\d3d11-$bits"
    wait_for grep -q "d3d11 .*llvmpipe" /tmp/d3d11-$bits || bad "Direct3D 11, $bits: $(cat /tmp/d3d11-$bits) $(errors)"
    sleep 3
    ask shot wine-d3d11-$bits
    ask sees 33cc66 20000
    ls -l /proc/$(pgrep -x wineserver | head -n 1)/fd | grep -q ntsync && ok "Direct3D 11 на $bits бита через DXVK, NTSYNC работает" || bad "нет ntsync: $(ls -l /proc/$(pgrep -x wineserver | head -n 1)/fd)"
    as_tester niri msg action close-window
    wait_for eval "! pgrep -f test$bits.exe" || bad "окно не закрылось"
    as_tester "${vulkan[@]}" wine $home/test$bits.exe d3d12 "Z:\\tmp\\d3d12-$bits" > /tmp/wine 2>&1
    grep -q "^d3d12" /tmp/d3d12-$bits && ok "Direct3D 12 на $bits бита через VKD3D-Proton" || bad "Direct3D 12, $bits: $(cat /tmp/d3d12-$bits) $(tail -n 20 /tmp/wine)"
done
cmp /usr/lib/dxvk/x32/d3d11.dll $home/.wine/drive_c/windows/syswow64/d3d11.dll && ok "библиотеки DXVK на месте" || bad "нет DXVK в ~/.wine"

# Окно из меню и удаление.
as_tester niri msg action spawn -- "${export_wine[@]}" wine
wait_for eval "as_tester niri msg windows | grep -q 'App ID: \"explorer.exe\"'" || bad "проводник: $(as_tester niri msg windows)"
sleep 2
ask shot wine-explorer
as_tester niri msg action close-window
# Двойной щелчок и Enter в «Файлах» делают одно и то же.
install -d -o tester -g tester $home/windows
install -o tester -g tester $home/.wine/drive_c/windows/notepad.exe $home/windows/
as_tester niri msg action spawn -- ams-files $home/windows
wait_for eval "as_tester niri msg windows | grep -q 'App ID: \"ams-files\"'" && sleep 1
ask keys down
ask keys ret
wait_for eval "as_tester niri msg windows | grep -q 'App ID: \"notepad.exe\"'" && ok "«Файлы» открывают .exe" || bad "exe из «Файлов»: $(as_tester niri msg windows)"
sleep 1
ask shot wine-from-files
as_tester niri msg action close-window
as_tester wineserver --kill
as_tester ams-store remove wine > /tmp/answer 2>&1 && [ ! -e /usr/bin/wine ] && [ -d $home/.wine ] && ! pacman -Q gnutls dxvk vkd3d-proton 2> /dev/null \
    && ok "Wine удаляется вместе со своими библиотеками, ~/.wine остаётся" || bad "удаление: $(cat /tmp/answer)"
check_units
finish
END
)

# Порталы. Просим помощника ams-portal прямо: общая служба закрыла бы окно вместе с командой, которая его просила.
portal=$(cat <<'END'
greeter_ready
type_password
wait_for as_tester niri msg version && wait_for layer tester ams-panel || bad "сеанс не начался"
sleep 1
home=/home/tester
opened() { as_tester niri msg windows | grep -q "App ID: \"$1\""; }
closed() { ! opened "$1"; }
bus() { as_tester env DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u tester)/bus gdbus "$@"; }
backend() { bus call --session --timeout 100 --dest org.freedesktop.impl.portal.desktop.ams --object-path /org/freedesktop/portal/desktop --method "org.freedesktop.impl.portal.$@"; }
front() { bus call --session --timeout 30 --dest org.freedesktop.portal.Desktop --object-path /org/freedesktop/portal/desktop --method "$@"; }
logs() { journalctl --no-pager -b -n 40 -o cat _UID=$(id -u tester); }
# Путь для портала: байты с нулём в конце. Записи b'текст' команда gdbus из glib 2.88 портит при отправке.
bytes() { printf '[%s byte 0]' "$(printf %s "$1" | od -An -v -tu1 | tr -s ' \n' '\n' | sed '/^$/d; s/.*/byte &,/' | tr '\n' ' ')"; }
# Просьба уходит в фоне, ответ ложится в /tmp/answer.
request() { backend "$@" > /tmp/answer 2>&1 & asking=$!; wait_for opened ams-portal || bad "окно портала: $(cat /tmp/answer) $(logs)"; sleep 1.5; }
answered() { wait $asking; grep -qF -- "$1" /tmp/answer; }

base64 -d <<< iVBORw0KGgoAAAANSUhEUgAAAKAAAABaCAIAAACwpMoFAAAAoElEQVR42u3RAQ0AAAjDsJvEJCrvA5pMwZrs6HIWABZgARZgARZgAQYswAIswAIswAIMWIAFWIAFWIAFWIABC7AAC7AAC7AAAxZgARZgARZgAQYswAIswAIswAIswIAFWIAFWIAFWIABC7AAC7AAC7AAA7YAsAALsAALsAALMGABFmABFmABFmDAAizAAizAAizAAgxYgAVYgAVYgAX4VwXk0AsJGXnWCAAAAABJRU5ErkJggg== > $home/Загрузки/a.png
echo текст > "$home/Загрузки/b #1%.txt"
echo ещё > "$home/Загрузки/c.txt"
mkdir $home/Загрузки/папка
chown -R tester: $home
filters="'filters': <[('Текст', [(uint32 1, 'text/plain')]), ('Картинки', [(uint32 0, '*.png')])]>"
request FileChooser.OpenFile /test/one org.example.App "" "Что отправить" "{'multiple': <true>, $filters, 'choices': <[('ro', 'Только чтение', @a(ss) [], 'true')]>}"
ask shot portal-open
as_tester niri msg windows | grep -A3 ams-portal | grep -q "Is floating: yes" && ok "окно выбора лежит поверх остальных" || bad "окно: $(as_tester niri msg windows)"
# Папка, «b #1%.txt», c.txt. Картинки прячет фильтр.
ask keys end
ask keys shift+up
ask keys ctrl+ret
answered "['file:///home/tester/%D0%97%D0%B0%D0%B3%D1%80%D1%83%D0%B7%D0%BA%D0%B8/b%20%231%25.txt', 'file:///home/tester/%D0%97%D0%B0%D0%B3%D1%80%D1%83%D0%B7%D0%BA%D0%B8/c.txt']" \
    && grep -q "(uint32 0," /tmp/answer && grep -qF "[('ro', 'true')]" /tmp/answer && grep -q "'current_filter': <('Текст'" /tmp/answer && ok "выбрано два файла" || bad "выбор: $(cat /tmp/answer) $(logs)"
request FileChooser.OpenFile /test/two org.example.App "" "" "{}"
ask keys esc
answered "(uint32 1," && ok "Esc это отказ" || bad "отказ: $(cat /tmp/answer)"
request FileChooser.OpenFile /test/folder "" "" "" "{'directory': <true>}"
ask keys end
ask keys ctrl+ret
answered "%D0%BF%D0%B0%D0%BF%D0%BA%D0%B0'" && ok "выбрана папка" || bad "папка: $(cat /tmp/answer)"

request FileChooser.SaveFile /test/three org.example.App "" "" "{'current_name': <'c.txt'>, 'current_folder': <$(bytes "$home/Загрузки")>}"
ask shot portal-save
ask keys ret
sleep 1
ask shot portal-replace
ask keys esc
sleep 0.5
opened ams-portal && ok "о замене файла спрашивают" || bad "замена без вопроса: $(cat /tmp/answer)"
ask type new
ask keys ret
answered "/new" && grep -q "(uint32 0," /tmp/answer && ok "имя для сохранения" || bad "сохранение: $(cat /tmp/answer)"
request FileChooser.SaveFiles /test/many org.example.App "" "" "{'current_folder': <$(bytes "$home/Загрузки")>, 'files': <[$(bytes c.txt), $(bytes d.txt)]>}"
ask keys ctrl+ret
answered "c%20%282%29.txt" && grep -q "/d.txt" /tmp/answer && ok "несколько файлов, занятое имя меняется" || bad "SaveFiles: $(cat /tmp/answer)"

request AppChooser.ChooseApplication /test/app org.example.App "" "['ams-files']" "{'filename': <'c.txt'>}"
ask shot portal-apps
ask keys ret
answered "'choice': <'ams-files'>" && ok "выбор программы" || bad "AppChooser: $(cat /tmp/answer)"
request Access.AccessDialog /test/access org.example.App "" "Включить камеру?" "" "Программа хочет показать тебя." "{'grant_label': <'_Включить'>}"
ask shot portal-access
ask keys ret
answered "(uint32 1," && ok "Enter ничего не разрешает" || bad "Access: $(cat /tmp/answer)"
request Access.AccessDialog /test/access2 org.example.App "" "Включить камеру?" "" "" "{}"
ask keys tab
ask keys ret
answered "(uint32 0," && ok "разрешение дано кнопкой" || bad "Access: $(cat /tmp/answer)"
request FileChooser.OpenFile /test/close "" "" "" "{}"
sender=$(bus call --session --dest org.freedesktop.impl.portal.desktop.ams --object-path /test/close --method org.freedesktop.impl.portal.Request.Close)
answered "(uint32" && wait_for closed ams-portal && ok "программа может закрыть окно сама" || bad "Close: $sender $(cat /tmp/answer)"

# Тема. Общая служба читает её через ams-portal.
theme() { front org.freedesktop.portal.Settings.ReadOne org.freedesktop.appearance "$1"; }
[ "$(theme color-scheme)" = "(<uint32 1>,)" ] && ok "программы знают, что тема тёмная" || bad "тема: $(theme color-scheme 2>&1) $(logs)"
bus monitor --session --dest org.freedesktop.portal.Desktop > /tmp/signals 2>&1 &
sleep 1
as_tester ams-theme light
light() { [ "$(theme color-scheme)" = "(<uint32 2>,)" ]; }
wait_for light && ok "светлая тема доходит до программ" || bad "светлая: $(theme color-scheme) $(cat $home/.config/ams/colors/portal)"
wait_for grep -q "SettingChanged ('org.freedesktop.appearance', 'color-scheme', <uint32 2>)" /tmp/signals && ok "о смене темы программы узнают сразу" || bad "сигнал: $(cat /tmp/signals)"
kill %%
request FileChooser.OpenFile /test/light "" "" "" "{}"
ask shot portal-light
ask keys esc
answered "(uint32 1," || bad "светлое окно: $(cat /tmp/answer)"

# Уведомления через портал и общие папки документов.
backend Notification.AddNotification org.example.App one "{'title': <'Письмо'>, 'body': <'От Маши'>, 'buttons': <[{'label': <'Прочесть'>, 'action': <'app.read'>}]>}"
sleep 1
ask shot portal-notification
as_tester quickshell -p /usr/share/ams-shell/shell.qml ipc call shell state | grep -q Письмо && ok "уведомление на панели" || ok "уведомление отправлено, см. снимок"
for part in FileChooser OpenURI Settings Notification Documents; do
    path=desktop; name=Desktop
    [ $part != Documents ] || { path=documents; name=Documents; }
    bus introspect --session --dest org.freedesktop.portal.$name --object-path /org/freedesktop/portal/$path | grep -q "org.freedesktop.portal.$part " && ok "портал $part" || bad "нет портала $part"
done
findmnt -no FSTYPE /run/user/$(id -u tester)/doc | grep -q fuse && ok "папка документов подключена" || bad "документы: $(logs)"
check_qml
finish
END
)

# Flatpak без чужих серверов: среда и программы собираются прямо в машине, хранилище подписано своим ключом.
flatpak=$(cat <<'END'
greeter_ready
type_password
wait_for as_tester niri msg version && wait_for layer tester ams-panel || bad "сеанс не начался"
home=/home/tester
opened() { as_tester niri msg windows | grep -q "App ID: \"$1\""; }
closed() { ! opened "$1"; }
titled() { as_tester niri msg windows | grep -q "Title: \"$1\""; }
start() { as_tester niri msg action spawn -- "$@"; }
flat() { as_tester env DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u tester)/bus XDG_DATA_DIRS="$(as_tester systemctl --user show-environment | sed -n 's/^XDG_DATA_DIRS=//p')" "$@"; }
helper() { flat /usr/lib/ams-flatpak/ams-flatpak "$@"; }
has() { flat flatpak info "$1" > /dev/null 2>&1; }
gone() { ! has "$1"; }
logs() { journalctl --no-pager -b -n 40 -o cat _UID=$(id -u tester); }

# Что есть сразу после первого входа.
wait_for as_tester systemctl --user is-active ams-flathub
[ "$(flat flatpak remotes --user --columns=name,url | tr -s '\t ' ' ')" = "flathub https://dl.flathub.org/repo/" ] && ok "Flathub подключён сам" || bad "Flathub: $(flat flatpak remotes; logs)"
grep -q 'XDG_DOWNLOAD_DIR="$HOME/Загрузки"' $home/.config/user-dirs.dirs && [ -d $home/Загрузки ] && ok "папка загрузок известна программам" || bad "user-dirs: $(cat $home/.config/user-dirs.dirs)"
[ ! -e /var/lib/greeter/.local/share/flatpak ] && [ ! -e /root/.local/share/flatpak ] && ok "root и экрану входа Flathub не нужен" || bad "лишний Flathub"
as_tester systemctl --user show ams-browser --property=ConditionResult --value | grep -qx no && ok "с файлом /etc/ams/no-browser браузер не ставится" || bad "ams-browser: $(as_tester systemctl --user status ams-browser)"
flat flatpak remote-delete --user --force flathub
as_tester systemctl --user restart ams-flathub
[ -z "$(flat flatpak remotes --user)" ] && ok "отключённый Flathub сам не возвращается" || bad "Flathub вернулся"

# Среда: bash, несколько команд и их библиотеки. Программа показывает, что ей видно.
made=/srv/flat
install -d -o tester $made
cat > $made/make <<'MAKE'
set -e
cd /srv/flat
export GNUPGHOME=$PWD/keys
[ -d keys ] || { mkdir -m 700 keys; gpg --batch --quiet --passphrase "" --quick-gen-key "Проверка <test@example.org>" ed25519 sign never; }
key=$(gpg --list-keys --with-colons | awk -F: '/^fpr/ { print $10; exit }')
if [ ! -d platform ]; then
    mkdir -p platform/files/{bin,lib,etc,share}
    ln -s lib platform/files/lib64
    for name in bash cat ls id env sleep mkdir; do
        cp /usr/bin/$name platform/files/bin/
        ldd /usr/bin/$name | sed -n 's/.*=> \([^ ]*\).*/\1/p; s/^\t\(\/[^ ]*\).*/\1/p' | xargs -I {} cp -nL {} platform/files/lib/
    done
    ln -s bash platform/files/bin/sh
    printf '[Runtime]\nname=org.ams.Platform\nruntime=org.ams.Platform/x86_64/1\nsdk=org.ams.Platform/x86_64/1\n' > platform/metadata
    flatpak build-export --disable-sandbox --runtime --files=files --gpg-sign=$key --gpg-homedir=keys repo platform 1
fi
# app <имя> <название> <версия> <разрешения>
app() {
    local id=org.ams.$1 name=$2 version=$3
    rm -rf app
    mkdir -p app/files/bin app/files/share/app-info/{xmls,icons/flatpak/{64x64,128x128}} app/export/share/{applications,icons/hicolor/64x64/apps}
    printf '[Application]\nname=%s\nruntime=org.ams.Platform/x86_64/1\nsdk=org.ams.Platform/x86_64/1\ncommand=run\n\n%b' "$id" "$4" > app/metadata
    printf '#!/bin/sh\necho "%s %s"\necho "$@" > "$XDG_DATA_HOME/../started"\nls /home/tester > "$XDG_DATA_HOME/../home" 2>&1\n' "$name" "$version" > app/files/bin/run
    chmod 755 app/files/bin/run
    printf '[Desktop Entry]\nType=Application\nName=%s\nIcon=%s\nExec=run %%U\nMimeType=x-scheme-handler/https;x-scheme-handler/http;text/html;\n' "$name" "$id" > app/export/share/applications/$id.desktop
    base64 -d icon > app/files/share/app-info/icons/flatpak/64x64/$id.png
    cp app/files/share/app-info/icons/flatpak/{64x64,128x128}/$id.png
    cp app/files/share/app-info/icons/flatpak/64x64/$id.png app/export/share/icons/hicolor/64x64/apps/
    gzip -c > app/files/share/app-info/xmls/$id.xml.gz <<XML
<?xml version="1.0" encoding="UTF-8"?>
<components version="0.8" origin="flatpak"><component type="desktop-application"><id>$id</id><name>$name</name>
<summary xml:lang="ru">Программа для проверки магазина</summary><summary>Test</summary>
<description><p xml:lang="ru">Она почти ничего не делает.</p></description><developer><name>AMS</name></developer><project_license>MIT</project_license>
<launchable type="desktop-id">$id.desktop</launchable><icon type="cached" width="64" height="64">$id.png</icon><icon type="cached" width="128" height="128">$id.png</icon>
<categories><category>Utility</category></categories><releases><release version="$version" timestamp="17${version}0000000"><description><p xml:lang="ru">Стало лучше.</p></description></release></releases>
<bundle type="flatpak" runtime="org.ams.Platform/x86_64/1">app/$id/x86_64/stable</bundle></component></components>
XML
    flatpak build-export --disable-sandbox --gpg-sign=$key --gpg-homedir=keys repo app stable
}
app Hello Привет $1 '[Context]\nshared=network;\nfilesystems=home:ro;\n'
[ "$1" != 1 ] || app Other Другая 1 ''
flatpak build-update-repo --gpg-sign=$key --gpg-homedir=keys repo
gpg --export $key > key.gpg
MAKE
echo iVBORw0KGgoAAAANSUhEUgAAAEAAAABACAIAAAAlC+aJAAAATUlEQVR42u3PQQkAAAgEsCtpSVNeBN/CYAWW7PwmICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgICAgIHApaKHw4u22I90AAAAASUVORK5CYII= > $made/icon
flat bash $made/make 1 > /tmp/make 2>&1 && ok "своё хранилище Flatpak собрано" || bad "хранилище: $(tail -n 20 /tmp/make)"
flat flatpak remote-add --user --gpg-import=$made/key.gpg flathub file://$made/repo && ok "оно подключено под именем flathub" || bad "remote-add"

# Терминал.
flat flatpak install -y flathub org.ams.Hello > /tmp/install 2>&1 && ok "flatpak install без root и без --user" || bad "install: $(cat /tmp/install)"
[ "$(flat flatpak run org.ams.Hello раз два)" = "Привет 1" ] && [ "$(cat $home/.var/app/org.ams.Hello/started)" = "раз два" ] && ok "программа работает в песочнице" || bad "run: $(flat flatpak run org.ams.Hello 2>&1)"
grep -q Загрузки $home/.var/app/org.ams.Hello/home || bad "home:ro: $(cat $home/.var/app/org.ams.Hello/home)"
flat flatpak run --command=bash org.ams.Hello -c 'echo > ~/../../../x || echo > /home/tester/x' 2> /dev/null; [ ! -e $home/x ] && ok "чужие файлы ей не изменить" || bad "песочница пропустила запись"
flat flatpak run --command=id org.ams.Hello | grep -q "uid=$(id -u tester)" || bad "id в песочнице"
flat flatpak uninstall -y org.ams.Hello > /dev/null 2>&1 && gone org.ams.Hello && ok "flatpak uninstall" || bad "uninstall"
flat flatpak uninstall -y --unused > /dev/null 2>&1

# Магазин.
start ams-store flathub
wait_for opened ams-store && ok "раздел Flathub открывается" || bad "магазин: $(logs)"
as_tester niri msg action maximize-column
wait_for test -e $home/.local/share/flatpak/appstream/flathub/x86_64/active/appstream.xml.gz && ok "каталог загружен" || bad "каталог: $(helper refresh; logs)"
sleep 2
ask shot flatpak-list
ask type jnrh
sleep 1
ask shot flatpak-nothing
ask keys esc
sleep 0.5
ask keys down
sleep 0.5
ask keys end
ask keys ret
sleep 3
ask shot flatpak-page
ask keys tab
ask keys ret
wait_for has org.ams.Hello && ok "программа поставлена из окна" || bad "установка: $(helper list; logs)"
sleep 2
ask shot flatpak-installed
rm -f $home/.var/app/org.ams.Hello/started
ask keys tab
ask keys ret
wait_for test -e $home/.var/app/org.ams.Hello/started && ok "и запускается оттуда же" || bad "запуск: $(logs)"
wait_for as_tester test -e $home/.local/share/flatpak/exports/share/applications/org.ams.Hello.desktop && ok "она есть в меню" || bad "меню"
as_tester niri msg action close-window
wait_for closed ams-store

# Новая версия.
flat bash $made/make 2 > /tmp/make 2>&1 || bad "вторая версия: $(tail -n 20 /tmp/make)"
helper updates | grep -q "app/org.ams.Hello/x86_64/stable" && ok "обновление видно" || bad "updates: $(helper updates)"
helper refresh > /dev/null
start ams-store flathub org.ams.Hello
wait_for titled Магазин
as_tester niri msg action maximize-column
sleep 4
ask shot flatpak-update
ask keys tab
ask keys tab
ask keys ret
updated() { [ "$(flat flatpak run org.ams.Hello)" = "Привет 2" ]; }
wait_for updated && ok "обновление из окна" || bad "обновление: $(helper list; logs)"
sleep 2
ask keys tab
ask keys tab
ask keys ret
sleep 1
ask shot flatpak-remove
ask keys shift+tab
ask keys ret
wait_for gone org.ams.Hello && ok "удаление из окна" || bad "удаление: $(logs)"
sleep 1
lonely() { ! flat flatpak list --runtime | grep -q org.ams.Platform; }
wait_for lonely && ok "ненужная среда удалена вместе с программой" || bad "среда осталась: $(flat flatpak list; logs)"
[ -d $home/.var/app/org.ams.Hello ] && ok "настройки программы остались" || bad "настройки пропали"
as_tester niri msg action close-window
wait_for closed ams-store

# Помощник: чужие имена, отказ, данные, отсутствие связи.
for name in "install runtime" "install --help" "install app/../x86_64/stable" "remove app/a/x86_64" "нет"; do helper $name | grep -q "Непонятная просьба" || bad "$name: $(helper $name)"; done
/usr/lib/ams-flatpak/ams-flatpak install app/org.ams.Hello/x86_64/stable | grep -q "а не root" && ok "root программу не поставит" || bad "root"
helper info app/org.ams.Hello/x86_64/stable > /tmp/info
grep -q "^size.[1-9]" /tmp/info && grep -q "^perm.Context.filesystems.home:ro;" /tmp/info && gone org.ams.Hello && ok "размер и разрешения видны до установки" || bad "info: $(cat /tmp/info)"
helper install app/org.ams.Hello/x86_64/stable > /tmp/progress; grep -q "^progress" /tmp/progress && has org.ams.Hello || bad "install: $(cat /tmp/progress)"
helper remove app/org.ams.Hello/x86_64/stable data | grep -qx ok && [ ! -e $home/.var/app/org.ams.Hello ] && ok "удаление вместе с данными" || bad "данные остались"
mv $made/repo $made/away
helper install app/org.ams.Other/x86_64/stable > /tmp/answer; grep -q "^error Flathub недоступен" /tmp/answer && ok "без хранилища понятная ошибка: $(cat /tmp/answer)" || bad "без хранилища: $(cat /tmp/answer)"
mv $made/away $made/repo

# Браузер по умолчанию. Пока его нет, ссылки ведут на его страницу в магазине.
flat gio mime x-scheme-handler/https | grep -q ams-browser.desktop && ok "без браузера ссылки открывает AMS" || bad "gio mime: $(flat gio mime x-scheme-handler/https)"
ask keys meta_l+b
wait_for opened ams-store && ok "Win+B без браузера открывает магазин" || bad "Win+B: $(logs)"
as_tester niri msg action close-window
wait_for closed ams-store
flat xdg-open /нет 2>&1 | grep -q "Нет такого файла" || bad "xdg-open: нет файла"
helper install app/org.ams.Other/x86_64/stable > /dev/null
mkdir -p $home/.config
printf '[Default Applications]\nx-scheme-handler/https=org.ams.Other.desktop\n' > $home/.config/mimeapps.list; chown tester: $home/.config/mimeapps.list
start xdg-open "https://example.org/a?b=c d"
wait_for grep -q "https://example.org/a?b=c" $home/.var/app/org.ams.Other/started && ok "xdg-open отдаёт ссылку программе Flatpak" || bad "xdg-open: $(logs)"
rm $home/.var/app/org.ams.Other/started
printf '[Default Applications]\nx-scheme-handler/https=org.ams.Other.desktop\ntext/html=org.ams.Other.desktop\n' > $home/.config/mimeapps.list
mkdir $home/страницы; echo '<p>Привет</p>' > $home/страницы/a.html; chown -R tester: $home/страницы
start ams-files $home/страницы
wait_for opened ams-files; sleep 1.5
ask keys down
ask keys ret
wait_for grep -q "a.html" $home/.var/app/org.ams.Other/started && ok "«Файлы» открывают страницу браузером" || bad "файлы: $(logs)"
ask shot flatpak-files
as_tester niri msg action close-window
wait_for closed ams-files
rm $home/.var/app/org.ams.Other/started
ask keys meta_l+b
wait_for test -e $home/.var/app/org.ams.Other/started && ok "Win+B открывает выбранный браузер" || bad "Win+B: $(logs)"

# Установка для всех: её делает администратор.
flatpak remote-add --system --gpg-import=$made/key.gpg flathub file://$made/repo && flatpak install -y --system flathub org.ams.Hello > /tmp/system 2>&1 \
    && [ "$(flat flatpak run org.ams.Hello)" = "Привет 2" ] && ok "sudo flatpak ставит программу для всех" || bad "system: $(cat /tmp/system)"
check_qml
finish
END
)

# Настоящий Flathub. Не входит в «все части»: результат зависит от чужого сервера.
flathub=$(cat <<'END'
greeter_ready
# Первый вход без сети: браузер ждёт её и ставится сам.
/usr/lib/systemd/systemd-networkd-wait-online --timeout=60 || bad "сеть"
card=$(basename "$(ls -d /sys/class/net/e* | head -n 1)")
networkctl down $card
type_password
wait_for as_tester niri msg version && wait_for layer tester ams-panel || bad "сеанс не начался"
output=$(as_tester niri msg --json focused-output | grep -o '"name":"[^"]*"' | head -n 1 | cut -d'"' -f4)
as_tester niri msg output "$output" custom-mode 1280x800@60; as_tester niri msg output "$output" scale 1
sleep 12
ask shot flathub-offline
as_tester systemctl --user is-active --quiet ams-browser && [ ! -e /home/tester/.local/state/ams/browser ] && ok "без сети браузер ждёт" || bad "без сети: $(as_tester systemctl --user status ams-browser)"
as_tester /usr/lib/ams-flatpak/ams-flatpak info app/com.brave.Browser/x86_64/stable | grep "^error" | tee /tmp/answer
grep -q "Нет связи с Flathub" /tmp/answer && ok "магазин без сети говорит, в чём дело" || bad "ошибка без сети: $(cat /tmp/answer)"
networkctl up $card
/usr/lib/systemd/systemd-networkd-wait-online --timeout=60 || bad "сеть не вернулась"
user_env() { as_tester systemctl --user show-environment; }
user_log() { journalctl --no-pager -b -n "${2:-30}" -o cat _SYSTEMD_USER_UNIT="$1"; }
wait_for as_tester systemctl --user is-active ams-flathub && ok "Flathub подключён" || bad "ams-flathub: $(user_log ams-flathub.service)"
as_tester flatpak remotes --columns=name,url,options
user_env | grep XDG_DATA_DIRS
for name in niri quickshell dbus-broker; do
    tr '\0' '\n' < /proc/$(pgrep -u tester -x $name | head -n 1)/environ | grep -q "XDG_DATA_DIRS=.*/flatpak/exports/share" && ok "$name видит программы Flatpak" || bad "XDG_DATA_DIRS у $name"
done
sleep 4
ask shot flathub-start
cat /home/tester/.config/user-dirs.dirs
for i in {1..120}; do
    [ ! -e /home/tester/.local/state/ams/browser ] || break
    sleep 10
    as_tester /usr/lib/ams-flatpak/ams-flatpak state
done
[ -e /home/tester/.local/state/ams/browser ] && ok "Brave поставился сам за $((i * 10)) с" || bad "Brave: $(user_log ams-browser.service)"
sleep 2
ask shot flathub-ready
as_tester flatpak list
as_tester flatpak run --command=sh com.brave.Browser -c 'cat /.flatpak-info; id; ls /app; ls ~' && ok "песочница запускается" || bad "песочница"
as_tester flatpak info --show-permissions com.brave.Browser
as_tester niri msg action spawn -- xdg-open https://example.org
brave() { as_tester niri msg windows | grep -qi 'App ID: .*brave'; }
wait_for brave && ok "xdg-open открыл Brave" || bad "Brave не открылся: $(as_tester niri msg windows; journalctl --no-pager -b -n 60 _UID=$(id -u tester))"
sleep 15
as_tester niri msg windows
ask shot flathub-brave
# Окно выбора файлов для настоящей программы из песочницы.
portal() { as_tester niri msg windows | grep -q 'App ID: "ams-portal"'; }
echo '<title>Файл из портала</title>' > /home/tester/Загрузки/a.html; chown tester: /home/tester/Загрузки/a.html
ask keys ctrl+o
wait_for portal && ok "Ctrl+O в Brave открывает окно AMS" || bad "портал: $(journalctl --no-pager -b -n 40 -o cat _UID=$(id -u tester))"
sleep 2
ask shot flathub-open
# Brave просит начать с домашней папки, «Загрузки» в ней одни.
ask keys end
ask keys ret
sleep 1
ask keys end
ask keys ret
wait_for eval 'as_tester niri msg windows | grep -q "Файл из портала"' && ok "Brave открыл выбранный файл" || bad "файл: $(as_tester niri msg windows)"
flat() { as_tester env "$(user_env | grep ^XDG_DATA_DIRS=)" "$@"; }
# Сохранение: xdg-desktop-portal, окно AMS и портал документов вместе.
sleep 2
ask keys ctrl+s
wait_for portal && ok "Ctrl+S в Brave открывает окно AMS" || bad "сохранение: $(journalctl --no-pager -b -n 40 -o cat _UID=$(id -u tester))"
sleep 2
ask shot flathub-save
ask type kept
ask keys ret
saved() { compgen -G "/home/tester/Загрузки/kept*"; }
wait_for saved && ok "страница сохранена: $(saved | head -n 1)" || bad "сохранение: $(ls -la /home/tester/Загрузки; journalctl --no-pager -b -n 40 -o cat _UID=$(id -u tester))"
flat flatpak run --command=sh com.brave.Browser -c '[ -S "${PULSE_SERVER#unix:}" ]' && ok "сокет звука виден в песочнице" || bad "звук: $(flat flatpak run --command=env com.brave.Browser | grep -i pulse)"
as_tester systemctl --user is-active pipewire-pulse.socket pipewire-pulse.service
du -sh /home/tester/.local/share/flatpak
[ "$(flat flatpak run --command=sh com.brave.Browser -c 'echo $LANG; date +%A -d 2026-12-30' | tr '\n' ' ')" = "ru_RU.UTF-8 Среда " ] && ok "программы Flatpak говорят по-русски" || bad "язык: $(flat flatpak run --command=sh com.brave.Browser -c 'echo $LANG; date +%A; locale -a' 2>&1 | head -n 20)"
# Магазин с настоящим каталогом. Уведомление закрыло бы часть окна.
for i in {1..9}; do as_tester env DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u tester)/bus gdbus call --session --dest org.freedesktop.Notifications \
    --object-path /org/freedesktop/Notifications --method org.freedesktop.Notifications.CloseNotification $i > /dev/null 2>&1; done
as_tester niri msg action spawn -- ams-store flathub
store() { as_tester niri msg windows | grep -q 'App ID: "ams-store"'; }
wait_for store || bad "магазин не открылся"
as_tester niri msg action maximize-column
sleep 5
ask shot flathub-store-fast
sleep 20
ask shot flathub-store
ask type vlc
sleep 2
ask shot flathub-search
ask keys ret
sleep 15
ask shot flathub-page
ps -o rss,etimes,cmd -C ams-desktop
as_tester niri msg action close-window
sleep 1
# Каталог уже загружен: сколько его читать, видно по снимку.
as_tester niri msg action spawn -- ams-store flathub
wait_for store && sleep 3
ask shot flathub-store-again
as_tester niri msg action close-window
# Удалённый Brave не возвращается.
as_tester /usr/lib/ams-flatpak/ams-flatpak remove app/com.brave.Browser/x86_64/stable | tail -n 1
as_tester systemctl --user restart ams-browser
sleep 10
as_tester flatpak info com.brave.Browser > /dev/null 2>&1 && bad "Brave вернулся" || ok "удалённый Brave сам не возвращается"
journalctl --no-pager -b -o cat _UID=$(id -u tester) | grep -iE 'portal|flatpak|brave' | tail -n 60
finish
END
)

# run_desktop <имя журнала> <скрипт> [параметры QEMU]
run_desktop() {
    local log=$1 script=$2
    shift 2
    cp "$ovmf_vars" "$tmp/vars.fd"
    rm -rf "$tmp/screen" "$tmp"/{port,qmp}.sock
    mkdir -p out/logs "$tmp/screen"
    # Окно QEMU рисуется на виртуальном экране, настоящий не нужен. Снимки берутся с него же.
    # Рисует процессор, это везде одинаково. С видеокартой в WSL: LIBGL_ALWAYS_SOFTWARE=0 GALLIUM_DRIVER=d3d12.
    # Без WAYLAND_DISPLAY: в WSL окно открылось бы на рабочем столе Windows.
    wrapper=(env -u WAYLAND_DISPLAY GDK_BACKEND=x11 "LIBGL_ALWAYS_SOFTWARE=${LIBGL_ALWAYS_SOFTWARE:-1}" xvfb-run -a -s "-screen 0 1440x1000x24 -fbdir $tmp/screen")
    python3 ci/screen.py "$tmp/port.sock" "$tmp/qmp.sock" "$tmp/screen/Xvfb_screen0" out/logs &
    local screen=$!
    run_test "$log" "$test_head$desktop_head
$script" "${gpu[@]}" "$@" "${desktop_args[@]}" -display "gtk,gl=on,show-menubar=off${window:-}" \
        -chardev "socket,id=port,path=$tmp/port.sock,server=on,wait=off" -serial chardev:port \
        -qmp "unix:$tmp/qmp.sock,server=on,wait=off" \
        -audiodev none,id=audio -device ich9-intel-hda -device hda-output,audiodev=audio
    kill "$screen" 2> /dev/null || true
    wrapper=()
}

if wants desktop; then
    echo "Экран входа, рабочий стол и блокировка"
    run_desktop desktop "$desktop"
    echo "Снимки: out/logs/{greeter,desktop,lock}.png"
fi

if wants power; then
    # Последнее слово ядра показывает, выключилась машина или пошла на перезагрузку.
    for action in "reboot 95 RebootWithFlags Restarting" "poweroff 141 PowerOffWithFlags Power"; do
        read -r name row method last <<< "$action"
        echo "Кнопка питания: $name"
        run_desktop "power-$name" "row=$row method=$method
$power"
        grep -aq "reboot: $last" "out/logs/power-$name.log" || { echo "ОШИБКА: после $name нет строки «reboot: $last»" >&2; exit 1; }
    done
fi

if wants flatpak; then
    echo "Flatpak и раздел Flathub на своём хранилище, без сети"
    run_desktop flatpak "$flatpak"
fi

if wants portal; then
    echo "Порталы: выбор файлов, программ, тема и уведомления"
    run_desktop portal "$portal"
fi

if wants flathub; then
    echo "Настоящий Flathub и Brave, нужна сеть"
    # Дома у tester отдельный диск: в образе места на Brave не хватит.
    truncate -s 16G "$tmp/home.raw"
    mkfs.btrfs --quiet "$tmp/home.raw"
    desktop_args=(-smbios "$(credential systemd.extra-unit.desktop-user.service <<< "${user_unit/ExecStart=/ExecStart=/usr/bin/mount /dev/disk/by-id/virtio-home /home
ExecStart=}")" "${desktop_args[@]:2}")
    # Окно QEMU не сжимает экран: эти снимки смотрит человек.
    window=,zoom-to-fit=off BOOT_TIMEOUT=1800 run_desktop flathub "$flathub" -m 4096 \
        -drive "if=none,id=home,format=raw,file=$tmp/home.raw" -device virtio-blk-pci,drive=home,serial=home
fi

if wants devices; then
    echo "Яркость, батарея и Bluetooth"
    cargo build --quiet --locked --release --manifest-path tools/forge/Cargo.toml
    tools/forge/target/release/forge build test-devices > /dev/null
    package=$(ls -t "out/bootstrap/$(uname -m)"/test-devices-[0-9]*.pkg.tar.zst | head -n 1)
    mkdir "$tmp/devices"
    bsdtar -xf "$package" -C "$tmp/devices" --strip-components 3 tools/share/test-devices
    tar -C "$tmp/devices" -cf "$tmp/devices.tar" .
    run_desktop devices "$devices" -drive "if=none,id=devices,format=raw,readonly=on,file=$tmp/devices.tar" \
        -device virtio-blk-pci,drive=devices,serial=test-devices
fi

if wants apps; then
    echo "Файловый менеджер и настройки"
    run_desktop apps "$apps"
fi

if wants store; then
    echo "Магазин"
    [ -f "out/repo/$(uname -m)/catalog.tar.zst.sig" ] || { echo "нет каталога, сначала ci/apps.sh" >&2; exit 1; }
    run_desktop store "$store"
fi

# Файлы пакета test-<имя> в $tmp/vulkan.
unpack_test() {
    local package
    package=$(ls -t "out/bootstrap/$(uname -m)/test-$1"-[0-9]*.pkg.tar.zst | head -n 1)
    bsdtar -xf "$package" -C "$tmp/vulkan" --strip-components 3 "tools/share/test-$1"
}

if wants wine; then
    echo "Программы Windows"
    [ -f "out/repo/$(uname -m)/catalog.tar.zst.sig" ] || { echo "нет каталога, сначала ci/apps.sh" >&2; exit 1; }
    cargo build --quiet --locked --release --manifest-path tools/forge/Cargo.toml
    tools/forge/target/release/forge build test-vulkan test-wine > /dev/null
    mkdir "$tmp/vulkan"
    unpack_test vulkan
    unpack_test wine
    tar -C "$tmp/vulkan" -cf "$tmp/vulkan.tar" .
    run_desktop wine "$wine" -drive "if=none,id=devices,format=raw,readonly=on,file=$tmp/vulkan.tar" \
        -device virtio-blk-pci,drive=devices,serial=test-devices
fi

if wants graphics; then
    echo "Vulkan и две видеокарты"
    cargo build --quiet --locked --release --manifest-path tools/forge/Cargo.toml
    tools/forge/target/release/forge build test-vulkan > /dev/null
    mkdir "$tmp/vulkan"
    unpack_test vulkan
    tar -C "$tmp/vulkan" -cf "$tmp/vulkan.tar" .
    run_desktop graphics "$graphics" -drive "if=none,id=devices,format=raw,readonly=on,file=$tmp/vulkan.tar" \
        -device virtio-blk-pci,drive=devices,serial=test-devices -device virtio-gpu-pci
fi

if wants panel; then
    echo "Пространства, история уведомлений, трей"
    cargo build --quiet --locked --release --manifest-path tools/forge/Cargo.toml
    tools/forge/target/release/forge build test-tray > /dev/null
    package=$(ls -t "out/bootstrap/$(uname -m)"/test-tray-[0-9]*.pkg.tar.zst | head -n 1)
    mkdir "$tmp/tray"
    bsdtar -xf "$package" -C "$tmp/tray" --strip-components 3 tools/share/test-tray
    tar -C "$tmp/tray" -cf "$tmp/tray.tar" .
    run_desktop panel "$panel" -drive "if=none,id=devices,format=raw,readonly=on,file=$tmp/tray.tar" \
        -device virtio-blk-pci,drive=devices,serial=test-devices
fi

if wants screens; then
    echo "Два экрана"
    run_desktop screens "$screens" -global virtio-vga-gl.max_outputs=2
fi

if wants kitty; then
    rm -f out/image/kitty*.png
    run_desktop kitty "$kitty"
fi

if wants x11; then
    echo "Программы X11"
    cargo build --quiet --locked --release --manifest-path tools/forge/Cargo.toml
    tools/forge/target/release/forge build test-x11 > /dev/null
    package=$(ls -t "out/bootstrap/$(uname -m)"/test-x11-[0-9]*.pkg.tar.zst | head -n 1)
    mkdir "$tmp/x11"
    bsdtar -xf "$package" -C "$tmp/x11" --strip-components 3 tools/share/test-x11
    tar -C "$tmp/x11" -cf "$tmp/x11.tar" .
    run_desktop x11 "$x11" -drive "if=none,id=devices,format=raw,readonly=on,file=$tmp/x11.tar" \
        -device virtio-blk-pci,drive=devices,serial=test-devices
fi

if wants theme; then
    echo "Темы"
    run_desktop theme "$theme"
fi

wants vmware || exit 0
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
    && curl -sSf -o /dev/null "$(sed -n 's/^Server = //p' /etc/pacman.d/ams-repo.conf)/ams.db" \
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
