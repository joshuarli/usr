#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
sh "$here/native-cli-test.sh"
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) exit 2 ;;
esac
export XSH_MODULE_PATH="$root/tools/mdtool"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/prose_pointers_test.xsh"
for test in anchors check-findings consumers duplicates markdown-references metadata references-audit references-commands references-spans router rst site-links source-comments template-links; do
    sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$here/$test-test.xsh"
done
sh "$here/metadata-test.sh"
sh "$here/composite-cli-test.sh"
sh "$here/deleted-paths-test.sh"
