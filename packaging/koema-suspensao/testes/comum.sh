# Sourced by the tests of the suspension: a folder of their own, throwaway keys in it, and the stand-in server.
# Nothing here reaches the network, the person's own gpg or any folder of the system.
fail() { echo "FAIL: $1" >&2; exit 1; }
[ "$(id -u)" != 0 ] || fail "run it as an ordinary user, never as root"
aqui=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
t=$(mktemp -d)
servidor=
memoria= # another folder of the test, if it makes one
dominio=koema.invalid
export HOME=$t/casa; mkdir "$HOME"
unset GNUPGHOME KOEMA_GNUPGHOME KOEMA_R2_CONF XDG_CACHE_HOME XDG_STATE_HOME LC_ALL LC_MESSAGES LANGUAGE TRIGGER_UNIT
export LANG=pt_BR.UTF-8
# sockets_de <gpg home>: its folder of sockets, by gpg's own rule. Asking gpgconf would make the folder
sockets_de() {
    python3 -c 'import hashlib, os, sys
n = int.from_bytes(hashlib.sha1(sys.argv[1].encode()).digest()[:15], "big")
print("/run/user/%d/gnupg/d.%s" % (os.getuid(), "".join("ybndrfg8ejkmcpqxot1uwisza345h769"[n >> 115 - 5 * i & 31] for i in range(24))))' "$1"
}
# casa_de_gpg <folder>: what gpg left running for this throwaway home ends, and its folder of sockets, in /run/user, goes; then it looks
casa_de_gpg() {
    local s; s=$(sockets_de "$1")
    [ ! -d "$1" ] || { gpgconf --homedir "$1" --kill all; gpgconf --homedir "$1" --remove-socketdir; } > /dev/null 2>&1 || true
    [ ! -e "$s" ] || { echo "FAIL: $1 left its folder of sockets, $s" >&2; return 1; }
}
# at the end, however the test ends; $t/casas names the homes that were not under $t/chaves
limpar() {
    local fim=$? d
    trap - EXIT
    [ -z "$servidor" ] || kill "$servidor" 2> /dev/null || true
    for d in "$t"/chaves/*; do [ ! -d "$d" ] || casa_de_gpg "$d" || fim=1; done
    if [ -f "$t/casas" ]; then while IFS= read -r d; do casa_de_gpg "$d" || fim=1; done < <(sort -u "$t/casas"); fi
    rm -rf "${t:?}" ${memoria:+"$memoria"}
    exit "$fim"
}
trap 'exit 130' INT TERM HUP
trap limpar EXIT
# the rule is still gpg's: a home of ours, asked once
mkdir -p "$t/chaves"; mkdir -m 700 "$t/chaves/regra"
[ "$(gpgconf --homedir "$t/chaves/regra" --list-dirs socketdir)" = "$(sockets_de "$t/chaves/regra")" ] || fail "gpg names its folder of sockets in another way"

# chave <name> [<passphrase>]: a key home $t/chaves/<name> as the project's: a primary that certifies and a subkey that
# signs. Its fingerprints go to the files `primaria` and `sub`, its public part, armored, to `publica`
chave() {
    local d=$t/chaves/$1 senha=${2:-}
    mkdir -p "$t/chaves"; mkdir -m 700 "$d"
    g "$1" --passphrase "$senha" --quick-generate-key "$1 <$1@$dominio>" ed25519 cert never
    g "$1" --with-colons --list-keys | awk -F: '/^fpr/ { print $10; exit }' > "$d/primaria"
    g "$1" --passphrase "$senha" --quick-add-key "$(cat "$d/primaria")" ed25519 sign 2y
    g "$1" --with-colons --list-keys | awk -F: '$1 == "sub" { s = 1 } s && $1 == "fpr" { print $10; exit }' > "$d/sub"
    g "$1" --armor --export > "$d/publica"
}
g() { local d=$t/chaves/$1; shift; gpg --homedir "$d" --batch --pinentry-mode loopback "$@" 2>> "$t/gpg.log"; }

# assinar <name> <file>: <file>.sig, by the subkey
assinar() { g "$1" --passphrase '' --yes --local-user "$(cat "$t/chaves/$1/sub")!" --detach-sign --no-armor -o "$2.sig" "$2" || fail "could not sign with $1: $(tail -2 "$t/gpg.log")"; }

# servir <folder>: the server; $url is its address and $t/pedidos what it was asked
servir() {
    python3 "$aqui/servidor.py" "$1" "$t/porta" "$t/pedidos" &
    servidor=$!
    for _ in $(seq 100); do [ -s "$t/porta" ] && break; sleep 0.1; done
    [ -s "$t/porta" ] || fail "the stand-in server did not start"
    url=http://127.0.0.1:$(cat "$t/porta")
}
