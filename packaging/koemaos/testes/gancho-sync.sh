#!/bin/sh
# The hook that puts the update on the disk runs after every other hook, on every transaction, and
# its command is one sync takes.
set -eu
here=$(cd "$(dirname "$0")/.." && pwd)
hook=zzz-koemaos-sync.hook
last=$( (echo "$hook"; for h in "$here"/../*/*.hook /usr/share/libalpm/hooks/*.hook; do echo "${h##*/}"; done) | LC_ALL=C sort -u | tail -n 1)
[ "$last" = "$hook" ] || { echo "$last would run after $hook" >&2; exit 1; }
for line in 'Operation = Install' 'Operation = Upgrade' 'Operation = Remove' 'Target = *' 'When = PostTransaction'; do
    grep -qxF "$line" "$here/$hook" || { echo "$hook: missing: $line" >&2; exit 1; }
done
command=$(sed -n 's/^Exec = //p' "$here/$hook")
paths=${command#/usr/bin/sync -f }
[ "$paths" = '/boot /etc /opt /usr /var' ] || { echo "$hook: not the sync of the packages' folders: $command" >&2; exit 1; }
# the same command on a folder of its own: the disks of who builds the package are not touched
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
/usr/bin/sync -f "$dir"
