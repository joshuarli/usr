#!/bin/sh
set -eu
baseline=${1:?pass the prechange checkout root}
jaq=${JAQ:?pass the pinned jaq executable as JAQ}
expected=93231fd047d59f98538095c74cb1f22bb38bf95b845275543a823c8556a22ef7
actual=$(sha256sum "$jaq")
[ "${actual%% *}" = "$expected" ]
script_dir=$(dirname "$0")
root=$(CDPATH='' cd -- "$script_dir/../../.." && pwd -P)
cache=${SYNC_XSH_CACHE:-${XDG_CACHE_HOME:-$HOME/.cache}/usr-xsh}
scratch=$(mktemp -d "${TMPDIR:-$root/.work/tmp}/session-parity.XXXXXX")
trap 'rm -rf "$scratch"' 0
trap 'rm -rf "$scratch"; trap - INT; kill -INT "$$"' INT
trap 'rm -rf "$scratch"; trap - TERM; kill -TERM "$$"' TERM
mkdir -p "$scratch/home/.pi/agent/sessions/p" "$scratch/bin"
ln -s "$jaq" "$scratch/bin/jaq"
file=$scratch/home/.pi/agent/sessions/p/case.jsonl
run_report() {
  env -i HOME="$scratch/home" SYNC_XSH_CACHE="$cache" USR_ADMISSION=off PATH="$scratch/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    sh "$1/dotfiles/base/.local/bin/session-inspect" cost pi --since 2026-12-20T00:00:00Z --json --home "$scratch/home"
}
printf '%s\377%s\n' '{"type":"message","timestamp":"2026-12-21T00:00:00Z","ignored":"' '","message":{"role":"assistant","model":"m","usage":{"input":1}}}' > "$file"
run_report "$baseline" > "$scratch/before" 2> "$scratch/before.err"
if run_report "$root" > "$scratch/after" 2> "$scratch/after.err"; then
  printf 'expected current consumer to reject invalid UTF-8 in an ignored field\n' >&2
  exit 1
fi
model=$("$jaq" -r '.models[0].model' "$scratch/before")
[ "$model" = m ]
printf 'invalid UTF-8 in ignored field: baseline accepts; current consumer rejects\n'
printf '%s\n' '{"type":"message","timestamp":"2026-12-21T00:00:00Z","ignored":999999999999999999999999999999999999,"message":{"role":"assistant","model":"m","usage":{"input":1}}}' > "$file"
run_report "$baseline" > "$scratch/before" 2> "$scratch/before.err"
if run_report "$root" > "$scratch/after" 2> "$scratch/after.err"; then
  printf 'expected current consumer to reject an oversized integer in an ignored field\n' >&2
  exit 1
fi
count=$("$jaq" -r '.models | length' "$scratch/before")
[ "$count" = 1 ]
printf 'oversized integer in ignored field: baseline counts call; current consumer rejects\n'
