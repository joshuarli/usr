#!/bin/sh
# Pack each binary in DIST with the notices into a reproducible .tar.xz and write SHA256SUMS.
set -eu
[ "$#" -eq 2 ] || { echo "usage: usr-hook-archive.sh DIST NOTICES" >&2; exit 2; }
dist=$1
notices_dir=$(mktemp -d)
trap 'rm -rf "$notices_dir"' EXIT
cp "$2" "$notices_dir/THIRD-PARTY-NOTICES.txt"
chmod 644 "$notices_dir/THIRD-PARTY-NOTICES.txt"
for f in "$dist"/*; do
  chmod 755 "$f"
  tar --sort=name --mtime=@0 --owner=0 --group=0 --numeric-owner -cJf "$f.tar.xz" \
    -C "$dist" "$(basename "$f")" -C "$notices_dir" THIRD-PARTY-NOTICES.txt
done
cd "$dist"
sha256sum ./*.tar.xz | sed 's|  \./|  |' | LC_ALL=C sort -k2 > SHA256SUMS
sha256sum -c SHA256SUMS
