#!/bin/bash
# What the package puts in the system, made by the recipe's own package(): the hook, whose mistakes would stop every
# update of every computer, the units and the polkit action. `systemd-analyze` only reads.
set -eu
fail() { echo "FAIL: $1" >&2; exit 1; }
[ "$(id -u)" != 0 ] || fail "run it as an ordinary user, never as root"
aqui=$(cd "$(dirname "$0")/.." && pwd)
t=$(mktemp -d); trap 'fim=$?; gpgconf --homedir "$t/gpg" --kill all; gpgconf --homedir "$t/gpg" --remove-socketdir; [ ! -d "$sockets" ] || { echo "FAIL: $sockets was left" >&2; fim=1; }; rm -rf "${t:?}"; exit "$fim"' EXIT
trap 'exit 130' INT TERM HUP
mkdir -m 700 "$t/gpg"; sockets=$(gpgconf --homedir "$t/gpg" --list-dirs socketdir)
export pkgdir=$t/raiz srcdir=$t/src; mkdir "$pkgdir" "$srcdir"
. "$aqui/PKGBUILD"
n=0
for f in "${source[@]}"; do
    cp "$aqui/$f" "$srcdir"
    [ "$(sha256sum < "$aqui/$f" | cut -c1-64)" = "${sha256sums[$n]}" ] || fail "the sum of $f in the recipe is not the file's"
    n=$((n + 1))
done
[ "$n" = "${#sha256sums[@]}" ] || fail "more sums than files"
(cd "$srcdir" && set -e && package)

# --- exactly these files, and nothing of the administrator's
(cd "$pkgdir" && { find . -mindepth 1 ! -type d -printf '%m %P\n'; find . -mindepth 1 -type d -empty -printf '%m %P/\n'; }) | LC_ALL=C sort > "$t/tem"
cat > "$t/deve" <<'FIM'
644 usr/lib/koema-suspensao/formato
644 usr/lib/systemd/system/koema-suspensao-buscar.service
644 usr/lib/systemd/system/koema-suspensao-buscar.timer
644 usr/lib/systemd/system/koema-suspensao-hora.service
644 usr/lib/systemd/system/koema-suspensao-hora.timer
644 usr/share/libalpm/hooks/00-koema-suspensao.hook
644 usr/share/polkit-1/actions/org.koema.suspensao.policy
755 usr/lib/koema-suspensao/buscar
755 usr/lib/koema-suspensao/decide
755 usr/lib/koema-suspensao/hora
755 usr/lib/koema-suspensao/pedir
755 var/lib/koema-suspensao/
777 usr/lib/systemd/system/timers.target.wants/koema-suspensao-buscar.timer
777 usr/lib/systemd/system/timers.target.wants/koema-suspensao-hora.timer
FIM
diff "$t/deve" "$t/tem" || fail "the package does not hold what it should"
for l in "$pkgdir"/usr/lib/systemd/system/timers.target.wants/*; do [ -f "$l" ] || fail "$l leads nowhere"; done
! grep -rn 'pacman\.conf' "$pkgdir" || fail "something of the package names pacman.conf"

# --- the hook: nothing but the lines a pacman was seen to take
g=$pkgdir/usr/share/libalpm/hooks/00-koema-suspensao.hook
cat > "$t/gancho" <<'FIM'
[Trigger]
Type = Package
Operation = Upgrade
Target = *
[Action]
Description = Checking whether system updates are suspended...
When = PreTransaction
Exec = /bin/sh -c '/usr/lib/koema-suspensao/decide; [ $? -eq 75 ] || exit 0; exit 1'
AbortOnFail
FIM
grep -v '^#' "$g" | grep . | diff "$t/gancho" - || fail "the hook is not the one that was tried"
# before every hook that runs before a transaction: those of the installed system, and the ones of our other packages
antes="10-glibc-remove-locale-archive.hook 10-openssh-mark-sshd-for-restart.hook 11-glibc-remove-ldconfig-cache.hook
    12-glibc-remove-iconvconfig-cache.hook 60-mkinitcpio-remove.hook gdk-pixbuf-remove-loaders-cache.hook
    gio-remove-module-cache.hook glib-remove-compiled-schemas.hook gtk-remove-immodules-cache.hook"
for h in $antes $(cd "$aqui/.." && ls ./*/*.hook | sed 's|.*/||' | grep -v '^00-koema-suspensao'); do
    [ "$(printf '%s\n' "$h" "${g##*/}" | LC_ALL=C sort | head -n 1)" = "${g##*/}" ] || fail "$h runs before ours"
done

# --- the project's own keyring, opened as `buscar` opens it: the same keys as gpg sees, the signing one among them
kr=$aqui/../koemaos-keyring
export GNUPGHOME=$t/gpg
eval "$(sed -n "/^awk '\/^-----BEGIN/,/base64 -d/p" "$aqui/buscar" | sed -e 's|"$chaveiro"|"$kr/koemaos.gpg"|' -e 's|"$n/chaves".*|"$t/chaves"|')"
digitais() { gpg --batch --show-keys --with-colons "$1" 2> /dev/null | awk -F: '$1 == "fpr" { print $10 }'; }
digitais "$kr/koemaos.gpg" > "$t/f1"; digitais "$t/chaves" > "$t/f2"
[ -s "$t/f1" ] && cmp "$t/f1" "$t/f2" && grep -qx "$(cat "$kr/chave-de-assinatura")" "$t/f2" || fail "buscar cannot open the project's keyring"
[ "$(gpg --batch --show-keys --with-colons "$t/chaves" 2> /dev/null | grep -c '^pub')" = "$(grep -c . "$kr/koemaos-trusted")" ] || fail "not every trusted key was opened"

# --- the units
s=$pkgdir/usr/lib/systemd/system
secao() { sed -n "/^\[$1\]/,/^\[/p" "$s/$2"; }
secao Unit koema-suspensao-buscar.service | grep -qx StartLimitIntervalSec=0 || fail "a few fetches in ten seconds would have the next one refused"
prazo=$(secao Service koema-suspensao-buscar.service | sed -n 's/^TimeoutStartSec=//p')
curl=$(sed -n 's/.*--max-time \([0-9]*\).*/\1/p' "$pkgdir/usr/lib/koema-suspensao/buscar")
[ -n "$prazo" ] && [ -n "$curl" ] && [ "$prazo" -gt $((2 * curl)) ] || fail "the service (${prazo:-no limit} s) does not outlast its two requests (${curl:-no limit} s each)"
grep -qx 'ExecStart=/usr/lib/koema-suspensao/buscar' "$s/koema-suspensao-buscar.service" || fail "the service does not run buscar"
grep -qx 'StateDirectory=koema-suspensao' "$s/koema-suspensao-buscar.service" || fail "the service cannot write its folder"
grep -qF 'start koema-suspensao-buscar.service' "$pkgdir/usr/lib/koema-suspensao/decide" || fail "decide asks for another unit"
grep -qx 'OnBootSec=2min' "$s/koema-suspensao-buscar.timer" || fail "no fetch at boot"
minutos() { TZ=UTC systemd-analyze calendar --iterations=24 --base-time='2026-12-24 00:00:01 UTC' "$(sed -n 's/^OnCalendar=//p' "$s/$1")" | sed -n 's/^.*20[0-9-]* \([0-9:]*\) UTC.*/\1/p' | sort -u | tr '\n' ' '; }
[ "$(minutos koema-suspensao-buscar.timer)" = '00:30:00 06:30:00 12:30:00 18:30:00 ' ] || fail "not every six hours: $(minutos koema-suspensao-buscar.timer)"
[ "$(minutos koema-suspensao-hora.timer | wc -w)" = 24 ] || fail "not every hour"
grep -qx 'RandomizedDelaySec=20min' "$s/koema-suspensao-buscar.timer" && grep -qx 'RandomizedDelaySec=5min' "$s/koema-suspensao-hora.timer" || fail "every computer would ask at the same second"
# systemd keeps the name of the first timer that went off and gives it to every later start, whoever asks: a script that
# believed it stopped fetching for good
! grep -rn 'TRIGGER_' "$pkgdir" || fail "something of the package looks at who started it"
# the hourly timer has a service of its own (the one of its name), and that one asks for the fetch
! grep -q '^Unit=' "$s/koema-suspensao-hora.timer" || fail "the hourly timer starts another unit"
grep -qx 'ExecStart=/usr/lib/koema-suspensao/hora' "$s/koema-suspensao-hora.service" || fail "the hourly service does not run hora"
# the walls of the fetch, which reads what comes from the network; each was seen to hold in an installed system
for l in ProtectSystem=strict ProtectHome=yes PrivateTmp=yes PrivateDevices=yes ProtectKernelTunables=yes ProtectKernelModules=yes \
    ProtectControlGroups=yes NoNewPrivileges=yes CapabilityBoundingSet= 'RestrictAddressFamilies=AF_INET AF_INET6 AF_NETLINK' \
    PrivatePIDs=yes ProcSubset=pid \
    'InaccessiblePaths=-/etc/shadow -/etc/shadow- -/etc/gshadow -/etc/gshadow- -/etc/ssh -/etc/NetworkManager/system-connections -/etc/pacman.d/gnupg' \
    'InaccessiblePaths=-/run/NetworkManager/system-connections -/run/cups/certs -/run/dmeventd-client -/run/dmeventd-server' \
    ReadOnlyPaths=/run 'InaccessiblePaths=/sys -/dev/shm -/dev/mqueue' RestrictNamespaces=yes RestrictRealtime=yes RestrictSUIDSGID=yes \
    LockPersonality=yes MemoryDenyWriteExecute=yes SystemCallArchitectures=native SystemCallFilter=@system-service 'SystemCallFilter=~@aio @keyring socketpair' \
    SystemCallErrorNumber=EPERM ProtectKernelLogs=yes ProtectClock=yes ProtectHostname=yes; do
    secao Service koema-suspensao-buscar.service | grep -qxF "$l" || fail "the fetch lost $l"
done

# --- the install script, run on a folder in the place of the system's root, which is where pacman runs it
roteiro() { # roteiro <function> <0 when in a chroot>
    (cd "$t/r"; chroot=$2; . "$aqui/$install"
     systemctl() { echo "systemctl $*; $([ -d var/lib/koema-suspensao ] && echo pasta)" >> "$t/pedidos"; return 1; }
     systemd-detect-virt() { return "$chroot"; }
     "$1" 1.0.0-1) || fail "the install script fails in $1"
}
relogios="koema-suspensao-buscar.timer koema-suspensao-hora.timer"
for f in post_install post_upgrade; do
    rm -rf "$t/r"; mkdir -p "$t/r/run/systemd/system"; : > "$t/pedidos"
    roteiro "$f" 1; [ "$(cut -d';' -f1 "$t/pedidos")" = "systemctl daemon-reload
systemctl start $relogios" ] || fail "$f does not start the timers, after systemd read them again"
    : > "$t/pedidos"; roteiro "$f" 0; [ ! -s "$t/pedidos" ] || fail "$f asks systemd from a chroot"
    rmdir "$t/r/run/systemd/system"; roteiro "$f" 1; [ ! -s "$t/pedidos" ] || fail "$f asks a systemd that is not running"
done
: > "$t/pedidos"; mkdir -p "$t/r/run/systemd/system" "$t/r/var/lib/koema-suspensao/.par.x"; : > "$t/r/var/lib/koema-suspensao/barrado"; : > "$t/r/var/lib/outra"
ln -s .par.x "$t/r/var/lib/koema-suspensao/atual"
roteiro pre_remove 1; grep -q "^systemctl stop $relogios " "$t/pedidos" || fail "the timers are left running without their files"
grep -q '^systemctl stop .*koema-suspensao-buscar.service' "$t/pedidos" || fail "a fetch still running would write the folder again"
sed '0,/^systemctl stop/d' "$t/pedidos" | grep -q '^systemctl reset-failed .*koema-suspensao-buscar.service' || fail "a fetch stopped halfway is left as failed"
: > "$t/pedidos"; roteiro pre_remove 0; [ ! -s "$t/pedidos" ] || fail "pre_remove asks systemd from a chroot"
roteiro post_remove 0; [ ! -e "$t/r/var/lib/koema-suspensao" ] && [ -e "$t/r/var/lib/outra" ] || fail "the state is left, and a screen would still say suspended"

# --- who may ask for the fetch: the person at the computer, by one program that takes nothing, and never by a rule about
# the unit (it cannot tell the mode of the request, which can cancel other jobs or hold a shutdown, nor a unit made up on the spot)
python3 - "$pkgdir" <<'FIM' || fail "the polkit action"
import sys, xml.etree.ElementTree as E
a, = E.parse(sys.argv[1] + "/usr/share/polkit-1/actions/org.koema.suspensao.policy").getroot().iter("action")
assert a.get("id") == "org.koema.suspensao.buscar"
assert {d.tag: d.text for d in a.find("defaults")} == {"allow_any": "no", "allow_inactive": "no", "allow_active": "yes"}
assert [(n.get("key"), n.text) for n in a.iter("annotate")] == [("org.freedesktop.policykit.exec.path", "/usr/lib/koema-suspensao/pedir")]
FIM
echo "pacote: ok"
