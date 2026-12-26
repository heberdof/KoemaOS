#!/bin/sh
# Test (GPL-3.0-or-later): koema-es-pagina.po, laid over upstream's po/es.po the way prepare() does (msgcat
# --use-first, ours first), leaves every string we meant to translate translated and not fuzzy, and gives the page
# no untranslated string at all. Needs gettext. The source tarball is the one build-package.sh keeps:
# WEBUI_TAR, or ${XDG_CACHE_HOME:-~/.cache}/koema/fontes-webui/anaconda-webui-90.tar.xz (without it only ours is checked).
# Usage: sh packaging/anaconda-webui-koema/testes/espanhol.sh
set -eu
aqui=$(cd "$(dirname "$0")/.." && pwd)
ours=$aqui/koema-es-pagina.po
msgfmt -c -o /dev/null "$ours" 2>/dev/null
[ -z "$(msgattrib --untranslated --fuzzy "$ours" | grep '^msgid "."' || true)" ] || { echo "FAIL: ours has an empty or fuzzy string"; exit 1; }
# Spanish says "equipo" for the computer and writes "video" with no accent: our catalogue, and what the patches
# add to po/es.po
spanish() {
    cat "$ours"
    awk '/^\+\+\+ /{es = $2 == "b/po/es.po"; next} es && /^\+/' "$aqui"/00*.patch
}
if spanish | grep -iqE 'computador|ordenador|vídeo'; then echo "FAIL: a word the Spanish does not use"; exit 1; fi
tar=${WEBUI_TAR:-${XDG_CACHE_HOME:-$HOME/.cache}/koema/fontes-webui/anaconda-webui-90.tar.xz}
[ -f "$tar" ] || { echo "koema-es-pagina.po: no empty or fuzzy string (SKIP merge: no $tar)"; exit 0; }
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
tar -xf "$tar" -C "$w"
msgcat --use-first "$ours" "$w"/*/po/es.po -o "$w/merged.po"
# every string of ours is in the result, as ours, and not fuzzy
python3 -I - "$ours" "$w/merged.po" <<'PY'
import subprocess, sys, tempfile, os, gettext
def catalog(po):
    with tempfile.TemporaryDirectory() as d:
        mo = os.path.join(d, "x.mo")
        subprocess.run(["msgfmt", "-o", mo, po], check=True, stderr=subprocess.DEVNULL)  # msgfmt leaves fuzzy out
        with open(mo, "rb") as f:
            return {k: v for k, v in gettext.GNUTranslations(f)._catalog.items() if k}
ours, merged = catalog(sys.argv[1]), catalog(sys.argv[2])
bad = [k[:60] for k, v in ours.items() if merged.get(k) != v]
if bad:
    sys.exit("FAIL: not translated as ours (or fuzzy) in the merged catalogue: %s" % bad)
print("merged es.po: the %d strings of ours are translated and not fuzzy" % len(ours))
PY
# what upstream says is read too: a new version of it may bring "usted" back. Only the strings the page still has once
# our patches are in (the others are never shown)
src=$(dirname "$(dirname "$w"/*/po/es.po)")
for p in "$aqui"/00*.patch; do patch -d "$src" -s -Np1 -F0 -i "$p"; done
cp "$aqui"/koema-*.js "$aqui"/koema-*.jsx "$src/src/"
msgattrib --no-obsolete --no-fuzzy --no-wrap "$w/merged.po" > "$w/flat.po"
python3 -I - "$src/src" "$w/flat.po" > "$w/shown.po" <<'PY'
import pathlib, re, sys
plain = lambda text: re.sub(r"\s+", " ", text.replace('\\"', '"'))
code = "\n".join(p.read_text(encoding="utf-8") for p in pathlib.Path(sys.argv[1]).rglob("*.js*"))
code = plain(re.sub(r'"\s*\+\s*"', "", code))
shown = 0
for entry in open(sys.argv[2], encoding="utf-8").read().split("\n\n"):
    msgid = re.search(r'^msgid "(.*)"$', entry, re.M)[1]
    if plain(msgid) in code:
        shown += msgid != ""
        print(entry, end="\n\n")
if shown < 200:
    sys.exit("FAIL: only %d strings of the page found in its code" % shown)
PY
msgfmt -o "$w/shown.mo" "$w/shown.po"
sh "$aqui/../anaconda-koema/testes/catalogos.sh" "$w/shown.mo"
