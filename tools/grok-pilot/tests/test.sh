#!/bin/sh
set -eu
entry=$(realpath "$0")
here=${entry%/*}
GROK_PILOT_ENTRY=$here/test.xsh exec sh "$here/../pilot.sh"
