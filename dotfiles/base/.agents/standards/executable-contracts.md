+++
name = "executable-contracts"
summary = "Put behavioral guarantees in executable contracts and verification, not prose alone; prove replacements reject violations before deleting written rules."

review_deletions = true

[[trigger]]
paths = ["*.md","*.rst","*.mdc","*.adoc","AGENTS","*.lean","*.proto","*.wit","*.tla","*.graphql","*.schema.json","*.schema.yaml","*.schema.yml","schema/","schemas/","spec/","specs/","contracts/","*contract*","*conformance*","test/","tests/","checks/","test_*","test-*","*_test.*","*-test.*","*.test.*","*.spec.*","*.bats",".github/workflows/",".githooks/",".husky/",".pre-commit-config.yaml","lefthook.yml","Makefile","makefile","GNUmakefile","justfile","Justfile","Taskfile.yml","Taskfile.yaml",".gitlab-ci.yml","Jenkinsfile","package.json","Cargo.toml","build.zig","CMakeLists.txt","meson.build","!TODO.md","!CHANGELOG.md","!CHANGES.md","!NEWS.md","!HISTORY.md","!evidence/","!.git/","!vendor/","!node_modules/"]

[examples]
match = ["AGENTS.md", "docs/api.md", "docs/spec.rst", ".cursor/rules/core.mdc", "formal/Semantics.lean", "api/v1.proto", "api/request.schema.json", "schemas/config.json", "src/contracts/parser.rs", "tests/test_conformance.xsh", "src/math_test.rs", "src/parser.test.ts", "tools/checks/verify.xsh", "dotfiles/standards-native-test.xsh", ".github/workflows/ci.yml", ".githooks/pre-push", ".pre-commit-config.yaml", "Makefile", "crates/foo/Cargo.toml", "package.json", "Taskfile.yaml"]
skip = ["src/math.rs", "assets/photo.png", "fixtures/output.json", "vendor/specs/grammar.md", "vendor/tests/test_foo.rs", "node_modules/package/README.md", "web/.github/workflows/nested.yml", "TODO.md", "CHANGELOG.md", "docs/evidence/2026-12-audit.md", ".work/tmp/lane-brief.md"]
+++

# Executable Contracts

An ordinary explanatory or agent-instruction file must not be the sole authority for an enforceable behavioral guarantee. Removing explanatory prose must not change what software accepts, rejects, or guarantees. Files consumed as executable specifications, fixtures, configuration or policy are machinery even if their extension is Markdown. The goal is reliable behavior without relying on an agent remembering prose, not a ban on documentation.

## Code

- **One authoritative contract.** Put new or changed mechanically enforceable behavior in types, schemas with actual boundary validation, executable specifications, assertions, tests, or deterministic checks. Use the smallest mechanism that expresses the invariant soundly. A schema or proof that no production path or required verification step consumes is not enforcement. Use an existing compiler, test runner or validator before adding machinery.
- **Separate specification from conformance.** Where a formal model exists (for example XSH's Lean language rules), it owns the specified semantics; implementation conformance needs its own evidence, such as independently derived cases or differential tests. A proof about the model is not a proof about an unconnected implementation. A test suite is not automatically a complete specification. Keep independent oracles independent: do not generate expected outcomes from the implementation under test.
- **Prove the replacement before pruning.** When moving a written rule into machinery, show the intended valid case succeeds and a real violation is rejected for the intended reason. A compiler or validator must reject an invalid construct; a regression test must fail against the actual defect, a controlled mutation, or an equivalent broken fixture and pass against the correct implementation. A passing test of invalid-input rejection alone does not prove that the test detects a regression. Restore any deliberate mutation and run the final check. Preserve the old rule until its replacement works and is exercised by the ordinary verification path (CI where available). Do not delete a safety, security, operational, or runtime guardrail on the strength of a design sketch.
- **Enforcement is only where it runs.** A check binds only the surfaces that execute it: a tool-call hook covers the harnesses that register it, a repository hook covers clones where it is installed, a release-built binary covers hosts after the release is pinned and installed. Confirm the path is active, not just present in the tree. Prune a written rule only for the surfaces the check covers; a rule shared across harnesses or repositories stays, shortened to the rule and where it is enforced, until every audience is covered. A rule that binds agents but not the owner needs an enforcement point that can tell them apart, or the owner's decision.
- **Keep prose for what it does well.** Retain rationale, examples, user-facing explanations, design trade-offs, judgment calls, and operational or safety instructions not yet enforced. Keep public API documentation and independently useful examples even when they describe enforced behavior; generate reference material or check it against the authority when practical. Remove redundant agent instructions, not the documentation users need. Do not introduce formalism, a new toolchain, or a duplicate validation layer merely to satisfy this rule.
- **Scope to the touched contract.** Inspect changed requirements and the relevant enforcement and callers, not every document in the repository. Selection is a review lead, not a finding. Plain explanation, editorial changes, ordinary tests and unrelated code require no migration or ablation. A deletion or weakening of a contract or its check requires the same scrutiny as an addition. Path selection is deliberately conservative, not a completeness claim; inspect affected checks and inline tests when reviewing a behavioral change. When you add a check or another file whose purpose is a contract, and the repository declares its contract files in `.agents/standards.toml`, add the new file there. Report a specific enforcement gap if verification cannot run; do not claim the migration is complete.

**The test:** would a deliberately wrong implementation or invalid input still pass if the explanatory text disappeared?

**Report:** the authoritative contract and verification entrypoint for each migrated rule, the surfaces it covers and whether it is active there, the observed negative and positive results, and any remaining prose-only rule or missing verification.

## Adoption

### Inspect

Inventory first-party agent instructions, specifications, architecture and operational docs, including their existing types, schemas, validators and test entrypoints. Classify claims individually: already enforced, mechanically enforceable but not yet enforced, or judgment/rationale/operational guidance that must remain. Exclude generated and vendored material from hand editing. Prioritize repeated agent failures and high-consequence guarantees; history (commit subjects, reverted changes, repeated review findings) measures how often a rule is broken. A prose inventory is not a new permanent registry.

For each enforcement point found, record where it runs: which harnesses, hosts, clones, or CI jobs execute it, and whether it is installed there.

### Passes

Consolidate duplicates into the actual authority. Before each batch identify the existing authorized requirement, its enforcement owner, the smallest distinguishing positive and negative cases, and the ordinary verification entrypoint. If prose conflicts with observed behavior, or would introduce a new rejection, permission or guarantee, report the discrepancy and do not resolve it by inventing policy. Convert enforceable claims in coherent batches, preserving public behavior. Verify each replacement before removing obsolete normative prose; retain useful explanation, independent test oracles, agent-discovery instructions, and guardrails with no working replacement. If the baseline or replacement cannot be verified, leave the rule intact and report the blocker. Do not delete a file or change its format before checking its consumers, links and harness discovery. Connect checks to existing verification; if CI changes need authorization, report the gap instead of calling the migration complete.

Declare the repository's contract authorities that path triggers cannot recognize (checks, lints, hooks, policy sources, verification wiring) in `.agents/standards.toml`, so a change or deletion of one selects this standard; `standards check` must pass. Declare a file because its purpose is a contract, not because it sometimes contains one.

For a substantial always-on instruction set whose residual value is genuinely uncertain, optionally run a blinded ablation: predeclare representative tasks, objective probes, replicates and retention threshold; compare isolated runs differing only in the text; audit leaks and grade artifacts without condition labels. Use the result to prune or encode recurring failures. Do not require ablation for ordinary changes or short, necessary instructions.

### Verify

Run the smallest authoritative checks and their negative cases, then the relevant normal verification entrypoint. Inspect the final diff for lost guardrails, weakened tests, unreachable checks, and duplicated sources of truth. Do not report a pass for an unrun, skipped, or empty check. Review the migration against the pre-change requirement, not just the resulting implementation; a no-op on a second audit is the desired result, not more cleanup for its own sake.

Inspired by [Cursor's no-prose skill](https://github.com/cursor/plugins/blob/main/pstack/skills/no-prose/SKILL.md).
