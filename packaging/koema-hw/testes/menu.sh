#!/bin/sh
# The boot menu when pacman updates koema-hw: a transaction is played in a folder standing in for /, with
# stand-ins for grub-mkconfig and koema-boot (the real ones never run). A kernel is taken out of /boot before
# the packages change and is back only when the 90-mkinitcpio-install hook runs, as Arch does it.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
fail() { echo "FAIL: $1" >&2; exit 1; }
# as root a slip would reach the real /boot
[ "$(id -u)" != 0 ] || fail "run it as an ordinary user, never as root"
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
r=$t/raiz
cfg=$r/boot/grub/grub.cfg
mkdir -p "$t/bin" "$r/boot/grub"

# the menu as the real one makes it: this system's entry only with its kernel in /boot, and in its initrd line only
# what is there (the processor's microcode always is); another Linux, found by os-prober, and the firmware always
cat > "$t/bin/grub-mkconfig" <<EOF
#!/bin/sh
[ "\$1" = -o ] || exit 2
echo made >> "$t/made"
[ ! -e "$t/mkconfig-fails" ] || { echo half > "\$2.new"; exit 1; }
{
    if [ -e "$r/boot/vmlinuz-linux" ]; then
        echo "menuentry 'KoemaOS Linux, with Linux linux' --class os \\\$menuentry_id_option 'gnulinux-linux-advanced-abc' {"
        [ ! -e "$r/boot/initramfs-linux.img" ] || image=" /boot/initramfs-linux.img"
        printf '\tinitrd\t/boot/amd-ucode.img%s\n}\n' "\$image"
    fi
    echo "menuentry 'Other Linux (on /dev/sda2)' --class gnu-linux \\\$menuentry_id_option 'osprober-gnulinux-simple-def' {"
    printf '\tinitrd /boot/initramfs-linux.img\n}\n'
    echo "menuentry 'UEFI Firmware Settings' \\\$menuentry_id_option 'uefi-firmware' {"
} > "\$2"
EOF
cat > "$t/bin/koema-boot" <<'EOF'
#!/bin/sh
[ "$1" = grub-cfg ] || exit 7
sed -i "s/KoemaOS Linux, with Linux linux/KoemaOS/" "$2"
EOF
chmod +x "$t/bin"/*
code=0; "$t/bin/koema-boot" none 2> /dev/null || code=$?
[ "$code" = 7 ] || fail "the stand-ins do not run in $t (noexec?): set TMPDIR to another folder"

# a script of the package, with every path of the system pointed at the stand-ins
pointed() {
    sed -e "s|^PATH=/usr/bin;|PATH=$t/bin:/usr/bin;|" -e "s|/usr/bin/koema-boot|$t/bin/koema-boot|g" \
        -e "s|/boot/grub|$r/boot/grub|g" "$1" > "$2"
    grep -qF "PATH=$t/bin:/usr/bin;" "$2" || fail "$1 does not set its PATH as expected: not run"
}
# transaction kernel|no-kernel: koema-hw goes up, with a kernel or alone; what pacman shows goes to $t/said
transaction() {
    rm -f "$t/made"
    [ "$1" = no-kernel ] || rm -f "$r/boot/vmlinuz-linux" "$r/boot/initramfs-linux.img"
    if [ -f "$here/koema-hw.install" ]; then
        pointed "$here/koema-hw.install" "$t/install"
        sh -c ". '$t/install'; ! command -v post_upgrade > /dev/null || post_upgrade" >> "$t/said" 2>&1
    fi
    [ "$1" = no-kernel ] || [ -e "$t/no-kernel-comes" ] || : > "$r/boot/vmlinuz-linux"
    [ "$1" = no-kernel ] || [ -e "$t/no-image-comes" ] || : > "$r/boot/initramfs-linux.img"
    if [ -f "$here/koema-hw-menu.hook" ]; then
        pointed "$here/koema-hw-menu.sh" "$t/menu"
        sh "$t/menu" >> "$t/said" 2>&1 || fail "the hook ended with an error"
    fi
}
has_koemaos() { grep -q "^menuentry 'KoemaOS' .*'gnulinux-linux-advanced-abc'" "$cfg"; }
clean() { [ "$(ls "$r/boot/grub")" = grub.cfg ] || fail "$1: left beside grub.cfg: $(ls "$r/boot/grub")"; }

# koema-hw and a kernel together: the menu has the system, with its plain name
echo "menuentry 'KoemaOS' 'gnulinux-old' {" > "$cfg"; chmod 640 "$cfg"
: > "$r/boot/vmlinuz-linux"; : > "$r/boot/initramfs-linux.img"
transaction kernel
has_koemaos || fail "koema-hw and a kernel together: the menu has no KoemaOS: $(cat "$cfg")"
[ "$(wc -l < "$t/made")" = 1 ] || fail "the menu is made once, at the end"
[ "$(stat -c %a "$cfg")" = 640 ] || fail "the mode of grub.cfg changed"
clean together

# koema-hw alone, on a machine whose menu is already without the system: it comes back
echo "menuentry 'UEFI Firmware Settings' 'uefi-firmware' {" > "$cfg"
transaction no-kernel
has_koemaos || fail "koema-hw alone did not bring the system back to the menu"
clean alone

# no kernel in /boot at the end, or a kernel whose boot image was not made (mkinitcpio failed): the old menu stays as
# it was, another Linux in the new one does not count, nor does the microcode, and one line says it
cp "$cfg" "$t/old"
for missing in no-kernel-comes no-image-comes; do
    : > "$t/no-image-comes"; : > "$t/$missing"; : > "$t/said"
    transaction kernel
    cmp -s "$t/old" "$cfg" || fail "$missing: a menu that does not start this system replaced the old one: $(cat "$cfg")"
    [ "$(wc -l < "$t/said")" = 1 ] || fail "$missing: one line about the refused menu: $(cat "$t/said")"
    grep -q "previous one stays" "$t/said" || fail "$missing: the refused menu is not said: $(cat "$t/said")"
    clean "$missing"
    rm "$t"/no-*-comes
done

# grub-mkconfig fails: the same (its .new stays, which is the file its own message points to)
: > "$t/mkconfig-fails"; : > "$t/said"
transaction kernel
cmp -s "$t/old" "$cfg" || fail "a grub-mkconfig that fails changed the menu"
grep -q "previous one stays" "$t/said" || fail "a grub-mkconfig that fails is not said"
rm "$t/mkconfig-fails" "$r/boot/grub"/grub.cfg.*

# no grub.cfg (the image being built, a machine with another boot loader): nothing
rm "$cfg"; : > "$t/said"
transaction kernel
[ ! -e "$t/made" ] && [ ! -s "$t/said" ] && [ -z "$(ls "$r/boot/grub")" ] || fail "no grub.cfg: something was done"

# the moment: after the transaction, on the first installation of the package or of koema-boot (whose theme has the
# fonts the menu loads) and on every upgrade of either, with a kernel or not; by name after the kernel, the boot image,
# the driver check and the theme
hook=$here/koema-hw-menu.hook
for line in "When = PostTransaction" "Type = Package" "Operation = Install" "Operation = Upgrade" "Target = koema-hw" \
    "Target = koema-boot" "Exec = /usr/share/libalpm/scripts/koema-hw-menu"; do
    grep -qx "$line" "$hook" || fail "the hook has no line: $line"
done
last=$(printf '%s\n' koema-hw-menu 90-mkinitcpio-install 95-koema-hw koema-boot-plymouth koema-boot-tema | LC_ALL=C sort | tail -n 1)
[ "$last" = koema-hw-menu ] || fail "the hook runs before $last"

# the recipe puts both in the package, and has no script of its own for pacman to run in the middle: its package()
# runs here on the files of its source=, where only the ones of the repository's build are missing
mkdir -p "$t/src/koema" "$t/pkg"
PATH=/usr/bin bash -c '
    cd "$1"; . ./PKGBUILD
    [ -z "${install:-}" ] || exit 1
    for f in "${source[@]}"; do [ ! -f "$f" ] || cp "$f" "$2/src"; done
    srcdir=$2/src pkgdir=$2/pkg; cd "$srcdir"; package 2> /dev/null; exit 0' recipe "$here" "$t" ||
    fail "the recipe has an install script again"
cmp "$hook" "$t/pkg/usr/share/libalpm/hooks/koema-hw-menu.hook" || fail "the recipe does not install the hook"
script=$t/pkg/usr/share/libalpm/scripts/koema-hw-menu
cmp "$here/koema-hw-menu.sh" "$script" || fail "the recipe does not install what the hook runs"
[ "$(stat -c %a "$script")" = 755 ] || fail "what the hook runs is not installed with mode 755"

echo "menu do koema-hw: ok"
