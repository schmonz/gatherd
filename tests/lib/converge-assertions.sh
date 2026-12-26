#!/bin/sh
# Invariants that must hold on a machine after a converge, checked on the machine
# itself. Run as root, by tests/test and tests/vm-converge. Exit 0 if all hold.
set -u
rc=0
verdict() { if [ "$2" -eq 0 ]; then echo "PASS: $1"; else echo "FAIL: $1"; rc=1; fi; }

# First member: pacman must still be able to prepare a transaction. Registering
# a repository in /etc/pacman.conf without downloading its database wedges every
# subsequent `pacman -S`, whatever the package, with "failed to prepare
# transaction (could not find database)". That shipped and reached a real
# machine, because the first task to trip over it was gated on
# `has_screen_backlight` -- and this VM has no backlight, so neither run touched
# it while every path they did take passed `update_cache:` and silently repaired
# the state on the way past.
(
if pacman -Sp --print-format '%n' bash >/dev/null 2>/tmp/gatherd-pacman-check; then
    exit 0
fi
echo "pacman cannot prepare a transaction:"
sed 's/^/  /' /tmp/gatherd-pacman-check
echo "repositories in /etc/pacman.conf with no database in /var/lib/pacman/sync:"
sed -n 's/^\[\(.*\)\]$/\1/p' /etc/pacman.conf | grep -vx options | while read -r repo; do
    [ -f "/var/lib/pacman/sync/$repo.db" ] || echo "  $repo"
done
exit 1
)
verdict "pacman can prepare a transaction" $?

# Second member: pacman's copy of every local repository must be the current one,
# or packages that arrived stay invisible to it. Every file:// repository in
# /etc/pacman.conf is checked rather than one by name, and one with no database
# at all is a failure, not a skip.
(
work=$(mktemp -d) || exit 1
trap 'rm -rf "$work"' EXIT
status=0

awk '/^\[/ { name = substr($0, 2, length($0) - 2) }
     /^Server *= *file:\/\// { sub(/^Server *= *file:\/\//, ""); print name "\t" $0 }' \
    /etc/pacman.conf > "$work/repos"

if [ ! -s "$work/repos" ]; then
    echo "no file:// repository is registered in /etc/pacman.conf"
    exit 1
fi

while IFS="$(printf '\t')" read -r name dir; do
    # $name.db, followed, is the path pacman fetches through -- not the
    # .db.tar.zst behind it, which can agree while the symlink is broken.
    repo="$dir/$name.db"
    synced="/var/lib/pacman/sync/$name.db"
    missing=
    for f in "$repo" "$synced"; do
        [ -f "$f" ] && continue
        echo "$name: $f does not exist"
        missing=yes
        status=1
    done
    # Per repository, not the shared $status: one bad repository must not stop
    # the next from being looked at, which is the whole reason for the loop.
    [ -z "$missing" ] || continue
    [ "$(md5sum <"$repo")" = "$(md5sum <"$synced")" ] && continue

    status=1
    echo "pacman's copy of $name is not the repository it copies:"
    echo "  $repo   $(date -r "$repo" '+%F %T')"
    echo "  $synced $(date -r "$synced" '+%F %T')"
    bsdtar -tf "$repo" | sed -n 's|^\(.*\)-[^-]*-[^-]*/$|\1|p' |
        LC_ALL=C sort -u > "$work/in-repo"
    pacman -Sl "$name" | awk '{print $2}' | LC_ALL=C sort > "$work/in-pacman"
    # Both directions. The reverse -- pacman's copy naming packages the
    # repository no longer has -- comes from a clock that stepped back or a
    # restored snapshot, not from paccache, which only ever reads
    # /var/cache/pacman/pkg. A failure that prints an empty list under a
    # heading is the kind people learn to ignore.
    comm -13 "$work/in-pacman" "$work/in-repo" |
        sed 's/^/  in the repository, invisible to pacman: /'
    comm -23 "$work/in-pacman" "$work/in-repo" |
        sed 's/^/  known to pacman, gone from the repository: /'
done < "$work/repos"

exit "$status"
)
verdict "pacman's copy of every local repository is current" $?

exit "$rc"
