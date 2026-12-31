# Общее для ci/vm.sh и ci/iso-test.sh. Подключается через source из корня репозитория.
# shellcheck shell=bash
# shellcheck disable=SC2034  # переменные нужны тем, кто подключает файл

find_file() {
    local f
    for f in "$@"; do [ -f "$f" ] && { echo "$f"; return; }; done
    echo "не найдена прошивка OVMF" >&2
    exit 1
}
ovmf_code=$(find_file /usr/share/OVMF/OVMF_CODE_4M.fd /usr/share/edk2/x64/OVMF_CODE.4m.fd)
ovmf_vars=$(find_file /usr/share/OVMF/OVMF_VARS_4M.fd /usr/share/edk2/x64/OVMF_VARS.4m.fd)

tmp=$(mktemp -d)
server=
trap '[ -z "$server" ] || kill "$server" 2>/dev/null; rm -rf "$tmp"' EXIT
cp "$ovmf_vars" "$tmp/vars.fd"

# Репозиторий для pacman: виртуальная машина видит этот компьютер как 10.0.2.2.
serve_repo() {
    local repo port
    repo=out/repo/$(uname -m)
    port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')
    python3 -m http.server --bind 127.0.0.1 --directory "$repo" "$port" > "$tmp/http.log" 2>&1 &
    server=$!
    # Вместо адреса на GitHub, который ставит ams-update.
    tmpfiles="f+ /etc/pacman.d/ams-repo.conf 0644 root root - [ams]\\nServer = http://10.0.2.2:$port\\n"
    # Каталог магазина из ci/apps.sh лежит там же.
    tmpfiles+=$'\n'"f+ /etc/ams/store.conf 0644 root root - Server = http://10.0.2.2:$port\\n"
}

args=(-machine q35 -smp 2 -nographic -no-reboot
    -drive "if=pflash,format=raw,readonly=on,file=$ovmf_code"
    -drive "if=pflash,format=raw,file=$tmp/vars.fd"
    -netdev user,id=net -device virtio-net-pci,netdev=net,romfile=
    -device virtio-rng-pci)
if [ -w /dev/kvm ]; then args+=(-accel kvm -cpu host); else args+=(-accel tcg -cpu max); fi

credential() { printf 'type=11,value=io.systemd.credential.binary:%s=%s' "$1" "$(base64 -w0)"; }

# Служба, которая выполняет скрипт и выключает машину. Передаётся снаружи, в образе её нет.
# Пишет во второй порт: на первом живёт приглашение входа и при старте сбрасывает его.
test_unit() {
    cat <<END
[Unit]
Description=AMS test
After=multi-user.target
[Service]
Type=exec
ExecStart=/usr/bin/bash -c "echo $(base64 -w0 <<< "$1") | base64 -d | bash"
ExecStopPost=/usr/bin/systemctl poweroff --no-block
StandardOutput=tty
StandardError=tty
TTYPath=/dev/ttyS1
END
}

# run_test <имя журнала> <скрипт> [параметры QEMU]
# Команда из wrapper, если она задана, запускает QEMU внутри себя.
wrapper=()
run_test() {
    local log=out/logs/$1.log result=out/logs/$1-test.log script=$2
    shift 2
    mkdir -p out/logs
    rm -f "$result"
    "${wrapper[@]}" timeout "${BOOT_TIMEOUT:-600}" qemu-system-x86_64 "${args[@]}" \
        -serial mon:stdio -serial "file:$result" \
        -smbios "$(test_unit "$script" | credential systemd.extra-unit.ams-test.service)" \
        -smbios "$(printf '[Unit]\nWants=ams-test.service\n' | credential systemd.unit-dropin.multi-user.target)" \
        "$@" < /dev/null > "$log" 2>&1 || echo "QEMU завершился с кодом $?" >> "$log"
    tr -d '\r' < "$result" | grep -a 'AMS-TEST' || true
    if ! grep -aq 'AMS-TEST-RESULT=PASS' "$result"; then
        tail -n 40 "$log"
        echo "ОШИБКА: загрузка не прошла проверку, журналы $log и $result" >&2
        exit 1
    fi
}

# Начало каждого скрипта проверки внутри AMS.
test_head='
set -u
fail=0
ok() { echo "AMS-TEST ok: $*"; }
bad() { echo "AMS-TEST FAIL: $*"; fail=1; }
finish() { [ $fail = 0 ] && echo AMS-TEST-RESULT=PASS || echo AMS-TEST-RESULT=FAIL; }
# Подпись проверяет pacman: целый пакет ставится, подменённый нет.
check_signatures() {
    pacman -R --noconfirm --noprogressbar less && [ ! -e /usr/bin/less ] \
        && pacman -Sy --noconfirm --noprogressbar less && pacman -Qkk less && less --version > /dev/null \
        && ok "pacman удаляет и ставит подписанные пакеты" || bad "pacman"
    local dir=/var/tmp/tampered file
    mkdir -p $dir
    file=$(pacman -Sp less)
    curl -sSf --output-dir $dir -O "$file" -O "$file.sig"
    file=$dir/${file##*/}
    pacman -Up "$file" > /dev/null && ok "верная подпись файла принята" || bad "верная подпись файла отвергнута"
    printf x >> "$file"
    if pacman -U --noconfirm --noprogressbar "$file"; then bad "подменённый пакет установился"
    else ok "подменённый пакет отвергнут"; fi
    rm -f "$file.sig"
    if pacman -U --noconfirm --noprogressbar "$file"; then bad "пакет без подписи установился"
    else ok "пакет без подписи отвергнут"; fi
}
console_on_screen() {
    grep -q "frame buffer" /sys/class/vtconsole/vtcon1/name \
        && [ "$(cat /sys/class/vtconsole/vtcon1/bind)" = 1 ] && ok "консоль на экране" || bad "на экране нет консоли"
    setfont -C /dev/tty1 -O /tmp/font && [ "$(stat -c %s /tmp/font)" -gt 10000 ] && ok "шрифт консоли" || bad "шрифт консоли"
}
# Для каждого устройства в ядре есть драйвер. Сами устройства при этом не нужны.
check_drivers() {
    local id want
    while read -r id want; do
        modprobe -R "$id" 2> /dev/null | tr - _ | grep -qx "$want" && ok "драйвер $want" || bad "нет драйвера $want для $id"
    done
}
# Базовые команды не только лежат на месте, но и делают своё дело.
check_commands() {
    local dir=/var/tmp/commands name pack missing=
    for name in find xargs diff patch tar gzip bzip2 xz file which tree nano killall pstree fuser htop awk hostname \
        ip ss bridge tc ping tracepath lspci lsusb ssh scp ssh-keygen sudo aplay amixer alsamixer bluetoothctl wpctl pw-cli; do
        command -v $name > /dev/null || missing+=" $name"
    done
    [ -z "$missing" ] && ok "базовые команды на месте" || bad "нет команд:$missing"
    mkdir -p $dir/a $dir/b
    seq 100 > $dir/a/text
    sed "s/^50$/полсотни/" $dir/a/text > $dir/b/text
    (cd $dir && diff -u a/text b/text > change; patch -s a/text change && cmp a/text b/text) && ok "diff и patch" || bad "diff и patch"
    for pack in z j J; do
        tar -C $dir -c${pack}f $dir/pack b && rm -rf $dir/c && mkdir $dir/c && tar -C $dir/c -xf $dir/pack \
            && cmp $dir/b/text $dir/c/b/text || bad "tar -$pack"
    done
    file $dir/pack | grep -q "XZ compressed" && ok "tar с gzip, bzip2 и xz, file" || bad "file: $(file $dir/pack)"
    [ "$(find $dir -name text -print0 | xargs -0 cat | awk "END { print NR }")" = 300 ] && ok "find, xargs, awk" || bad "find, xargs, awk"
    [ "$(hostname)" = "$(cat /proc/sys/kernel/hostname)" ] && ok "hostname" || bad "hostname"
    ip -brief address | grep -q 10.0.2 && ping -c 1 -W 10 10.0.2.2 > /dev/null && ok "ip и ping" || bad "ip и ping"
    lspci | grep -q "Host bridge: Intel" && ok "lspci знает названия" || bad "lspci: $(lspci | head -n 1)"
    ssh -V && ssh-keygen -q -t ed25519 -N "" -f $dir/key && ok "ssh" || bad "ssh"
    nano --version > /dev/null && htop --version > /dev/null && pstree 1 | grep -q systemd && lsusb --version > /dev/null \
        && ok "nano, htop, pstree, lsusb" || bad "nano, htop, pstree или lsusb"
}
check_units() {
    local state failed
    state=$(systemctl is-system-running --wait)
    failed=$(systemctl --failed --no-legend --plain --no-pager)
    [ -z "$failed" ] && ok "упавших служб нет, состояние $state" || { bad "$failed"; journalctl --no-pager -b -n 40 $(printf -- " -u %s" $(cut -d" " -f1 <<< "$failed")); }
}
'
# Отдельно, потому что здесь нужны одинарные кавычки.
test_head+=$(cat <<'END'
# Делает установленный пакет старым: правит его версию в базе pacman.
older() {
    local dir
    dir=$(echo /var/lib/pacman/local/$1-[0-9]*)
    sed -i '/^%VERSION%$/{n;s/.*/0-1/}' "$dir/desc"
    mv "$dir" "/var/lib/pacman/local/$1-0-1"
}
# Защита системы: check_security <пользователь> <его пароль>
check_security() {
    local user=$1 keys=/usr/share/pacman/keyrings dir=/var/tmp/newkey key i
    [ "$(stat -c %a /home/$user)" = 700 ] && ok "домашняя папка закрыта от других" || bad "права /home/$user: $(stat -c %a /home/$user)"
    # Процесс того же пользователя, но не свой потомок: его память читал бы любой вирус в сеансе.
    su $user -c 'sleep 100 > /dev/null 2>&1 & echo $! > /tmp/victim' < /dev/null
    # Память своего потомка открыть можно, иначе проверка ничего не доказывала бы.
    su $user -c 'sleep 3 & : < /proc/$!/mem' > /dev/null 2>&1 || bad "память своего потомка закрыта"
    su $user -c ': < /proc/$(cat /tmp/victim)/mem' > /dev/null 2>&1 && bad "программа читает память чужого процесса" || ok "память чужого процесса того же пользователя закрыта"
    kill "$(cat /tmp/victim)"
    [ "$(cat /proc/sys/kernel/dmesg_restrict)" = 1 ] && [ "$(cat /proc/sys/dev/tty/legacy_tiocsti)" = 0 ] && ok "журнал ядра и чужой терминал закрыты" || bad "dmesg_restrict или legacy_tiocsti"
    # Сеть слушают только свои адреса и DHCP.
    ss -tulnH > /tmp/listen && [ -s /tmp/listen ] || bad "ss ничего не показал"
    awk '{ print $5 }' /tmp/listen | grep -vE '^(127\.|\[::1\]|.*:(68|546)$)' | grep . && bad "сеть слушает лишнее: $(cat /tmp/listen)" || ok "сеть никто не слушает"
    # Пять неверных паролей закрывают вход на минуту и для верного.
    try() { (sleep 1; echo "$1"; sleep 4) | su -s /usr/bin/bash nobody -c "script -qec 'su $user -c id' /dev/null" | grep -q "uid=.*$user"; }
    for i in 1 2 3 4 5; do try неверно && bad "неверный пароль принят"; done
    try "$2" && bad "вход не закрылся после пяти ошибок" || ok "после пяти неверных паролей вход закрыт"
    faillock --user $user --reset
    try "$2" && ok "верный пароль снова принят" || bad "вход не открылся: $(faillock --user $user)"
    # Новый ключ подписи начинает действовать, отозванный перестаёт.
    mkdir -m 700 $dir
    gpg --homedir $dir --batch --quiet --pinentry-mode loopback --passphrase '' --quick-generate-key 'AMS next' ed25519 sign never
    key=$(gpg --homedir $dir --list-keys --with-colons | awk -F: '$1 == "fpr" { print $10; exit }')
    # Спрашиваем сам pacman: отозванный ключ отключён, pacman-key --verify этого не замечает.
    curl -sSf --output-dir $dir -O "$(pacman -Sp less)"
    gpg --homedir $dir --batch --quiet --pinentry-mode loopback --passphrase '' --detach-sign $dir/less-*.zst
    accepted() { pacman -Up $dir/less-*.zst > /tmp/accepted 2>&1; }
    accepted && bad "незнакомый ключ принят" || ok "незнакомый ключ отвергнут"
    cp $keys/ams.gpg $keys/ams-trusted $dir/
    gpg --homedir $dir --export "$key" >> $keys/ams.gpg
    echo "$key:4:" >> $keys/ams-trusted
    /usr/lib/ams/keyring-update > /tmp/keys 2>&1 && accepted && ok "новый ключ действует" || bad "новый ключ: $(cat /tmp/keys /tmp/accepted)"
    echo "$key" > $keys/ams-revoked
    /usr/lib/ams/keyring-update > /tmp/keys 2>&1 && ! accepted && grep -q "PGP signature" /tmp/accepted && ok "отозванный ключ не действует" || bad "отзыв ключа: $(cat /tmp/keys /tmp/accepted)"
    rm $keys/ams-revoked
    cp $dir/ams.gpg $dir/ams-trusted $keys/
    pacman -S --noconfirm --noprogressbar ams-keyring 2>&1 | grep -q "Обновляю ключи" && ok "ключи обновляет сам пакет" || bad "хук ams-keyring не сработал"
}
END
)$'\n'
