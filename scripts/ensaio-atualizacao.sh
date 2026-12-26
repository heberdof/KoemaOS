#!/bin/sh
# Usage: scripts/ensaio-atualizacao.sh [--repo DIR | --publico] [--pasta DIR] [--iso FILE]
#        scripts/ensaio-atualizacao.sh --conferir [DIR [HOUR]]
#        scripts/ensaio-atualizacao.sh --ganchos
# The update rehearsal: in a virtual machine, a KoemaOS installed from the image takes the packages that are
# about to go out, plus the Arch of the day, and must restart up to the session. It is done twice, each time on
# a layer of its own over the same installed disk: once by PackageKit (the service the Painel uses), once by
# pacman. scripts/publicar-repo.sh --enviar refuses packages that have no approved rehearsal.
#
#   --repo DIR   the repository of scripts/build-repo.sh (default ${XDG_CACHE_HOME:-~/.cache}/koema/repo). It is
#                only read; the guest gets it from this machine, on the loopback address, signatures required.
#   --publico    the public repository instead, with the guest's pacman.conf as installed. Approves nothing.
#   --pasta DIR  where the guests live (default .../koema/ensaio-atualizacao): the installed disk, kept for the
#                next time, and one folder per run (volta-<date>-xxx) with the facts, the logs and the pictures.
#   --iso FILE   the serial variant of the published image (default: the one of .../koema/iso/out with its date).
#                The published image, beside it, must have the sha256 of scripts/imagem-publica.sha256 (changed
#                after each publication: first the repository, then the image, last this sum), and both must hold the same list of packages. An
#                image made from the candidates would have nothing to update, and would approve anything.
#   VM_CPUS      in the environment: the processors the guest is kept on (0-15, or 2,3). Unset, on any.
#   --conferir   only answers whether the repository, as it is now, has an approved rehearsal (0 yes, 1 no).
#                HOUR (2026-01-31T12:00:00Z) stands for now, for the test; without it, this machine's clock.
#   --ganchos    prints "<package> <hook>" for every pacman hook of ours, read from packaging/.
#
# Exit: 0 every check passed; 1 the rehearsal failed; 2 wrong use, or nothing to rehearse; 3 it could not run
# (another virtual machine is open, no memory): nothing was learnt about the packages; 4 only with --publico: a
# suspension of the updates is in force there, so the rehearsal neither passed nor failed; 5 the candidates
# changed nothing of ours in the installed system: nothing was proved, and nothing is approved.
#
# The approval is a file beside the repository, <DIR>.ensaio: chave=valor lines, then the sha256 of every file
# that would be sent (packages, signatures, database). Signing again changes a signature, so it voids the approval,
# and so does starting another rehearsal of the same repository. It lasts 24 hours from the hour the rehearsal ended
# (data=): the Arch of the day moves on, and what was rehearsed is no longer what a machine would receive.
#
# The guest: no window, no sound, one at a time, 4 GB and 4 processors, never as root. It has the network only
# while it updates (the Arch mirrors); it restarts and is looked at without it.
# Needs qemu, edk2-ovmf, tesseract, bsdtar, python3 with Pillow. The test: scripts/testes/ensaio-atualizacao.sh.
set -eu
export LC_ALL=C

die() { echo "$*" >&2; exit 2; }
here=$(cd "$(dirname "$0")" && pwd -P)
cache="${XDG_CACHE_HOME:-$HOME/.cache}/koema"
repo="$cache/repo"; pasta="$cache/ensaio-atualizacao"; iso=; publico=

# what publicar-repo.sh sends, with its checksums, always in the same order
somas() { (cd "$1/x86_64" && sha256sum -- koemaos.db koemaos.db.sig koemaos.files koemaos.files.sig *.pkg.tar.zst *.pkg.tar.zst.sig); }

segundos_de() { # the seconds of an hour written as the record writes it, and as nothing else
    echo "$1" | grep -qxE '[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z' && date -d "$1" +%s 2>/dev/null
}

conferir() { # conferir <repository> <hour of now>: 0 approved, 1 no approval of these very files, 2 it expired
    [ -f "$1.ensaio" ] && [ "$(sed -n 1p "$1.ensaio")" = formato=1 ] && [ "$(sed -n 2p "$1.ensaio")" = resultado=aprovado ] || return 1
    atuais=$(somas "$1") || return 1
    [ "$(grep -E '^[0-9a-f]{64}  ' "$1.ensaio")" = "$atuais" ] || return 1
    fim=$(segundos_de "$(sed -n 's/^data=//p' "$1.ensaio")") && agora=$(segundos_de "$2") || return 1
    [ "$fim" -le "$agora" ] || return 1
    [ $((agora - fim)) -le 86400 ] || return 2
}

ganchos() {
    for f in "$here"/../packaging/*/*.hook; do
        [ -f "$f" ] || die "no pacman hook in packaging/: the list cannot be empty"
        echo "$(basename "$(dirname "$f")") $(basename "$f")"
    done
}

case "${1:-}" in
    --ganchos) ganchos; exit 0 ;;
    --conferir)
        rc=0; conferir "${2:-$repo}" "${3:-$(date -u +%Y-%m-%dT%H:%M:%SZ)}" || rc=$?
        [ "$rc" != 0 ] || exit 0
        [ "$rc" != 2 ] || { echo "Envio recusado: a aprovação do ensaio venceu. Ela vale por 24 horas, porque os pacotes do Arch mudam todo dia. Rode scripts/ensaio-atualizacao.sh de novo e, quando ele terminar com APROVADO, envie." >&2; exit 1; }
        echo "Envio recusado: falta um ensaio de atualização aprovado para estes pacotes exatos (assinar de novo anula o anterior). Rode scripts/ensaio-atualizacao.sh e, quando ele terminar com APROVADO, envie de novo." >&2
        exit 1 ;;
esac
while [ $# -gt 0 ]; do
    case "$1" in
        --publico) publico=1; shift; continue ;;
        --repo | --pasta | --iso) [ $# -ge 2 ] || die "$1 needs a value" ;;
        *) die "usage: scripts/ensaio-atualizacao.sh [--repo DIR | --publico] [--pasta DIR] [--iso FILE] | --conferir [DIR] | --ganchos" ;;
    esac
    case "$1" in --repo) repo=${2%/} ;; --pasta) pasta=$2 ;; --iso) iso=$2 ;; esac
    shift 2
done
[ "$(id -u)" != 0 ] || die "run it as an ordinary user, never as root"
publicada=$(sed -n '1s/^[0-9a-f]\{64\}  //p' "$here/imagem-publica.sha256")
[ -n "$publicada" ] || die "scripts/imagem-publica.sha256 does not name the published image"
[ -n "$iso" ] || iso="$cache/iso/out/koemaos-serial-${publicada#koemaos-}"
[ -f "$iso" ] || die "no serial image $iso: give one with --iso"
ao_lado="$(dirname "$iso")/$publicada"
[ -f "$ao_lado" ] || die "the published image $publicada is not beside $iso: it is what the serial one is compared with"
(cd "$(dirname "$iso")" && sha256sum -c --status "$here/imagem-publica.sha256") \
    || die "Imagem recusada: $publicada não é a que está no ar (a soma não é a de scripts/imagem-publica.sha256)."
pacotes() { bsdtar -xOf "$1" arch/pkglist.x86_64.txt 2>/dev/null; }
lista=$(pacotes "$iso") && [ -n "$lista" ] && [ "$lista" = "$(pacotes "$ao_lado")" ] \
    || die "Imagem recusada: $(basename "$iso") não traz os mesmos pacotes da imagem que está no ar, $publicada."
soma_iso=$(sha256sum < "$iso" | cut -c1-64)
pasta=$(realpath -m "$pasta")
base="$pasta/base-$(basename "$iso" .iso)"
[ ! -e "$base/pronta" ] || [ "$(cat "$base/pronta")" = "$soma_iso" ] \
    || die "Sistema instalado recusado: $base não foi feito desta imagem ($(basename "$iso")). Apague a pasta e rode de novo."
ganchos_nossos=$(ganchos)
antes=
[ -n "$publico" ] || antes=$(somas "$repo") || die "$repo/x86_64 is not a whole signed repository"
antigo=$(pgrep -a qemu-system | grep -F -- "$pasta/" | cut -d ' ' -f 1 | xargs) || true
[ -z "$antigo" ] || { echo "Um convidado de uma volta anterior deste ensaio continua ligado (processo $antigo). Este ensaio não o desliga: encerre-o e rode de novo." >&2; exit 3; }
qemus=$(pgrep -c qemu-system || true)
[ "$qemus" = 0 ] || { echo "another virtual machine is running: one at a time, try later" >&2; exit 3; }

# from here on an earlier approval no longer counts
[ -n "$publico" ] || rm -f "$repo.ensaio"
mkdir -p "$pasta"; volta=$(mktemp -d "$pasta/volta-$(date +%Y%m%d-%H%M%S)-XXX")
echo "the record of this run: $volta"
inicio=$(date +%s)
set -- --pasta "$pasta" --volta "$volta" --iso "$iso" --soma-iso "$soma_iso" --ganchos "$ganchos_nossos"
if [ -n "$publico" ]; then set -- "$@" --publico; else set -- "$@" --repo "$repo"; fi
# the guest part runs beside this shell, which waits: told to stop, or with the terminal closed, it passes the word on
# and only leaves when the guest is off
python3 "$here/ensaio-convidado.py" "$@" & filho=$!
parou=
trap 'parou=1; kill -TERM "$filho" 2>/dev/null || true' HUP INT TERM
rc=0; wait "$filho" || rc=$?
while kill -0 "$filho" 2>/dev/null; do rc=0; wait "$filho" || rc=$?; done
trap - HUP INT TERM
[ -z "$parou" ] || { echo "Ensaio interrompido: nada foi aprovado nem reprovado." >&2; exit 3; }
segundos=$(($(date +%s) - inicio))
do_veredito() { grep -h "$1" "$volta/veredito.txt" 2>/dev/null | sort -u || true; } # what must be seen without opening it
aviso_do_kernel() { do_veredito '^nota   o kernel não mudou' | sed 's/^nota   /Atenção: /'; }
case "$rc" in
    0) ;;
    3) echo "O ensaio não pôde rodar: nada foi aprovado nem reprovado." >&2; exit 3 ;;
    4) [ -z "$publico" ] || { echo "SUSPENSO: há uma suspensão das atualizações em vigor. O ensaio não passou nem reprovou: veja $volta" >&2; exit 4; } ;;
    5) [ -n "$publico" ] || { echo "NÃO PROVOU NADA: nenhum pacote nosso mudou no sistema instalado, então estes pacotes não foram exercitados. Nada foi aprovado: veja $volta" >&2
        graves=$(do_veredito '^FALHOU')
        [ -z "$graves" ] || printf 'E houve falhas no sistema atualizado, que precisam ser olhadas antes de qualquer envio:\n%s\n' "$graves" >&2
        exit 5; } ;;
esac
case "$rc" in
    0) ;;
    *) echo "REPROVADO em $segundos s: veja $volta" >&2; exit 1 ;;
esac
[ -z "$publico" ] || { echo "PASSOU em $segundos s (repositório público: nenhum envio foi aprovado)"; aviso_do_kernel; exit 0; }
[ "$(somas "$repo")" = "$antes" ] || { echo "REPROVADO: o repositório mudou durante o ensaio. Rode de novo." >&2; exit 1; }
{
    printf 'formato=1\nresultado=aprovado\ndata=%s\nimagem=%s\nsegundos=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$(basename "$iso")" "$segundos"
    echo "$antes"
} > "$repo.ensaio.novo"
mv "$repo.ensaio.novo" "$repo.ensaio"
echo "APROVADO em $segundos s: $repo.ensaio"
aviso_do_kernel
