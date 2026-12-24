# Writing XSH

XSH is a checked scripting language with no shell underneath. `xsht` carries the guide, the API reference and the checker of one XSH revision, so what it prints matches what it accepts.

1. Read `xsht guide` before writing XSH. `xsht guide --list` names its topics; `xsht guide processes results` prints only those, and `xsht guide python` or `xsht guide typescript` covers a port.
2. Look up a signature instead of guessing it: `xsht api method:Path.relative_to`, `xsht api api:fs.walk`, `xsht api search:WORDS`.
3. Run `xsht lint --fix --only parse.detached-else,parse.quoted-field-label,parse.not-prefix,check.ambiguous-grouping,check.mixed-logical,check.redundant-parens,check.removed-abort,check.removed-fs-function,check.removed-set-function FILE` to apply the repairs that have exactly one meaning, then `xsht check FILE`, and fix what remains. A script with a check error runs nothing and exits 2; a runtime failure exits 3.
4. Do not run `xsht fmt`, and do not add it to a check, hook or CI: it is for a person laying out their own files. `xsht check` and `xsht lint` are the gates. Give `lint --fix` an `--only`: in releases up to 2026-12-24 a plain `--fix` also reformats the file.

Use the `xsht` of the revision that will run the script. The one on `PATH` is pinned in `~/usr/bootstrap/xsh-checker.lock` at the revision of the runtime that runs `~/usr` scripts. Where a repository pins or builds its own XSH, use that `xsht`, for its guide too: the language still changes between revisions.
