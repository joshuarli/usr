#!/bin/sh
printf 'gh %s\n' "$*" >> "$FAKE_LOG"
case "$1 $2" in
  "auth status")
    printf 'Logged in to github.com account octotest\n' >&2
    exit 0
    ;;
  "auth token")
    printf '%s\n' "${FAKE_GH_TOKEN:?}"
    exit 0
    ;;
  *) exit 1 ;;
esac
