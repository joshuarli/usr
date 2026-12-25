#!/bin/sh
printf 'git %s\n' "$*" >> "$FAKE_LOG"
if [ "$1 $2 $3" = "config --global --get" ]; then
    # shellcheck disable=SC2088
    printf '%s\n' '~/.gitignore_global'
    exit 0
fi
exit 1
