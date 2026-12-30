#!/bin/sh
# Test of scripts/boot-iso.sh: the machine it starts has no network card (QEMU gives one with a way out to this
# computer's network and the internet when nothing is said). No machine is started: a pretend qemu-system-x86_64, first
# in PATH, writes down what it was given and shows the login the script waits for.
# Usage: sh scripts/testes/boot-iso.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
fail() { echo "FAIL: $1" >&2; exit 1; }
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir -p "$t/bin" "$t/cache/koema/iso/out"
: > "$t/cache/koema/iso/out/koemaos-serial-2026.01.01-x86_64.iso"
cat > "$t/bin/qemu-system-x86_64" <<EOF
#!/bin/sh
printf '%s\n' "\$@" > "$t/given"
for a; do case \$a in file:*) echo 'koemaos login: root (automatic login)' > "\${a#file:}" ;; esac; done
exec sleep 60
EOF
# the pretend taskset, too: which processors the machine is kept on, if any
cat > "$t/bin/taskset" <<EOF
#!/bin/sh
printf '%s %s\n' "\$1" "\$2" > "$t/kept"
shift 2
exec "\$@"
EOF
unset VM_CPUS
chmod +x "$t/bin/qemu-system-x86_64" "$t/bin/taskset"
[ "$(PATH="$t/bin:$PATH" command -v qemu-system-x86_64)" = "$t/bin/qemu-system-x86_64" ] ||
    fail "the pretend QEMU does not run in $t (noexec?): set TMPDIR to another folder"

modes=bios
[ ! -f /usr/share/edk2/x64/OVMF_VARS.4m.fd ] || modes="bios uefi"
for mode in $modes; do
    rm -f "$t/given" "$t/kept"
    # the script ends the pretend machine by its pid: it has no QMP to be told to quit by
    PATH="$t/bin:$PATH" XDG_CACHE_HOME="$t/cache" sh "$here/boot-iso.sh" "$mode" > "$t/said" 2>&1 ||
        fail "$mode: the script did not see the login: $(cat "$t/said")"
    [ -s "$t/given" ] || fail "$mode: the pretend QEMU was not the one started"
    [ "$(grep -A1 -xE -e '-(nic|net|netdev)' "$t/given" | tr '\n' ' ')" = "-nic none " ] ||
        fail "$mode: the machine is not started with -nic none, and only that: $(tr '\n' ' ' < "$t/given")"
    [ ! -e "$t/kept" ] || fail "$mode: no VM_CPUS, and the machine is kept on some processors: $(cat "$t/kept")"
    PATH="$t/bin:$PATH" XDG_CACHE_HOME="$t/cache" VM_CPUS=0-15 sh "$here/boot-iso.sh" "$mode" > "$t/said" 2>&1 ||
        fail "$mode, VM_CPUS=0-15: the script did not see the login: $(cat "$t/said")"
    [ "$(cat "$t/kept" 2>&1)" = "-c 0-15" ] || fail "$mode: VM_CPUS=0-15 does not keep the machine there"
done
echo "boot-iso ($modes): ok"
