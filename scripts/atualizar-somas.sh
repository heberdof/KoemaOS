#!/bin/sh
# Usage: scripts/atualizar-somas.sh <version of the KoemaDE release, e.g. 0.1.0> [pkgrel]
# Points the seven packages that build KoemaDE's code at its release tarball (the tag v<version> of
# github.com/heberdof/KoemaDE): sets pkgver, goes back to pkgrel=1 and fills the checksum of the
# downloaded tarball (updpkgsums, from pacman-contrib). The tag must exist. When the recipes changed and
# the release did not, give the pkgrel: one more than the published one.
set -eu

version=${1:?usage: atualizar-somas.sh <KoemaDE version, e.g. 0.1.0> [pkgrel]}
pkgrel=${2:-1}
case $pkgrel in *[!0-9]* | 0*) echo "atualizar-somas: $pkgrel is not a pkgrel" >&2; exit 2 ;; esac
root=$(cd "$(dirname "$0")/.." && pwd)

for name in koema-comp koema-shell koema-painel koema-loja koema-login koema-lock koema-hw; do
    sed -i "s/^pkgver=.*/pkgver=$version/; s/^pkgrel=.*/pkgrel=$pkgrel/" "$root/packaging/$name/PKGBUILD"
    (cd "$root/packaging/$name" && updpkgsums)
done
