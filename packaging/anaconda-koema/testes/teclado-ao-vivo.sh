#!/bin/sh
# Test (GPL-3.0-or-later), without the installer's dependencies: the file that gives the live session the
# installer's keyboard layouts, from the source with the patches on. The rest of test_teclado.py, the language
# included, runs with the others of testes/instalado/, where the package is installed.
# The source tarball is the one build-package.sh keeps: ANACONDA_TAR, or ${XDG_CACHE_HOME:-~/.cache}/koema/pacotes/srcdest/.
# Usage: sh packaging/anaconda-koema/testes/teclado-ao-vivo.sh
set -eu
aqui=$(cd "$(dirname "$0")/.." && pwd)
tar=${ANACONDA_TAR:-${XDG_CACHE_HOME:-$HOME/.cache}/koema/pacotes/srcdest/anaconda-koema-45.30.tar.gz}
[ -f "$tar" ] || { echo "SKIP: no $tar"; exit 0; }
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
tar xzf "$tar" -C "$w"; cd "$w"/anaconda-*
for p in "$aqui"/00*.patch; do
    case $p in *0053*) patch -Np1 -F0 -s -i "$p" ;; *) patch -Np1 -s -i "$p" >/dev/null ;; esac
done
grep -q 'set_live_layouts(layouts_variants)' pyanaconda/modules/localization/localed.py \
    || { echo "FAIL: the installer does not give its layouts to the live session"; exit 1; }
PYTHONDONTWRITEBYTECODE=1 PYTHONPATH="$PWD:$aqui/testes/instalado" python3 -m unittest test_teclado.LayoutsInTheFile
