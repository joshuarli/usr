#!/bin/sh
# Tests for the zsh and bash shims: they exec the real shell with unchanged arguments, refuse to run a command when no shell exists, and keep the caller's PATH order.

shim="${PWD}/darwin/.local/bin/zsh"
nfailed=0

mkdir -p "${PWD}/../.work/tmp"
scratch=$(mktemp -d "${PWD}/../.work/tmp/zsh-shim.XXXXXX") || exit 1
trap 'rm -rf "$scratch"' 0
mkdir -p "$scratch/config/sh" "$scratch/empty" "$scratch/withzsh"
: > "$scratch/config/sh/config.sh"
cat > "$scratch/withzsh/zsh" <<'EOF'
#!/bin/sh
printf 'real-zsh'
printf ' [%s]' "$@"
EOF
chmod +x "$scratch/withzsh/zsh"

# expect <description> <wanted exit> <wanted stdout> <PATH dir> <shim args...>
expect () {
    description=$1 wanted_status=$2 wanted_out=$3 dir=$4
    shift 4
    out=$(env -u AGENT -u AI_AGENT -u CLAUDECODE -u CLAUDE_CODE_SESSION_ID -u OPENCODE_SESSION_ID -u CODEX_THREAD_ID \
        XDG_CONFIG_HOME="$scratch/config" PATH="$dir" "$shim" "$@" 2>/dev/null)
    status=$?
    if [ "$status" = "$wanted_status" ] && [ "$out" = "$wanted_out" ]; then
        printf 'ok: %s\n' "$description"
    else
        printf 'FAIL: %s (wanted %s %s, got %s %s)\n' "$description" "$wanted_status" "$wanted_out" "$status" "$out"
        nfailed=$((nfailed + 1))
    fi
}

expect 'a real zsh receives the arguments unchanged' 0 'real-zsh [-c] [-l] [echo hi]' "$scratch/withzsh" -c -l 'echo hi'
expect 'a command is refused when no zsh exists' 127 '' "$scratch/empty" -c 'echo ran'
expect 'a login command is refused when no zsh exists' 127 '' "$scratch/empty" -lc 'echo ran'

# Agent contexts run -c commands under zsh's sh emulation and other invocations with SH_WORD_SPLIT.
agent_env () {
    env -u AGENT -u AI_AGENT -u CLAUDE_CODE_SESSION_ID -u OPENCODE_SESSION_ID -u CODEX_THREAD_ID "$@"
}
out=$(agent_env CLAUDECODE=1 XDG_CONFIG_HOME="$scratch/config" PATH="$scratch/withzsh" "$shim" script.sh arg 2>/dev/null)
if [ "$out" = "real-zsh [-o] [SH_WORD_SPLIT] [script.sh] [arg]" ]; then
    printf 'ok: a script operand keeps SH_WORD_SPLIT\n'
else
    printf 'FAIL: script operand (got %s)\n' "$out"
    nfailed=$((nfailed + 1))
fi

if [ -x /bin/zsh ]; then
    mkdir -p "$scratch/realzsh"
    ln -sf /bin/zsh "$scratch/realzsh/zsh"
    # agent_case <description> <wanted stdout> <marker> <shim args...>
    agent_case () {
        description=$1 wanted=$2 marker=$3
        shift 3
        out=$(agent_env "$marker=1" XDG_CONFIG_HOME="$scratch/config" PATH="$scratch/realzsh:/usr/bin:/bin:/usr/sbin:/sbin" "$shim" "$@" 2>&1)
        if [ "$out" = "$wanted" ]; then
            printf 'ok: %s\n' "$description"
        else
            printf 'FAIL: %s (wanted %s, got %s)\n' "$description" "$wanted" "$out"
            nfailed=$((nfailed + 1))
        fi
    }
    # shellcheck disable=SC2016 # the expansions belong to the inner zsh, not this test shell
    {
        for marker in AGENT AI_AGENT CLAUDECODE CLAUDE_CODE_SESSION_ID OPENCODE_SESSION_ID CODEX_THREAD_ID; do
            agent_case "$marker leaves \$b:t alone" 'ref/x:tighten.md' "$marker" -c 'b=ref/x; echo $b:tighten.md'
        done
        agent_case 'words split' '[a][b][c]' CLAUDECODE -c 'x="a b c"; for i in $x; do printf "[%s]" "$i"; done'
        agent_case 'an unmatched glob stays literal' 'nm:*.zzqq' CLAUDECODE -c 'echo nm:*.zzqq'
        agent_case 'path is an ordinary variable' 'ok' CODEX_THREAD_ID -lc 'path=/nonexistent; command -v ls >/dev/null && echo ok'
        agent_case 'the name and arguments reach the command' 'n [a b] [c]' CLAUDECODE -c 'printf "%s" "$0"; printf " [%s]" "$@"' n 'a b' c
        agent_case 'the wrapper variables are gone' 'unset' CLAUDECODE -c 'echo "${__usr_agent_cmd-unset}"'
        agent_case 'pipefail carries over' '1' CLAUDECODE -o pipefail -c 'false | true; echo $?'
        agent_case 'errexit carries over' '' CLAUDECODE -ec 'false; echo ran'
        wrapper='source "$1" 2>/dev/null || true && \builtin setopt NO_EXTENDED_GLOB 2>/dev/null || true && eval '"'"'b=ref/x; echo $b:t'"'"
    }
    status=$(agent_env CLAUDECODE=1 XDG_CONFIG_HOME="$scratch/config" PATH="$scratch/realzsh:/usr/bin:/bin:/usr/sbin:/sbin" "$shim" -c 'exit 7' >/dev/null 2>&1; echo $?)
    if [ "$status" = 7 ]; then
        printf 'ok: the exit status is the command status\n'
    else
        printf 'FAIL: exit status (got %s)\n' "$status"
        nfailed=$((nfailed + 1))
    fi
    printf 'f () { :; }\nsetopt extendedglob\n' > "$scratch/snapshot.sh"
    agent_case 'the claude snapshot wrapper runs emulated' 'ref/x:t' CLAUDECODE -c "$wrapper" zsh "$scratch/snapshot.sh"
fi

# A missing shared config under a privileged HOME is not a warning: root
# has no user config, and doas keeps HOME=/root.
for shell in "${PWD}/darwin/.local/bin/zsh" "${PWD}/base/.local/bin/bash"; do
    err=$(env -u XDG_CONFIG_HOME PATH="$scratch/withzsh:/usr/bin:/bin" HOME=/root "$shell" -c 'printf x' 2>&1 >/dev/null)
    if [ -z "$err" ]; then
        printf 'ok: %s stays quiet under HOME=/root\n' "${shell##*/}"
    else
        printf 'FAIL: %s warned under HOME=/root: %s\n' "${shell##*/}" "$err"
        nfailed=$((nfailed + 1))
    fi
done

# The shared config must not move user directories ahead of a caller's PATH.
mkdir -p "$scratch/home/.local/bin" "$scratch/first"
for name in zsh bash; do
    cat > "$scratch/first/$name" <<'EOF'
#!/bin/sh
printf %s "${PATH%%:*}"
EOF
    chmod +x "$scratch/first/$name"
done
managed=$(HOME="$scratch/home" PATH=/usr/bin:/bin sh -c '. "$1"; printf %s "$PATH"' sh "${PWD}/base/.config/sh/config.sh")
for shell in "${PWD}/darwin/.local/bin/zsh" "${PWD}/base/.local/bin/bash"; do
    out=$(agent_env HOME="$scratch/home" XDG_CONFIG_HOME="${PWD}/base/.config" PATH="$scratch/first:$managed" "$shell" -c : 2>/dev/null)
    if [ "$out" = "$scratch/first" ]; then
        printf 'ok: %s keeps the caller PATH order\n' "${shell##*/}"
    else
        printf 'FAIL: %s moved %s ahead of the caller PATH\n' "${shell##*/}" "$out"
        nfailed=$((nfailed + 1))
    fi
done

# The shared config must replace TERM values that have no terminfo entry.
expect_term () {
    description=$1 given=$2 wanted=$3
    out=$(HOME="$scratch/home" TERM="$given" sh -c '. "$1"; printf %s "${TERM-}"' sh "${PWD}/base/.config/sh/config.sh")
    if [ "$out" = "$wanted" ]; then
        printf 'ok: %s\n' "$description"
    else
        printf 'FAIL: %s (wanted %s, got %s)\n' "$description" "$wanted" "$out"
        nfailed=$((nfailed + 1))
    fi
}

expect_term 'network is replaced with a usable terminal' network xterm-256color
expect_term 'a valid terminal is left alone' xterm-256color xterm-256color

echo "testing finished."
[ "$nfailed" -eq 0 ]
