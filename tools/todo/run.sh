#!/bin/sh
set -eu
directory=$(dirname "$0")
here=$(CDPATH='' cd -- "$directory" && pwd)
exec "$here/../../dotfiles/base/.local/bin/todo" "$@"
