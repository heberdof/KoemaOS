#!/bin/sh
# Usage: scripts/testes/ensaio-atualizacao.sh
# Tries scripts/ensaio-atualizacao.sh without a virtual machine: a copy of it runs in a stand-in tree, beside a
# stand-in for the part that drives the guest, over a small repository signed with a throwaway key. Nothing
# leaves this machine: scripts/publicar-repo.sh runs from a copy whose bucket file does not exist, beside
# stand-ins for curl and docker that only tell they were called (and never are).
# Needs bsdtar, repo-add, gpg.
set -eu

here=$(cd "$(dirname "$0")/.." && pwd -P)
W=$(mktemp -d)
export GNUPGHOME="$W/g" XDG_CACHE_HOME="$W/cache" HOME="$W/casa" LC_ALL=C
cleanup() {
    gpgconf --homedir "$W/g" --kill all 2>/dev/null || true
    gpgconf --homedir "$W/g" --remove-socketdir 2>/dev/null || true
    rm -rf "$W"
}
trap cleanup EXIT
trap 'exit 130' INT TERM HUP
ok=0; failed=0
check() { d=$1; shift; if "$@" >/dev/null 2>&1; then ok=$((ok + 1)); echo "ok   $d"; else failed=$((failed + 1)); echo "FAIL $d"; fi; }

# --- the stand-in tree: the script, two hooks, a guest that does what the files in $W/faz say, no real pgrep
mkdir -p "$W/raiz/scripts" "$W/raiz/packaging/um" "$W/raiz/packaging/dois" "$W/bin" "$W/casa" "$W/cache/koema"
mkdir -m 700 "$W/g"
cp "$here/ensaio-atualizacao.sh" "$W/raiz/scripts/"
E="$W/raiz/scripts/ensaio-atualizacao.sh"
echo x > "$W/raiz/packaging/um/10-um.hook"
echo x > "$W/raiz/packaging/dois/dois.hook"
cat > "$W/raiz/scripts/ensaio-convidado.py" <<EOF
import os, sys
open("$W/argumentos", "w").write("\n".join(sys.argv[1:]))
if os.path.exists("$W/faz.py"): exec(open("$W/faz.py").read())
sys.exit(int(open("$W/saida").read()))
EOF
printf '#!/bin/sh\ncase "$1" in -a) cat "%s/qemus-a" ;; *) cat "%s/qemus" ;; esac\n' "$W" "$W" > "$W/bin/pgrep"
for c in curl docker; do printf '#!/bin/sh\necho %s >> "%s/chamou"\nexit 1\n' "$c" "$W" > "$W/bin/$c"; done
chmod +x "$W"/bin/*
echo 0 > "$W/qemus"; : > "$W/qemus-a"
PATH="$W/bin:$PATH"
# the two images: the published one, named with its sum in the tree, and its serial twin, with the same packages
imagem() { # imagem <file> <packages>
    mkdir -p "$W/i/arch"; printf '%s\n' "$2" > "$W/i/arch/pkglist.x86_64.txt"
    echo "$1" > "$W/i/nome"; (cd "$W/i" && bsdtar --format iso9660 -cf "$1" arch nome)
}
publica="$W/koemaos-2026.01.01-x86_64.iso"; iso="$W/koemaos-serial-2026.01.01-x86_64.iso"
imagem "$publica" "um 0-1"; imagem "$iso" "um 0-1"
somar() { (cd "$W" && sha256sum koemaos-2026.01.01-x86_64.iso) > "$W/raiz/scripts/imagem-publica.sha256"; }
somar

# --- the repository
g() { gpg --batch --quiet --pinentry-mode loopback --passphrase '' "$@" 2>/dev/null; }
g --quick-generate-key ensaio-de-teste ed25519 sign never
R="$W/cache/koema/repo"; X="$R/x86_64"; mkdir -p "$X"
pacote() { # pacote <name> <text>
    mkdir -p "$W/p"; printf 'pkgname = %s\npkgver = 1-1\narch = any\nsize = 1\n' "$1" > "$W/p/.PKGINFO"; echo "$2" > "$W/p/v"
    (cd "$W/p" && bsdtar --zstd -cf "$X/$1-1-1-any.pkg.tar.zst" .PKGINFO v)
    rm -f "$X/$1-1-1-any.pkg.tar.zst.sig"; g --detach-sign "$X/$1-1-1-any.pkg.tar.zst"
}
banco() { (cd "$X" && rm -f koemaos.* && repo-add --sign koemaos.db.tar.gz ./*.pkg.tar.zst) >/dev/null 2>&1; }
pacote um a; pacote dois a; banco
check "the stand-in repository is signed" gpg --verify "$X/koemaos.db.sig" "$X/koemaos.db"

roda() { rc=0; sh "$E" --iso "$iso" "$@" > "$W/out" 2>&1 || rc=$?; }
confere() { rc=0; sh "$E" --conferir > "$W/out" 2>&1 || rc=$?; }
saiu() { [ "$rc" = "$1" ]; }
recusado() { confere; [ "$rc" = 1 ] && grep -q 'Envio recusado' "$W/out" && grep -q 'scripts/ensaio-atualizacao.sh' "$W/out"; }
aprova() { rm -f "$W/faz.py"; echo 0 > "$W/saida"; roda; [ "$rc" = 0 ] && confere && [ "$rc" = 0 ]; }

# --- the record
check "without a record: refused, and the sentence says what to run" recusado
check "an approved rehearsal: exit 0, and the record is accepted" aprova
check "  the record names its format, its result and the image" sh -c "
    grep -qE '^data=[0-9-]{10}T[0-9:]{8}Z\$' '$R.ensaio' && [ \"\$(sed -n 1p '$R.ensaio')\" = formato=1 ] && grep -qx resultado=aprovado '$R.ensaio' &&
    grep -qx 'imagem=koemaos-serial-2026.01.01-x86_64.iso' '$R.ensaio' && grep -qE '^segundos=[0-9]+$' '$R.ensaio'"
check "  and the checksum of the database" grep -qx "$(sha256sum < "$X/koemaos.db" | cut -c1-64)  koemaos.db" "$R.ensaio"
check "  nothing was written in the repository" sh -c "! ls -A '$R' | grep -qvx x86_64"
sleep 1.1 # a signature carries its second
rm "$X/koemaos.db.sig"; g --detach-sign -o "$X/koemaos.db.sig" "$X/koemaos.db"
check "only the database signed again: refused" recusado
check "  (approved again)" aprova
sleep 1.1; banco
check "the whole database made and signed again: refused" recusado
check "  (approved again)" aprova
rm "$X/um-1-1-any.pkg.tar.zst.sig"; sleep 1.1; g --detach-sign "$X/um-1-1-any.pkg.tar.zst"
check "one package signed again, the database as it was: refused" recusado
check "  (approved again)" aprova
printf x >> "$X/um-1-1-any.pkg.tar.zst"
check "one package with other bytes, the database as it was: refused" recusado
pacote um a; banco
check "  (approved again)" aprova
pacote tres a
check "a package more: refused" recusado
rm "$X"/tres-*
check "  and accepted again without it" sh -c "sh '$E' --conferir"
sed -i 's/^resultado=.*/resultado=reprovado/' "$R.ensaio"
check "a record that does not say approved: refused" recusado
check "  (approved again)" aprova
sed -i 's/^formato=.*/formato=2/' "$R.ensaio"
check "a record of another format: refused" recusado
check "  (approved again)" aprova
sed -i '/ koemaos.db.sig$/d' "$R.ensaio"
check "a record with a line missing: refused" recusado

# --- 24 hours, counted from the hour in the record; the hour of now is given, the clock is not touched
check "  (approved again)" aprova
sed -i 's/^data=.*/data=2026-03-10T12:00:00Z/' "$R.ensaio"
as() { rc=0; sh "$E" --conferir "$R" "$1" > "$W/out" 2>&1 || rc=$?; }
as 2026-03-11T11:59:00Z; check "23 h 59 after the rehearsal: accepted" saiu 0
as 2026-03-11T12:01:00Z; check "24 h 01 after it: refused, and the sentence says it expired" sh -c "[ $rc = 1 ] && grep -q 'venceu' '$W/out' && grep -q 'scripts/ensaio-atualizacao.sh' '$W/out'"
as 2026-03-10T11:59:00Z; check "an hour in the future: refused" saiu 1
check "without the hour of now, this machine's clock counts: refused as expired" sh -c "! sh '$E' --conferir '$R' 2> '$W/out' && grep -q venceu '$W/out'"
cp "$R.ensaio" "$W/bom"
sed -i '/^data=/d' "$R.ensaio"; as 2026-03-10T13:00:00Z; check "no hour: refused" saiu 1
for h in '' ontem 2026-13-40T99:00:00Z now; do
    sed "s/^data=.*/data=$h/" "$W/bom" > "$R.ensaio"; as 2026-03-10T13:00:00Z; check "an hour that cannot be read ($h): refused" saiu 1
done
{ cat "$W/bom"; echo data=2026-03-10T12:30:00Z; } > "$R.ensaio"; as 2026-03-10T13:00:00Z; check "two hours in it: refused" saiu 1

# --- exit codes: 0 only when the guest part approved, over a repository that stood still
check "  (approved again)" aprova
echo 1 > "$W/saida"; roda
check "the guest part fails: exit 1" saiu 1
check "  and the earlier approval of the same packages is gone" recusado
aprova || true; echo 3 > "$W/saida"; roda
check "the guest part could not run: exit 3" saiu 3
check "  and nothing is approved" recusado
echo 0 > "$W/saida"; echo 'import signal; os.kill(os.getpid(), signal.SIGKILL)' > "$W/faz.py"; roda
check "the guest part is killed: not 0" sh -c "[ $rc != 0 ]"
check "  and nothing is approved" recusado
echo "open('$X/um-1-1-any.pkg.tar.zst', 'ab').write(b'x')" > "$W/faz.py"; roda
check "the repository changes during the rehearsal: exit 1" saiu 1
check "  and nothing is approved" recusado
rm -f "$W/faz.py"; pacote um a; banco
aprova || true; echo 1 > "$W/qemus"; roda
check "another virtual machine is running: exit 3" saiu 3
check "  and the earlier approval stays" sh -c "sh '$E' --conferir"
echo 0 > "$W/qemus"
mv "$X/koemaos.files.sig" "$W/"; roda
check "a repository without one of its files: exit 2" saiu 2
mv "$W/koemaos.files.sig" "$X/"

# --- a guest of an earlier run, still on: named, and never stopped by this one
echo 1 > "$W/qemus"; echo "4242 qemu-system-x86_64 -pidfile $W/cache/koema/ensaio-atualizacao/volta-x/painel/pid" > "$W/qemus-a"; roda
check "a guest of an earlier run is still on: exit 3, and its process is named" sh -c "[ $rc = 3 ] && grep -q 'volta anterior' '$W/out' && grep -q 4242 '$W/out'"
echo 0 > "$W/qemus"; : > "$W/qemus-a"

# --- the image has to be what the public has, and the installed system has to come from it
aprova || true
roda; check "the serial twin of the published image: accepted" saiu 0
check "  and the guest part gets its sum" grep -qx "$(sha256sum < "$iso" | cut -c1-64)" "$W/argumentos"
imagem "$iso" "um 1-1"; roda
check "a serial image that already has other packages: refused by name" sh -c "[ $rc = 2 ] && grep -q 'koemaos-serial-2026.01.01-x86_64.iso' '$W/out' && grep -q 'mesmos pacotes' '$W/out'"
imagem "$iso" "um 0-1"; imagem "$publica" "um 0-1 outra"; roda
check "a published image with another sum: refused by name" sh -c "[ $rc = 2 ] && grep -q 'koemaos-2026.01.01-x86_64.iso' '$W/out' && grep -q 'imagem-publica.sha256' '$W/out'"
rm "$publica"; roda
check "no published image beside it: refused" saiu 2
imagem "$publica" "um 0-1"; somar
B="$W/cache/koema/ensaio-atualizacao/base-koemaos-serial-2026.01.01-x86_64"; mkdir -p "$B"
sha256sum < "$iso" | cut -c1-64 > "$B/pronta"; roda
check "an installed system made from this image: accepted" saiu 0
: > "$B/pronta"; roda
check "an installed system of unknown origin: refused by name" sh -c "[ $rc = 2 ] && grep -q '$B' '$W/out'"
rm -r "$B"
echo 5 > "$W/saida"; roda
check "nothing of ours changed: exit 5, neither approved nor failed, and nothing is approved" sh -c "[ $rc = 5 ] && grep -q 'NÃO PROVOU NADA' '$W/out' && ! grep -qE 'APROVADO|REPROVADO' '$W/out' && [ ! -e '$R.ensaio' ]"
echo 0 > "$W/saida"

# --- what the guest part wrote that a person has to see without opening the file
veredito() { cat > "$W/faz.py" <<EOF
open(sys.argv[sys.argv.index("--volta") + 1] + "/veredito.txt", "w").write("""$1""")
EOF
}
echo 5 > "$W/saida"; veredito "== painel: 9 s
ok     sessão
FALHOU menu de início na tela
"; roda
check "nothing of ours changed, but there were failures: exit 5, and the screen names them" sh -c "[ $rc = 5 ] && grep -q 'NÃO PROVOU NADA' '$W/out' && grep -q 'FALHOU menu de início na tela' '$W/out' && [ ! -e '$R.ensaio' ]"
veredito "== painel: 9 s
ok     sessão
"; roda
check "  and without failures it speaks of none" sh -c "[ $rc = 5 ] && ! grep -qi 'falh' '$W/out'"
echo 0 > "$W/saida"; veredito "== painel: 9 s
nota   o kernel não mudou: x
== pacman: 9 s
nota   o kernel não mudou: x
"; roda
check "approved without a new kernel: said beside APROVADO, once" sh -c "[ $rc = 0 ] && [ -e '$R.ensaio' ] && grep -A1 APROVADO '$W/out' | grep -q 'o kernel não mudou' && [ \$(grep -c 'kernel não mudou' '$W/out') = 1 ]"
roda --publico
check "  and beside PASSOU" sh -c "[ $rc = 0 ] && grep -A1 PASSOU '$W/out' | grep -q 'o kernel não mudou'"
rm "$W/faz.py"; roda
check "  with a new kernel, nothing is said of it" sh -c "[ $rc = 0 ] && ! grep -q kernel '$W/out'"

# --- the terminal closes, or someone stops it: the guest part is told, and nothing is approved
cat > "$W/faz.py" <<EOF
import signal, time
def fim(*a):
    open("$W/avisado", "w").write("x"); sys.exit(0)
for s in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM): signal.signal(s, fim)
open("$W/pronto", "w").write("x"); time.sleep(20)
EOF
for s in HUP INT TERM; do
    rm -f "$W/pronto" "$W/avisado"
    # through python, because a shell starts what is in the background deaf to INT
    python3 -c 'import os, signal, sys; signal.signal(signal.SIGINT, signal.SIG_DFL); os.execvp("sh", ["sh"] + sys.argv[1:])' "$E" --iso "$iso" > "$W/out" 2>&1 & p=$!
    for _ in $(seq 50); do [ ! -e "$W/pronto" ] || break; sleep 0.1; done
    kill -s "$s" "$p"; rc=0; wait "$p" || rc=$?
    check "$s to the rehearsal: the guest part ends first, exit 3, nothing approved" sh -c "[ -e '$W/avisado' ] && [ $rc = 3 ] && [ ! -e '$R.ensaio' ]"
done
rm "$W/faz.py"

# --- the public repository: the same rehearsal, which approves nothing
rm -f "$R.ensaio"; roda --publico
check "--publico: exit 0 and the guest part is told so" sh -c "[ $rc = 0 ] && grep -qx -- --publico '$W/argumentos'"
check "  and no packages are approved by it" recusado

echo 4 > "$W/saida"; roda --publico
check "  with a suspension in force: exit 4, neither passed nor failed" sh -c "[ $rc = 4 ] && grep -q SUSPENSO '$W/out' && ! grep -qE 'PASSOU|REPROVADO' '$W/out'"
roda
check "  an answer that the candidates never have: exit 1, nothing approved" sh -c "[ $rc = 1 ] && [ ! -e '$R.ensaio' ]"
echo 0 > "$W/saida"

# --- the hooks come from packaging/
check "the list of hooks is read from packaging/" sh -c "[ \"\$(sh '$E' --ganchos)\" = \"\$(printf 'dois dois.hook\num 10-um.hook')\" ]"
mkdir "$W/raiz/packaging/novo"; echo x > "$W/raiz/packaging/novo/00-novo.hook"
check "  a new one shows up by itself" sh -c "sh '$E' --ganchos | grep -qx 'novo 00-novo.hook'"
roda
check "  and the guest part gets the list" grep -qx "novo 00-novo.hook" "$W/argumentos"
rm "$W"/raiz/packaging/*/*.hook; roda
check "no hook found at all: exit 2" saiu 2

echo x > "$W/raiz/packaging/um/10-um.hook"

# --- the whole sending script, from a copy; its bucket file does not exist, so nothing can be sent
export KOEMA_R2_CONF="$W/nao-existe/r2.conf"
mkdir -p "$W/raiz/packaging/koemaos-keyring"; echo ABCDEF > "$W/raiz/packaging/koemaos-keyring/chave-de-assinatura"
echo "real ABCDEF" > "$R/.kind"; cp "$here/publicar-repo.sh" "$W/raiz/scripts/"
envia() { rc=0; sh "$W/raiz/scripts/publicar-repo.sh" --enviar > "$W/out" 2>&1 || rc=$?; }
parou_no_registro() { [ "$rc" = 2 ] && grep -q 'Envio recusado' "$W/out" && ! grep -q 'r2.conf' "$W/out"; }
rm -f "$R.ensaio"; envia
check "--enviar without a record: refused, exit 2" parou_no_registro
aprova || true; envia
check "--enviar with the record of these files: goes past it, and stops at the missing bucket file" \
    sh -c "[ $rc = 2 ] && ! grep -q 'Envio recusado' '$W/out' && grep -q 'no $KOEMA_R2_CONF' '$W/out'"
sed -i "s/^data=.*/data=$(date -u -d '-24 hours -1 minute' +%Y-%m-%dT%H:%M:%SZ)/" "$R.ensaio"; envia
check "--enviar 24 h 01 after the rehearsal: refused as expired, exit 2" sh -c "[ $rc = 2 ] && grep -q venceu '$W/out' && ! grep -q r2.conf '$W/out'"
sed -i "s/^data=.*/data=$(date -u -d '-23 hours -59 minutes' +%Y-%m-%dT%H:%M:%SZ)/" "$R.ensaio"; envia
check "--enviar 23 h 59 after it: goes past it" grep -q "no $KOEMA_R2_CONF" "$W/out"
sleep 1.1; banco; envia
check "--enviar after signing again: refused" parou_no_registro
check "and nothing was sent: neither curl nor docker was ever called" test ! -e "$W/chamou"

# --- where it asks, read in the file
P="$here/publicar-repo.sh"
linha() { grep -nF -- "$1" "$P" | head -n 1 | cut -d: -f1; }
check "publicar-repo.sh --enviar asks for the record, and stops without it" \
    grep -qxF '[ -z "$enviar" ] || sh "$repo_root/scripts/ensaio-atualizacao.sh" --conferir "$repo" || exit 2' "$P"
{ echo "enviar=1 repo_root='$W/raiz' repo='$R'"; grep -F -- '--conferir "$repo"' "$P" | head -n 1; echo 'echo segue'; } > "$W/linha.sh"
rm -f "$R.ensaio"; rc=0; sh "$W/linha.sh" > "$W/out" 2>&1 || rc=$?
check "  that line, run by itself without a record: exit 2 and the sentence" sh -c "[ $rc = 2 ] && grep -q 'Envio recusado' '$W/out' && ! grep -q segue '$W/out'"
check "  before it reads the bucket's key" sh -c "[ '$(linha '--conferir "$repo"')' -lt '$(linha 'conf=${KOEMA_R2_CONF')' ]"

check "  (approved again)" aprova
rc=0; sh "$W/linha.sh" > "$W/out" 2>&1 || rc=$?
check "  and with the record it lets the sending go on" sh -c "[ $rc = 0 ] && grep -qx segue '$W/out'"

check "  it asks again before the database goes" sh -c "[ \$(grep -cF -- '--conferir \"\$repo\"' '$P') = 2 ] && [ \$(grep -nF -- '--conferir \"\$repo\"' '$P' | tail -n 1 | cut -d: -f1) -gt \$(grep -nF 'PARAR_ANTES_DO_BANCO:-' '$P' | cut -d: -f1) ] && [ \$(grep -nF -- '--conferir \"\$repo\"' '$P' | tail -n 1 | cut -d: -f1) -lt \$(grep -nF 'for f in \$dbs; do put' '$P' | cut -d: -f1) ]"

echo "== $ok ok, $failed failed"
[ "$failed" = 0 ]
