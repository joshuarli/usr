---
name: dotfiles-health
description: "Apply when changing anything in dotfiles/ that configures AI agents (skills, subagent definitions, AGENTS.md, Claude or Codex settings and rules) or home link reconciliation, and before calling that work done. Also use to audit the setup. Skip changes outside agent setup and link reconciliation."
---

# Dotfiles Health

`~/usr` is the source of truth, and `sh sync` makes the home directory match it.

The layout, the commands, and where each piece of agent configuration lives are in the repo `AGENTS.md`. This skill holds the invariants to check.

## Invariants

- **Global instructions:** `dotfiles/base/.agents/instructions/AGENTS.md` owns the normal contract and `lean.md` the lean one; every other harness file is a `make generate` projection carrying only its own delegation rules, so edit the sources, never a projection. `child.claude.md` owns the contract every Claude subagent gets. Claude's `CLAUDE.md` and Codex's `AGENTS.override.md` link to the profile bootstrap; `tools/agent-instructions/main.xsh` selects one complete contract at startup. Never append lean to normal, replace vendor system prompts, or rewrite shared files per session. `dotfiles/instructions-test.xsh` and the named adapter cases in `dotfiles/skills-campaign-test.xsh` check selection and discovery. Update the adapter, setup reference, and checks together when discovery changes.
- **Skill metadata:** `tools/skills/skills.xsh` owns the structural rules (name and directory, description, the one authored invocation field and its generated Codex and OpenCode adapters, `Skip` clauses, resolvable references, size and `**Report:**` warnings). Run `sh tools/skills/skills.sh generate` after changing invocation, then `check`; fix findings at the source rather than restating its rules here.
- **Scripts pass their linters.** Shell is POSIX sh whatever its shebang; Python passes `ruff.toml`. `sh sync check --changed` runs `shellcheck`, `ruff` and `ty` on exactly the files you changed.
- **Descriptions and shape:** an auto-triggered description names its situations and a skip clause, because a broad one fires on every task. Skills stay dense: a thesis, bold rules, a closing `**The test:**`, and a `**Report:**`. `skills.sh check` fails a skip pointer `(use NAME)` that names no skill.
- **A rule has one owner.** The shim rules live in `dead-code-archaeology`, the Oracle Test in `test-audit`, task routing and completion in the selected instruction contract and requested workflows, explicit-only loading in each skill's shared policy metadata, signal and crash policy and retry bounds in the `lifecycle-concurrency` standard, the worktree and branch lifecycle in `orchestrate`, benchmark statistics in `benchmark-checklist`, benchmark and test tier ceilings in `test-pyramid`, the single roadmap and its final shape in `orchestrate/references/campaigns.md` and `campaign-preflight/references/procedure.md`, typing escape-hatch rules in the `python` and `typescript` standards, banned model families in `tools/subagent-bridge/src/policy.ts`, repeated facts, settings and logic, including junk-drawer modules, in `single-source-of-truth`, and the permission posture here. Coding standards live in `~/.agents/standards/`, one rule set per standard, and the standards gate owns how they are applied. The fleet-stack, third-party posting, performance pointer, `.work` scratch, disk-pressure, commit-format and shell-safety rules live in `tools/policy/contract-rules.ts`, rendered into every contract (procedures stay in `owned-tools.md`, `performance.md` and `coding-standards.md`); busy-host performance evidence in `performance.md`; which models select the lean contract in `tools/agent-instructions/main.xsh`; when Claude may use native Sonnet lanes in `tools/subagent-bridge/src/native-guard.ts`; standard authoring in `docs/standards.md`; process signaling in `spkill`. Other skills and standards point to the owner; do not copy.
- **Model and effort ownership:** root routes and native exceptions live in `tools/subagent-bridge/src/policy.ts`; nested Pi pins and ceilings live in `tools/subagent-bridge/src/tier-policy.ts`. Codex's `CODEX_NATIVE` expert/god lanes do not expand bridge admission. `make generate` derives policy tables, contract fragments and native profile fields; `make check-generated` rejects drift. `tier-profile.ts` validates installed profiles. Session defaults remain in each harness's tracked config and belong to the owner; do not change them unprompted.
- **Permission posture:** Claude uses `bypassPermissions` with sandboxing disabled; Codex uses `approval_policy = "never"`, `sandbox_mode = "danger-full-access"`, and an empty `rules/default.rules`; Muse uses `:unrestricted`; OpenCode allows everything with a `permissions` allow-all rule. Preserve the owner's no-approval, no-sandbox preference wherever supported. Repository instructions still govern what work is appropriate.
- **Copilot CLI pilot:** use native-only named lanes after live model/effort qualification; verify the strict scout tool list. Use explicit `--allow-all --no-sandbox` only for reviewed worktrees. Follow [qualification](../../../docs/copilot-native.md); settings and scope are not enforcement of filesystem isolation.
- **Check tool behavior against current docs, not memory.** Established so far: Claude agent files take `model` and `effort` and hot-reload. Codex skills use `agents/openai.yaml`. Each posture value above disables approval and sandboxing in its harness.

## Home link reconciliation

The Python link manager in `tools/sync/` owns `.sym-dir` discovery, preflight, ownership, and recovery. Follow the repository `AGENTS.md`, [sync reference](../../../docs/sync.md), and [development checks](../../../docs/development.md). The standalone `sym` command is retired.

## After a substantive change

- For link-reconciliation changes that rewrite home paths, get a fresh adversarial review of source preservation.
- **Choose proof by the mechanism changed:**
  - Wording with unchanged meaning: inspect the diff and relevant references; stop when checked.
  - Renames, removals, or heading and anchor changes: check the changed files and inbound references.
  - Local workflow composition: read the directly composed procedures and applicable global rules, then check the specific transitions and effects. A short instruction that composes workflows is a behavior change, not cosmetic wording.
  - Invocation metadata, discovery adapters, checkers, or fixture code: run the corresponding existing named structural tests and relevant metadata or link checks.
  - Broad shared policy, authority, or consequential uncertain behavior: get one focused independent consistency review and run the smallest behavioral scenario that can resolve the uncertainty.
- Check review claims against the files; a past claim here was wrong. Do not stack reviews that address the same uncertainty, repeat successful checks on unchanged relevant inputs, or create a process artifact just to report that checking is complete.
- When compressing a prompt, diff its backticked tokens against the old version so no decision is lost.
- Use `/audit-jstack` to judge from sessions whether an auto-triggered skill earns its place.

**The test:** `sh tools/skills/skills.sh check` and the structural tests pass, no rule is stated outside its owner, and `sh sync plan` shows no `CONFLICT`.

**Report:** what changed, which checks ran, and any `CONFLICT` you saw.
