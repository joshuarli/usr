---
name: docs-refresh
description: "Use for /docs-refresh: refresh and shorten docs, replace enforceable agent instructions with code or checks, and evaluate remaining text through blinded ablation. Scope is the whole repo or the requested change."
disable-model-invocation: true
metadata:
  opencode/autoinvoke: "false"
---

# Docs refresh

Make docs accurate and findable. Replace enforceable agent prose with code, then measure which remaining instructions earn their context cost.

## Scope

Default to the whole repo: README, nested agent instructions, skills and references, harness rules including Cursor `.mdc` files, architecture/spec docs, backlog, roadmaps, help, config examples, and public API doc comments. Inspect harness configuration and record global or parent instruction sources.

A whole-repo refresh includes enforcement and ablation. For a requested change, cover its affected surfaces; user-doc-only changes need no agent eval. Honor narrower read-only or docs-only boundaries, including `ultrareview`. Permit types, API boundaries, lints, tests, and refactors that enforce existing constraints while preserving intended behavior. Report unrelated product defects and blocked enforcement separately.

## Inventory and classify

Save the original text and source commit. List tracked paths with `git ls-files` and drafts with `git ls-files --others --exclude-standard`. Inventory submodules separately and record inline instruction fields and their containers manually. Run `mdtool check` over the scoped docs, adding `--untracked` for drafts, and use `mdtool anchors` to inspect headings as needed. Count Markdown lines too.

For every doc, rule, and skill, record audience, generated source or symlink target, code consumers, and delivery mode: injected, advertised metadata, or available on demand. Record independent purposes such as human manuals, legal notices, history, and executable fixtures.

Classify each substantive claim by file and section or line range in an audit ledger:

| Class | Evidence and action |
| --- | --- |
| Restates code or types | Cite the authoritative symbol or declaration, then delete the redundant agent prose. Check for an unresolved constraint first. |
| Mechanically enforceable | Name the existing or proposed type, API, lint, compiler check, or test and a violating case. Implement and prove the protection before deleting its prose. |
| Irreducible judgment | State the decision the code cannot make. Reduce it to a concise candidate and evaluate its retention. |

Split mixed claims. Distinguish required constraints from discretionary advice in the ledger before the eval. Keep unresolved requirements visible until enforcement or obsolescence is proven. File-level labels are insufficient. Store the ledger and evidence outside normal agent routing.

## Enforce and prune

Prefer an expressive type or API over a new rule engine. Wire checks into the normal build, lint, or CI entry point. Demonstrate rejection of the violating case and acceptance of intended behavior, including when relying on an existing check. Tests that copy the implementation do not establish enforcement.

After that proof, delete redundant prose. Limit root instructions to navigation and decisions automated checks cannot catch. Remove duplicated rules at their source and regenerate harness projections. Apply `comment-cleanup` within scope. Convert recurring failures into checks, not more warnings.

Before keeping residual agent instructions or skills, follow the [blinded ablation procedure](references/ablation.md). Freeze enforcement changes in a common code baseline so only text varies. Use one or two real tasks, a preregistered rubric and prune rule, and three fresh isolated replicates per task for each condition:

- **A:** the saved full instructions and skills.
- **B:** a declared domain-only subset.
- **C:** minimal root instructions, with zero optional skills or extra agent docs exposed.

Audit injected context and actual file access. Grade anonymized diffs and built artifacts with automated probes and a separate judge model. Apply the locked rule to valid results. Structural checks and reviewer opinions do not prove text helps. If isolation, exposure records, model access, or the judge is unavailable, finish useful maintenance and report the eval blocked. Untested constraints remain provisional.

## Standard format

- **README.md serves end users:** purpose, install, usage, configuration, output, help, license, and public API usage. Put internal architecture and testing in developer docs.
- **AGENTS.md routes developers:** purpose, build/check entry points, residual decisions, and links to topic owners. Preserve the AGENTS.md/CLAUDE.md arrangement without repeating global or enforced rules.
- **One topic has one home.** Small repos need only README and short AGENTS.md sections. Add `docs/` topics when either becomes hard to scan. Split independently consulted topics; merge inseparable ones. Update links after moves. Relocation alone does not justify retaining text.

## Rules

- Verify examples through the supported launcher. Use a read-only preview for commands that write. Check flags, defaults, paths, versions and architecture against code. Check support links against the current maintainer, even when links resolve. Link to authoritative declarations instead of copying tables. Report unverified claims.
- Before moving or cutting text, search source and build files for its consumers, including embeds, doctests, hashes, fixtures, and layout checks. Preserve its executable role or change the owning generator and consumer together. Exclude such inputs from text-only ablations.
- Apply `technical-writing`, `unslop`, and `single-source-of-truth` to touched prose. Reduce bytes and lines; explain a net increase for a previously missing topic. Do not rewrite for taste.
- Check backlog items against code and history. Use `todo close` for completed or obsolete work and `todo edit` to narrow partial work. Move still-needed facts from completed RFCs or campaigns to their topic owner, then delete the finished record as `todo` requires. Run `todo check` after changes.
- Preserve changelogs, ADRs, and release records; mark superseded records rather than rewriting history. Edit generated text at its source. Assign one writer per file.
- Run one `mdtool check PATH...` for the changed scope, with `--untracked` for drafts. Use `mdtool anchors FILE...` when needed. Without it, inspect links and headings with `rg`, resolve backticked paths, search each changed doc path for consumers, and check README and AGENTS.md routing. Run the repo's affected doctests and checks too.

**The test:** docs are accurate and reachable, deleted requirements are obsolete or demonstrably enforced, and discretionary advice follows the locked eval rule. The final text matches the validated bundle or is explicitly unevaluated. Unfinished enforcement or retention remains explicit.

**Report:** per-file inventory and claim ledger; bytes and lines before/after; executable replacements and negative-case evidence; files changed, moved, or removed; tickets closed or narrowed; the ablation scorecard, exposure audit, prune decisions, and limitations; unresolved claims and code defects. Distinguish maintenance complete from evaluation complete.
