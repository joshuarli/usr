#!/bin/sh
set -eu

repo=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd)
sh "$repo/sync" list | grep -qx rg
mkdir -p "$repo/.work/tmp"
fixture=$(mktemp -d "$repo/.work/tmp/doctor-test.XXXXXX")
trap 'rm -rf "$fixture"' EXIT
trap 'exit 130' HUP INT TERM

mkdir -p "$fixture/dotfiles/base/.config" "$fixture/dotfiles/base/.agents/instructions" \
    "$fixture/dotfiles/base/.agents/skills/example" "$fixture/dotfiles/linux/.config" \
    "$fixture/dotfiles" "$fixture/home/.local/bin" "$fixture/tmp" "$fixture/mock" "$fixture/tools/sync"
cp "$repo/sync" "$fixture/sync"
cp "$repo/harnesses.json" "$fixture/harnesses.json"
mkdir -p "$fixture/tools/policy"
cp "$repo/tools/sync/capabilities.py" "$fixture/tools/sync/"
cp "$repo/tools/policy/policy.generated.json" "$fixture/tools/policy/"
cp "$repo/tools/sync/main.py" "$repo/tools/sync/dag.py" "$repo/tools/sync/uninstall.py" \
   "$repo/tools/sync/ownership.py" "$repo/tools/sync/links.py" \
   "$repo/tools/sync/link_plan.py" "$repo/tools/sync/link_apply.py" "$repo/tools/sync/link_recovery.py" "$repo/tools/sync/report.py" \
   "$repo/tools/sync/harnesses.py" "$repo/tools/sync/pi_extensions.py" "$repo/tools/sync/pi_auth.py" "$repo/tools/sync/auth.py" "$fixture/tools/sync/"
cp "$repo/dotfiles/doctor" "$fixture/dotfiles/doctor"
printf '#!/bin/sh\nexit 0\n' > "$fixture/dotfiles/migrate-pinact.sh"
printf '%s\n' 'def default_tools(os_name, arch, profile, server_tools=None, *, musl_loader=None, rustup=False, harness_switches=None):' '    return ["testtool"]' '' 'def agent_desktop_bundle_problem(binary):' '    raise AssertionError("unexpected desktop probe")' '' 'CTRS_GUEST_FILES = ("Image", "initramfs.cpio", "data.img")' '' 'class SkipInstall(Exception):' '    pass' '' 'class Installer:' '    def __init__(self, home, env=None):' '        self.claims = []' '        self.removed = set()' '        self.changed = False' '    def install(self, tool):' '        raise SkipInstall(tool, "fixture")' > "$fixture/tools/sync/installer.py"
printf '#!/bin/sh\nprintf "Linux\\n"\n' > "$fixture/mock/uname"
printf '#!/bin/sh\nexit 0\n' > "$fixture/home/.local/bin/testtool"
printf '#!/bin/sh\nexit 0\n' > "$fixture/home/.local/bin/uv"
chmod +x "$fixture/home/.local/bin/uv" "$fixture/home/.local/bin/testtool"
printf 'configured\n' > "$fixture/dotfiles/base/.config/example.conf"
printf 'instructions\n' > "$fixture/dotfiles/base/.agents/instructions/AGENTS.md"
printf 'skills\n' > "$fixture/dotfiles/base/.agents/skills/example/SKILL.md"
printf 'linux\n' > "$fixture/dotfiles/linux/.config/linux.conf"
printf '#!/usr/bin/env python3\nimport sys\n' > "$fixture/tools/sync/claude-worker.py"
chmod +x "$fixture/mock/uname"
git -C "$fixture" init -q
git -C "$fixture" add dotfiles/base dotfiles/linux

export HOME="$fixture/home" TARGET="$fixture/home" XDG_STATE_HOME="$fixture/state" TMPDIR="$fixture/tmp" DL_PROFILE=server
PATH="$fixture/mock:$PATH"; export PATH

sh "$fixture/sync" links > "$fixture/link-output"
sh "$fixture/sync" doctor > "$fixture/healthy"
grep -q 'ok: doctor passed' "$fixture/healthy"
[ -L "$HOME/.config/example.conf" ]

rm "$HOME/.config/example.conf"
if sh "$fixture/sync" doctor > "$fixture/missing"; then
    echo 'doctor failed to detect missing link' >&2; exit 1
fi
grep -q '^ *LINK:' "$fixture/missing"
[ ! -e "$HOME/.config/example.conf" ]

printf 'foreign\n' > "$HOME/.config/example.conf"
if sh "$fixture/sync" doctor > "$fixture/conflict"; then
    echo 'doctor failed to detect conflict' >&2; exit 1
fi
grep -q '^ *CONFLICT:' "$fixture/conflict"
[ "$(cat "$HOME/.config/example.conf")" = foreign ]

rm "$HOME/.config/example.conf"
sh "$fixture/sync" links > "$fixture/relink-output"
rm "$HOME/.local/bin/testtool"
if sh "$fixture/sync" doctor > "$fixture/missing-tool"; then
    echo 'doctor failed to detect missing default tool' >&2; exit 1
fi
grep -q 'missing: testtool' "$fixture/missing-tool"

printf '#!/bin/sh\nexit 0\n' > "$HOME/.local/bin/testtool"
chmod +x "$HOME/.local/bin/testtool"
rm "$HOME/.agents/instructions/AGENTS.md"
if sh "$fixture/sync" doctor > "$fixture/missing-agent"; then
    echo 'doctor failed to detect missing agent instructions' >&2; exit 1
fi
grep -q 'canonical agent instructions are unavailable' "$fixture/missing-agent"

sh "$fixture/sync" links > "$fixture/relink-agents"
printf '%s\n' 'def default_tools(os_name, arch, profile, server_tools=None, *, musl_loader=None, rustup=False, harness_switches=None):' '    return ["ffmpeg"]' '' 'def agent_desktop_bundle_problem(binary):' '    raise AssertionError("unexpected desktop probe")' '' 'CTRS_GUEST_FILES = ("Image", "initramfs.cpio", "data.img")' '' 'class SkipInstall(Exception):' '    pass' '' 'class Installer:' '    def __init__(self, home, env=None):' '        self.claims = []' '        self.removed = set()' '        self.changed = False' '    def install(self, tool):' '        raise SkipInstall(tool, "fixture")' > "$fixture/tools/sync/installer.py"
printf '#!/bin/sh\nexit 0\n' > "$HOME/.local/bin/ffmpeg"
chmod +x "$HOME/.local/bin/ffmpeg"
if sh "$fixture/sync" doctor > "$fixture/half-pair"; then
    echo 'doctor accepted ffmpeg without ffprobe' >&2; exit 1
fi
grep -q 'missing: ffmpeg (~/.local/bin/ffprobe)' "$fixture/half-pair"
if grep -q 'missing: ffmpeg (~/.local/bin/ffmpeg)' "$fixture/half-pair"; then
    echo 'doctor reported the present ffmpeg launcher' >&2; exit 1
fi
printf '#!/bin/sh\nexit 0\n' > "$HOME/.local/bin/ffprobe"
chmod +x "$HOME/.local/bin/ffprobe"
sh "$fixture/sync" doctor > "$fixture/full-pair"
grep -q 'ok: doctor passed' "$fixture/full-pair"

printf '%s\n' 'def default_tools(os_name, arch, profile, server_tools=None, *, musl_loader=None, rustup=False, harness_switches=None):' '    return ["gluon", "lz"]' '' 'def agent_desktop_bundle_problem(binary):' '    raise AssertionError("unexpected desktop probe")' '' 'CTRS_GUEST_FILES = ("Image", "initramfs.cpio", "data.img")' '' 'class SkipInstall(Exception):' '    pass' '' 'class Installer:' '    def __init__(self, home, env=None):' '        self.claims = []' '        self.removed = set()' '        self.changed = False' '    def install(self, tool):' '        raise SkipInstall(tool, "fixture")' > "$fixture/tools/sync/installer.py"
for launcher in meson ninja gluon-build less; do
    printf '#!/bin/sh\nexit 0\n' > "$HOME/.local/bin/$launcher"
    chmod +x "$HOME/.local/bin/$launcher"
done
sh "$fixture/sync" doctor > "$fixture/renamed-launchers"
if ! grep -q 'ok: doctor passed' "$fixture/renamed-launchers"; then
    echo 'doctor rejected the launchers gluon and lz actually install' >&2; cat "$fixture/renamed-launchers" >&2; exit 1
fi
rm "$HOME/.local/bin/gluon-build"
if sh "$fixture/sync" doctor > "$fixture/missing-gluon-build"; then
    echo 'doctor accepted gluon without gluon-build' >&2; exit 1
fi
grep -q 'missing: gluon (~/.local/bin/gluon-build)' "$fixture/missing-gluon-build"

printf 'doctor: fixture checks passed\n'
