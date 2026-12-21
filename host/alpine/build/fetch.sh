# Sourced by the build scripts. fetch URL [FILE] writes the body of URL to FILE, or to standard output without one.
# Under SYNC_XSH_OFFLINE_URLS, the offline map sync reads, it copies the staged file the map names for URL instead,
# and a URL the map does not stage fails, naming it: a VM journey's guest has no network.
fetch() {
	if [ -n "${SYNC_XSH_OFFLINE_URLS:-}" ]; then
		staged=$(jq -r --arg url "$1" '.[$url].path // empty' "$SYNC_XSH_OFFLINE_URLS") || return
		if [ -z "$staged" ]; then
			printf 'home: %s is not staged in %s\n' "$1" "$SYNC_XSH_OFFLINE_URLS" >&2
			return 1
		fi
		if [ -n "${2:-}" ]; then cp "$staged" "$2"; else cat "$staged"; fi
	elif [ -n "${2:-}" ]; then
		curl -fsSL "$1" -o "$2"
	else
		curl -fsSL "$1"
	fi
}
