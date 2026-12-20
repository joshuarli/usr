# Instruction profiles

Load one user contract, not a normal contract plus model-specific corrections. Native harness prompts, project instructions, model/effort defaults, and permissions remain unchanged. Delegation follows the generated [routing policy](../tools/subagent-bridge/README.md); instruction profile selection remains separate.

| Harness and reported model | Contract |
| --- | --- |
| Claude Code, a model `select_contract` selects | [Lean, Claude projection](../dotfiles/base/.agents/instructions/lean.claude.md) |
| Codex, a model `select_contract` selects | [Lean](../dotfiles/base/.agents/instructions/lean.md) |
| Claude Code, any other or missing model | [Normal, Claude projection](../dotfiles/base/.agents/instructions/normal.claude.md) |
| Codex, any other or missing model | [Normal](../dotfiles/base/.agents/instructions/AGENTS.md) |
| Claude Code subagent, any model | [Child](../dotfiles/base/.agents/instructions/child.claude.md) |
| Oh My Pi | [Normal](../dotfiles/base/.agents/instructions/AGENTS.md), linked as `~/.omp/agent/AGENTS.md` |
| Other harnesses | Their own normal projection at the path in [agent setup](agent-setup.md) |

Edit only `lean.md`, `AGENTS.md` and `child.claude.md` in `dotfiles/base/.agents/instructions/`; the other contracts are projections of the first two. `make generate` copies each source and rewrites its `delegation`, `routing-advice` and `shared-rules` blocks, so no session carries another harness's routing exceptions. The `shared-rules` text comes from [`contract-rules.ts`](../tools/policy/contract-rules.ts), so both contracts state those rules once. `make check-generated` rejects a hand-edited projection.

The lean version keeps owner preferences and boundaries rather than general coaching. It no longer requires loading `do` merely because a task is substantive. Requested workflows and useful task-specific skills still apply; `orchestrate` still governs every delegation. Performance, structured-data and renaming procedures are read only when relevant. The shared skill catalog and its invocation metadata have not changed, so this reduces the user contract, not all context a harness may load.

## Antigravity Neon guidance

Antigravity CLI retains its normal global contract and gains a small `always_on` native rule at `~/.gemini/config/rules/neon.md`. It scopes Neon to evidence-grounded tool use and bounded acceptance checks while Helium implements delegated narrow slices. This is guidance, not an official model-card prompt template or a model-switching hook. The [Neon model card](https://deepmind.google/models/model-cards/gemini-4-neon/) reports a March 2026 knowledge cutoff and residual hallucination risk: validate post-cutoff facts and actual CLI models, not confidence alone.

See [Antigravity native tiers](antigravity-native.md) for the native model-selection limitation and runtime checks.

## Astra 6.3 model baseline

Reviewed December 11, 2026 against the [GPT-6.3 system card](https://deploymentsafety.openai.com/gpt-6-3-astra), [model card](https://developers.openai.com/api/docs/models/gpt-6.3-astra), [migration and prompting guidance](https://developers.openai.com/api/docs/guides/latest-model?model=gpt-6.3-astra), and [Codex release documentation](https://learn.chatgpt.com/docs/whats-new/gpt-63-astra). The Codex coordinator is `gpt-6.3-astra` at `medium` effort and `default` service tier. Native child pins are generated from `CODEX_NATIVE` in the [model policy](../tools/subagent-bridge/src/policy.ts) into [orchestrate](../dotfiles/base/.agents/skills/orchestrate/SKILL.md); `god` is Astra 6.3 high and Codex-native only. The Codex tier allocation is recorded in the next section. Astra 6, 6.1 and 6.2, Terra 6.1, Carbon and Fable are prohibited, including every effort variant. The metered API worker guards continue to reject every Astra version, so the API-credit expert lane stays Sol 6.2 medium.

The API card retains a 1.05M-token context window, 922K maximum input, 128K maximum output, and fixed low/medium/high/xhigh/max efforts. Codex supplies its own native context limit and instructions: leave the context-window override unset. Retain the owner's 400000-token total compaction trigger; it is not a context-window override. Keep standard fixed reasoning: the new optional Persistent mode can consume substantially more tokens and needs an explicit bounded task and verification criteria. Astra 6.3 supports Fast but not Ultrafast or API Pro mode. Do not infer local client support from API availability.

The migration guidance favors removing generic prompting while preserving actual project conventions, independent judgment, acceptance checks, and authorized work completion. Keep the lean profile; its execution rule now distinguishes recoverable implementation failures from explicit warnings, stop conditions and permission boundaries. The system card reports more persistence in both useful and unwanted situations, including a rise from 17.4% to 29.3% on its warning-respect misbehavior evaluation. The prompt reinforces existing scope and reporting rules, not a security boundary. Do not broaden permissions or substitute different deliverables merely to complete a task.

Use a fresh Astra 6.3 conversation when migrating. Keep the startup-only selection mechanism, native Codex instructions, and exact-model/effort attestation. Evaluate on representative work before attributing improved compliance or throughput to the profile.

## Codex tier allocation (owner decision 2026-12-12)

Scout is Luna medium, mechanic Luna high, worker Sol 6.2 medium, expert Astra 6.3 medium and god Astra 6.3 high. The worker was Terra 6.1 high and the expert Sol 6.2 medium. Terra 6.1 and Astra 6.2 join the prohibited families in `BANNED_MODELS`; the API-credit Pi worker lane and the Codex memory consolidation model moved from Terra to Sol 6.2.

Evidence, same briefs on two zxsh checker tickets (BPOZ-184 and BPOZ-193) plus lane behaviour that day:

| Model and effort | Outcome | Input / output tokens | Wall time |
| --- | --- | --- | --- |
| Sol 6.2 medium | Found and fixed two real checker gaps | 38.8M / 60k | 46 min |
| Astra 6.3 low | Found one different real gap | 4.1M / 10k | 50 min |
| Astra 6.3 medium | Found no gap; added only regression cases | 5.3M / 9k | 40 min |
| Terra 6.1 high | No commit | not recorded | 61 min |

Four Terra 6.1 high campaign lanes the same day stopped early with work remaining and no real blocker. The comparison is one pair of tickets, so it does not rank the models in general.

## Loading

[Claude's `CLAUDE.md`](../dotfiles/base/.claude/CLAUDE.md) and [Codex's `AGENTS.override.md`](../dotfiles/base/.codex/AGENTS.override.md) are relative symlinks to the same short [bootstrap](../dotfiles/base/.agents/instructions/bootstrap.md). Codex reads only the override; `~/.codex/` holds no normal contract.

The stateless [selector](../tools/agent-instructions/main.xsh) emits exactly one complete contract from `SessionStart`. Codex also uses `SubagentStart`, selecting from the child's own reported model, never the parent's model or a tier name. Claude's `SubagentStart` event does not report the child's model, so every Claude child gets the same short child contract, under 2 KiB: scope, commit format, tool choice and reporting, without the parent's planning, delegation and integration rules. A child without it broke the commit format in 48 of 124 commits on one host in the December 2026 audit, against 2 of 9 that had read a contract. Each checked-in contract contains a generated routing block for its harness, but generation runs only during development. No renderer runs at session startup, and no per-prompt contract injection, model-switch reset notice, session database or launcher wrapper is needed. Prompt refinement and proposal review are explicit skills (`/p` and `/consider`); message length does not select a workflow. The selector has no `UserPromptSubmit` registration. Unrelated mail hooks remain.

The hook reads fixed tracked paths through its resolved source location, not paths supplied in the event. Input is limited to 1 MiB and a contract to 32 KiB. Invalid input and unreadable selected contracts report errors without echoing private payloads. Codex sets `additionalContextLimit = 0` only on these bounded handlers so the complete normal contract is not replaced by a spill-file notice. The `agent-instructions` launcher runs the hook on the pinned XSH runtime under a five-second hook timeout.

If the hook is disabled, untrusted, unsupported, or fails, the bootstrap directs the agent to read the normal contract before working. That is a prompt-level fallback, not enforcement. No existing trust record is forged or bypassed. A missing normal contract must be reported.

## Activate and switch

After pulling, review `sh sync plan`, then run `sh sync`. This installs the new selector, profile files, and Codex override through existing link ownership, and removes previously owned overlay paths. An unmanaged pre-existing `AGENTS.override.md` is a conflict to resolve, not something to overwrite. No host sync is performed by the tests.

If hook commands change, review/trust them in Codex's `/hooks`; changing the selected model does not change those commands. Start a fresh conversation on the intended model. Claude needs a fresh session after a settings change. The selector's model predicate decides, from the child's own reported model, which contract a session or child gets; models it does not name select the normal contract.

**Change profiles by starting a fresh conversation without inherited history.** In-session model changes do not replace the selected contract. Startup/resume/clear/compaction/fork events can reload according to the reported model, but hooks cannot erase earlier messages or summaries. Resuming, forking, switching models, or spawning a child with inherited context is therefore not proof that the old contract is absent. A hidden provider fallback is also not observable here. Do not use this mechanism as a security boundary.

Other harnesses retain their normal adapters. A harness that imports Claude hooks may additionally receive the normal contract if it reports a nonmatching model; the selector never guesses that an alias is Opus. `sbx` deliberately imports neither normal user hooks/settings nor the Codex override, so its private home retains the normal contract. Skills and project instructions can add their own context independently.

## Verify

Run `sh dotfiles/xsh-test.sh instructions`. The scratch guard requires `.work/` in `.git/info/exclude` and rejects symlinked scratch paths. Tests cover exact selection, complete normal fallback, rebuild events, no repeated contract on prompt/switch events, prompt submission ignored regardless of length, child models, bounded malformed input, file errors, installed symlinks, actual registered commands, and the lean entry-point budget. The lean contract plus bootstrap must stay under the byte budget in that test; this is not a tokenizer measurement.

Also run the named `global-instruction-adapters-resolve-to-their-selected-entry-points`, `claude-skips-instruction-adapters-while-working-in-this-repo`, and `claude-finds-no-nested-skills-directory-in-this-repo` cases with `sh dotfiles/xsh-test.sh skills-campaign CASE`, plus the `harness policy` case in `tools/decide/tests/test.xsh` (run with `sh tools/decide/tests/test.sh`).

Offline checks establish routing and context composition, not model compliance or a quality improvement. Compare representative work at the same model, effort, tools, and revision before attributing better results to a shorter contract. Missing preferences should be restored; generic coaching should earn its cost.

## Native contracts

Reviewed November 10, 2026: [Codex instruction precedence](https://learn.chatgpt.com/docs/agent-configuration/agents-md), [Codex hook context and trust](https://learn.chatgpt.com/docs/hooks), and [Claude startup hooks](https://code.claude.com/docs/en/hooks). `model_instructions_file` is intentionally not used: it replaces Codex's built-in instructions rather than selecting this user contract. The earlier additive overlays and their tests are removed, not retained as another compatibility layer.
