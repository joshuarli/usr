#!/bin/sh
# curl for third-party installers that download with curl themselves. With SYNC_XSH_OFFLINE_URLS it serves the URL
# from that offline map and refuses one the map lacks; with SYNC_XSH_RECORD_URLS it runs curl and records the body as
# sync_fetch records its own downloads. Only the URL, -o/--output, -D/--dump-header and the %{http_code} of
# -w/--write-out are read.
set -eu
url='' output='' headers='' format=''
for argument in "$@"; do
	case ${expect:-} in
	output) output=$argument expect='' ; continue ;;
	headers) headers=$argument expect='' ; continue ;;
	format) format=$argument expect='' ; continue ;;
	esac
	case $argument in
	-o | --output) expect=output ;;
	-D | --dump-header) expect=headers ;;
	-w | --write-out) expect=format ;;
	https://* | http://*) url=$argument ;;
	esac
done
here=$(dirname "$0")
real() {
	PATH=$(printf '%s' "$PATH" | tr ':' '\n' | while IFS= read -r entry; do [ "$entry" = "$here" ] || printf '%s:' "$entry"; done)
	PATH=${PATH%:} exec curl "$@"
}
if [ -n "${SYNC_XSH_OFFLINE_URLS:-}" ]; then
	[ -n "$url" ] || { echo "curl: no URL to serve offline" >&2; exit 2; }
	entry=$(jq -c --arg url "$url" '.[$url] // empty' "$SYNC_XSH_OFFLINE_URLS")
	[ -n "$entry" ] || { echo "curl: $url is not staged in $SYNC_XSH_OFFLINE_URLS" >&2; exit 22; }
	status=$(printf '%s' "$entry" | jq -r '.status // 200')
	[ "$status" -lt 400 ] || { echo "curl: $url answered $status" >&2; exit 22; }
	[ -z "$headers" ] || printf 'HTTP/1.1 %s\r\n\r\n' "$status" > "$headers"
	path=$(printf '%s' "$entry" | jq -r '.path // empty')
	if [ -z "$output" ]; then
		[ -z "$path" ] || cat "$path"
	elif [ -n "$path" ]; then
		cp "$path" "$output"
	else
		: > "$output"
	fi
	# shellcheck disable=SC2059 # the format is curl's, with its backslash escapes
	[ -z "$format" ] || printf "$(printf '%s' "$format" | sed "s/%{http_code}/$status/g")"
	exit 0
fi
[ -n "${SYNC_XSH_RECORD_URLS:-}" ] && [ -n "$url" ] || real "$@"
dir=$SYNC_XSH_RECORD_URLS
mkdir -p "$dir/urls" "$dir/blobs"
body=$output
if [ -z "$output" ]; then
	body=$(mktemp "$dir/.curl.XXXXXX")
	( real "$@" ) > "$body" || { status=$?; rm -f "$body"; exit "$status"; }
	cat "$body"
else
	( real "$@" )
fi
sum=$(sha256sum < "$body" | cut -d' ' -f1)
size=$(wc -c < "$body" | tr -d ' ')
[ -e "$dir/blobs/$sum" ] || cp "$body" "$dir/blobs/$sum"
[ -n "$output" ] || rm -f "$body"
name=$(printf '%s' "$url" | sha256sum | cut -d' ' -f1)
jq -n --arg url "$url" --arg sha256 "$sum" --argjson size "$size" '{url: $url, sha256: $sha256, size: $size, etag: "", status: 0}' > "$dir/urls/$name.json"
