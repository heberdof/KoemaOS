#!/bin/sh
# Test (GPL-3.0-or-later): our own installer strings are in every language we ship, and only there.
# koema-pt_BR.po and koema-es.po have the same msgids, every one translated, with the same placeholders,
# so a string added to one never ships in one language only. Needs gettext and python.
# Usage: sh packaging/anaconda-koema/testes/catalogos.sh [catalogue.mo ...]   (more Spanish to look for "usted" in)
set -eu
aqui=$(cd "$(dirname "$0")/.." && pwd)
for f in "$aqui"/koema-*.po; do
    msgfmt -c --check-format -o /dev/null "$f" 2>/dev/null
    [ -z "$(msgattrib --untranslated --fuzzy "$f" | grep '^msgid "."' || true)" ] || { echo "FAIL: $f has untranslated or fuzzy strings"; exit 1; }
done
w=$(mktemp -d); trap 'rm -rf "$w"' EXIT
for f in "$@"; do cp "$f" "$w/shown-$(basename "$f")"; done
for f in "$aqui"/koema-*.po; do msgfmt -o "$w/$(basename "$f" .po).mo" "$f"; done
# the strings the installer's page gets from us
msgfmt -o "$w/page.mo" "$aqui/../anaconda-webui-koema/koema-es-pagina.po"
# what Anaconda's own Spanish says with "usted", reworded
msgfmt -o "$w/es-tu.mo" "$aqui/es-tu.po"
# the whole catalogue as the package lays it: a new version of Anaconda's may bring "usted" back. Its source is the one
# the build keeps (L10N_ES, or the cache); what only the parts the package removes say is left out
l10n=${L10N_ES:-${XDG_CACHE_HOME:-$HOME/.cache}/koema/fontes-l10n/anaconda-l10n-es-$(sed -n 's/^_l10n=//p' "$aqui/PKGBUILD").po}
if [ -f "$l10n" ]; then
    msgcat --use-first "$aqui/koema-es.po" "$aqui/es-tu.po" "$l10n" -o "$w/all.po"
    python3 -I - "$w/all.po" > "$w/shown.po" <<'PY'
import sys
gone = ("pyanaconda/ui/gui", "pyanaconda/modules/subscription", "pyanaconda/ui/lib/subscription", "widgets/", "tests/", "data/")
for entry in open(sys.argv[1], encoding="utf-8").read().split("\n\n"):
    refs = [ref for line in entry.splitlines() if line.startswith("#:") for ref in line[2:].split()]
    if not refs or not all(ref.startswith(gone) for ref in refs):
        print(entry, end="\n\n")
PY
    msgfmt -o "$w/shown.mo" "$w/shown.po"
else
    echo "SKIP the merged Spanish: no $l10n"
fi
python3 -I - "$w" <<'PY'
import gettext, glob, os, re, sys
ph = lambda s: sorted(re.findall(r"%\([a-z]+\)[sd]|%[sd]|\{\}", s))
catalogs = {}
for f in sorted(glob.glob(sys.argv[1] + "/koema-*.mo")):
    with open(f, "rb") as fobj:
        pairs = {k: v for k, v in gettext.GNUTranslations(fobj)._catalog.items() if k}
    for msgid, msgstr in pairs.items():
        if ph(msgid) != ph(msgstr):
            sys.exit("FAIL: placeholders differ in %s: %s" % (f, msgid[:60]))
    catalogs[f] = pairs
for f, pairs in catalogs.items():
    # Spanish says "equipo" for the computer and writes "video" with no accent
    if f.endswith("-es.mo"):
        bad = [v[:60] for v in pairs.values() if re.search("computador|ordenador|v\u00eddeo", v, re.I)]
        if bad:
            sys.exit("FAIL: a word the Spanish does not use in %s: %s" % (f, bad))
# the catalogues as laid in the packages (shown*.mo): only read for the words below
given = {}
for f in glob.glob(sys.argv[1] + "/shown*.mo"):
    with open(f, "rb") as fobj:
        given[f + "-es.mo"] = {k: v for k, v in gettext.GNUTranslations(fobj)._catalog.items() if k}
catalogs.update(given)
# the reader is «tú»: no «usted» and none of its imperatives («se corrija» speaks of a thing)
formal = set("""usted ustedes abra ábrala acepte active actívelo actualice agregue apague apártelo arrastre
encontrará establezca modernice
asigne asígnele borre busque cambie cámbiele cierre compílelo compruebe comuníquese conecte confíe
confirme consulte corrija deje déjelo desactive descargue descubra ejecute elija elimine encienda
enciéndala envíe escriba espere fije grabe guarde haga indique inicie instale instálela
instálelo intente inténtelo introduzca lea léala léalo libere mantenga manténgalo mire muévala
olvide pegue pida pídalo ponga presione pruebe pulse quite quítelo reinicie reinstale
repita revise revíselo seleccione siga suelte tenga toque trátelo use vaya vea
vuelva adjunte asegúrese desmóntelo especifique evite formatéelo modifique proporcione redimensione
restrinja retírelo salga utilice verifique""".split())
# third persons: Windows starts, the Secure Boot stays on, the other system keeps starting
not_the_reader = ("primera vez que inicie", "secure boot siga", "que siga iniciando",
                  "quien la tenga", "--only-use", "selinux vuelva")
others = [(os.path.join(sys.argv[1], mo), None) for mo in ("page.mo", "es-tu.mo")]
for f, pairs in list(catalogs.items()) + others:
    if not f.endswith(("-es.mo", "page.mo", "es-tu.mo")):
        continue
    if pairs is None:
        with open(f, "rb") as fobj:
            pairs = {k: v for k, v in gettext.GNUTranslations(fobj)._catalog.items() if k}
        bad = [v[:60] for k, v in pairs.items() if isinstance(k, str) and ph(k) != ph(v)]
        if bad:
            sys.exit("FAIL: placeholders differ in %s: %s" % (f, bad))
    bad = []
    for v in pairs.values():
        low = v.lower()
        for third in not_the_reader:
            low = low.replace(third, "")
        words = re.findall(r"[^\W_]+", low)
        if any(w in formal and words[i - 1 : i] != ["se"] for i, w in enumerate(words)):
            bad.append(v[:60])
    if bad:
        sys.exit("FAIL: %d sentences in «usted» in %s: %s" % (len(bad), f, bad))
for f in given:
    del catalogs[f]
first = next(iter(catalogs))
for f, pairs in catalogs.items():
    if set(pairs) != set(catalogs[first]):
        only = set(pairs) ^ set(catalogs[first])
        sys.exit("FAIL: %s and %s do not have the same msgids, e.g. %s" % (f, first, sorted(only)[0][:60]))
print("koema-*.po: %d files, %d msgids each, all translated, same placeholders" % (len(catalogs), len(catalogs[first])))
PY
