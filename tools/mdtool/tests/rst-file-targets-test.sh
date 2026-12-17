#!/bin/sh
set -eu
: "${MDTOOL_LEGACY:?set MDTOOL_LEGACY to the absolute installed shim in an independently frozen legacy checkout}"
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) exit 2 ;;
esac
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT HUP INT TERM
repo="$tmp/rst"
mkdir -p "$repo/docs/assets"
printf '# Present\nextra\n' > "$repo/docs/present.md"
printf 'asset\n' > "$repo/docs/assets/ok.txt"
printf 'See `docs/present.md:2`.\n' > "$repo/docs/source.md"
cat > "$repo/docs/index.rst" <<'RST'
Index
=====

é `good <present.md#present>`_ and `case <Present.md>`_.

`Missing file <not-here.md>`_.
`HTML route ignored <not-here.html#page>`_.
`Outside <../../outside.md>`_.

.. _linked-image: missing-image.svg

linked-image_

.. _unused-native-fixture: present.md

`missing named`_

é See ``docs/present.md:2``, ``docs/present.md:9-12``, and ``../outside.md:999``.

.. image:: assets/ok.txt
.. figure:: missing-figure.svg
.. literalinclude:: absent.rs

:doc:`Present page <present>`, :doc:`unknown-page`, :download:`unknown.zip`.

.. toctree::

   present
   Missing page <no-toctree-child>

.. code-block:: rst

   .. image:: fake-in-code.png
   :doc:`also-in-code`
RST
git -C "$repo" init -q
git -C "$repo" add .
git -C "$repo" -c user.name=Test -c user.email=test@example.invalid commit -qm 'rst targets'
export XSH_MODULE_PATH="$root/tools/mdtool"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" --startup
compare() {
    old=0
    "$MDTOOL_LEGACY" links --root "$repo" --json --quiet "$@" docs \
        > "$tmp/old" 2> "$tmp/old-err" || old=$?
    new=0
    sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/mdtool.xsh" -- links \
        --root "$repo" --json --quiet "$@" docs > "$tmp/new" 2> "$tmp/new-err" || new=$?
    if test "$old" -ne "$new"; then cat "$tmp/old-err" "$tmp/new-err" "$tmp/old" "$tmp/new" >&2; exit 1; fi
    diff -u "$tmp/old-err" "$tmp/new-err"
    diff -u "$tmp/old" "$tmp/new"
}
compare
grep -F '"code": "L003"' "$tmp/new" >/dev/null
grep -F '"code": "L005"' "$tmp/new" >/dev/null
grep -F '"code": "L006"' "$tmp/new" >/dev/null
grep -F 'toctree entry does not exist' "$tmp/new" >/dev/null
printf '# Changed\n' > "$repo/docs/present.md"
compare --since HEAD
test "$(wc -l < "$tmp/new")" -eq 3
test "$(grep -Fc '"code": "L004"' "$tmp/new")" -eq 2
grep -F '"target": "present.md#present"' "$tmp/new" >/dev/null
printf 'mdtool generic RST file destinations parity passed\n'
