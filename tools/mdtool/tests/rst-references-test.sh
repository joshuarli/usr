#!/bin/sh
set -eu
root=$(CDPATH='' cd -- "$(dirname -- "$0")/../../.." && pwd -P)
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
export XSH_MODULE_PATH="$root/tools/mdtool"
mkdir "$scratch/git"
cat > "$scratch/git/sample.rst" <<'RST'
Élan Title
==========

See known_ and alias_, `Élan Title`_, and _`defined inline`.
See `defined inline`_ and named_.
See `named <https://example.invalid>`_ and `anonymous <https://example.invalid>`__.
Élan missing_ and `Missing Phrase`_ and |Unknown Label|_.
See `Indirect <known_>`__ and :ref:`Ignore Sphinx Role`.
Escaped \ignored_ and encoded ``literal_unknown_``.
See |ignored substitution|__ and
`Unknown
 Multiline`_.

.. |Unknown Label| replace:: substitution_name_

.. _known: https://example.invalid
.. _alias: known_
.. _unused: https://example.invalid
.. _unused: https://example.invalid/duplicate

.. code-block:: rst

   example_ and `code link`_
RST
git -C "$scratch/git" init -q
git -C "$scratch/git" add .
sh "$root/bootstrap/xsh-run" x86_64-unknown-linux-musl "$root/bootstrap/xsh-runtime.lock" --startup
old=0
python3 "$root/tools/mdtool/src/mdtool.py" links --root "$scratch/git" --json --quiet sample.rst >"$scratch/old" 2>"$scratch/old.err" || old=$?
new=0
sh "$root/bootstrap/xsh-run" x86_64-unknown-linux-musl "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/tests/rst-reference-driver.xsh" -- "$scratch/git/sample.rst" >"$scratch/new" 2>"$scratch/new.err" || new=$?
if test "$old" -ne 1 || test "$new" -ne 1; then
  cat "$scratch/old" "$scratch/new" "$scratch/old.err" "$scratch/new.err" >&2
  exit 1
fi
if test -s "$scratch/old.err" || test -s "$scratch/new.err"; then
  head -n 40 "$scratch/old.err" "$scratch/new.err" >&2
  exit 1
fi
diff -u "$scratch/old" "$scratch/new"
if ! grep -F '"code": "L005"' "$scratch/new" || ! grep -F '"code": "L006"' "$scratch/new"; then
  head -n 40 "$scratch/new" >&2
  exit 1
fi
