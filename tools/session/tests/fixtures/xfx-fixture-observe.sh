#!/bin/sh
# Fixture `xfx observe` that embeds the stateful fake xd.xsh observation into a stored session.observe/v1 document.
set -eu
id=""
xd=""
while [ $# -gt 0 ]; do
  case "$1" in
    --session) shift; id=$1 ;;
    --xd-store) shift; xd=$1 ;;
  esac
  shift
done
template="@SOURCE@/$id.json"
if [ ! -f "$template" ]; then
  printf 'session not found: %s\n' "$id" >&2
  exit 1
fi
if [ -n "$xd" ]; then
  lines=$(xd.xsh observe "$xd" --jsonl)
  array=$(printf '%s' "$lines" | jaq -cs 'map(select(. != null))')
  exec jaq -c --argjson xd "$array" '.xd = $xd' "$template"
fi
cat "$template"
