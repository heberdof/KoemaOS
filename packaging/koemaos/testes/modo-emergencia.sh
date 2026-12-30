#!/bin/sh
# The package puts the drop-in that opens the root shell on the emergency and the rescue mode: two
# units systemd has, both starting the program that reads the variable. The drop-in loads the console's
# font first, with the program systemd has for it.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
grep -qxF '[Service]' "$here/koemaos-sulogin.conf"
grep -qxF 'Environment=SYSTEMD_SULOGIN_FORCE=1' "$here/koemaos-sulogin.conf"
pre=$(grep '^ExecStartPre=-/usr/bin/sh -c ' "$here/koemaos-sulogin.conf") || { echo "the shell's first words are written before the font is loaded" >&2; exit 1; }
case $pre in
*'printf ".'*/sys/class/vtconsole/vtcon1*'exec /usr/lib/systemd/systemd-vconsole-setup'*) ;;
*) echo "not in this order: a character, the wait for the console, the font" >&2; exit 1 ;;
esac
[ -x /usr/lib/systemd/systemd-vconsole-setup ] || { echo "systemd has no program for the font" >&2; exit 1; }
grep -q SYSTEMD_SULOGIN_FORCE /usr/lib/systemd/systemd-sulogin-shell || { echo "systemd reads the variable no more" >&2; exit 1; }
for unit in emergency rescue; do
    grep -qF "koemaos-sulogin.conf \"\$pkgdir/usr/lib/systemd/system/$unit.service.d/koemaos-sulogin.conf\"" "$here/PKGBUILD" || { echo "no drop-in for $unit.service" >&2; exit 1; }
    grep -q '^ExecStart=.*/systemd-sulogin-shell' "/usr/lib/systemd/system/$unit.service" || { echo "$unit.service starts something else" >&2; exit 1; }
done
# systemd takes the line as it is written
mkdir -p "${TMPDIR:-/tmp}/sulogin.$$/emergency.service.d"; trap 'rm -r "${TMPDIR:-/tmp}/sulogin.$$"' EXIT
cp /usr/lib/systemd/system/emergency.service "${TMPDIR:-/tmp}/sulogin.$$/"
cp "$here/koemaos-sulogin.conf" "${TMPDIR:-/tmp}/sulogin.$$/emergency.service.d/"
said=$(systemd-analyze verify --recursive-errors=no --man=no "${TMPDIR:-/tmp}/sulogin.$$/emergency.service" 2>&1 | grep koemaos-sulogin || :)
[ -z "$said" ] || { echo "$said" >&2; exit 1; }
