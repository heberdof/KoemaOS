#!/bin/sh
# Usage: scripts/testes/publicar-iso.sh
# Runs scripts/publicar-iso.sh whole, without a network: a stand-in for curl keeps the bucket in a throwaway folder,
# and the key is made up. What is tried: an image goes out only after the repository it was made from, and the last
# line says what comes next.
# Needs bsdtar, vercmp (pacman).
set -eu
here=$(cd "$(dirname "$0")/.." && pwd -P)
W=$(mktemp -d); trap 'rm -rf "$W"' EXIT
ok=0; failed=0
check() { d=$1; shift; if "$@" >/dev/null 2>&1; then ok=$((ok + 1)); echo "ok   $d"; else failed=$((failed + 1)); echo "FAIL $d"; fi; }

mkdir -p "$W/raiz/scripts" "$W/bin" "$W/no-ar/iso" "$W/no-ar/x86_64"
cp "$here/publicar-iso.sh" "$W/raiz/scripts/"
cat > "$W/bin/curl" <<EOF
#!/bin/sh
# only what publicar-iso.sh asks for: list, send, size, read
eval "url=\\\${\$#}"; envia=; cabeca=
while [ \$# -gt 0 ]; do case "\$1" in -T) envia=\$2; shift ;; -sSI) cabeca=1 ;; esac; shift; done
case "\$url" in
    *'?list-type=2'*) for f in "$W"/no-ar/iso/*; do echo "<Key>iso/\${f##*/}</Key>"; done; exit 0 ;;
    https://bucket.invalid/b/*) f="$W/no-ar/\${url#https://bucket.invalid/b/}" ;;
    https://publico.invalid/*) f="$W/no-ar/\${url#https://publico.invalid/}" ;;
    *) echo "unexpected: \$url" >> "$W/estranho"; exit 1 ;;
esac
if [ -n "\$envia" ]; then cp "\$envia" "\$f"; exit; fi
[ -f "\$f" ] || exit 22
if [ -n "\$cabeca" ]; then echo "Content-Length: \$(stat -c %s "\$f")"; else cat "\$f"; fi
EOF
chmod +x "$W/bin/curl"
printf 'bucket=b\nchave=inventada\nsegredo=inventado\nendpoint=https://bucket.invalid\npublico=https://publico.invalid\n' > "$W/r2.conf"; chmod 600 "$W/r2.conf"
I="$W/koemaos-2026.01.02-x86_64.iso"
imagem() { # imagem <package list>
    mkdir -p "$W/i/arch"; printf '%b' "$1" > "$W/i/arch/pkglist.x86_64.txt"; (cd "$W/i" && bsdtar --format iso9660 -cf "$I" arch)
    (cd "$W" && sha256sum "${I##*/}" > "$I.sha256"); echo assinatura > "$I.sig"
}
no_ar() { # no_ar <name-version-release>...: the database of the public repository
    rm -rf "$W/b"; mkdir "$W/b"; for p in "$@"; do mkdir "$W/b/$p"; echo x > "$W/b/$p/desc"; done
    (cd "$W/b" && bsdtar -czf "$W/no-ar/x86_64/koemaos.db" ./* 2>/dev/null || bsdtar -czf "$W/no-ar/x86_64/koemaos.db" -T /dev/null)
}
envia() { rm -f "$W"/no-ar/iso/*; rc=0; PATH="$W/bin:$PATH" KOEMA_R2_CONF="$W/r2.conf" sh "$W/raiz/scripts/publicar-iso.sh" "$I" "$@" > "$W/out" 2>&1 || rc=$?; }
nada_enviado() { [ -z "$(ls "$W/no-ar/iso")" ]; }
recusada() { [ "$rc" = 2 ] && nada_enviado && grep -q 'Imagem recusada' "$W/out" && grep -q "$1" "$W/out" && grep -q 'publicar-repo.sh' "$W/out"; }

imagem 'bash 5.3-1\nkoema-hw r10.a-1\nkoemaos 0.2-1\nlinux 9.9-1\n'
no_ar koema-hw-r9.b-1 koemaos-0.2-1; envia --enviar
check "the public repository is older than the image: refused by name, nothing sent" recusada 'koema-hw r10.a-1'
check "  and only what is newer is named" sh -c "! grep -qE 'koemaos 0.2|linux|bash' '$W/out'"
envia
check "  the look before sending refuses it too" recusada 'koema-hw r10.a-1'
no_ar koemaos-0.2-1; envia --enviar
check "a package of ours that the public repository does not have: refused" recusada 'koema-hw r10.a-1'
rm "$W/no-ar/x86_64/koemaos.db"; envia --enviar
check "the public repository could not be read: not sent" sh -c "[ $rc = 2 ] && [ -z \"\$(ls '$W/no-ar/iso')\" ]"
no_ar koema-hw-r11.c-1 koemaos-0.2-1; envia --enviar
check "the public repository is newer than the image: sent" test "$rc" = 0
no_ar koema-hw-r10.a-1 koemaos-0.2-1; envia --enviar
check "the same versions: sent, the three files" sh -c "[ $rc = 0 ] && [ \$(ls '$W/no-ar/iso' | wc -l) = 3 ]"
tail -n 1 "$W/out" > "$W/ultima"
check "the last line: the sum to change, and the order" sh -c "grep -q 'scripts/imagem-publica.sha256' '$W/ultima' && grep -q '${I##*/}.sha256' '$W/ultima' && grep -q 'primeiro o repositório, depois a imagem, por último a soma' '$W/ultima'"
printf 'x\n' > "$W/i/arch/outro"; (cd "$W/i" && rm arch/pkglist.x86_64.txt && bsdtar --format iso9660 -cf "$I" arch); (cd "$W" && sha256sum "${I##*/}" > "$I.sha256"); envia --enviar
check "an image that does not say its packages: not sent" sh -c "[ $rc = 2 ] && [ -z \"\$(ls '$W/no-ar/iso')\" ]"
check "no other address was asked for" test ! -e "$W/estranho"

echo "== $ok ok, $failed failed"
[ "$failed" = 0 ]
