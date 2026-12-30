#!/bin/bash
# 42_koema-outro-linux over real btrfs file systems, in image files: the entry of the other Linux is there, and not a
# byte of its file system changes, also when it was not shut down. As root and ONLY in a virtual machine: it mounts.
# In its own folder: the package build runs every test beside this one as an ordinary user.
set -eu
script=${1:-$(cd "$(dirname "$0")/../.." && pwd)/42_koema-outro-linux}
bad=0
no() { echo "FAIL: $1" >&2; bad=1; }
[ "$(id -u)" = 0 ] && systemd-detect-virt -q --vm || { echo "run it as root, in a virtual machine" >&2; exit 1; }
t=$(mktemp -d); top=$t/top; loop=
end() { ! mountpoint -q "$top" || umount "$top"; [ -z "$loop" ] || losetup -d "$loop"; rm -rf --one-file-system "$t"; }
trap end EXIT
mkdir "$top" "$t/bin"
# only the image is looked at, never a disk of the machine
printf '#!/bin/sh\necho "$LOOP btrfs"\n' > "$t/bin/lsblk"
for name in os-prober findmnt; do printf '#!/bin/sh\n' > "$t/bin/$name"; done
chmod +x "$t/bin/"*

# image cut|clean: a btrfs with a system in @, as the end of a session or as a power cut leaves it
image() {
    truncate -s 0 "$t/whole"; truncate -s 320M "$t/whole"; mkfs.btrfs -q "$t/whole"; mount -o loop "$t/whole" "$top"
    btrfs -q subvolume create "$top/@"; btrfs -q subvolume create "$top/@home"
    mkdir -p "$top/@/boot/grub" "$top/@/etc"; echo x > "$top/@/boot/grub/grub.cfg"; echo PRETTY_NAME=Neighbour > "$top/@/etc/os-release"
    sync; btrfs filesystem sync "$top"
    [ "$1" = clean ] || { dd if=/dev/urandom of="$top/@/saved" bs=100k count=1 conv=fsync status=none; cp "$t/whole" "$t/image"; }
    umount "$top"
    [ "$1" = cut ] || cp "$t/whole" "$t/image"
    loop=$(losetup --find --show "$t/image")
}
gone() { losetup -d "$loop"; loop=; }
sum() { sync; sha256sum < "$loop"; }
log_root() { btrfs inspect-internal dump-super "$loop" | awk '$1 == "log_root" { print $2 }'; }
listed() { LOOP=$loop PATH="$t/bin:$PATH" sh "$script" | grep -c "^menuentry 'Neighbour (on $loop, subvolume @)'"; }

for state in clean cut; do
    image $state
    [ "$state" = clean ] || [ "$(log_root)" != 0 ] || no "the image has no pending log: it proves nothing"
    before=$(sum)
    [ "$(listed)" = 1 ] || no "$state: the other system is not listed"
    [ "$(sum)" = "$before" ] || no "$state: the other system was written to (log_root is now $(log_root))"
    gone
done

# open in the file manager of this system while the menu is made
for how in ro rw; do
    image clean
    mount -o "$how" "$loop" "$top"
    [ "$(listed)" = 1 ] || no "mounted $how by the person: the other system is not listed"
    umount "$top"; gone
done
[ $bad = 0 ] && echo "outro linux do grub, em imagens: ok"
exit $bad
