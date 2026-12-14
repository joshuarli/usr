+++
name = "executable-contracts"
summary = "Put behavioral guarantees in executable contracts and verification, not prose alone; prove replacements reject violations before deleting written rules."

[[trigger]]
paths = ["*.md","*.rst","AGENTS","*.lean","*.proto","*.schema.json","*.schema.yaml","*.schema.yml","schema/","schemas/","spec/","specs/","contracts/","*contract*","*conformance*",".github/workflows/",".githooks/",".husky/",".pre-commit-config.yaml","lefthook.yml","!TODO.md","!CHANGELOG.md","!CHANGES.md","!NEWS.md","!HISTORY.md","!evidence/","!.git/","!vendor/","!node_modules/"]

[examples]
match = ["AGENTS.md", "docs/api.md", "docs/spec.rst", "formal/Semantics.lean", "api/v1.proto", "api/request.schema.json", "schemas/config.json", "src/contracts/parser.rs", "tests/test_conformance.xsh", ".github/workflows/ci.yml", ".githooks/pre-push", ".pre-commit-config.yaml"]
skip = ["src/math.rs", "assets/photo.png", "fixtures/output.json", "vendor/specs/grammar.md", "node_modules/package/README.md", "TODO.md", "CHANGELOG.md", "docs/evidence/2026-12-audit.md", ".work/tmp/lane-brief.md"]
+++

# Executable Contracts

Deleting a prose-only Markdown file must not change what software accepts, rejects, or guarantees. The objective is reliable behavior without relying on an agent reading or remembering prose, not a ban on documentation.

## Code

- **One authoritative contract.** Put new or changed mechanically enforceable behavior in types, schemas with actual boundary validation, executable specifications, assertions, tests, or deterministic checks. Use the smallest mechanism that expresses the invariant soundly. A schema or proof that no production path or verification step consumes is not enforcement.
- **Separate specification from conformance.** Where a formal model exists (for example XSH's Lean language rules), it owns the specified semantics; implementation conformance needs its own evidence, such as independently derived cases or differential tests. A proof about the model is not a proof about an unconnected implementation. A test suite is not automatically a complete specification.
- **Prove the replacement before pruning.** When moving a written rule into machinery, demonstrate a real violation: a deliberately invalid input, broken implementation, or negative fixture must fail the relevant check for the intended reason; the corrected case must pass. Restore any deliberate mutation and run the final check. Preserve the old rule until its replacement works and is exercised by the ordinary verification path (CI where available). Do not delete a safety, security, operational, or runtime guardrail on the strength of a design sketch.
- **Enforcement is only where it runs.** A check binds only the surfaces that execute it: a tool-call hook covers the harnesses that register it, a repository hook covers clones where it is installed, a release-built binary covers hosts after the release is pinned and installed. Confirm the path is active, not just present in the tree. Prune a written rule only for the surfaces the check covers; a rule shared across harnesses or repositories stays, shortened to the rule and where it is enforced, until every audience is covered. A rule that binds agents but not the owner needs an enforcement point that can tell them apart, or the owner's decision.
- **Keep prose for what it does well.** Retain rationale, examples, user-facing explanations, design trade-offs, judgment calls, and operational or safety instructions not yet enforced. Generate reference material from the authority when practical; otherwise point to it rather than maintain a second normative specification. Do not introduce formalism, a new toolchain, or a duplicate validation layer merely to satisfy this rule.
- **Scope to the touched contract.** Inspect changed requirements and the relevant enforcement and callers, not every document in the repository. Plain explanation, editorial changes, and unrelated code require no migration or ablation. A deletion or weakening of a contract or its check requires the same scrutiny as an addition. When you add a check or another file whose purpose is a contract, and the repository declares its contract files in `.agents/standards.toml`, add the new file there. Report a specific enforcement gap if verification cannot run; do not claim the migration is complete.

**The test:** would a deliberately wrong implementation or invalid input still pass if the explanatory text disappeared?

**Report:** the authoritative contract and verification entrypoint for each migrated rule, the surfaces it covers and whether it is active there, the observed negative and positive results, and any remaining prose-only rule or missing verification.

## Adoption

### Inspect

Inventory first-party agent instructions, specifications, architecture and operational docs, including their existing types, schemas, validators and test entrypoints. Classify claims individually: already enforced, mechanically enforceable but not yet enforced, or judgment/rationale/operational guidance that must remain. Exclude generated and vendored material from hand editing. Prioritize repeated agent failures and high-consequence guarantees; history (commit subjects, reverted changes, repeated review findings) measures how often a rule is broken. A prose inventory is not a new permanent registry.

For each enforcement point found, record where it runs: which harnesses, hosts, clones, or CI jobs execute it, and whether it is installed there.

### Passes

Consolidate duplicates into the actual authority. Convert enforceable claims in coherent batches, preserving public behavior. Verify each replacement before removing the obsolete normative prose; retain useful explanation and guardrails with no working replacement. Connect checks to existing verification; if CI changes need authorization, report the gap instead of calling the migration complete.

Declare the repository's contract authorities that path triggers cannot recognize (checks, lints, hooks, policy sources, verification wiring) in `.agents/standards.toml`, so a change or deletion of one selects this standard; `standards check` must pass. Declare a file because its purpose is a contract, not because it sometimes contains one.

For a substantial always-on instruction set whose residual value is genuinely uncertain, optionally run a blinded ablation: predeclare the tasks, objective probes and retention threshold, compare isolated runs differing only in the text, audit leaks and grade artifacts without condition labels. Use the result to prune or encode recurring failures. Do not require ablation for ordinary changes or short, necessary instructions.

### Verify

Run the smallest authoritative checks and their negative cases, then the relevant normal verification entrypoint. Inspect the final diff for lost guardrails, weakened tests, unreachable checks, and duplicated sources of truth. Do not report a pass for an unrun, skipped, or empty check.

Inspired by [Cursor's no-prose skill](https://github.com/cursor/plugins/blob/main/pstack/skills/no-prose/SKILL.md).
