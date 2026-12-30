#!/bin/bash
# Usage, as root in the guest of the update rehearsal: ensaio-no-convidado.sh prepara ADDRESS
#        ensaio-no-convidado.sh painel|pacman [candidatos]
#        ensaio-no-convidado.sh visto
# Updates the installed KoemaOS and leaves the facts in /root/ensaio, for the verdict of
# scripts/ensaio-convidado.py. It judges nothing and overrides nothing: no pacman option but --noconfirm, no
# signature level touched, no key imported. "painel" updates by PackageKit, "pacman" by pacman.
# "prepara", for candidate packages only, runs in a start without any network card. ADDRESS is where they are
# served: the one line of pacman.conf that changes is its Server, and the public address of the repository goes
# to /etc/hosts as unreachable (the reason is beside the line).
# "visto": after the restart, prints what is running.
export LC_ALL=C PATH=/usr/bin
S=/root/ensaio C=/etc/pacman.conf LOG=/var/log/pacman.log
mkdir -p "$S"

if [ "$1" = visto ]; then
    echo "nucleo=$(uname -r)"
    echo "greetd=$(systemctl is-active greetd)"
    echo "reinicios=$(systemctl show greetd -p NRestarts --value)"
    # a tool that does not answer leaves no fact, and a missing fact fails: never a 0 that nobody counted
    f=$(systemctl --failed --no-legend --plain) && echo "falhas=$(grep -c . <<< "$f")"
    q=$(coredumpctl list --no-legend --since "$(uptime -s)" 2>&1); r=$?
    if [ $r = 0 ]; then echo "quedas=$(grep -c . <<< "$q")"
    elif [[ $q == *"No coredumps found"* ]]; then echo "quedas=0"; fi
    exit
fi

config() { # the signature level that is in force, and how many lines differ from the installed file
    echo "sigs=$(pacman-conf --repo=koemaos SigLevel | xargs)"
    echo "linhas=$(diff "$S/conf-instalada" "$C" | grep -c '^[<>]')"
}
[ -f "$S/conf-instalada" ] || cp "$C" "$S/conf-instalada"
if [ "$1" = prepara ]; then
    sed -i "/^\[koemaos\]/,/^\[/s|^Server = .*|Server = $2/\$arch|" "$C"
    # The public address stays out of a rehearsal of candidates: a suspension of the updates in force there
    # would stop the very packages that are to end it.
    # It is done before the guest has ever had a network, so that no fetch at boot can have stored a state.
    echo "0.0.0.0 repo.koemaos.com.br" >> /etc/hosts
    {
        echo "placas=$(ls /sys/class/net | xargs)"
        echo "publico=$(getent hosts repo.koemaos.com.br | awk '{print $1}' | sort -u | xargs)"
        echo "guardado=$(ls -A /var/lib/koema-suspensao 2>/dev/null | wc -l)"
    } > "$S/sem-rede.txt"
    sync
    # not as it should be: say it and stop here, before anyone gives this guest a network
    feito=$(config | tail -n 1; cat "$S/sem-rede.txt")
    [ "$feito" = $'linhas=2\nplacas=lo\npublico=0.0.0.0\nguardado=0' ] || { echo "not prepared: $feito" >&2; exit 1; }
    exit 0
fi
como=$1 candidatos=${2:-}
config > "$S/antes.txt"
pacman -Q > "$S/antes-pacotes.txt"
inicio=$(date '+%F %T')
linhas=$(cat "$LOG" 2>/dev/null | wc -l)

if [ "$como" = painel ]; then
    { pkgcli --no-color -y refresh && pkgcli --no-color -y update; } > "$S/atualiza.txt" 2>&1; saida=$?
else
    pacman -Syu --noconfirm > "$S/atualiza.txt" 2>&1; saida=$?
fi

{
    config
    echo "saida=$saida"
    echo "segundos=$(($(date +%s) - $(date -d "$inicio" +%s)))"
    echo "banco=$(sha256sum < /var/lib/pacman/sync/koemaos.db | cut -c1-64)"
    p=$(pacman -Qu 2> "$S/pendentes-erro.txt"); [ -s "$S/pendentes-erro.txt" ] || echo "pendentes=$(grep -c . <<< "$p")"
} > "$S/depois.txt" 2> "$S/coleta.txt"
pacman -Sl koemaos > "$S/repo.txt"
mapfile -t nossos < <(pacman -Qq $(awk '{print $2}' "$S/repo.txt") 2>/dev/null)
pacman -Qi "${nossos[@]}" | awk -F ' *: ' '$1 == "Name" {n = $2} $1 == "Version" {v = $2 } $1 ~ /^Validated/ {print n, v, $2}' > "$S/pacotes.txt"
pacman -Qlq "${nossos[@]}" | grep '^/usr/share/libalpm/hooks/.*\.hook$' > "$S/ganchos.txt"
pacman -Qlq "${nossos[@]}" | grep '^/usr/bin/.' | while read -r f; do ldd "$f" 2>/dev/null | grep 'not found' | sed "s|^|$f: |"; done > "$S/bibliotecas.txt"
# what the package leans on in gcr, if an update changed it: a note, not a failure
[ ! -x /usr/lib/koemaos/koemaos-ssh-confere ] || /usr/lib/koemaos/koemaos-ssh-confere > "$S/ssh.txt"
echo "faltam=$(wc -l < "$S/bibliotecas.txt")" >> "$S/depois.txt"

# /boot, before the restart
for d in /usr/lib/modules/*/; do
    [ -f "$d/pkgbase" ] || continue
    b=$(cat "$d/pkgbase"); e=falta
    cmp -s "$d/vmlinuz" "/boot/vmlinuz-$b" && [ -s "/boot/initramfs-$b.img" ] && e=ok
    echo "$(basename "$d") $b $e"
done > "$S/nucleos.txt"
ls /boot > "$S/boot.txt"
cp /boot/grub/grub.cfg "$S/grub.cfg"

# The next transaction: pacman reads every hook file before it changes anything, so a hook it does not accept
# stops the machine's updates from here on.
pacman -S --debug --noconfirm koemaos-keyring > /root/debug.txt 2>&1
echo "segunda=$?" >> "$S/depois.txt"
sed -n 's/^debug: parsing hook file \([^ ]*\)$/\1/p' /root/debug.txt | sort -u > "$S/lidos.txt"
if [ -n "$candidatos" ]; then # what is in the repository and not in an installed system: at least its signature
    pacman -Swdd --noconfirm $(awk '{print $2}' "$S/repo.txt") > "$S/baixados.txt" 2>&1
    echo "baixados=$?" >> "$S/depois.txt"
fi

cp /var/lib/koema-suspensao/estado "$S/suspensao.txt" 2>/dev/null
tail -n +$((linhas + 1)) "$LOG" > "$S/pacman.log"
journalctl --no-pager -o cat -u packagekit --since "$inicio" > "$S/packagekit.txt" 2>&1
# a mirror that does not have a file is not an error: pacman goes to the next one, and says so if none has it
cat "$S/atualiza.txt" "$S/packagekit.txt" /root/debug.txt "$S/pacman.log" |
    grep -E '^error: |parsing hook file .* failed|error while reading hook|hook .* line [0-9]+: |command failed to execute|the previous one stays' |
    grep -v 'failed retrieving file' > "$S/erros.txt"
tar -C "$S" -czf /root/ensaio.tar.gz .
echo FIM > /root/fim
