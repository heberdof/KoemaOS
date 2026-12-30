#!/bin/sh
# Usage: scripts/conferir-bibliotecas.sh PKGDIR [DEPENDENCY | -libX.so:PROGRAM]...
# Fails if a program in PKGDIR links a library whose package says which number it is (`provides` has
# libX.so=N-64) and libX.so is not among the DEPENDENCIES: makepkg turns that name into the number, and
# pacman then refuses to change the library under the program for one it cannot open. The package() of the
# recipes ends with it, with their own $pkgdir and depends. -libX.so:PROGRAM lets that one program (its path in
# the package, usr/bin/x) link a library left out on purpose.
#
# It fails too on a libX.so that no program links, or that no installed package provides with the number
# linked: makepkg only warns of the first and writes the name with no number, which holds nothing. A library
# whose package gives no number is only told: there is nothing to depend on.
set -eu
export LC_ALL=C
fail() { echo "conferir-bibliotecas: $1" >&2; exit 1; }
for tool in awk find readelf grep sed sort pacman; do
    command -v "$tool" > /dev/null || fail "$tool is not there"
done
[ $# -gt 0 ] && [ -d "$1" ] || { echo "usage: conferir-bibliotecas.sh PKGDIR [DEPENDENCY | -libX.so:PROGRAM]..." >&2; exit 2; }
pkgdir=$1
shift

# the find arguments after PKGDIR: the libraries that the files they choose link, one a line
linked() { find "$pkgdir" -type f "$@" -exec readelf -d {} + 2> /dev/null | sed -n 's/.*Shared library: \[\(.*\)\].*/\1/p' | sort -u; }
# the programs that link LIBRARY, by their path in the package, one a line
programs() {
    # shellcheck disable=SC2016 # the inner sh expands them
    find "$pkgdir" -type f -perm -u+x -exec sh -c 'readelf -d "$1" 2> /dev/null | grep -qF "Shared library: [$2]"' sh {} "$1" \; -printf '%P\n'
}
# makepkg reads only what its owner may run
[ -z "$(linked ! -perm -u+x)" ] || fail "a program or library in $pkgdir is not executable, and makepkg would not read what it links"
libraries=$(linked -perm -u+x)
[ -n "$libraries" ] || fail "no program that links a library in $pkgdir"

declared=' ' left_out=' '
for dependency; do
    case $dependency in
        -*.so:?*) left_out="$left_out${dependency#-} " ;;
        -*) fail "$dependency: a library left out is said with its program, -libX.so:usr/bin/x" ;;
        *.so) declared="$declared$dependency " ;;
    esac
done

installed=$(pacman -Qlq | grep '^/usr/lib/.*\.so') || fail "pacman does not list the installed libraries"

bad=0
say() { echo "conferir-bibliotecas: $1" >&2; bad=1; }
names=' ' excused=' '
for library in $libraries; do
    # both as makepkg writes them
    name=${library%.so*}.so
    names="$names$name "
    # shortcut: 64 bits only, as every recipe is x86_64; read the class of the file when one is not
    numbered="$name=${library##*.so.}-64"
    # with no network: 0 is that an installed package provides it, 127 that none does
    pacman -T "$numbered" > /dev/null && provided=0 || provided=$?
    case $provided in 0 | 127) ;; *) fail "pacman -T $numbered ended with $provided" ;; esac
    undeclared=
    for program in $(programs "$library"); do
        case $left_out in
            *" $name:$program "*) excused="$excused$name:$program " ;;
            *) undeclared="$undeclared $program" ;;
        esac
    done
    if [ -n "$(find "$pkgdir" -name "$library" ! -type d)" ]; then
        case $declared in *" $name "*) ;; *) echo "conferir-bibliotecas: not held: $library, as this package has it"; continue ;; esac
    fi
    owner=$(pacman -Qqo "/usr/lib/$library" 2> /dev/null) || owner=
    if [ -z "$owner" ] && [ "$provided" = 127 ]; then
        # the same library with another number: cargo does not link again when only that changed
        other=$(printf '%s\n' "$installed" | awk -v p="/usr/lib/$name." 'index($0, p) == 1 && substr($0, length(p) + 1) !~ "/" && !n++')
        private=$(printf '%s\n' "$installed" | awk -v s="/$library" 'substr($0, length($0) - length(s) + 1) == s && !n++')
        if [ -n "$other" ]; then
            say "$library is linked, and $other is what is installed: an earlier build left it; delete the src/ of this package and build again"
            continue
        elif [ -z "$private" ]; then
            say "$library is linked by$undeclared, and neither this package nor an installed one has it"
            continue
        fi
        owner=$(pacman -Qqo "$private") || fail "pacman does not say whose $private is"
    fi
    case $declared in
        *" $name "*) [ "$provided" = 0 ] || say "$name is in depends, and no installed package provides $numbered: take $name out of depends in the PKGBUILD" ;;
        *)
            if [ "$provided" = 127 ]; then
                echo "conferir-bibliotecas: not held: $library, as $owner declares no number"
            elif [ -n "$undeclared" ]; then
                say "$library is linked by$undeclared, and $owner declares its number: add the line $name to depends in the PKGBUILD"
            fi ;;
    esac
done
for name in $declared; do
    case $names in *" $name "*) ;; *) say "$name is in depends, and no program links it" ;; esac
done
for entry in $left_out; do
    case $excused in *" $entry "*) ;; *) say "-$entry is given, and that program does not link it" ;; esac
done
exit $bad
