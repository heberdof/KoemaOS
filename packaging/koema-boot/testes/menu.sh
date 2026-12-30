#!/bin/sh
# The boot menu when pacman updates koema-boot and not koema-hw (GPL-3.0-or-later). The fonts of the theme are loaded
# by lines of grub.cfg, which grub-mkconfig writes from the fonts it finds in the folder of the theme at that moment;
# the theme itself is copied there again on every upgrade, with the fonts of the scale of the screen of the day. A
# theme with other fonts and a menu that was not made again: GRUB does not find the files it is told to load, and
# writes the menu in another font. The transaction is played in a folder standing in for /, with a stand-in for
# grub-mkconfig; the theme, its copy and the hooks are the real ones.
# Needs grub-mkfont (the grub package) and Inter.ttc (inter-font).
# Usage: sh packaging/koema-boot/testes/menu.sh
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
hw=$here/../koema-hw
fail() { echo "FAIL: $1" >&2; exit 1; }
# as root a slip would reach the real /boot
[ "$(id -u)" != 0 ] || fail "run it as an ordinary user, never as root"
inter=${INTER_TTC:-/usr/share/fonts/inter/Inter.ttc}
[ -f "$inter" ] || { echo "SKIP: no $inter (inter-font)"; exit 0; }
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
r=$t/raiz
cfg=$r/boot/grub/grub.cfg
theme=$r/boot/grub/themes/koema
mkdir -p "$t/bin" "$r/boot/grub" "$r/etc" "$r/usr/share/koema-boot" "$r/sys/class/drm/card0-DP-1"
echo LANG=pt_BR.UTF-8 > "$r/etc/locale.conf"
echo connected > "$r/sys/class/drm/card0-DP-1/status"
"$here/monta-tema.sh" "$inter" "$r/usr/share/koema-boot/grub" 100 133 200

# the lines of the theme as 00_header writes them, and this system's entry
cat > "$t/bin/grub-mkconfig" <<EOF
#!/bin/sh
[ "\$1" = -o ] || exit 2
{
    echo "insmod gfxmenu"
    for f in "$theme"/*.pf2; do echo "loadfont (\\\$root)/boot/grub/themes/koema/\${f##*/}"; done
    echo "set theme=(\\\$root)/boot/grub/themes/koema/theme.txt"
    echo "export theme"
    echo "menuentry 'KoemaOS Linux, with Linux linux' --class os \\\$menuentry_id_option 'gnulinux-linux-advanced-abc' {"
    printf '\tinitrd /boot/initramfs-linux.img\n}\n'
} > "\$2"
EOF
chmod +x "$t/bin/grub-mkconfig"
ln -s "$here/koema-boot" "$t/bin/koema-boot"
code=0; "$t/bin/grub-mkconfig" none || code=$?
[ "$code" = 2 ] || fail "the stand-in does not run in $t (noexec?): set TMPDIR to another folder"

# the script of the other package, with every path of the system pointed at the stand-ins
sed -e "s|^PATH=/usr/bin;|PATH=$t/bin:/usr/bin;|" -e "s|/usr/bin/koema-boot|$t/bin/koema-boot|g" \
    -e "s|/boot/grub|$r/boot/grub|g" "$hw/koema-hw-menu.sh" > "$t/menu"
grep -qF "PATH=$t/bin:/usr/bin;" "$t/menu" || fail "koema-hw-menu.sh does not set its PATH as expected: not run"

# installed <folder of a package> <hook>: the name the recipe gives it in the hooks of pacman
installed() {
    line=$(grep "^ *install -Dm644 $2 " "$1/PKGBUILD") || fail "the recipe of ${1##*/} does not install $2"
    case $line in
        *'-t "$pkgdir/usr/share/libalpm/hooks"') echo "$2" ;;
        *'"$pkgdir/usr/share/libalpm/hooks/'*.hook'"') name=${line##*/}; echo "${name%?}" ;;
        *) fail "the recipe of ${1##*/} does not install $2 as a hook: $line" ;;
    esac
}
tema=$(installed "$here" koema-boot-tema.hook)
menu=$(installed "$hw" koema-hw-menu.hook)
# the order of pacman: by the names the files have once installed
hooks=$(printf '%s\n' "$tema" "$menu" | sed 's/\.hook$//' | LC_ALL=C sort)

# upgraded <package>: the hooks that pacman runs after a transaction with that package alone
upgraded() {
    for hook in $hooks; do
        case $hook.hook in
            # its trigger is the files of the theme, all of koema-boot
            "$tema") [ "$1" != koema-boot ] || "$here/koema-boot" grub-tema --raiz "$r" ;;
            "$menu") ! grep -qx "Target = $1" "$hw/koema-hw-menu.hook" || sh "$t/menu" ;;
        esac
    done
}
screen() { echo "$1" > "$r/sys/class/drm/card0-DP-1/modes"; }
# what the menu loads is what is in the folder, and the theme asks for no font but those
agrees() {
    loaded=$(sed -n 's|^loadfont .*/||p' "$cfg")
    [ "$loaded" = "$(cd "$theme" && ls ./*.pf2 | sed 's|^\./||')" ] ||
        fail "$1: the menu loads $(echo $loaded), and the theme has $(cd "$theme" && echo *.pf2)"
    asked=$(sed -n 's/^[^#]*font[ =:]*"Inter Regular \([0-9]*\)".*/inter-\1.pf2/p' "$theme/theme.txt" | sort -u)
    [ -n "$asked" ] && [ "$asked" = "$loaded" ] || fail "$1: the menu loads $(echo $loaded), and the theme asks for $(echo $asked)"
}

# the machine as the installer leaves it, on a screen of 1080 lines
screen 1920x1080
"$here/koema-boot" grub-tema --raiz "$r"
"$t/bin/grub-mkconfig" -o "$cfg"
agrees "installed"

# koema-boot alone, the same screen; then on another one, whose theme has other fonts; then back
for size in 1920x1080 2560x1440 3840x2160 1920x1080; do
    screen "$size"
    upgraded koema-boot
    agrees "koema-boot alone, on a screen of $size"
done
grep -q "^menuentry 'KoemaOS' " "$cfg" || fail "the menu made again does not have the plain names"

echo "menu do koema-boot: ok"
