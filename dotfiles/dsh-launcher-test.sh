#!/bin/sh
set -eu
unset DEEPSEEK_API_KEY

script_dir=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
repo_root=$(CDPATH='' cd -- "$script_dir/.." && pwd)
work_root="$repo_root/.work/tmp"
mkdir -p "$work_root"
test_root=$(mktemp -d "$work_root/dsh-launcher.XXXXXX")
trap 'rm -rf "$test_root"' 0
trap 'exit 1' HUP INT TERM

home="$test_root/home"
data="$home/data"
capture="$test_root/args"
bin="$data/dsh/bin"
mock_bin="$test_root/bin"
launcher="$home/.local/bin/dsh"
vault_capture="$test_root/vault"
mkdir -p "$bin" "$mock_bin" "$(dirname "$launcher")"
ln -s "$repo_root/dotfiles/base/.local/bin/dsh" "$launcher"

cat > "$mock_bin/vault" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$DSH_VAULT_CAPTURE"
[ "$1" = DEEPSEEK_API_KEY ] || exit 64
[ "$2" = -- ] || exit 64
shift 2
exec "$@"
EOF

cat > "$bin/dsh" <<'EOF'
#!/bin/sh
printf '%s\n' core > "$DSH_COMMAND_CAPTURE"
printf '%s\n' "$@" > "$DSH_CAPTURE"
printf '%s\n' "${DEEPSEEK_API_KEY:-}" > "$DSH_KEY_CAPTURE"
[ -z "${DSH_TELEMETRY_CAPTURE:-}" ] || printf '%s\n' "${DSH_TELEMETRY_DISABLED:-}" > "$DSH_TELEMETRY_CAPTURE"
EOF
cat > "$bin/dsh-tui" <<'EOF'
#!/bin/sh
printf '%s\n' tui > "$DSH_COMMAND_CAPTURE"
printf '%s\n' "$@" > "$DSH_CAPTURE"
printf '%s\n' "${DEEPSEEK_API_KEY:-}" > "$DSH_KEY_CAPTURE"
[ -z "${DSH_TELEMETRY_CAPTURE:-}" ] || printf '%s\n' "${DSH_TELEMETRY_DISABLED:-}" > "$DSH_TELEMETRY_CAPTURE"
[ -z "${DSH_PATH_CAPTURE:-}" ] || printf '%s\n' "$PATH" > "$DSH_PATH_CAPTURE"
EOF
chmod +x "$bin/dsh" "$bin/dsh-tui" "$mock_bin/vault"
PATH="$mock_bin:$PATH"
DSH_VAULT_CAPTURE="$vault_capture"
export PATH DSH_VAULT_CAPTURE

if output=$(HOME="$home" XDG_DATA_HOME="$data" DSH_CAPTURE="$capture" \
    DSH_COMMAND_CAPTURE="$test_root/command" \
    DSH_KEY_CAPTURE="$test_root/key" \
    DSH_PATH_CAPTURE="$test_root/path" \
    sh "$launcher" 2>&1); then
    :
else
    printf '%s\n' "$output" >&2
    exit 1
fi
[ "$(cat "$test_root/command")" = tui ]
[ "$(sed -n '1p' "$vault_capture")" = DEEPSEEK_API_KEY ]
[ "$(sed -n '2p' "$vault_capture")" = -- ]
[ "$(sed -n '1p' "$capture")" = --patch ]
[ "$(sed -n '2p' "$capture")" = "$repo_root/dotfiles/base/.local/bin/../../.config/dsh/tui.patch.yml" ]
[ "$(sed -n '1p' "$test_root/path" | cut -d: -f1)" = "$bin" ]
[ "$(sed -n '1p' "$test_root/path" | cut -d: -f2)" = "$data/nodejs/current/bin" ]
patch="$repo_root/dotfiles/base/.config/dsh/tui.patch.yml"
for plugin in session-log-deepseek plugin-package-inventory-deepseek; do
    awk -v id="$plugin" '$0 == "- id: " id { found = 1; next } found && /^- id:/ { exit } found && /enabled: false/ { disabled = 1; exit } END { exit !disabled }' "$patch"
done

if output=$(HOME="$home" XDG_DATA_HOME="$data" DSH_CAPTURE="$capture" \
    DSH_COMMAND_CAPTURE="$test_root/command" \
    DSH_KEY_CAPTURE="$test_root/key" \
    sh "$launcher" web --dump-config 2>&1); then
    :
else
    printf '%s\n' "$output" >&2
    exit 1
fi
[ "$(cat "$test_root/command")" = core ]
[ "$(sed -n '1p' "$vault_capture")" = DEEPSEEK_API_KEY ]
[ "$(sed -n '2p' "$vault_capture")" = -- ]
[ "$(sed -n '1p' "$capture")" = --profile ]
[ "$(sed -n '2p' "$capture")" = web ]
[ "$(sed -n '3p' "$capture")" = --patch ]
[ "$(sed -n '4p' "$capture")" = "$repo_root/dotfiles/base/.local/bin/../../.config/dsh/tui.patch.yml" ]
[ "$(sed -n '5p' "$capture")" = --dump-config ]

if output=$(HOME="$home" XDG_DATA_HOME="$data" DSH_CAPTURE="$capture" \
    DSH_COMMAND_CAPTURE="$test_root/command" \
    DSH_KEY_CAPTURE="$test_root/key" \
    sh "$launcher" --profile web --dump-config 2>&1); then
    :
else
    printf '%s\n' "$output" >&2
    exit 1
fi
[ "$(cat "$test_root/command")" = core ]
[ "$(sed -n '1p' "$vault_capture")" = DEEPSEEK_API_KEY ]
[ "$(sed -n '2p' "$vault_capture")" = -- ]
[ "$(sed -n '1p' "$capture")" = --profile ]
[ "$(sed -n '2p' "$capture")" = web ]
[ "$(sed -n '3p' "$capture")" = --patch ]
[ "$(sed -n '5p' "$capture")" = --dump-config ]

rm -f "$vault_capture"
if output=$(HOME="$home" XDG_DATA_HOME="$data" DSH_CAPTURE="$capture" \
    DSH_COMMAND_CAPTURE="$test_root/command" \
    DSH_KEY_CAPTURE="$test_root/key" \
    sh "$launcher" plugin --profile web add example 2>&1); then
    :
else
    printf '%s\n' "$output" >&2
    exit 1
fi
[ "$(cat "$test_root/command")" = core ]
[ ! -e "$vault_capture" ]
[ "$(sed -n '1p' "$capture")" = plugin ]

if output=$(HOME="$home" XDG_DATA_HOME="$data" DSH_CAPTURE="$capture" \
    DSH_COMMAND_CAPTURE="$test_root/command" \
    DSH_KEY_CAPTURE="$test_root/key" \
    sh "$launcher" tui --resume session-1 2>&1); then
    :
else
    printf '%s\n' "$output" >&2
    exit 1
fi
[ "$(cat "$test_root/command")" = tui ]
[ "$(sed -n '1p' "$vault_capture")" = DEEPSEEK_API_KEY ]
[ "$(sed -n '2p' "$vault_capture")" = -- ]
[ "$(sed -n '1p' "$capture")" = --patch ]
[ "$(sed -n '3p' "$capture")" = --resume ]
[ "$(sed -n '4p' "$capture")" = session-1 ]

if output=$(HOME="$home" XDG_DATA_HOME="$data" DSH_CAPTURE="$capture" \
    DSH_COMMAND_CAPTURE="$test_root/command" \
    DSH_KEY_CAPTURE="$test_root/key" \
    sh "$launcher" --profile tui --resume session-2 2>&1); then
    :
else
    printf '%s\n' "$output" >&2
    exit 1
fi
[ "$(cat "$test_root/command")" = tui ]
[ "$(sed -n '1p' "$vault_capture")" = DEEPSEEK_API_KEY ]
[ "$(sed -n '2p' "$vault_capture")" = -- ]
[ "$(sed -n '1p' "$capture")" = --patch ]
[ "$(sed -n '3p' "$capture")" = --resume ]
[ "$(sed -n '4p' "$capture")" = session-2 ]

rm -f "$vault_capture"
if output=$(env PATH="$bin:/usr/bin:/bin" HOME="$home" XDG_DATA_HOME="$data" \
    DSH_CAPTURE="$capture" DSH_COMMAND_CAPTURE="$test_root/command" \
    DSH_KEY_CAPTURE="$test_root/key" DEEPSEEK_API_KEY=fixture-key \
    sh "$launcher" web --dump-config 2>&1); then
    :
else
    printf '%s\n' "$output" >&2
    exit 1
fi
[ "$(cat "$test_root/command")" = core ]
[ "$(cat "$test_root/key")" = fixture-key ]
[ ! -e "$vault_capture" ]

rm -f "$test_root/command"
if output=$(env PATH="$bin:/usr/bin:/bin" HOME="$home" XDG_DATA_HOME="$data" \
    DSH_CAPTURE="$capture" DSH_COMMAND_CAPTURE="$test_root/command" \
    DSH_KEY_CAPTURE="$test_root/key" sh "$launcher" web 2>&1); then
    printf '%s\n' 'dsh unexpectedly started without a key source' >&2
    exit 1
fi
printf '%s\n' "$output" | grep -Fqx 'dsh: set DEEPSEEK_API_KEY or install vault with that entry'
[ ! -e "$test_root/command" ]

# Both launch routes carry the telemetry opt-out through vault to the runtime.
for profile in tui headless; do
    HOME="$home" XDG_DATA_HOME="$data" DSH_CAPTURE="$capture" \
        DSH_COMMAND_CAPTURE="$test_root/command" DSH_KEY_CAPTURE="$test_root/key" \
        DSH_TELEMETRY_DISABLED='' DSH_TELEMETRY_CAPTURE="$test_root/telemetry" \
        sh "$launcher" "$profile" --dump-config
    if [ "$(cat "$test_root/telemetry")" != 1 ]; then
        printf '%s\n' "dsh: telemetry opt-out did not reach $profile" >&2
        exit 1
    fi
done

# Update resolves sync beside the tracked launcher, not a dl command on PATH.
# Use a repo-shaped fixture so this test cannot invoke the real installer.
update_repo="$test_root/update-repo"
update_launcher="$update_repo/dotfiles/base/.local/bin/dsh"
mkdir -p "$(dirname "$update_launcher")"
cp "$repo_root/dotfiles/base/.local/bin/dsh" "$update_launcher"
if output=$(HOME="$home" DEEPSEEK_API_KEY=fixture-key sh "$update_launcher" headless 2>&1); then
    printf '%s\n' 'dsh unexpectedly started without its privacy overlay' >&2
    exit 1
fi
printf '%s\n' "$output" | grep -Fqx 'dsh: managed privacy configuration is missing or unreadable'
cat > "$update_repo/sync" <<'EOF'
#!/bin/sh
printf '%s\n' "$@" > "$DSH_UPDATE_CAPTURE"
EOF
if output=$(HOME="$home" DSH_UPDATE_CAPTURE="$test_root/update" \
    sh "$update_launcher" update 2>&1); then
    :
else
    printf '%s\n' "$output" >&2
    exit 1
fi
[ "$(sed -n '1p' "$test_root/update")" = tools ]
[ "$(sed -n '2p' "$test_root/update")" = dsh ]

if output=$(HOME="$home" DSH_UPDATE_CAPTURE="$test_root/update" \
    sh "$update_launcher" update --check 2>&1); then
    printf '%s\n' 'dsh update accepted an unsupported argument' >&2
    exit 1
fi
[ "$(sed -n '1p' "$test_root/update")" = tools ]
[ "$(sed -n '2p' "$test_root/update")" = dsh ]
