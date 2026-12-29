# For a CPU older than x86-64-v3: a login shell reads this from /etc/profile.d, and any other interactive shell through ENV. Interactive shells hand off to the portable ish build; see also ~/.config/sh/config.sh, which carries the same handoff for hosts whose /etc hook predates it.
case $- in *i*)
	hook=/etc/profile.d/home-session.sh
	[ ! -r "$HOME/.config/sh/config.sh" ] || . "$HOME/.config/sh/config.sh"
	[ -x "${EDITOR:-}" ] || EDITOR='vi'
	export EDITOR CARGO_BUILD_RUSTC_WRAPPER=
	if [ "${ENV:-}" != "$hook" ]; then
		export ENV="$hook"
		if [ "$(tty 2>/dev/null)" = /dev/tty1 ] && [ -z "${WAYLAND_DISPLAY:-}" ] &&
			id -Gn 2>/dev/null | tr ' ' '\n' | grep -qx seat; then
			/usr/local/bin/home-session
		fi
	fi
	if [ "$(cat "/proc/$PPID/comm" 2>/dev/null)" != ish ] && [ -x "$HOME/.local/bin/ish" ]; then
		exec "$HOME/.local/bin/ish"
	fi
	if [ -z "${BASH_VERSION:-}" ]; then
		[ ! -x /bin/bash ] || exec /bin/bash --rcfile "$hook" -i
	fi
	PS1='\w \$ '
	if [ -r "$HOME/.config/ish/config.ish" ]; then
		while read -r word name command; do
			if [ "$word" = alias ] && command -v "${command%% *}" >/dev/null 2>&1; then
				definition=$name=$command
				alias "$definition"
			fi
		done <"$HOME/.config/ish/config.ish"
	fi
	unset hook word name command definition
	;;
esac
