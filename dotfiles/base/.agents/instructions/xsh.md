# Writing XSH

XSH is a checked scripting language with no shell underneath. Learn it from `docs/agent-context.md` in the [xsh repository](https://github.com/laputa-systems/xsh) or `xsht api language:core`. Look up signatures with `xsht api method:Path.relative_to`, `xsht api api:fs.walk` or `xsht api search:WORDS`, and tools with `xsht help COMMAND`. Run `xsht check FILE` before running: a check error exits 2 and runs nothing; a runtime failure exits 3. The `xsh` on `PATH`, a repository's pinned runtime (`bootstrap/xsh-runtime.lock` in `~/usr`) and xsh master can differ, so check with the runtime that will run the script.

These rules prevent the mistakes agents made most often in measured XSH authoring runs:

- Negate with prefix `!`: `if !done`. `not` appears only in `x not in xs`. Mixing `and` with `or` needs parentheses, `a or (b and c)`; any other parentheses that change nothing are a check error.
- Nothing converts implicitly. `as` converts only from `Str` (`"8" as Int`, or `text.parse_int() ?? 0`); format a number with `f"{n}"`, never `n as Str`.
- `Str` has no `len()`, `.contains` or indexing: use `byte_len()` or `count_chars()`, `"." in s`, and `s[i..i + 1]`. Loop over indices with `for i in range(n)`; `0..n` is only a slice bound.
- Labelled parameters stay labelled: `s.replace(" ", with: "_")`, `src.rename(to: dest)?`.
- `stream`, `type`, `match`, `run`, `retry`, `loop` and `spawn` cannot name a binding; `Command` and `Group` are built-in types. Do not name a binding or parameter after a standard module (`path`, `fs`, `json`, `user`, `csv`): XSH before `a800fc81` rejects it, and later XSH hides the module in that scope. `type`, `error` and functions are top-level only. Script arguments are the predeclared `args`; `let args = args` is a duplicate.
- `print` takes a literal, an f-string, `$name` or `(expr)`: `print $id`, never `print id`. Lists and records cannot appear in `f"..."`; use `xs.join(",")` or `json.encode(v)?`.
- Apply `?`, `??` and `Ok`/`Err` arms only to a call whose signature returns `Result` or an optional. `Path.relative_to` and `display` are plain; so are `pure` functions and a `proc` declared `-> T`. A `proc` with a value tail and no return type returns `Result`: `f(1)?`. Bind a failing call's `Result` directly, `let r = f(x)`; `try f(x)` does not parse. Host predicates return `Result`: `if p.exists()? { ... }`. `m.get(k)` returns a `Result`, never `null`: `m.get(k) ?? 0`, or test `k in m`.
- Errors: declare `error FetchError = Busy | Gone(url: Str)` and construct `FetchError.Busy("message")`. An `Err(e)` arm binds `e` as `Error`: a helper takes `e: Error` and matches `FetchError.Busy {..}` inside. Read `e.message`; `f"{e}"`, `e.kind` and `Error("...")` are errors. The catch-all arm is `else =>`.
- `return` works only in a function. A script ends with `exit N`, `exit N when bad` or `exit N unless ok`; `exit N if bad` does not parse.
- Processes: a value is one argument. Splice a bound list with `@argv`; `@job.argv` is a check error. `$name` interpolates inside quoted command words. Read output with `run.text`, or `run.capture --text` without `try` for `{status, stdout, stderr}` (`out.status.ok`). Options come first and take expressions: `run.text --timeout=limit --accept=[0, 1] ...`, not `--timeout=$limit`.
- A `cd` or `env` block used as a value yields a `Result`, and a nested scope keeps its own `?`: `cd (dir) { env (overlay) { run.text tool }? }?`.
- Name a record type before using it as a type argument: `type Row = {a: Int}`, then `List[Row]`; `List[{a: Int}]` does not parse.
- Map destructuring names are exactly `key` and `value`: `for {key: sku, value: n} in m`. Stage options are named: `par-map(jobs: 3)`, never `par-map(3)`.
