#!/bin/sh
set -eu
here=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd -P)
root=$(CDPATH='' cd -- "$here/../../.." && pwd -P)
case "$(uname -sm)" in
    Darwin\ arm64) triple=aarch64-apple-darwin ;;
    Linux\ x86_64) triple=x86_64-unknown-linux-musl ;;
    Linux\ aarch64|Linux\ arm64) triple=aarch64-unknown-linux-musl ;;
    *) printf 'mdtool Sphinx label test: unsupported XSH host\n' >&2; exit 2 ;;
esac
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT HUP INT TERM
checkout="$scratch/checkout"
mkdir -p "$checkout/docs" "$checkout/other" "$checkout/docs/build-draft"
printf '%s\n' '{"version":1,"sphinx":[{"source":"docs","suffixes":[".rst",".md"],"exclude":["build-*"],"extensions":["sphinx.ext.autosectionlabel"],"autosectionlabel_prefix_document":true},{"source":"other","extensions":["sphinx.ext.intersphinx"]}]}' > "$checkout/mdtool.json"
cat > "$checkout/docs/conf.py" <<'PY'
extensions = ["sphinx.ext.autosectionlabel", "myst_parser"]
exclude_patterns = ["build-*"]
autosectionlabel_prefix_document = True
PY
printf '%s\n' 'extensions = ["sphinx.ext.intersphinx"]' > "$checkout/other/conf.py"
cat > "$checkout/docs/index.rst" <<'RST'
Index
=====

.. toctree::

   guide
   topic

é :ref:`Guide <known>`, :ref:`guide:Guide`, :ref:`genindex`, :ref:`foreign`,
:ref:`excluded`, and :ref:`gone
 label`. Cross-format :ref:`myst-known` and :ref:`topic:Topic`.

.. code-block:: rst

   :ref:`ignored`
RST
cat > "$checkout/docs/guide.rst" <<'RST'
.. _known:

Guide
=====

:ref:`out-of-scope`
RST
cat > "$checkout/docs/topic.md" <<'MARKDOWN'
(myst-known)=
# Topic

é {ref}`RST <known>` and {std:ref}`missing-myst`.

`literal {ref}`

````text
{ref}`hidden-in-fence`
```
{ref}`still-hidden`
````

    {ref}`hidden-in-indent`
MARKDOWN
printf '.. _excluded:\n' > "$checkout/docs/build-draft/hidden.rst"
cat > "$checkout/other/index.rst" <<'RST'
.. _foreign:

Independent project
===================

:ref:`unresolved` and :ref:`external:page`
RST
git -C "$checkout" init -q
git -C "$checkout" add .
# A Git-scoped audit must not pick up labels from arbitrary untracked inputs.
printf '.. _gone label:\n' > "$checkout/docs/untracked.rst"
export XSH_MODULE_PATH="$root/tools/mdtool"
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" --startup
old=0
python3 "$root/tools/mdtool/src/mdtool.py" links --root "$checkout" --json --quiet docs/index.rst other/index.rst docs/topic.md \
    > "$scratch/old" 2> "$scratch/old-err" || old=$?
new=0
sh "$root/bootstrap/xsh-run" "$triple" "$root/bootstrap/xsh-runtime.lock" "$root/tools/mdtool/sphinx_labels_cli.xsh" -- \
    "$checkout" docs/index.rst other/index.rst docs/topic.md > "$scratch/new" 2> "$scratch/new-err" || new=$?
if test "$old" -ne 1 || test "$new" -ne 1; then cat "$scratch/old-err" "$scratch/new-err" >&2; exit 1; fi
test ! -s "$scratch/old-err"
test ! -s "$scratch/new-err"
diff -u "$scratch/old" "$scratch/new"
test "$(wc -l < "$scratch/new")" -eq 5
printf 'mdtool explicit RST/MyST Sphinx label parity passed\n'
