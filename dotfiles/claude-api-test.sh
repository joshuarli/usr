#!/bin/sh

set -eu

root=$(CDPATH='' cd -P "$(dirname "$0")/.." && pwd -P)
TMPDIR="$root/.work/tmp"
export TMPDIR
mkdir -p "$TMPDIR"
work=$(mktemp -d "$TMPDIR/claude-api-test.XXXXXX")
trap 'rm -rf "$work"' 0 HUP INT TERM

bin="$work/bin"
repo="$work/repo"
launcher="$root/dotfiles/base/.local/bin/claude-api"
args="$work/args"
calls="$work/calls"
expected="$work/expected"
output="$work/output"
error="$work/error"
mkdir -p "$bin" "$repo"
git -C "$repo" init -q

cat >"$bin/vault" <<'EOF'
#!/bin/sh
case ${1-} in
ls) [ "${FIXTURE_CASE-}" != vault-list ] || exit 46; printf '%s\n' ANTHROPIC_API_KEY ;;
ANTHROPIC_API_KEY)
	[ "${2-}" = -- ] || exit 64
	shift 2
	exec "$@"
	;;
*) exit 64 ;;
esac
EOF

cat >"$bin/claude" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" >"$CLAUDE_API_ARGS"
printf '%s\n' called >>"$CLAUDE_API_CALLS"
printf '%s\n' '{"type":"assistant","message":{"id":"m1","model":"claude-opus-5-6","usage":{"input_tokens":1000000,"output_tokens":0},"content":[{"type":"tool_use","name":"Bash","input":{"command":"echo hi"}}]}}'
[ "${FIXTURE_CASE-}" != no-usage ] || printf '%s\n' '{"type":"assistant","message":{"id":"m1","model":"claude-opus-5-6","content":[{"type":"tool_use","name":"Bash","input":{}}]}}'
if [ "${FIXTURE_CASE-}" = pricing ]; then
	printf '%s\n' '{"type":"assistant","message":{"id":"m2","model":"claude-opus-5-6","usage":{"input_tokens":1000000,"output_tokens":1000000,"cache_read_input_tokens":1000000,"cache_creation":{"ephemeral_5m_input_tokens":1000000,"ephemeral_1h_input_tokens":1000000}},"content":[{"type":"tool_use","name":"Bash","input":{}}]}}'
	printf '%s\n' '{"type":"assistant","message":{"id":"m3","model":"claude-sonnet-5-6","usage":{"input_tokens":1000000,"output_tokens":1000000,"cache_read_input_tokens":1000000,"cache_creation":{"ephemeral_5m_input_tokens":1000000,"ephemeral_1h_input_tokens":1000000}},"content":[{"type":"tool_use","name":"Bash","input":{}}]}}'
fi
printf '%s\n' '{"type":"result","subtype":"success","is_error":false,"result":"completed","num_turns":1,"duration_ms":0,"total_cost_usd":0}'
case ${FIXTURE_CASE-} in
provider|provider-summary) exit 42 ;;
later-failure) printf '%s\n' '{"type":"result","subtype":"error","is_error":true,"result":"failed","num_turns":1,"duration_ms":0,"total_cost_usd":0}' ;;
renderer) printf '%s\n' '{"type":"user","message":{"content":[{"type":"tool_result","is_error":true,"content":1}]}}' ;;
esac
EOF

cat >"$bin/editor" <<'EOF'
#!/bin/sh
for last in "$@"; do :; done
printf '%s\n' "$last" >"$EDITOR_FILE"
printf '%s\n' "$EDITOR_PROMPT" >"$last"
EOF

real_git=$(command -v git)
real_tee=$(command -v tee)
export real_git real_tee
cat >"$bin/git" <<'EOF'
#!/bin/sh
case ${FIXTURE_CASE-}:$3:$4 in
preflight:status:--porcelain|summary:diff:--stat|provider-summary:diff:--stat) exit 48 ;;
esac
exec "$real_git" "$@"
EOF
cat >"$bin/tee" <<'EOF'
#!/bin/sh
"$real_tee" "$@" || exit $?
[ "${FIXTURE_CASE-}" != tee ] || exit 49
EOF
chmod +x "$bin/vault" "$bin/claude" "$bin/editor" "$bin/git" "$bin/tee"

run() {
	(
		cd "$repo"
		umask 022
		PATH="$bin:$PATH" CLAUDE_API_ARGS="$args" CLAUDE_API_CALLS="$calls" "$launcher" "$@"
	) >"$output" 2>"$error"
}

fail() {
	printf '%s\n' "claude-api test: $1" >&2
	exit 1
}

if run --help; then
	:
else
	fail "help returned an error"
fi
[ ! -s "$error" ] || fail "help wrote to stderr"
grep -q 'only the first /skill-name' "$output" || fail "help omitted the print-mode caveat"
grep -q 'later /skill-name tokens' "$output" || fail "help omitted how later skill tokens are handled"
# shellcheck disable=SC2016 # $EDITOR is literal help text
grep -Fq 'opens $EDITOR' "$output" || fail "help omitted editor composition"
grep -Fq 'Defaults: unlimited budget, claude-opus-5-6, medium effort.' "$output" || fail "help omitted the defaults"

: >"$calls"
mkdir -p "$repo/.work/logs"
chmod 777 "$repo/.work/logs"
run --budget 7 --model test-model --effort low Review the cache /skill1 /skill2
log=$(sed -n 's/^raw log: //p' "$error")
python3 -c 'import os, sys; assert os.stat(sys.argv[1]).st_mode & 0o777 == 0o700; assert os.stat(sys.argv[2]).st_mode & 0o777 == 0o600' "$repo/.work/logs" "$log" || fail "log paths were not private"
cat >"$expected" <<'EOF'
-p
Review the cache /skill1 /skill2
--max-budget-usd
7
--dangerously-skip-permissions
--model
test-model
--effort
low
--output-format
stream-json
--verbose
EOF
cmp -s "$expected" "$args" || fail "prompt and options were not forwarded"
# shellcheck disable=SC2016 # $7 is literal budget text
grep -Fq '/ $7' "$output" || fail "capped budget was not shown in the cost display"
observed=$(grep -c '^called$' "$calls")
[ "$observed" -eq 1 ] || fail "launcher made an unexpected number of Claude calls"

run -- '/skill1 /skill2 inspect src/'
cat >"$expected" <<'EOF'
-p
/skill1 /skill2 inspect src/
--dangerously-skip-permissions
--model
claude-opus-5-6
--effort
medium
--output-format
stream-json
--verbose
EOF
cmp -s "$expected" "$args" || fail "default budget or prompt was wrong"
grep -Fq '**Bash**' "$output" || fail "cost display did not render the tool use"
if grep -Fq '/ $' "$output"; then
	fail "unlimited budget was rendered as a cap"
fi
observed=$(grep -c '^called$' "$calls")
[ "$observed" -eq 2 ] || fail "skill preflight called Claude separately"

EDITOR="$bin/editor --wait"
editor_file="$work/editor-file"
EDITOR_FILE="$editor_file"
EDITOR_PROMPT='Review the cache from the editor
and check /skill1'
export EDITOR EDITOR_FILE EDITOR_PROMPT
: >"$calls"
run
observed=$(grep -c '^called$' "$calls")
[ "$observed" -eq 1 ] || fail "editor prompt did not reach Claude"
prompt_file=$(cat "$editor_file")
[ ! -e "$prompt_file" ] || fail "editor temp file was left behind"
cat >"$expected" <<'EOF'
-p
Review the cache from the editor
and check /skill1
--dangerously-skip-permissions
--model
claude-opus-5-6
--effort
medium
--output-format
stream-json
--verbose
EOF
cmp -s "$expected" "$args" || fail "editor prompt and options were not forwarded"

EDITOR_PROMPT=''
if run; then
	fail "accepted an empty editor buffer"
else
	[ "$?" -eq 2 ] || fail "empty editor buffer returned the wrong status"
fi
grep -q 'no prompt entered' "$error" || fail "empty editor buffer was not reported"
observed=$(grep -c '^called$' "$calls")
[ "$observed" -eq 1 ] || fail "empty editor buffer started Claude"

EDITOR=''
if run; then
	fail "accepted a missing EDITOR"
else
	[ "$?" -eq 2 ] || fail "missing EDITOR returned the wrong status"
fi
grep -q 'EDITOR is not set' "$error" || fail "missing EDITOR was not reported"
observed=$(grep -c '^called$' "$calls")
[ "$observed" -eq 1 ] || fail "missing EDITOR started Claude"

if run ""; then
	fail "accepted an empty string as a prompt"
else
	[ "$?" -eq 2 ] || fail "empty string prompt returned the wrong status"
fi

# The historical price table remains accurate for audit, but no Fable launch is permitted.
grep -q 'startswith("claude-fable-5-2").*{i: 8,  o: 40, r: 0.2}' "$launcher" || fail "missing Fable 5.2 historical pricing"
for banned in fable fable-5-2 claude-fable-5-1 claude-fable-5-2 anthropic/claude-fable-5-2; do
  if run --model "$banned" test; then
    fail "accepted banned Fable model $banned"
  else
    [ "$?" -eq 2 ] || fail "Fable ban returned wrong status"
  fi
  grep -q 'prohibited Fable model' "$error" || fail "Fable rejection was not explicit"
done
observed=$(grep -c '^called$' "$calls")
[ "$observed" -eq 1 ] || fail "Fable rejection launched Claude"
if run --prompt example; then
	fail "accepted the removed --prompt option"
else
	[ "$?" -eq 2 ] || fail "removed --prompt option returned the wrong status"
fi
observed=$(grep -c '^called$' "$calls")
[ "$observed" -eq 1 ] || fail "invalid prompt started Claude"

for scenario in vault-list preflight provider tee renderer later-failure summary provider-summary; do
	FIXTURE_CASE=$scenario
	export FIXTURE_CASE
	: >"$calls"
	if run inspect; then
		fail "$scenario returned success"
	else
		case $scenario:$? in
		provider:42|provider-summary:42|tee:49|vault-list:1|preflight:1|renderer:*|later-failure:1|summary:1) : ;;
		*) fail "$scenario returned the wrong status" ;;
		esac
	fi
	if grep -qx completed "$output"; then
		fail "$scenario printed a successful final result"
	fi
	case $scenario in
	vault-list|preflight) [ ! -s "$calls" ] || fail "$scenario started Claude" ;;
	esac
done
FIXTURE_CASE=no-usage
export FIXTURE_CASE
run inspect
observed=$(grep -c 'Bash.*~[$]4' "$output")
[ "$observed" -eq 2 ] || fail "usage-free assistant event reset the estimate"
FIXTURE_CASE=pricing
export FIXTURE_CASE
run inspect
# shellcheck disable=SC2016 # prices are literal output
grep -Fq '~$41.2' "$output" || fail "Opus 5.6 token category pricing was wrong"
# shellcheck disable=SC2016 # prices are literal output
grep -Fq '~$59.8' "$output" || fail "Sonnet 5.6 token category pricing was wrong"
unset FIXTURE_CASE

printf '%s\n' 'claude-api tests passed'
