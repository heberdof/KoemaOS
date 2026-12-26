#!/bin/sh
# Usage: scripts/testes/ensaio-no-convidado.sh
# Tries the preparation and the look of scripts/ensaio-no-convidado.sh without a guest: a copy whose paths point
# into a throwaway folder, with stand-ins for what it asks the system. Never as root.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd -P)
[ "$(id -u)" != 0 ] || { echo "run it as an ordinary user, never as root" >&2; exit 1; }
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
ok=0; failed=0
check() { d=$1; shift; if "$@" >/dev/null 2>&1; then ok=$((ok + 1)); echo "ok   $d"; else failed=$((failed + 1)); echo "FAIL $d"; fi; }

mkdir -p "$W/bin" "$W/net/lo" "$W/ks"
sed -e "s|/root/|$W/root/|g; s|/etc/|$W/etc/|g; s|/var/lib/koema-suspensao|$W/ks|g; s|/sys/class/net|$W/net|g" \
    -e "s|PATH=/usr/bin|PATH=$W/bin:/usr/bin|" "$here/ensaio-no-convidado.sh" > "$W/e.sh"
E="$W/e.sh"
check "the copy reaches nothing outside its folder" sh -c "! grep -E '(^|[^a-z0-9A-Z.])/(root|etc)/' '$E' | grep -v '^#' | grep -vF '$W'"
novo() { rm -rf "$W/etc" "$W/root" "$W/net" "$W/ks"; mkdir -p "$W/etc" "$W/root" "$W/net/lo" "$W/ks"
    printf '[koemaos]\nSigLevel = Required\nServer = https://repo.koemaos.com.br/$arch\n\n[core]\nServer = https://um.exemplo/$repo\n' > "$W/etc/pacman.conf"
    echo "127.0.0.1 localhost" > "$W/etc/hosts"; }
faz() { printf '#!/bin/sh\n%s\n' "$2" > "$W/bin/$1"; chmod +x "$W/bin/$1"; }
faz getent "grep repo.koemaos.com.br '$W/etc/hosts'"
faz pacman-conf "echo PackageRequired; echo DatabaseRequired"
prepara() { rc=0; bash "$E" prepara http://10.0.2.2:1 > "$W/out" 2>&1 || rc=$?; }

novo; prepara
check "prepared: exit 0" test "$rc" = 0
check "  only the address of ours changed" sh -c "grep -qxF 'Server = http://10.0.2.2:1/\$arch' '$W/etc/pacman.conf' && grep -qxF 'Server = https://um.exemplo/\$repo' '$W/etc/pacman.conf'"
novo; mkdir "$W/net/ens3"; prepara
check "there is a network card: not 0, and it says so" sh -c "[ $rc != 0 ] && grep -q ens3 '$W/out'"
novo; chmod 444 "$W/etc/hosts"; prepara
check "the public address could not be hidden: not 0, and it says so" sh -c "[ $rc != 0 ] && grep -q publico '$W/out'"
novo; echo x > "$W/ks/estado"; prepara
check "a state of the suspension is already there: not 0" test "$rc" != 0
novo; sed -i '/koemaos.com.br/d' "$W/etc/pacman.conf"; prepara
check "the address of ours is not in pacman.conf: not 0" test "$rc" != 0

# --- the look after the restart: a tool that does not answer leaves no fact
faz uname 'echo 7'
faz uptime 'echo 2026-01-01 00:00:00'
faz systemctl 'case "$1" in --failed) [ -z "$QUEBRA" ] || exit 1; echo "um.service failed" ;; is-active) echo active ;; show) echo 0 ;; esac'
faz coredumpctl '[ -z "$QUEBRA" ] || { echo "cannot open the journal" >&2; exit 1; }; [ -z "$NADA" ] || { echo "No coredumps found." >&2; exit 1; }; echo a; echo b'
visto() { QUEBRA=${1:-} NADA=${2:-} bash "$E" visto > "$W/out" 2>&1 || true; }
novo; visto
check "one failed service and two crashes are counted" sh -c "grep -qx falhas=1 '$W/out' && grep -qx quedas=2 '$W/out'"
visto '' 1
check "no crash: 0" grep -qx quedas=0 "$W/out"
visto 1
check "the tools do not answer: no fact, not a 0" sh -c "! grep -qE '^(falhas|quedas)=' '$W/out'"

echo "== $ok ok, $failed failed"
[ "$failed" = 0 ]
