#!/bin/sh
set -eu

root=$(CDPATH='' cd -P "$(dirname "$0")/.." && pwd -P)
TMPDIR="$root/.work/tmp"
export TMPDIR
mkdir -p "$TMPDIR"
work=$(mktemp -d "$TMPDIR/claude-gateways-test.XXXXXX")
trap 'rm -rf "$work"' 0
trap 'exit 1' HUP INT TERM

bin="$work/bin"
store="$work/store"
mkdir -p "$bin" "$store"
printf '%s' or-secret > "$store/OPENROUTER_API_KEY"
printf '%s' ds-secret > "$store/DEEPSEEK_API_KEY"
printf '%s' shared-secret > "$store/ANTHROPIC_AUTH_TOKEN"

cat > "$bin/vault" <<'EOF'
#!/bin/sh
while [ "$#" -gt 0 ] && [ "$1" != -- ]; do
	printf '%s\n' "$1" >> "$VAULT_REQUESTS"
	[ -f "$VAULT_STORE/$1" ] || exit 66
	value=$(cat "$VAULT_STORE/$1")
	export "$1=$value"
	shift
done
[ "${1-}" = -- ] || exit 64
shift
exec "$@"
EOF

cat > "$bin/claude" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$CLAUDE_ARGS"
printf '%s|%s|%s|%s\n' "${ANTHROPIC_AUTH_TOKEN-}" "${ANTHROPIC_BASE_URL-}" "${OPENROUTER_API_KEY-}" "${DEEPSEEK_API_KEY-}" > "$CLAUDE_ENV"
EOF
chmod +x "$bin/vault" "$bin/claude"

requests="$work/requests"
args="$work/args"
env_capture="$work/env"
nfailed=0

# check <description> <launcher> <wanted vault request> <wanted token> <wanted base URL> <argument...>
check() {
	description=$1 launcher=$2 want_request=$3 want_token=$4 want_url=$5
	shift 5
	: > "$requests"
	if ! PATH="$bin:$PATH" VAULT_STORE="$store" VAULT_REQUESTS="$requests" CLAUDE_ARGS="$args" CLAUDE_ENV="$env_capture" \
		"$root/dotfiles/base/.local/bin/$launcher" "$@" > "$work/out" 2>&1; then
		printf 'FAIL: %s (launcher failed: %s)\n' "$description" "$(cat "$work/out")"
		nfailed=$((nfailed + 1))
		return
	fi
	got_request=$(tr '\n' ' ' < "$requests")
	got_env=$(cat "$env_capture")
	want_env="$want_token|$want_url||"
	want_args=$(printf '%s\n' --dangerously-skip-permissions "$@")
	got_args=$(cat "$args")
	if [ "$got_request" = "$want_request " ] && [ "$got_env" = "$want_env" ] && [ "$got_args" = "$want_args" ]; then
		printf 'ok: %s\n' "$description"
	else
		printf 'FAIL: %s (vault asked [%s], claude env [%s], args [%s])\n' "$description" "$got_request" "$got_env" "$got_args"
		nfailed=$((nfailed + 1))
	fi
}

check 'claude-or requests only its own key and forwards arguments' claude-or OPENROUTER_API_KEY or-secret https://openrouter.ai/api --resume 'two words' -p
check 'claude-or runs without arguments' claude-or OPENROUTER_API_KEY or-secret https://openrouter.ai/api
check 'claude-ds requests only its own key and forwards arguments' claude-ds DEEPSEEK_API_KEY ds-secret https://api.deepseek.com/anthropic --resume 'two words' -p
check 'claude-ds runs without arguments' claude-ds DEEPSEEK_API_KEY ds-secret https://api.deepseek.com/anthropic

if [ "$nfailed" -ne 0 ]; then
	printf '%s claude gateway launcher check(s) failed\n' "$nfailed" >&2
	exit 1
fi
