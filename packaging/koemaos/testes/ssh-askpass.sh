#!/bin/sh
# The saved ssh passphrase that is wrong, with make-believe programs in place of secret-tool and gcr's asker:
#  - koemaos-ssh-askpass forgets it when ssh-add says it was wrong, before the question goes on, and in no other case,
#    and nothing but the answer of gcr's asker comes out;
#  - its drop-in has both mounts, gcr's own file taken first;
#  - the generator puts the drop-in only where gcr's asker is there and there are user namespaces;
#  - the check of each update says what changed in gcr, and nothing when nothing did;
#  - the PKGBUILD installs each where the others look for it.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
fail() { echo "ssh-askpass: $*" >&2; exit 1; }

mkdir -p "$dir/bin" "$dir/koemaos"
printf '#!/bin/sh\necho noise\nfor a; do printf "[%%s]" "$a"; done >> "%s/calls"; echo >> "%s/calls"; exit 1\n' "$dir" "$dir" > "$dir/bin/secret-tool"
printf '#!/bin/sh\necho "ask [$1]" >> "%s/calls"; echo typed; exit 3\n' "$dir" > "$dir/koemaos/gcr4-ssh-askpass"
chmod +x "$dir/bin/secret-tool" "$dir/koemaos/gcr4-ssh-askpass"

asks() { # <question> <the calls it must make>
    : > "$dir/calls"; code=0
    said=$(PATH="$dir/bin:$PATH" XDG_RUNTIME_DIR="$dir" sh "$here/koemaos-ssh-askpass.sh" "$1") || code=$?
    [ "$said $code" = "typed 3" ] || fail "the answer of gcr's asker and its code do not come back alone: $said $code"
    [ "$(cat "$dir/calls")" = "$2" ] || fail "asked «$1», it did: $(cat "$dir/calls")"
}
q="Enter passphrase for /home/maria/.ssh/id_ed25519: "
asks "$q" "ask [$q]"
q="Bad passphrase, try again for /home/maria/.ssh/id_ed25519: "
asks "$q" "[clear][unique][ssh-store:/home/maria/.ssh/id_ed25519]
ask [$q]"
q="Bad passphrase, try again for /home/maria/.ssh/a chave: nova: "
asks "$q" "[clear][unique][ssh-store:/home/maria/.ssh/a chave: nova]
ask [$q]"

[ "$(grep -v '^#' "$here/koemaos-ssh-askpass.conf")" = "[Service]
BindReadOnlyPaths=/usr/lib/gcr4-ssh-askpass:%t/koemaos/gcr4-ssh-askpass
BindReadOnlyPaths=/usr/lib/koemaos/koemaos-ssh-askpass:/usr/lib/gcr4-ssh-askpass" ] || fail "the drop-in is not the two mounts, gcr's own first"

generates() { # <unshare's code> <gcr's asker> <yes|no>
    printf '#!/bin/sh\nexit %s\n' "$1" > "$dir/bin/unshare"; chmod +x "$dir/bin/unshare"; rm -rf "$dir/out"; mkdir "$dir/out"
    sed "s|/usr/lib/gcr4-ssh-askpass|$2|" "$here/koemaos-ssh-askpass-generator.sh" > "$dir/generator"
    PATH="$dir/bin:$PATH" sh "$dir/generator" "$dir/out" "$dir/out" "$dir/out" || fail "the generator failed ($*)"
    got=no; [ "$(readlink "$dir/out/gcr-ssh-agent.service.d/koemaos.conf")" != /usr/lib/koemaos/koemaos-ssh-askpass.conf ] || got=yes
    [ "$got" = "$3" ] || fail "the generator, unshare $1 and the asker at $2: the drop-in is there: $got"
}
generates 0 "$dir/koemaos/gcr4-ssh-askpass" yes
generates 1 "$dir/koemaos/gcr4-ssh-askpass" no
generates 0 "$dir/nowhere" no

lib=$dir/root/usr/lib; mkdir -p "$lib" "$dir/root/usr/bin"
says() { [ "$(sh "$here/koemaos-ssh-confere.sh" "$dir/root" | wc -l)" = "$1" ] || fail "the check of the update does not say $1 line(s): $2"; }
says 4 "nothing of gcr nor ssh-add there"
: > "$lib/gcr4-ssh-askpass"; chmod +x "$lib/gcr4-ssh-askpass"
printf 'x\0/usr/lib/gcr4-ssh-askpass\0' > "$lib/libgcr-4.so"; printf 'x\0ssh-store:%%s\0' > "$lib/gcr-ssh-agent"
printf 'x\0Bad passphrase, try again for %%s%%s: \0' > "$dir/root/usr/bin/ssh-add"
says 0 "all as it was"
printf 'x' > "$lib/libgcr-4.so"; says 1 "the library calls another"
printf 'x' > "$dir/root/usr/bin/ssh-add"; says 2 "ssh-add has other words as well"

for l in 'askpass.sh "$pkgdir/usr/lib/koemaos/koemaos-ssh-askpass"' 'askpass.conf -t "$pkgdir/usr/lib/koemaos"' \
    'confere.sh "$pkgdir/usr/lib/koemaos/koemaos-ssh-confere"' 'askpass-generator.sh "$pkgdir/usr/lib/systemd/user-generators/koemaos-ssh-askpass"'; do
    grep -qF "koemaos-ssh-$l" "$here/PKGBUILD" || fail "the package does not install: koemaos-ssh-$l"
done
echo "ssh-askpass: ok"
