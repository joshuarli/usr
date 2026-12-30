# Nested shells source this file too; prepending only missing directories
# keeps a caller's PATH order (such as a pinned toolchain first) intact.
_usr_path_prepend() {
    for _usr_dir in "$@"; do
        case ":$PATH:" in
            *":$_usr_dir:"*) ;;
            *) PATH="$_usr_dir:$PATH" ;;
        esac
    done
    unset _usr_dir
}
_usr_path_prepend /opt/homebrew/bin "$HOME/.cache/.bun/bin" "$HOME/go/bin" "$HOME/.cargo/bin" /opt/homebrew/opt/rustup/bin "$HOME/.local/share/sentry-devenv/bin" /opt/homebrew/share/google-cloud-sdk/bin "$HOME/.local/bin" "$HOME/.local/lib/harness-shims"
unset -f _usr_path_prepend
export PATH
export EDITOR="$HOME/.local/bin/e"
export PAGER="less"
export LS_COLORS="su=00:sg=00:ca=00:or=40;31;01:"
export XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
export XDG_CACHE_HOME="${XDG_CACHE_HOME:-$HOME/.cache}"
export XDG_DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
if [ "${TERM-}" = network ]; then
    TERM=xterm-256color
    export TERM
fi
export HOMEBREW_NO_AUTO_UPDATE="1"
export HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK="1"
export HOMEBREW_NO_INSTALL_CLEANUP="1"
export HOMEBREW_NO_ANALYTICS="1"
export CARGO_NET_GIT_FETCH_WITH_CLI="true"
export CLAUDE_CODE_MAX_WEB_SEARCHES_PER_SESSION="9001"
export OPENCODE_DISABLE_FFF="1"
case $- in
*i*)
	if [ "$(uname -s)" = Linux ] && [ "$(uname -m)" = x86_64 ] && [ -r /proc/cpuinfo ] &&
		[ -x "$HOME/.local/bin/ish" ] && [ "$(cat "/proc/$PPID/comm" 2>/dev/null)" != ish ] &&
		{ [ "$(tty 2>/dev/null)" != /dev/tty1 ] || [ -n "${WAYLAND_DISPLAY:-}" ] || ! id -Gn 2>/dev/null | tr ' ' '\n' | grep -qx seat; }; then
		_usr_flags=$(grep -m1 '^flags' /proc/cpuinfo 2>/dev/null)
		_usr_portable=''
		for _usr_feature in cx16 lahf_lm popcnt pni ssse3 sse4_1 sse4_2 avx avx2 bmi1 bmi2 f16c fma abm movbe xsave adx aes pclmulqdq; do
			case " $_usr_flags " in *" $_usr_feature "*) ;; *) _usr_portable=1 ;; esac
		done
		unset _usr_flags _usr_feature
		if [ -n "$_usr_portable" ]; then
			exec "$HOME/.local/bin/ish"
		fi
		unset _usr_portable
	fi
	;;
esac
