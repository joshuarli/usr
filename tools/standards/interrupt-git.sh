#!/bin/sh
set -eu
if [ "$1" = diff ] && [ "$2" = --no-color ]; then
    kill -s "$GATE_SIGNAL" "$PPID"
fi
PATH=$GATE_PATH
export PATH
exec git "$@"
