#!/bin/sh
# Tests that zsh started outside ish, login or not, puts the managed bin directories ahead of the system ones.

nfailed=0
zsh=$(command -v zsh) || { echo "skip: no zsh"; exit 0; }
case "$zsh" in "$HOME"/*) zsh=/bin/zsh ;; esac
[ -x "$zsh" ] || { echo "skip: no system zsh"; exit 0; }

mkdir -p "${PWD}/../.work/tmp"
scratch=$(mktemp -d "${PWD}/../.work/tmp/zshenv.XXXXXX") || exit 1
trap 'rm -rf "$scratch"' 0
trap 'exit 1' HUP INT TERM
home=$scratch/home
mkdir -p "$home/.config/sh" "$home/.local/bin" "$home/.local/lib/harness-shims"
cp base/.zshenv base/.zprofile "$home/"
cp base/.config/sh/config.sh "$home/.config/sh/config.sh"
printf 'ZSHENV_LOCAL=seen\n' > "$home/.zshenv.local"

# expect <description> <zsh flags...>
expect () {
    description=$1
    shift
    # shellcheck disable=SC2016 # the zsh under test expands these
    out=$(env -i HOME="$home" TERM=dumb "$zsh" "$@" -c 'printf "%s|%s" "$PATH" "${ZSHENV_LOCAL-}"' 2>/dev/null)
    first=${out%%:*}
    path_part=${out%|*}
    rest=${path_part#*:}
    second=${rest%%:*}
    if [ "$first" = "$home/.local/lib/harness-shims" ] && [ "$second" = "$home/.local/bin" ] && [ "${out##*|}" = seen ]; then
        printf 'ok: %s\n' "$description"
    else
        printf 'FAIL: %s (got %s)\n' "$description" "$out"
        nfailed=$((nfailed + 1))
    fi
}

expect 'a non-login zsh reads the shared environment and the host-local file'
expect 'a login zsh keeps the managed directories first after /etc/zprofile' '-l'

echo "testing finished."
[ "$nfailed" -eq 0 ]
