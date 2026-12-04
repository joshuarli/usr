#!/bin/sh
set -eu
cd "$(dirname "$0")"
command -v curl >/dev/null || { echo 'verify: curl is missing; run install.sh first' >&2; exit 1; }
exec sh ../../bootstrap/buildlib-run -- -P -s -B provision.py verify "$@"
