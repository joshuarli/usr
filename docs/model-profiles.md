# Instruction profiles

Load one user contract, not a normal contract plus model-specific corrections. Native harness prompts, project instructions, model/effort defaults, and permissions remain unchanged. Delegation follows the generated [routing policy](../tools/subagent-bridge/README.md); instruction profile selection remains separate.

| Harness and reported model | Contract |
| --- | --- |
| Claude Code, a model `select_contract` selects | [Lean, Claude projection](../dotfiles/base/.agents/instructions/lean.claude.md) |
| Codex, a model `select_contract` selects | [Lean](../dotfiles/base/.agents/instructions/lean.md) |
| Claude Code, any other or missing model | [Normal, Claude projection](../dotfiles/base/.agents/instructions/normal.claude.md) |
| Codex, any other or missing model | [Normal](../dotfiles/base/.agents/instructions/AGENTS.md) |
| Claude Code subagent, any model | [Child](../dotfiles/base/.agents/instructions/child.claude.md) |
| Antigravity CLI, all models | [Lean, Antigravity projection](../dotfiles/base/.gemini/config/AGENTS.md) |
| River Pilot, all models | [Lean, River projection](../dotfiles/darwin/.config/river-pilot/AGENTS.md) |
| Oh My Pi | [Normal](../dotfiles/base/.agents/instructions/AGENTS.md), linked as `~/.omp/agent/AGENTS.md` |
| Other harnesses | Their own normal projection at the path in [agent setup](agent-setup.md) |

Edit only `lean.md`, `AGENTS.md` and `child.claude.md` in `dotfiles/base/.agents/instructions/`; the other contracts are projections of the first two. `make generate` copies each source and rewrites its `delegation`, `routing-advice` and `shared-rules` blocks, so no session carries another harness's routing exceptions. The `shared-rules` text comes from [`contract_rules.xsh`](../tools/policy/contract_rules.xsh), so both contracts state those rules once. The same file holds the commit types and length limit, which `make generate` also writes into the `commit-rule` blocks of `child.claude.md` and of the commit hook, `tools/owned-git-hook/hook.xsh`. `make check-generated` rejects a hand-edited projection.

The lean version keeps owner preferences and boundaries rather than general coaching. It no longer requires loading `do` merely because a task is substantive. Requested workflows and useful task-specific skills still apply; `orchestrate` still governs every delegation. Performance, structured-data and renaming procedures are read only when relevant. The shared skill catalog and its invocation metadata have not changed, so this reduces the user contract, not all context a harness may load.

## Antigravity Neon and Helium baseline

Reviewed December 24, 2026 against the [Neon model card](https://deepmind.google/models/model-cards/gemini-4-neon/), [Helium model card](https://deepmind.google/models/model-cards/gemini-helium/), [Helium launch](https://antigravity.google/blog/gemini-helium-in-google-antigravity/) and [CLI changelog](https://antigravity.google/docs/changelog/). Both cards report a March 2026 knowledge cutoff and hallucination risk; Helium also has occasional timeouts and variable token use at higher effort. The model card's 1M context is not the Antigravity CLI context limit; leave native limits unchanged.

AGY uses one generated lean user contract at its existing global instruction path, including the native-only routing policy and role-specific guidance: Neon emphasizes evidence, decomposition and independent acceptance; Helium emphasizes bounded execution and escalation of unresolved uncertainty. A top-level Helium session still owns acceptance and integration, while native leaf roles never delegate. The previous always-on `rules/neon.md` is retired rather than loaded alongside it. Native role prompts, project instructions, permissions and model allocation are unchanged. This is a static harness projection, not a model selector: manual Carbon and unknown models also receive it. No startup hook, model switching or additional overlay is necessary for the supported allocation.

The current native hook API provides session-start injection, but that is not a replacement for native global instructions and does not establish effective child identity. Start a fresh conversation after syncing; verify the old owned rule is retired. Compare matched tasks in the same model, effort, revision and tools against the previous normal contract; assess accepted work, scope violations, retries, wall time and actual subscription quota per accepted task. No live quality or throughput improvement is asserted by this change.

See [Antigravity native tiers](antigravity-native.md) for the native model-selection limitation and runtime checks.

## Claude 5.6 model baseline

Owner allocation, December 21, 2026: Opus 5.6 medium coordinator and native expert; Sonnet 5.6 low mechanic and medium worker; Haiku 5.5 high scout; explicit Opus 5.6 xhigh god escalation, subject to the existing parent ceiling. Native aliases remain in the typed policy; require the expected actual model and effort before relying on a lane. Claude Code's [subagent effort parameter](https://code.claude.com/docs/en/sub-agents#choose-an-effort-level) overrides the per-agent default but not the effort environment variable. Inspect `/tasks` and the session header; requested settings are not attestation. Start fresh sessions after updating.

The [Opus 5.6 playbook](https://claude.dev/blog/getting-the-most-out-of-opus-5-6/) favors independently judged results, measurable objectives, direct visual evidence when relevant, and explicit testing scope. Reuse the lean contract (5.5 remains an exact supported selector); do not add a second overlay. For routine work, reuse passing checks; expand verification for concrete risk. For open-ended work, preserve project constraints and independent parent acceptance while leaving strategy open. Use `/doctor prompt-audit` to inspect instructions, not to rewrite them automatically.

[Opus](https://platform.claude.com/docs/en/models/opus-5-6/overview) and [Sonnet](https://platform.claude.com/docs/en/models/sonnet-5-6/overview) support 1M context and 128K output, with adaptive thinking. Claude Code manages API compaction and caching itself. Custom API clients need to validate structured output and stop reasons, preserve history on model switches, stream long responses and evaluate longer cache TTL only when the workload warrants it. The [release and linked system card](https://www.anthropic.com/claude-opus-5-6-and-sonnet-5-6) describe updated safeguards, model redirection and 30-day self-serve Opus 5.6 API retention. Do not change context overrides, privacy policy, permissions or provider routes based on catalog availability. Report provider refusals and unexpected model substitution; never retry a refusal through another model. No host or paid inference qualification is implied by this refresh.

## Astra 6.3 model baseline

Reviewed December 11 and refreshed December 27, 2026 against the [GPT-6.3 system card](https://deploymentsafety.openai.com/gpt-6-3-astra), [model card](https://developers.openai.com/api/docs/models/gpt-6.3-astra), [migration and prompting guidance](https://developers.openai.com/api/docs/guides/latest-model?model=gpt-6.3-astra), and [Codex release documentation](https://learn.chatgpt.com/docs/whats-new/gpt-63-astra). The Codex coordinator is `gpt-6.3-astra` at `medium` effort and `default` service tier. Native child pins are generated from `CODEX_NATIVE` in the [model policy](../tools/policy/policy_data.xsh) into [orchestrate's pin reference](../dotfiles/base/.agents/skills/orchestrate/references/pins.md); `god` is Astra 6.3 high and Codex-native only. The current native allocation is below. Astra 6, 6.1 and 6.2, Carbon and Fable remain prohibited, including every effort variant; Terra 6.1 was restored December 15. The metered API worker guards continue to reject every Astra version, so the API-credit expert lane stays Sol 6.2 medium.

The API card retains a 1.05M-token context window, 922K maximum input, 128K maximum output, and fixed low/medium/high/xhigh/max efforts. Codex supplies its own native context limit and instructions: leave the context-window override unset. Retain the owner's 400000-token total compaction trigger; it is not a context-window override. Keep standard fixed reasoning: the new optional Persistent mode can consume substantially more tokens and needs an explicit bounded task and verification criteria. Astra 6.3 supports Fast but not Ultrafast or API Pro mode. Do not infer local client support from API availability.

The model card emphasizes project conventions, checking work and adapting after a failed check. The migration guide recommends removing generic prompting incrementally and comparing matched tasks at production reasoning settings. The shared lean contract retains owner preferences, makes direct execution the baseline, and distinguishes recoverable failures from binding stops. Orchestrate conditions delegation on expected critical-path or quality benefit and skips advisory routing for obvious tiers. The system card's warning-respect misbehavior rate rose from 17.4% to 29.3%; persistence is not permission. Never bypass provider refusals or binding warnings, broaden authority or substitute a different deliverable without approval. The prompt is not a security boundary.

Use a fresh Astra 6.3 conversation when migrating. Keep the startup-only selection mechanism, native Codex instructions, and exact-model/effort attestation. Evaluate on representative work before attributing improved compliance or throughput to the profile.

## Codex tier allocation

Current native policy: scout Luna medium, mechanic Luna high, worker Terra 6.1 high, expert Astra 6.3 medium, god Astra 6.3 high. The bridge is enabled but Codex bridge workers are disabled; expert/god use native Codex and lower native tiers follow the configured fallback or native-only policy. The API-credit Pi worker and memory consolidation remain Sol 6.2.

History: the December 12 owner decision (`eeacd41a`) moved worker to Sol 6.2 medium and expert to Astra 6.3 medium and banned Terra 6.1. December 15 (`fb50865b`) restored Terra high for worker; the typed policy no longer bans Terra. The old checker comparison below is historical evidence, not a justification for a fresh pin change.

Evidence, same briefs on two zxsh checker tickets (BPOZ-184 and BPOZ-193) plus lane behaviour that day:

| Model and effort | Outcome | Input / output tokens | Wall time |
| --- | --- | --- | --- |
| Sol 6.2 medium | Found and fixed two real checker gaps | 38.8M / 60k | 46 min |
| Astra 6.3 low | Found one different real gap | 4.1M / 10k | 50 min |
| Astra 6.3 medium | Found no gap; added only regression cases | 5.3M / 9k | 40 min |
| Terra 6.1 high | No commit | not recorded | 61 min |

Four Terra 6.1 high campaign lanes the same day stopped early with work remaining and no real blocker. The comparison is one pair of tickets, so it does not rank the models in general.

For a controlled Astra refresh, compare fresh sessions with identical repository revision, task, harness build, tool surface and effort before varying the instruction contract. Include a cohesive code fix, a cross-component implementation with disjoint work, a difficult investigation, a recoverable verification failure, and a binding stop with independently finishable work. Judge the final diff and executable acceptance independently. Reuse session inspection, usage and model attestation; record accepted results, scope/stop violations, unverified or incomplete work, parent review time, quota deltas where observable, cached/uncached tokens, tool calls, retries, compactions and wall time. Unknown quota is not zero. Compare direct vs delegated separately from prompt changes, and low vs medium vs high separately from both. Do not change default effort, permissions, model bans, service tier or context settings on the strength of a static prompt edit. Persistent mode is a separate bounded experiment: verify installed client support, specify the objective, acceptance oracle, time/quota budget and stops, and reuse XD for lifecycle ownership if applicable. API support is not proof of CLI support or subscription entitlement.

### Astra 6.3 qualification on 2026-12-27

In a six-session ChatGPT pilot on Codex 0.180.0, all four direct runs and
one parent with a fresh expert child returned the same three tested repairs
and deferred real provisioning. The shorter project instructions coincided
with 1,582 fewer first-input tokens at Medium. One MCP server missed the
first run, and the subscription meter lacked enough resolution to compare
cost. Keep the existing pins. For this small investigation, direct Medium
took 29 seconds and delegation took 44 seconds including parent review.

A fresh child still loaded 19,199 first-input tokens. Keep the shared contract
until the native hook can distinguish a leaf from a coordinator reliably.
Keep persistent execution opt-in under the existing
[XD adoption campaign](roadmap.md#campaign-xfx--xd-adoption-and-harness-retirement).

## Loading

[Claude's `CLAUDE.md`](../dotfiles/base/.claude/CLAUDE.md) and [Codex's `AGENTS.override.md`](../dotfiles/base/.codex/AGENTS.override.md) are relative symlinks to the same short [bootstrap](../dotfiles/base/.agents/instructions/bootstrap.md). Codex reads only the override; `~/.codex/` holds no normal contract.

The stateless [selector](../tools/agent-instructions/main.xsh) emits exactly one complete contract from `SessionStart`. Codex also uses `SubagentStart`, selecting from the child's own reported model, never the parent's model or a tier name. Claude's `SubagentStart` event does not report the child's model, so every Claude child gets the same short child contract, under 2 KiB: scope, commit format, tool choice and reporting, without the parent's planning, delegation and integration rules. A child without it broke the commit format in 48 of 124 commits on one host in the December 2026 audit, against 2 of 9 that had read a contract. Each checked-in contract contains a generated routing block for its harness, but generation runs only during development. No renderer runs at session startup, and no per-prompt contract injection, model-switch reset notice, session database or launcher wrapper is needed. Prompt refinement and proposal review are explicit skills (`/p` and `/consider`); message length does not select a workflow. The selector has no `UserPromptSubmit` registration. Unrelated mail hooks remain.

The hook reads fixed tracked paths through its resolved source location, not paths supplied in the event. Input is limited to 1 MiB and a contract to 32 KiB. Invalid input and unreadable selected contracts report errors without echoing private payloads. Codex sets `additionalContextLimit = 0` only on these bounded handlers so the complete normal contract is not replaced by a spill-file notice. The `agent-instructions` launcher runs the hook on the pinned XSH runtime under a five-second hook timeout.

If the hook is disabled, untrusted, unsupported, or fails, the bootstrap directs the agent to read the normal contract before working. That is a prompt-level fallback, not enforcement. No existing trust record is forged or bypassed. A missing normal contract must be reported.

## Activate and switch

After pulling, review `sh sync plan`, then run `sh sync`. This installs the new selector, profile files, and Codex override through existing link ownership, and removes previously owned overlay paths. An unmanaged pre-existing `AGENTS.override.md` is a conflict to resolve, not something to overwrite. No host sync is performed by the tests.

If hook commands change, review/trust them in Codex's `/hooks`; changing the selected model does not change those commands. Start a fresh conversation on the intended model. Claude needs a fresh session after a settings change. The selector's model predicate decides, from the child's own reported model, which contract a session or child gets; models it does not name select the normal contract.

**Change profiles by starting a fresh conversation without inherited history.** In-session model changes do not replace the selected contract. Startup/resume/clear/compaction/fork events can reload according to the reported model, but hooks cannot erase earlier messages or summaries. Resuming, forking, switching models, or spawning a child with inherited context is therefore not proof that the old contract is absent. A hidden provider fallback is also not observable here. Do not use this mechanism as a security boundary.

Other harnesses retain their normal adapters except Antigravity, which uses its static lean projection. A harness that imports Claude hooks may additionally receive the normal contract if it reports a nonmatching model; the selector never guesses that an alias is Opus. `sbx` deliberately imports neither normal user hooks/settings nor the Codex override, so its private home retains the normal contract. Skills and project instructions can add their own context independently.

## Verify

Run `sh dotfiles/xsh-test.sh instructions`. The scratch guard requires `.work/` in `.git/info/exclude` and rejects symlinked scratch paths. Tests cover exact selection, complete normal fallback, rebuild events, no repeated contract on prompt/switch events, prompt submission ignored regardless of length, child models, bounded malformed input, file errors, installed symlinks, actual registered commands, and the lean entry-point budget. The lean contract plus bootstrap must stay under the byte budget in that test; this is not a tokenizer measurement.

Also run the named `global-instruction-adapters-resolve-to-their-selected-entry-points`, `claude-skips-instruction-adapters-while-working-in-this-repo`, and `claude-finds-no-nested-skills-directory-in-this-repo` cases with `sh dotfiles/xsh-test.sh skills-campaign CASE`, plus the `harness policy` case in `tools/decide/tests/test.xsh` (run with `sh tools/decide/tests/test.sh`).

Offline checks establish routing and context composition, not model compliance or a quality improvement. Compare representative work at the same model, effort, tools, and revision before attributing better results to a shorter contract. Missing preferences should be restored; generic coaching should earn its cost.

## Native contracts

Reviewed November 10, 2026: [Codex instruction precedence](https://learn.chatgpt.com/docs/agent-configuration/agents-md), [Codex hook context and trust](https://learn.chatgpt.com/docs/hooks), and [Claude startup hooks](https://code.claude.com/docs/en/hooks). `model_instructions_file` is intentionally not used: it replaces Codex's built-in instructions rather than selecting this user contract. The earlier additive overlays and their tests are removed, not retained as another compatibility layer.
