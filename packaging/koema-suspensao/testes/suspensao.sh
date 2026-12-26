#!/bin/bash
# The suspension of the updates, from the published file to the transaction held back: the package's own scripts, with a
# folder standing in for /var/lib, a server on 127.0.0.1 and throwaway keys. `systemctl` is a stand-in too.
set -eu
. "$(dirname "$0")/comum.sh"
pacote=$(cd "$aqui/.." && pwd)
lib=$t/lib; e=$t/estado; www=$t/www; chaveiro=$t/kr/koemaos.gpg
mkdir -p "$t/bin" "$lib" "$e" "$www" "$t/kr" "$t/fora"

# the package's scripts, with the stand-ins before /usr/bin
apontar() {
    for s in decide buscar formato hora pedir; do
        sed "s|^PATH=/usr/bin;|PATH=$t/bin:/usr/bin;|" "$pacote/$s" > "$lib/$s"; chmod 755 "$lib/$s"
    done
    grep -qF "PATH=$t/bin:" "$lib/decide" && grep -qF "PATH=$t/bin:" "$lib/buscar" && grep -qF "PATH=$t/bin:" "$lib/hora" && grep -qF "PATH=$t/bin:" "$lib/pedir" || fail "the scripts do not set their PATH"
    # in a chroot `decide` runs `buscar` with its defaults: never the project's real address from here
    sed -i -e "s|\${2:-https://repo.koemaos.com.br/estado/atualizacoes}|\$(cat '$t/endereco')|" \
        -e "s|\${3:-/usr/share/pacman/keyrings/koemaos.gpg}|'$chaveiro'|" "$lib/buscar"
    sed -i "s|/var/lib/koema-suspensao/estado|$e/estado|" "$lib/hora"; grep -qF "$e/estado" "$lib/hora" || fail "hora reads another file"
    ! grep -q 'https:\|/usr/share' "$lib/buscar" || fail "buscar still points at the real address or keyring"
}
apontar
printf '#!/bin/sh\necho "$*" >> "%s/systemctl"\n[ ! -e "%s/preso" ] || exec sleep 30\nexec "%s/buscar" "%s" "$(cat "%s/endereco")" "%s"\n' \
    "$t" "$t" "$lib" "$e" "$t" "$chaveiro" > "$t/bin/systemctl"
chmod +x "$t/bin/systemctl"
# deteccao <exit code>: what systemd-detect-virt --chroot says; 0 is a chroot
deteccao() { printf '#!/bin/sh\n[ "$*" = "--quiet --chroot" ] || exit 9\nexit %s\n' "$1" > "$t/bin/systemd-detect-virt"; chmod +x "$t/bin/systemd-detect-virt"; }
deteccao 1

chave projeto; chave outra; chave emergencia
# two blocks, one after the other, as the keyring the system has
cat "$t/chaves/projeto/publica" "$t/chaves/emergencia/publica" > "$chaveiro"; cp "$chaveiro" "$t/chaveiro"
: > "$t/kr/koemaos-revoked"
gpg --homedir "$t/chaves/projeto" --batch --export > "$t/aberto" 2> /dev/null
servir "$www"; echo "$url/atualizacoes" > "$t/endereco"

ha() { date -u -d "$1" +%Y-%m-%dT%H:%M:%SZ; }
# suspenso <signed at> <until> / liberado <signed at>: publishes a file, signed by the project ($quem signs)
quem=projeto
suspenso() {
    printf '%s\n' formato=1 estado=suspenso "assinado=$(ha "$1")" "vale-ate=$(ha "$2")" \
        'motivo.pt-br=Uma atualização pode impedir o início.' 'motivo.en=An update may stop the start.' \
        'motivo.es=Una actualización puede impedir el inicio.' > "$www/atualizacoes"
    assinar "$quem" "$www/atualizacoes"
}
liberado() { printf '%s\n' formato=1 estado=liberado "assinado=$(ha "$1")" > "$www/atualizacoes"; assinar "$quem" "$www/atualizacoes"; }
# muda <sed expression>: changes the published file and signs it again: only the format is wrong
muda() { LC_ALL=C sed -i "$1" "$www/atualizacoes"; assinar "$quem" "$www/atualizacoes"; }
nova() { rm -rf "${e:?}"; mkdir "$e"; }
# decide: runs the package's `decide`; $codigo is how it ended
decide() { codigo=0; "$lib/decide" "$e" > "$t/disse" 2>&1 || codigo=$?; }
barra() { decide; [ "$codigo" = 75 ] || fail "$1: not held back (ended with $codigo): $(cat "$t/disse")"; }
passa() {
    decide
    [ "$codigo" = 0 ] || fail "$1: ended with $codigo, not 0"
    [ ! -s "$t/disse" ] || fail "$1: said $(cat "$t/disse")"
    [ ! -e "$e/barrado" ] || fail "$1: barrado was touched"
}
# the hook's own line, with the package's folder at the stand-in's
linha=$(sed -n 's/^Exec = //p' "$pacote/00-koema-suspensao.hook" | sed "s|/usr/lib/koema-suspensao/decide|$lib/decide $e|")
gancho() { codigo=0; eval "$linha" > "$t/disse" 2>&1 || codigo=$?; }

# --- a suspension in force
nova; suspenso '-1 hour' '+6 days'; barra "a valid suspension"
[ -e "$e/barrado" ] || fail "barrado was not touched"
cat > "$t/espera" <<'FIM'

Atualizações do sistema suspensas por enquanto

Para proteger o seu computador, o KoemaOS suspendeu as atualizações do sistema.
Motivo: Uma atualização pode impedir o início.

Já estamos resolvendo. Assim que estiver resolvido, as atualizações serão liberadas e você receberá um aviso. Enquanto isso, pode continuar usando o computador normalmente.

Nada foi alterado no sistema.

FIM
cmp "$t/espera" "$t/disse" || fail "the Portuguese sentences are not the approved ones"
[ "$(cat "$t/systemctl")" = '--no-ask-password start koema-suspensao-buscar.service' ] || fail "the fetch was not asked of systemd: $(cat "$t/systemctl")"
for f in atualizacoes estado; do cmp "$www/atualizacoes" "$e/$f" || fail "$f is not the published file"; done
cmp "$www/atualizacoes.sig" "$e/atualizacoes.sig" || fail "the signature was not kept"
[ "$(stat -Lc %a "$e/estado")" = 644 ] && [ "$(stat -Lc %a "$e/atual")" = 755 ] || fail "estado cannot be read by everybody"
[ "$(ls -A "$e" | sed 's/^\.par\..*/.par/' | LC_ALL=C sort | tr '\n' ' ')" = '.par atual atualizacoes atualizacoes.sig barrado estado ' ] || fail "something else was left in the folder: $(ls -A "$e")"
# a fetch taken over could leave a link there: the hook has no walls, and would make the file it points to
rm "$e/barrado"; ln -s "$t/alheio" "$e/barrado"; barra "a link in the place of barrado"
[ ! -e "$t/alheio" ] || fail "the hook made a file out of its folder"
rm "$e/barrado"; barra "the link is gone"; [ -f "$e/barrado" ] || fail "barrado did not come back"
cat > "$t/espera" <<'FIM'

Actualizaciones del sistema suspendidas por ahora

Para proteger tu equipo, KoemaOS suspendió las actualizaciones del sistema.
Motivo: Una actualización puede impedir el inicio.

Ya lo estamos resolviendo. En cuanto esté resuelto, las actualizaciones se liberarán y recibirás un aviso. Mientras tanto, puedes seguir usando el equipo normalmente.

No se cambió nada en el sistema.

FIM
LANG=es_ES.UTF-8 barra Spanish; cmp "$t/espera" "$t/disse" || fail "the Spanish sentences are not the approved ones"
cat > "$t/espera" <<'FIM'

System updates suspended for now

To protect your computer, KoemaOS has suspended system updates.
Reason: An update may stop the start.

We are already working on it. As soon as it is resolved, updates will be released and you will get a notice. Meanwhile, you can keep using your computer as usual.

Nothing was changed on the system.

FIM
LANG=en_US.UTF-8 barra English; cmp "$t/espera" "$t/disse" || fail "the English sentences are not the approved ones"
for outra in de_DE.UTF-8 fr_FR.UTF-8 C; do LANG=$outra barra "a language that is none of the three ($outra)"; cmp "$t/espera" "$t/disse" || fail "LANG='$outra' does not get English"; done
gancho; [ "$codigo" = 1 ] || fail "the hook's line ended with $codigo during a suspension"
# the request: the two files, and nothing of the machine
sed -e '/^  host: 127/d' -e 's/^  user-[a-z]*:/  name:/' "$t/pedidos" | sort -u > "$t/pedido"
printf '%s\n' '  accept: */*' '  name: KoemaOS' 'GET /atualizacoes' 'GET /atualizacoes.sig' | sort | cmp - "$t/pedido" || fail "the request: $(cat "$t/pedido")"

# --- a release, and no going back to an older file
cp "$www/atualizacoes" "$t/velho"; cp "$www/atualizacoes.sig" "$t/velho.sig"
mv "$e/barrado" "$t/fora"; liberado '-10 minutes'; passa "a release"
cmp "$www/atualizacoes" "$e/estado" || fail "the release was not kept"
cp "$t/velho" "$www/atualizacoes"; cp "$t/velho.sig" "$www/atualizacoes.sig"
passa "the older suspension served again after the release"
grep -q estado=liberado "$e/estado" || fail "an older file replaced the kept one"

# --- the pair changes in one step
for f in estado atualizacoes atualizacoes.sig; do
    case "$(readlink "$e/$f")" in atual/atualizacoes | atual/atualizacoes.sig) ;; *) fail "$f does not go through the one link" ;; esac
done
# read without a pause while two suspensions take turns: there is always one in force, and a file with its signature
nova; suspenso '-50 minutes' '+6 days'; "$lib/buscar" "$e"; : > "$t/lendo"
( n=0
  . "$lib/formato"
  while [ -e "$t/lendo" ]; do
      em_vigor "$(cat "$e/estado")" || { echo "no suspension in force"; break; }
      d=$(readlink "$e/atual"); gpgv --homedir "$t/kr" --keyring "$t/aberto" "$e/$d/atualizacoes.sig" "$e/$d/atualizacoes" 2> /dev/null || [ ! -e "$e/$d" ] || { echo "a file without its signature"; break; }
      n=$((n + 1))
  done; echo "$n" > "$t/leituras" ) > "$t/leitor" 2>&1 &
leitor=$!
for m in $(seq 40 -1 26); do suspenso "-$m minutes" '+6 days'; "$lib/buscar" "$e"; cmp -s "$www/atualizacoes" "$e/estado" || fail "swap $m did not happen"; done
rm "${t:?}/lendo"; wait "$leitor"
[ ! -s "$t/leitor" ] || fail "read during the swaps: $(cat "$t/leitor")"
[ "$(cat "$t/leituras")" -ge 15 ] || fail "only $(cat "$t/leituras") reads during the swaps"
# killed at the last moment before the change: what was kept stays whole, and the next fetch mends it
cp "$e/estado" "$t/antes"; suspenso '-20 minutes' '+6 days'
sed 's/&& mv -fT /\&\& kill -9 $$ \&\& mv -fT /' "$lib/buscar" > "$lib/morre"; ! cmp -s "$lib/morre" "$lib/buscar" || fail "the kill was not put in"
( sh "$lib/morre" "$e" || : ) > /dev/null 2>&1
cmp "$t/antes" "$e/estado" || fail "a fetch killed before the change touched what was kept"
"$lib/buscar" "$e"; cmp "$www/atualizacoes" "$e/estado" || fail "the fetch after a killed one did not mend it"
[ "$(ls -d "$e"/.par.* | wc -l)" -le 2 ] || fail "killed fetches pile up"

# --- in doubt, the update passes: one case each, from a machine that has nothing kept
nova; suspenso '-1 hour' '+6 days'
certo=$(cat "$t/endereco"); sem_rede=http://127.0.0.1:1/atualizacoes
echo "$sem_rede" > "$t/endereco"; passa "no network"; echo "$certo" > "$t/endereco"
mv "$www/atualizacoes.sig" "$t/guarda.sig"; passa "no signature"; mv "$t/guarda.sig" "$www/atualizacoes.sig"
sed -i 's/impedir/estragar/' "$www/atualizacoes"; passa "a signature that is not of this file"
quem=outra; suspenso '-1 hour' '+6 days'; passa "the signature of another key"
quem=projeto; suspenso '-1 hour' '+6 days'
cp "$www/atualizacoes.sig" "$t/a.sig"; cat "$t/a.sig" >> "$www/atualizacoes.sig"; passa "two signatures"
# a message signed with its text inside, by the project itself, in the place of the detached signature: of this very file
# and of another one (what whoever holds something the project once signed could try)
suspenso '-1 hour' '+6 days'; echo 'signed once, for another thing' > "$t/outro"
for d in "$www/atualizacoes" "$t/outro"; do
    for como in --sign --clearsign '--sign --armor' '--sign --compress-algo none'; do
        # shellcheck disable=SC2086
        g projeto --passphrase '' --yes --local-user "$(cat "$t/chaves/projeto/sub")!" $como -o "$www/atualizacoes.sig" "$d" || fail "could not make the message ($como)"
        nova; passa "a message with its text inside ($como of ${d##*/})"; [ ! -e "$e/estado" ] || fail "a message with its text inside was kept"
    done
done
assinar projeto "$www/atualizacoes"; barra "the same file with its detached signature"; nova
errado() { nova; suspenso '-1 hour' '+6 days'; muda "$2"; passa "$1"; [ ! -e "$e/estado" ] || fail "$1: it was kept"; }
errado "an unknown format" 's/^formato=1/formato=2/'
errado "an unknown state" 's/^estado=.*/estado=parado/'
errado "an unknown key" '$a outra=1'
errado "a repeated key" '$a estado=suspenso'
errado "a missing reason" '/^motivo.es/d'
errado "an empty reason" 's/^motivo.es=.*/motivo.es=/'
errado "a missing date" '/^vale-ate/d'
errado "an unreadable date" 's/^vale-ate=.*/vale-ate=amanhã/'
errado "a date in another form" 's/^vale-ate=.*/vale-ate=tomorrow/'
errado "a date that does not exist" 's/^assinado=.*/assinado=2026-02-31T00:00:00Z/'
errado "a control character" 's/^motivo.en=.*/motivo.en=a\x1b[2Jb/'
errado "a character of more than one byte that controls" 's/^motivo.en=.*/motivo.en=a\xc2\x9bb/'
errado "a zero byte" 's/^motivo.en=.*/motivo.en=a\x00b/'
errado "a letter that turns the direction" 's/^motivo.en=.*/motivo.en=a\xe2\x80\xaeb/'
errado "a mark that turns the direction" 's/^motivo.en=.*/motivo.en=a\xe2\x80\x8fb/'
errado "bytes that are not UTF-8" 's/^motivo.en=.*/motivo.en=a\xff/'
nova; : > "$www/atualizacoes"; assinar projeto "$www/atualizacoes"; passa "an empty file"
nova; suspenso '-1 hour' '+8 days'; passa "more than seven days after the signing"
nova; suspenso '-8 days' '-1 day - 1 hour'; passa "a clock past the end"
nova; suspenso '+3 days' '+5 days'; passa "signed in the future"
[ ! -e "$e/estado" ] || fail "a file signed in the future was kept: no later one would get in"
# --- the bad server. Nine thousand empty lines at the end: only the size is wrong
modo() { echo "$*" > "$t/pedidos.modo"; }
nova; suspenso '-1 hour' '+6 days'; head -c 9000 /dev/zero | tr '\0' '\n' >> "$www/atualizacoes"; assinar projeto "$www/atualizacoes"
( . "$lib/formato"; em_vigor "$(cat "$www/atualizacoes")" ) || fail "the long file is wrong in more than its size: the test tests nothing"
passa "more than 8 KB"; [ ! -e "$e/estado" ] || fail "more than 8 KB was kept"
modo sem-tamanho; nova; passa "more than 8 KB, and the server does not say so"; [ ! -e "$e/estado" ] || fail "more than 8 KB was kept"
nova; suspenso '-1 hour' '+6 days'; barra "a server that does not say the size"
modo desvia; mkdir "$www/desvio"; cp "$www"/atualizacoes* "$www/desvio"
nova; passa "a redirect"; ! grep -q 'GET /desvio' "$t/pedidos" || fail "a redirect was followed"
modo; nova; printf 'header = "X-Quem: maria"\nlocation\n' > "$HOME/.curlrc"; barra "with a .curlrc"; rm "${HOME:?}/.curlrc"
! grep -qi 'x-quem' "$t/pedidos" || fail "the .curlrc was read"
# a byte a second: the request has an end of its own (shortened here), and what was kept stays
nova; "$lib/buscar" "$e"; cp "$e/estado" "$t/antes"; liberado '-1 minute'; modo lento
sed 's/--max-time 20/--max-time 2/' "$lib/buscar" > "$lib/apressado"; ! cmp -s "$lib/buscar" "$lib/apressado" || fail "the time limit was not found"
inicio=$(date +%s); sh "$lib/apressado" "$e" 2> /dev/null; levou=$(($(date +%s) - inicio))
[ "$levou" -le 6 ] || fail "a slow body held the fetch for $levou s"
cmp "$t/antes" "$e/estado" || fail "a slow body changed what was kept"
inicio=$(date +%s); barra "a slow body, a kept suspension"; levou=$(($(date +%s) - inicio)); [ "$levou" -le 7 ] || fail "a slow body held the update for $levou s"
modo; sleep 1

# the end also falls on what was kept: the network has nothing to say here
nova; suspenso '-2 days' '+3 seconds'; barra "seconds before the end"
mv "$e/barrado" "$t/fora"; echo "$sem_rede" > "$t/endereco"; sleep 4; passa "the kept suspension, after the end"
echo "$certo" > "$t/endereco"

# --- the keys: the emergency one of the project counts, a revoked one never
nova; quem=emergencia; suspenso '-1 hour' '+6 days'; barra "the second key of the keyring"; quem=projeto
suspenso '-1 hour' '+6 days'
nova; cat "$t/chaves/projeto/sub" > "$t/kr/koemaos-revoked"; passa "the subkey in the list of the revoked"
cat "$t/chaves/projeto/primaria" > "$t/kr/koemaos-revoked"; passa "the primary in the list of the revoked"
: > "$t/kr/koemaos-revoked"
primaria=$(cat "$t/chaves/projeto/primaria")
# in a copy: the project's own goes on signing
mkdir -m 700 "$t/chaves/copia"; cp -r "$t/chaves/projeto"/{private-keys-v1.d,pubring.kbx,trustdb.gpg} "$t/chaves/copia"
printf '%s\n' 'key 1' revkey y 1 '' y save | gpg --homedir "$t/chaves/copia" --no-tty --command-fd 0 \
    --pinentry-mode loopback --passphrase '' --edit-key "$primaria" >> "$t/gpg.log" 2>&1
g copia --with-colons --list-keys | grep -q '^sub:r' || fail "the test did not revoke the subkey"
g copia --armor --export > "$chaveiro"; passa "a revoked subkey"
g outra --import "$t/chaves/projeto/publica"
sed 's/^:---/---/' "$t/chaves/projeto/openpgp-revocs.d/$primaria.rev" > "$t/rev"; g outra --import "$t/rev"
g outra --with-colons --list-keys "$primaria" | grep -q '^pub:r' || fail "the test did not revoke the primary"
g outra --armor --export "$primaria" > "$chaveiro"; passa "a revoked primary"
cp "$t/chaveiro" "$chaveiro"; barra "the same file with the key as it was"
mv "$chaveiro" "$t/fora"; nova; passa "no keyring"; cp "$t/chaveiro" "$chaveiro"

# --- an expired subkey: made, and used, in the days it was good
mkdir -m 700 "$t/chaves/vencida"; ontem=$(date -u -d '-40 days' +%Y%m%dT%H%M%S)
v() { g vencida --passphrase '' "$@"; }
v --faked-system-time "$ontem" --quick-generate-key "vencida <vencida@$dominio>" ed25519 cert never
primaria=$(g vencida --with-colons --list-keys | awk -F: '/^fpr/ { print $10; exit }'); echo "$primaria" > "$t/chaves/vencida/primaria"
for prazo in 10d 2y; do
    v --faked-system-time "$ontem" --quick-add-key "$primaria" ed25519 sign "$prazo"
    g vencida --with-colons --list-keys | awk -F: '$1 == "sub" { s = 1 } s && $1 == "fpr" { u = $10 } END { print u }' > "$t/chaves/vencida/sub-$prazo"
done
g vencida --armor --export > "$chaveiro"
g vencida --with-colons --list-keys | grep -q '^sub:e' || fail "the test has no expired subkey"
nova; suspenso '-1 hour' '+6 days'
v --faked-system-time "$(date -u -d '-35 days' +%Y%m%dT%H%M%S)" --yes --local-user "$(cat "$t/chaves/vencida/sub-10d")!" --detach-sign -o "$www/atualizacoes.sig" "$www/atualizacoes" || fail "could not sign with the subkey that expired"
passa "an expired subkey"
# more than one subkey: a good one beside it counts
v --yes --local-user "$(cat "$t/chaves/vencida/sub-2y")!" --detach-sign -o "$www/atualizacoes.sig" "$www/atualizacoes" || fail "could not sign with the second subkey"
barra "the second subkey of the same key"
cp "$t/chaveiro" "$chaveiro"; nova; suspenso '-1 hour' '+6 days'; barra "the project's own key again"

# --- the fetch does not answer: five seconds, and what is kept decides
nova; "$lib/buscar" "$e" "$certo" "$chaveiro"; : > "$t/preso"
inicio=$(date +%s); barra "a fetch that hangs"; levou=$(($(date +%s) - inicio)); mv "$t/preso" "$t/fora"
[ "$levou" -ge 4 ] && [ "$levou" -le 9 ] || fail "a fetch that hangs took $levou s"
mv "$t/bin/systemctl" "$t/fora"; printf '#!/bin/sh\nexit 1\n' > "$t/bin/systemctl"; chmod +x "$t/bin/systemctl"
barra "systemd refuses the fetch, a kept suspension"
nova; passa "systemd refuses the fetch, nothing kept"; mv -f "$t/fora/systemctl" "$t/bin/systemctl"

# systemctl that ends well without doing anything, as in a chroot: what is kept decides, both ways
mv "$t/bin/systemctl" "$t/fora"; printf '#!/bin/sh\nexit 0\n' > "$t/bin/systemctl"; chmod +x "$t/bin/systemctl"
nova; suspenso '-1 hour' '+6 days'; passa "systemctl does nothing, nothing kept"
"$lib/buscar" "$e"; barra "systemctl does nothing, a kept suspension"
# a detector that is missing or fails is not a chroot
liberado '-10 minutes'
for c in 1 127; do deteccao "$c"; barra "not a chroot ($c): no fetch of our own"; done
rm "${t:?}/bin/systemd-detect-virt"; sed -i "s|systemd-detect-virt|$t/bin/systemd-detect-virt|" "$lib/decide"; barra "no detector"; apontar
# --- the repair from the live image: `decide` fetches by itself
deteccao 0; suspenso '-30 minutes' '+6 days'; barra "a chroot, a suspension in force"
mv "$e/barrado" "$t/fora"; echo "$sem_rede" > "$t/endereco"; barra "a chroot without a network, a kept suspension"
mv "$e/barrado" "$t/fora"; echo "$certo" > "$t/endereco"; liberado '-5 minutes'; passa "a chroot, the release"
nova; suspenso '-1 hour' '+6 days'; "$lib/buscar" "$e"; mv "$lib/buscar" "$t/fora/buscar"; printf '#!/bin/sh\nexec sleep 30\n' > "$lib/buscar"; chmod +x "$lib/buscar"
inicio=$(date +%s); barra "a chroot, a fetch that hangs"; levou=$(($(date +%s) - inicio)); [ "$levou" -le 9 ] || fail "a fetch that hangs in a chroot took $levou s"
apontar; deteccao 1; mv -f "$t/fora/systemctl" "$t/bin/systemctl"

# --- what is kept is looked at again, without `buscar`: it was right when it came in, and the clock may have changed
echo "$sem_rede" > "$t/endereco"
# guardado <text>: a machine that has this text kept, as the package keeps it
guardado() { nova; mkdir "$e/.par.a"; printf '%s\n' "$1" > "$e/.par.a/atualizacoes"; ln -s .par.a "$e/atual"; ln -s atual/atualizacoes "$e/estado"; }
texto() { suspenso "$1" "$2"; cat "$www/atualizacoes"; }
bom=$(texto '-1 hour' '+6 days'); guardado "$bom"; barra "a good text, kept"
guardado "$(texto '+3 days' '+5 days')"; passa "kept, signed in the future: the clock went back"
guardado "$(texto '+3 years' '+3 years + 6 days')"; passa "kept, signed years ahead: the clock lost its battery"
guardado "$(texto '-6 days' '-1 minute')"; passa "kept, past its end"
guardado "$(texto '-1 hour' '+8 days')"; passa "kept, more than seven days"
guardado ''; passa "kept, empty"
guardado "$(printf '%s\n' "$bom" | head -n 4)"; passa "kept, cut at a line"
guardado "${bom%????????}"$'\xc3'; passa "kept, cut in the middle of a letter"
guardado "$(printf '%s\n' "$bom" | sed 's/^formato=1/formato=2/')"; passa "kept, of another format"
guardado "$bom"$'\noutra=1'; passa "kept, with an unknown key"
guardado "$(head -c 300000 /dev/zero | tr '\0' x)"; passa "kept, huge"
nova; mkdir "$e/.par.a"; ln -s .par.a "$e/atual"; ln -s atual/atualizacoes "$e/estado"; head -c 4000 /dev/urandom > "$e/.par.a/atualizacoes"; passa "kept, strange bytes"
guardado "$bom"; chmod 000 "$e/.par.a/atualizacoes"; passa "kept, unreadable"
guardado "$bom"; rm "${e:?}/atual"; ln -s .par.nada "$e/atual"; passa "kept, a link that leads nowhere"
nova; suspenso '-1 hour' '+6 days'; echo "$certo" > "$t/endereco"

# --- our own fault: the hook's line, with a script that is not as it should be
barra "before the faults"
for falta in decide formato; do
    mv "$lib/$falta" "$t/fora"; gancho; [ "$codigo" = 0 ] || fail "$falta missing: the hook ended with $codigo"; apontar
    echo 'if then (' >> "$lib/$falta"; gancho; [ "$codigo" = 0 ] || [ "$falta" = decide ] || fail "$falta with a syntax error: the hook ended with $codigo"; apontar
done
sed -i '2i if then (' "$lib/decide"; gancho; [ "$codigo" = 0 ] || fail "decide with a syntax error: the hook ended with $codigo"; apontar
chmod 644 "$lib/decide"; gancho; [ "$codigo" = 0 ] || fail "decide not executable: the hook ended with $codigo"; apontar
for fim in 'exit 1' 'exit 2' 'exit 127' 'kill -9 $$'; do
    printf '#!/bin/sh\n%s\n' "$fim" > "$lib/decide"; gancho; [ "$codigo" = 0 ] || fail "decide with $fim: the hook ended with $codigo"
done
apontar; gancho; [ "$codigo" = 1 ] || fail "after the faults, the suspension holds no more"

# --- the timers: whoever starts `buscar`, it goes to the network. systemd may say the hourly timer started it when it did not
pedidos() { grep -c '^GET' "$t/pedidos" || :; }
for guarda in nada liberado; do
    nova; [ "$guarda" = nada ] || { liberado '-2 hours'; "$lib/buscar" "$e"; }
    suspenso '-1 hour' '+6 days'; : > "$t/pedidos"; TRIGGER_UNIT=koema-suspensao-hora.timer "$lib/buscar" "$e" "$certo" "$chaveiro"
    [ "$(pedidos)" = 2 ] && grep -q estado=suspenso "$e/estado" || fail "after the hourly timer, with $guarda kept, the fetch asked $(pedidos) times and the suspension did not come"
done
# the hourly service: asks for the fetch, without waiting for it, only during a suspension
hora() { : > "$t/systemctl"; "$lib/hora" || fail "hora ended with $?"; }
hora; [ "$(cat "$t/systemctl")" = '--no-block start koema-suspensao-buscar.service' ] || fail "during a suspension hora asked for: $(cat "$t/systemctl")"
liberado '-1 minute'; hora; grep -q estado=liberado "$e/estado" || fail "the hourly fetch did not bring the release"
hora; [ ! -s "$t/systemctl" ] || fail "hora asked for a fetch after the release"
nova; hora; [ ! -s "$t/systemctl" ] || fail "hora asked for a fetch with nothing kept"
guardado "$(texto '-6 days' '-1 minute')"; hora; [ ! -s "$t/systemctl" ] || fail "hora asked for a fetch after the end of the suspension"

# --- the request of a session: always the same, whatever comes with it, and with an end
: > "$t/systemctl"; "$lib/pedir" --job-mode=flush stop outra.service || fail "pedir ended with $?"
[ "$(cat "$t/systemctl")" = '--no-ask-password start koema-suspensao-buscar.service' ] || fail "pedir asked for: $(cat "$t/systemctl")"
: > "$t/preso"; inicio=$(date +%s); "$lib/pedir" || :; levou=$(($(date +%s) - inicio)); mv "$t/preso" "$t/fora"
[ "$levou" -ge 4 ] && [ "$levou" -le 7 ] || fail "a fetch that hangs held pedir for $levou s"

# --- nothing outside the folder: not even gpg in the home
[ -z "$(ls -A "$HOME")" ] || fail "something was written in the home: $(ls -A "$HOME")"

echo "suspensao: ok"
