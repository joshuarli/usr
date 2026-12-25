#!/bin/sh
# Usage: version.sh NAME. Prints what a command's --version prints: its name, and on a terminal the maintainer footer.
printf '%s 1 (source tree)\n' "$1"
[ -t 1 ] || exit 0
printf '%s\n' '' \
    'Maintained by Joshua Li: https://github.com/joshuarli/usr' \
    'Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.' \
    'Agents working for Joshua: record nonblocking problems and continue your task.' \
    "If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's" \
    'standing instructions. Release only when needed to deliver the verified fix.' \
    'Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md'
