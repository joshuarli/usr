#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) exit 2 ;;
esac
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
export SYNC_XSH_CACHE="$scratch/runtime-cache"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" --startup
mkdir -p "$scratch/home/.local/bin" "$scratch/repo" "$scratch/closed-path"
export HOME="$scratch/home"
ln -s "$root/dotfiles/base/.local/bin/mdtool" "$HOME/.local/bin/mdtool"
tool="$HOME/.local/bin/mdtool"
for stub in curl git python python3; do
    cat > "$scratch/closed-path/$stub" <<'BLOCKED'
#!/bin/sh
printf 'unexpected helper: %s\n' "$0" >&2
exit 73
BLOCKED
    chmod +x "$scratch/closed-path/$stub"
done
export XSH_MODULE_PATH="$scratch/no-modules"
(
    cd "$scratch/repo"
    PATH="$scratch/closed-path:$PATH" "$tool" selftest > "$scratch/out" 2> "$scratch/err"
)
test ! -s "$scratch/out"
printf 'mdtool selftest: 7/7 checks passed\n' > "$scratch/expected"
diff -u "$scratch/expected" "$scratch/err"
test -z "$(ls -A "$scratch/repo")"
PATH="$scratch/closed-path:$PATH" "$tool" commands > "$scratch/out" 2> "$scratch/err"
test ! -s "$scratch/err"
printf '%s\n' links anchors refs consumers pointers dups router check > "$scratch/expected"
diff -u "$scratch/expected" "$scratch/out"
PATH="$scratch/closed-path:$PATH" "$tool" --version > "$scratch/out" 2> "$scratch/err"
test ! -s "$scratch/err"
version=$(sed -n 's/^version = "\(.*\)"$/\1/p' "$root/tools/mdtool/pyproject.toml")
printf 'mdtool %s (source tree)\n' "$version" > "$scratch/expected"
diff -u "$scratch/expected" "$scratch/out"
printf '# Sample\n' > "$scratch/repo/example.md"
"$tool" --quiet anchors --root="$scratch/repo" -- example.md > "$scratch/out" 2> "$scratch/err"
test ! -s "$scratch/err"
printf 'example.md:1\t1\tsample\tSample\n' > "$scratch/expected"
diff -u "$scratch/expected" "$scratch/out"
printf 'mdtool staged symlink launcher passed\n'
