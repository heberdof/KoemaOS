#!/bin/sh
# scripts/conferir-bibliotecas.sh, on a package folder made up here: a program that links two libraries, and
# a pacman that knows the package of only one. Needs cc and readelf; asks nothing of the real pacman.
set -eu
check=$(cd "$(dirname "$0")/.." && pwd)/conferir-bibliotecas.sh
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
fail() { echo "FAIL: $1" >&2; exit 1; }

mkdir -p "$t/bin" "$t/lib" "$t/pkg/usr/bin" "$t/pkg/usr/share"
for lib in held loose; do
    echo "int $lib(void) { return 0; }" | cc -shared -fPIC -x c - -Wl,-soname,lib$lib-1.0.so.3 -o "$t/lib/lib$lib.so"
done
echo 'int held(void); int loose(void); int main(void) { return held() + loose(); }' |
    cc -x c - -L"$t/lib" -lheld -lloose -o "$t/pkg/usr/bin/program"
echo 'not a program' > "$t/pkg/usr/share/text"
cp "$t/pkg/usr/bin/program" "$t/pkg/usr/bin/helper"
cat > "$t/bin/pacman" <<'P'
#!/bin/sh
[ $# -gt 0 ] && [ "${2:-}" != "$PACMAN_BREAKS" ] || exit 1
case "$*" in
    -Qlq) printf '%s\n' /usr/bin/x /usr/lib/libheld-1.0.so.3 "/usr/lib/$LOOSE" /usr/lib/libc.so.6 ;;
    '-T libheld-1.0.so=3-64') ;;
    '-T '*) echo "$2"; exit 127 ;;
    '-Qqo /usr/lib/libheld-1.0.so.3') echo held ;;
    "-Qqo /usr/lib/$LOOSE") echo loose-package ;;
    '-Qqo /usr/lib/libc.so.6') echo glibc ;;
    *) exit 1 ;;
esac
P
chmod +x "$t/bin/pacman"
# LOOSE is where the package of libloose has it, under /usr/lib
PATH="$t/bin:$PATH" PACMAN_BREAKS=none LOOSE=libloose-1.0.so.3
export PATH PACMAN_BREAKS LOOSE

passes() { "$check" "$t/pkg" "$@" > "$t/told" 2> "$t/said" || fail "refused: $*: $(cat "$t/said")"; }
refuses() { # TEXT ARGUMENT...: refused, and the text is told
    text=$1
    shift
    ! "$check" "$t/pkg" "$@" > /dev/null 2> "$t/said" || fail "passed: $*"
    grep -qF -- "$text" "$t/said" || fail "$*: $(cat "$t/said")"
}

passes glibc held libheld-1.0.so
# what nothing can hold is told, with its package
grep -qxF 'conferir-bibliotecas: not held: libloose-1.0.so.3, as loose-package declares no number' "$t/told" || fail "$(cat "$t/told")"
grep -qF libheld "$t/told" && fail 'a library that is held was told'
# the package of the library is not its number, and neither is a number written by hand
undeclared='and held declares its number: add the line libheld-1.0.so to depends in the PKGBUILD'
refuses "$undeclared" glibc held
refuses "$undeclared"
refuses "$undeclared" libheld-1.0.so=2-64
# a library left out is left out for the program named alone
passes -libheld-1.0.so:usr/bin/helper -libheld-1.0.so:usr/bin/program
refuses 'libheld-1.0.so.3 is linked by usr/bin/program, and held' -libheld-1.0.so:usr/bin/helper
refuses 'is said with its program' -libheld-1.0.so
refuses '-libheld-1.0.so:usr/bin/other is given, and that program' libheld-1.0.so -libheld-1.0.so:usr/bin/other
# makepkg would write these with no number, or with one that nothing provides
refuses 'libother.so is in depends, and no program links it' libheld-1.0.so libother.so
refuses 'no installed package provides libloose-1.0.so=3-64' libheld-1.0.so libloose-1.0.so

# a program left by a build of before the library changed
LOOSE=libloose-1.0.so.4
refuses 'libloose-1.0.so.3 is linked, and /usr/lib/libloose-1.0.so.4 is what is installed: an earlier build' libheld-1.0.so
# a library that nobody has is not the fault of an earlier build
LOOSE=libother.so.3
refuses 'libloose-1.0.so.3 is linked by usr/bin/' libheld-1.0.so
grep -qF 'neither this package nor an installed one has it' "$t/said" || fail "$(cat "$t/said")"
grep -qF 'src/' "$t/said" && fail 'an earlier build was blamed'
# one the package brings with it
mkdir -p "$t/pkg/usr/lib/own"
cp "$t/lib/libloose.so" "$t/pkg/usr/lib/own/libloose-1.0.so.3"
passes libheld-1.0.so
grep -qxF 'conferir-bibliotecas: not held: libloose-1.0.so.3, as this package has it' "$t/told" || fail "$(cat "$t/told")"
rm -r "$t/pkg/usr/lib"
# and one that another package has in a folder of its own
LOOSE=loose/libloose-1.0.so.3
passes libheld-1.0.so
grep -qxF 'conferir-bibliotecas: not held: libloose-1.0.so.3, as loose-package declares no number' "$t/told" || fail "$(cat "$t/told")"
LOOSE=libloose-1.0.so.3

# a pacman that breaks is not a library with no package
PACMAN_BREAKS=libloose-1.0.so=3-64
refuses 'pacman -T libloose-1.0.so=3-64 ended with 1' libheld-1.0.so
PACMAN_BREAKS=none

# what makepkg does not read, and a folder with no program
cp "$t/lib/libheld.so" "$t/pkg/usr/share/plugin.so"
chmod 755 "$t/pkg/usr/share/plugin.so"
passes libheld-1.0.so
cp "$t/pkg/usr/bin/program" "$t/pkg/usr/share/program"
chmod 644 "$t/pkg/usr/share/program"
refuses 'is not executable' libheld-1.0.so
rm "$t/pkg/usr/share/program" "$t/pkg/usr/share/plugin.so" "$t/pkg/usr/bin/program" "$t/pkg/usr/bin/helper"
refuses 'no program that links a library' libheld-1.0.so
echo 'conferir-bibliotecas: ok'
