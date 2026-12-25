#!/bin/sh
printf 'git %s\n' "$*" >> "$FAKE_LOG"
if [ "$1 $2 $3" = "config --global --get" ]; then
    printf '~/.gitignore_global\n'
    exit 0
fi
exit 1
