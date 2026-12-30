#!/bin/sh
# Test of scripts/experimentar-iso.sh: the machine it starts has no network card, but for the option that asks for one
# by name, and what it does not know is refused before anything is started or erased. No machine is started: a pretend
# qemu-system-x86_64, first in PATH, writes down what it was given.
# Usage: sh scripts/testes/experimentar-iso.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
fail() { echo "FAIL: $1" >&2; exit 1; }
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin" "$t/cache/koema/iso/out"
: > "$t/cache/koema/iso/out/koemaos-2026.01.01-x86_64.iso"
cat > "$t/bin/qemu-system-x86_64" <<EOF
#!/bin/sh
printf '%s\n' "\$@" > "$t/given"
EOF
# create -q -f qcow2 DISK SIZE
printf '#!/bin/sh\n: > "$5"\n' > "$t/bin/qemu-img"
# the pretend taskset, too: which processors the machine is kept on, if any
cat > "$t/bin/taskset" <<EOF
#!/bin/sh
printf '%s %s\n' "\$1" "\$2" > "$t/kept"
shift 2
exec "\$@"
EOF
unset VM_CPUS
chmod +x "$t/bin/qemu-system-x86_64" "$t/bin/qemu-img" "$t/bin/taskset"
[ "$(PATH="$t/bin:$PATH" command -v qemu-system-x86_64)" = "$t/bin/qemu-system-x86_64" ] ||
    fail "the pretend QEMU does not run in $t (noexec?): set TMPDIR to another folder"
disk=$t/cache/koema/experimentar/disco.qcow2

run() {
    rm -f "$t/given" "$t/kept"
    PATH="$t/bin:$PATH" HOME="$t" XDG_CACHE_HOME="$t/cache" sh "$here/experimentar-iso.sh" "$@" > "$t/said" 2>&1 < /dev/null
}
# starts CARD ARGUMENTS...: that is the card of the machine, and the only one
starts() {
    card=$1; shift
    run "$@" || fail "$*: $(cat "$t/said")"
    [ -s "$t/given" ] || fail "$*: the pretend QEMU was not the one started"
    [ "$(grep -A1 -xE -e '-(nic|net|netdev)' "$t/given" | tr '\n' ' ')" = "-nic $card " ] ||
        fail "$*: the machine is not started with -nic $card, and only that: $(tr '\n' ' ' < "$t/given")"
}
# refused ARGUMENTS...: the usage is shown, nothing is started and the installed disk stays
refused() {
    code=0; run "$@" || code=$?
    [ "$code" = 2 ] || fail "$*: ended with $code, not refused"
    grep -q 'Uso: .*--com-rede' "$t/said" || fail "$*: the usage is not shown: $(cat "$t/said")"
    [ ! -e "$t/given" ] || fail "$*: a machine was started"
    [ -e "$disk" ] || fail "$*: the disk is gone"
}

modes=bios
[ ! -f /usr/share/edk2/x64/OVMF_VARS.4m.fd ] || modes="bios uefi"
for mode in $modes; do
    rm -rf "${disk%/*}"; starts none instalar "$mode"
    starts none ligar
    [ ! -e "$t/kept" ] || fail "no VM_CPUS, and the machine is kept on some processors: $(cat "$t/kept")"
    export VM_CPUS=0-15; starts none ligar; unset VM_CPUS
    [ "$(cat "$t/kept" 2>&1)" = "-c 0-15" ] || fail "VM_CPUS=0-15 does not keep the machine there"
    starts user,model=virtio ligar --com-rede
    rm -rf "${disk%/*}"; starts user,model=virtio instalar "$mode" --com-rede
    # asked for that time only
    starts none ligar
    rm -rf "${disk%/*}"; starts user,model=virtio instalar --com-rede "$mode"
done
refused
refused outra
refused instalar --rede
refused instalar bios --com-redes
refused ligar --sem-rede
refused ligar com-rede
refused apagar --com-rede
run apagar || fail "apagar: $(cat "$t/said")"
[ ! -e "${disk%/*}" ] || fail "apagar: the machine's folder is still there"
echo "experimentar-iso ($modes): ok"
