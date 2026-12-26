#!/bin/sh
# Makes the GRUB menu again, for koema-hw-menu.hook. The new menu is made beside the one in use and takes its place
# only if it starts this system. No grub.cfg (the image being built, the installer's target before GRUB is there,
# another boot loader): nothing to do.
# as root: the tools by their names below, and the names inside those tools, are the system's
PATH=/usr/bin; export PATH
cfg=/boot/grub/grub.cfg
new=$cfg.koema-hw
[ -f "$cfg" ] || exit 0
trap 'rm -f "$new"' EXIT

# 'gnulinux-...' is the id 10_linux gives this system's entries, in every language; the entries of another Linux
# begin with 'osprober- or 'koema-outro-linux-. One of them has to load a boot image: without it (mkinitcpio failed)
# the initrd line is not there, or has only the processor's microcode
starts() {
    awk "/^[ \t]*menuentry /{ own = /'gnulinux-/ }
        own && /^[ \t]*initrd[ \t].*\/(initr|booster-)/{ ok = 1 }
        END { exit !ok }" "$1"
}
if ! grub-mkconfig -o "$new" || ! starts "$new"; then
    echo "koema-hw: the new boot menu failed or has no entry that starts this system; the previous one stays in $cfg" >&2
    exit 0
fi
# the plain names of the entries (koema-boot): a menu that stays with grub-mkconfig's titles still boots
[ ! -x /usr/bin/koema-boot ] || /usr/bin/koema-boot grub-cfg "$new" || true
chmod --reference="$cfg" "$new" 2>/dev/null || true
mv -f "$new" "$cfg"
