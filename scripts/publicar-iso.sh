#!/bin/sh
# Usage: scripts/publicar-iso.sh <koemaos-YYYY.MM.DD-x86_64.iso> [--enviar]
# Sends an image already delivered by scripts/entregar-iso.sh (its .sha256 and .sig beside it) to
# the bucket of scripts/publicar-repo.sh, under iso/: that script lists and deletes only under
# x86_64/, so a later publication of the repository never touches the image.
# Without --enviar it is the rehearsal: reads the bucket, says what it would send, sends nothing.
# A name already in the bucket is refused: a published image never changes under its name.
# The image goes first and the two small files last, so whoever sees a checksum can fetch its image.
# Afterwards the public address is read back: the size of the image, the bytes of the two files.
# The settings file and the key handling are those of publicar-repo.sh (see its header).
# The repository goes out before the image made from it: an image with a package of ours newer than the
# public repository is refused. Otherwise the next update rehearsal, which starts from the published
# image, would have little or nothing of ours left to try.
# Needs bsdtar, vercmp (pacman). The test: scripts/testes/publicar-iso.sh.
set -eu

die() { echo "$*" >&2; exit 2; }
iso=${1:-}; enviar=
case "${2:-}" in '') ;; --enviar) enviar=1 ;; *) die "usage: scripts/publicar-iso.sh <image.iso> [--enviar]" ;; esac
[ -f "$iso" ] || die "usage: scripts/publicar-iso.sh <image.iso> [--enviar]"
name=$(basename "$iso"); dir=$(cd "$(dirname "$iso")" && pwd -P)
case "$name" in koemaos-[0-9]*-x86_64.iso) ;; *) die "$name: not an image to give out (koemaos-YYYY.MM.DD-x86_64.iso)" ;; esac
for f in "$name.sha256" "$name.sig"; do [ -f "$dir/$f" ] || die "$dir/$f is missing: run scripts/entregar-iso.sh first"; done
(cd "$dir" && sha256sum -c "$name.sha256" > /dev/null) || die "$name does not match its .sha256"
repo_root=$(cd "$(dirname "$0")/.." && pwd -P)

conf=${KOEMA_R2_CONF:-$HOME/.config/koema/r2.conf}
[ -f "$conf" ] || die "no $conf (see the header of scripts/publicar-repo.sh for its lines)"
conf=$(cd "$(dirname "$conf")" && pwd -P)/$(basename "$conf")
case "$conf" in "$repo_root"/*) die "$conf is inside the repository" ;; esac
[ -O "$conf" ] && [ "$(stat -c %a "$conf")" = 600 ] || die "$conf must be yours and mode 600 (chmod 600)"
get() { sed -n "s/^$1=//p" "$conf" | head -n 1 | tr -d '\r'; }
conta=$(get conta); bucket=$(get bucket); chave=$(get chave); segredo=$(get segredo)
endpoint=$(get endpoint); publico=$(get publico)
[ -n "$bucket" ] && [ -n "$chave" ] && [ -n "$segredo" ] || die "$conf: bucket, chave and segredo are needed"
[ -n "$endpoint" ] || { [ -n "$conta" ] || die "$conf: conta (or endpoint) is needed"; endpoint="https://$conta.r2.cloudflarestorage.com"; }
[ -n "$publico" ] || publico=https://repo.koemaos.com.br
case "$chave$segredo" in *'"'* | *'\'*) die "$conf: the key must not hold a quote or a backslash" ;; esac
# the key goes to curl by its standard input, never in an argument or in the environment
s3() { printf 'user = "%s:%s"\n' "$chave" "$segredo" | curl -sS --fail-with-body -K - --aws-sigv4 "aws:amz:auto:s3" "$@"; }

tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
s3 "$endpoint/$bucket?list-type=2&prefix=iso/" > "$tmp/list.xml" || { cat "$tmp/list.xml" >&2; die "could not list the bucket $bucket at $endpoint"; }
for f in "$name" "$name.sha256" "$name.sig"; do
    ! grep -qF "<Key>iso/$f</Key>" "$tmp/list.xml" || die "REFUSED: iso/$f is already in the bucket. A published image never changes under its name"
done
curl -sS --fail "$publico/x86_64/koemaos.db" > "$tmp/koemaos.db" || die "could not read $publico/x86_64/koemaos.db: the image is compared with the public repository"
bsdtar -tf "$tmp/koemaos.db" | sed -n 's|^\(\./\)\{0,1\}\(.*\)-\([^-]*-[^-/]*\)/.*|\2 \3|p' | sort -u > "$tmp/no-ar"
bsdtar -xOf "$iso" arch/pkglist.x86_64.txt > "$tmp/na-imagem" 2>/dev/null && [ -s "$tmp/na-imagem" ] || die "$name does not say its packages (arch/pkglist.x86_64.txt)"
novos=
while read -r p v; do
    a=$(sed -n "s/^$p //p" "$tmp/no-ar")
    if [ -n "$a" ]; then [ "$(vercmp "$v" "$a")" -le 0 ] || novos="$novos, $p $v"
    else case "$p" in koema*) novos="$novos, $p $v" ;; esac; fi
done < "$tmp/na-imagem"
[ -z "$novos" ] || die "Imagem recusada: ela traz pacotes nossos mais novos que os do repositório no ar (${novos#, }). Envie primeiro o repositório (scripts/publicar-repo.sh --enviar), depois a imagem."
echo "bucket $bucket at $endpoint: to send under iso/: $name ($(stat -c %s "$iso") bytes), $name.sha256, $name.sig"
if [ -z "$enviar" ]; then echo "nothing was sent (this was the rehearsal; --enviar sends)"; exit 0; fi

for f in "$name" "$name.sha256" "$name.sig"; do
    s3 -o /dev/null -T "$dir/$f" -H 'Cache-Control: no-cache' -H 'Content-Type: application/octet-stream' \
        "$endpoint/$bucket/iso/$f" || die "could not send $f"
    echo "sent $f"
done

size=$(curl -sSI --fail "$publico/iso/$name" | tr -d '\r' | awk 'tolower($1) == "content-length:" {print $2}')
[ "$size" = "$(stat -c %s "$iso")" ] || die "$publico/iso/$name: size $size, not the image's"
for f in "$name.sha256" "$name.sig"; do
    curl -sS --fail "$publico/iso/$f" | cmp -s - "$dir/$f" || die "$publico/iso/$f: not the bytes sent"
done
echo "published: $publico/iso/$name (with .sha256 and .sig), read back from the public address"
echo "Falta trocar o conteúdo de scripts/imagem-publica.sha256 pelo de $name.sha256. A ordem é sempre esta: primeiro o repositório, depois a imagem, por último a soma. Com a soma trocada antes, o ensaio parte de um sistema que já tem os pacotes e não os testa."
