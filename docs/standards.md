# Coding standards

Standards are plain files in [`dotfiles/base/.agents/standards/`](../dotfiles/base/.agents/standards/), linked to `~/.agents/standards/`, not skills. A skill's description sits in every session's context and loads only when the model decides it applies; a standard costs nothing until a change triggers it. Rules for how code must look (CLI design, error models, lifecycle and concurrency, OS boundaries, portability across macOS and Linux, security, durable state, and the language standards) are standards; methods and workflows such as `architect`, `root-cause` and `make-it-fast` stay skills. Prefer a lint or test for any rule a tool can check.

The [standards gate](../dotfiles/base/.agents/instructions/coding-standards.md) owns how agents select and apply standards; `do` and `review` run the same gate. `standards explain FILE` shows each trigger's verdict.

A standard's body splits into `## Code`, which the gate applies to touched code and contracts, and `## Adoption`, repository-wide work that only an explicit `/standardize` run performs. `/standardize` selects standards with `standards select --tree` and owns the shared process: scope, contract inspection, ordered passes, and verification.

The `executable-contracts` standard applies to touched behavioral contracts, including agent-facing prose, formal specifications, schemas, conformance checks and verification wiring. It uses the same gate; routine explanatory or editorial changes need no migration. An explicit `/standardize executable-contracts` inventories and migrates first-party contracts across a repository. Path selection is a review lead, not proof of complete contract coverage; an adoption run must inspect actual requirements and verification entrypoints. Prove the replacement rejects a violation before removing written rules.

## Repository declarations

Path triggers recognize a file by its name, so they cannot tell that `tools/usr-hook/src/shellrule.rs` enforces a command rule or that `tools/checks/check_registry.xsh` decides what `make test` runs. A repository names such files in `.agents/standards.toml`:

```toml
[[select]]
standard = "executable-contracts"
paths = ["/tools/checks/check_registry.xsh", "/tools/python-allowlist/"]
```

`paths` uses the trigger path syntax, and an entry may repeat a standard. `standards select` on a Git change or tree, `gate` and `explain` add each declared standard one more paths-only trigger, shown as `declared in .agents/standards.toml`. `standards select FILE` matches the standards' own triggers only, as the hook does:

- A changed declared path selects the standard. So does a deleted one; other triggers skip deleted paths unless the standard opts into `review_deletions`.
- The declarations at the base revision count as well as the current ones, and the declaration file selects each standard it names, so dropping an entry is reviewed too.
- An unknown standard, an unknown key or an empty list exits 2. `standards check`, run inside a repository, fails when a declared pattern matches no tracked file; `make test` runs it in this repository.
- The PostToolUse hook does not read declarations, because its native fast path verifies only the standards manifest; the completion gate applies them.

Selection from a declaration is exact: it is membership of a changed path in a list the repository wrote, using the same matcher as every trigger, and nothing is inferred from names or content. It still cannot see a contract no one declared, a rule inside a file declared for nothing (one validation function in a large module), a contract changed through an undeclared generated file or dependency, or whether a change to a declared file is semantic or editorial; the reviewer decides that. Declare a file because its purpose is a contract or its enforcement, not because it sometimes contains one; a broad declaration turns every change into a review.

## Adding a standard

Write `dotfiles/base/.agents/standards/<name>.md`. The file opens with TOML frontmatter between `+++` lines:

```toml
name = "<name>"                 # the file name
summary = "One line."

review_deletions = true         # optional; removed paths can select path-only triggers

[[trigger]]                     # a standard fires when any trigger fires
paths = ["*.py", "!*_pb2.py"]   # gitignore rules: last match wins, "/" anchors, "**" spans directories, a trailing "/" means a directory
content = ['\bargparse\b']    # conditions in one trigger must all hold: paths, shebang (first line), content (added lines)

[examples]                      # standards check proves these
match = ["tools/cli.py", { path = "bin/run", text = "#!/bin/sh\n" }]
skip = ["gen/a_pb2.py", "README.md"]
```

Use [trigger syntax shared by XSH and Rust](../tools/standards/README.md) for `content` and `shebang`. Look-around and backreferences fail validation. Regenerate `tools/standards/hook-manifest.json` with `standards manifest` after any standard edit and verify it with `standards manifest --check`.

`review_deletions` defaults to false. When true, `select` and `gate` include deleted paths (including the old side of a rename) for path-only triggers; removed content is not treated as added lines, and edit hooks still inspect existing files. Other standards keep their existing behavior. Paths declared in `.agents/standards.toml` also select their standard when deleted.

`content` regexes run in multiline mode over a file's added lines (its whole text for untracked files and `--tree`), so `^` and `$` anchor at line boundaries; prefer `[ \t]` over `\s` where a match must not cross a line break. `paths` are matched against the repository-relative path. A path under `.work/`, the disposable scratch and worktree directory, selects no standard in the selector or either hook, so lane briefs and scratch files written there never trigger one. A broad code trigger should exclude data files (`!*.json`, `!*.jsonl`, `!*.log`, and similar) so fixtures and logs do not select it.

The body needs a `## Code` section: the rules the gate applies to touched code. Put repository-wide work, such as adopting a tool or migrating every file, under `## Adoption`; only an explicit `/standardize` applies it. Run `standards check`, and `standards explain FILE` to see why a trigger matched or missed. Prefer a lint or test that rejects a violation mechanically; a standard covers what a tool cannot check.

## Out of scope

The owner has ruled these out. Do not write standards for them, and do not fold their rules into another standard:

- C and C headers.
- Python packaging and project layout: `pyproject.toml` project metadata, build backends, and source layouts. The `python` standard's ty and Ruff configuration stays in scope.
