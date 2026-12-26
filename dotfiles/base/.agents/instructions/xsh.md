# Writing XSH

XSH looks familiar and is not: it has no shell underneath, and it checks names, types and errors before anything runs. Do not write it from memory of Python, TypeScript or shell. `xsht` carries the guide, the API reference and the checker of one XSH revision, so what it prints matches what it accepts.

1. Run `xsht guide` once per session, before the first line of XSH. It is one page of about 3,000 tokens.
2. For a port, also run the topic for the source language, such as `xsht guide python` or `xsht guide typescript`. `xsht guide --list` names every topic. Read one again later with `xsht guide processes results`.
3. Look up a name instead of guessing it: `xsht api method:Path.relative_to`, `xsht api api:fs.walk`, `xsht api module:json`, `xsht api search:WORDS`.
4. After an edit, run `xsht lint --fix --only exact FILE`, which applies only the repairs with one possible meaning, then `xsht check FILE`, and fix what remains. An error's `help:` line often carries the exact fix. A script with a check error runs nothing and exits 2. An unhandled failure exits 3.
5. Do not run `xsht fmt`, and do not add it to a check, hook or CI: it is for a person laying out their own files. `xsht check` and `xsht lint` are the gates. Give `lint --fix` an `--only`: in releases up to 2026-12-24 a plain `--fix` also reformats the file.

Use the `xsht` of the revision that will run the script. The one on `PATH` is pinned in `~/usr/bootstrap/xsh-checker.lock` at the revision of the runtime that runs `~/usr` scripts. Where a repository pins or builds its own XSH, use that `xsht`, for its guide too: the language still changes between revisions.
