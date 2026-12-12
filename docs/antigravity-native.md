# Antigravity native Neon / Hydrogen tiers

Google AI Ultra. A top-level `agy` session delegates **exclusively** to native `invoke_subagent` with the tracked global `usr-*` agents. No Pi bridge, external coding harness or paid API fallback. Other harnesses keep their policies.

| Assignment | Intended model | Effort | Native agent | Custom-agent tier hint |
| --- | --- | --- | --- | --- |
| Main | `gemini-4-neon-high` | `high` | primary session | n/a |
| God | `gemini-4-neon-high` | `high` | primary session | n/a |
| scout | `gemini-4-hydrogen-low` | `low` | `usr-scout` | `flash` |
| mechanic | `gemini-4-hydrogen-low` | `low` | `usr-mechanic` | `flash` |
| worker | `gemini-4-neon-low` | `low` | `usr-worker` | `pro` |
| expert | `gemini-4-neon-medium` | `medium` | `usr-expert` | `pro` |

The `god` label is a direct parent-session mode; it does not create a new bridge tier or a god subagent. Start `agy --model gemini-4-neon-high` for normal or god-mode sessions; both now use the same model and effort. God mode is a task assignment, not a higher reasoning budget. Run `agy models` to verify model availability with the authenticated Google AI Ultra account; inspect `/agents` for the custom agent roster.

## CLI maintenance and discovery

Existing installations use the upstream updater, not a repository binary pin. `sh sync tools agy` installs a missing client and otherwise keeps it. Run `agy update`, then `agy --version`, `agy login --status`, `agy models --json`, and `agy agents --json` on each host before qualifying a new release. `login --status` (CLI 1.5.28+) checks authentication without making a model request; `models` separately checks the account's model catalog. Keep the automatic updater enabled. If a rollout has not reached a host, do not substitute another model or use paid API keys.

CLI 1.5.16+ discovers the canonical `~/.agents/skills/` directly. Do not recreate the former `~/.gemini/antigravity-cli/skills` symlink: that legacy directory has precedence over project skills. Review `sh sync plan` for retirement of the old owned link; preserve any foreign directory. Use `/skills` (and `/skills reload` after changes) to check that the canonical skills and any workspace override resolve correctly.

## Per-agent model selection limitation

The [documented native agent schema](https://antigravity.google/docs/subagents?tab=cli) supports only `model: inherit`, `flash`, or `pro`; there are no documented per-agent `gemini-4-*` ID pins or effort fields. Thus `flash` and `pro` are **abstract hints, not hard model or effort pins**. The table expresses the desired routing, not verified child behavior. At the first invocation of each native agent, inspect the resolved child model and effort in `/agents` (select the child and open its details). CLI 1.5.3+ also exposes each child's model in status-line JSON; the detail view reports the full model and effort. Do not infer effort from a tier hint or from the parent model. If a child resolves to the wrong model or effort, or either cannot be observed, **block that lane** rather than silently accepting the fallback. Hydrogen is reserved for scout and mechanic; Neon is required for worker and expert. Do not claim verified runtime tier compliance based only on the YAML file. When exact native pinning is documented, migrate after testing on a live host.

Carbon is excluded from automated delegation and remains banned in the shared automatic model policy; `gemini-4-carbon-high` is an operator-only selection for unusual long-horizon challenges, requiring explicit owner direction. Google's [Neon model card](https://deepmind.google/models/model-cards/gemini-4-neon/) says Neon was adapted from Carbon, while [Antigravity's release announcement](https://antigravity.google/blog/gemini-4-neon-in-google-antigravity/) still identifies Carbon as particularly strong for deep long-running work. There is no evidence Carbon is strictly inferior in every task.

## Native orchestration

Give children explicit writable paths, a worktree when they will write, a decisive acceptance check and a stopping condition. Scouts are read-only. Mechanics perform narrow deterministic edits. Workers implement scoped deliverables. Experts independently review difficult architecture or correctness. The parent owns worktree isolation, review, rerun of decisive checks and integration; native subagents do not inherit the Pi bridge's admission enforcement or durable fallback accounting. No automatic downgrades on quota exhaustion.

The small `~/.gemini/config/rules/neon.md` rule tunes evidence-grounded use without pretending to replace the model's built-in instructions. Keep the default native prompts and scoped tool lists. The scout also explicitly disables automatic command execution; its tool list remains read-only.

The user may explicitly select Orchestrator mode: CLI 1.5.14+ allows paid Pro/Ultra accounts to choose planner, executor and their effort levels in `/model` (Tab opens executor selection). A Neon High planner with Hydrogen Low executor is a candidate for bounded comparison, not a replacement for the four qualified tiers. `/swarm`, `/teamwork`, remote agents and automatic model routing remain opt-in experiments: they do not establish our exact tier pins or worktree acceptance contract. Use `agy usage --json` (1.5.22+) to inspect quota before a controlled comparison; do not purchase API credits or promote a new default without acceptance and quota evidence.

After updating and pulling, review `sh sync plan`, resolve any conflicts, then run `sh sync` and start a fresh agy session. Antigravity rewrites its own untracked `~/.gemini/antigravity-cli/settings.json`; do not commit or overwrite that state. Inspect actual native child model identity and effort before relying on each tier.

## Evidence-based child attestation

On the actual authenticated host, obtain each native child's **resolved** concrete model, effective effort and evidence of one bounded tool call. Write a private JSON receipt (not a fabricated config-derived value) containing `harness`, `requested_model`, `observed_model`, `requested_effort`, `observed_effort`, `probe_ok` and `evidence` (path/identifier to the original host log); run `model-attest < receipt.json`. The validator only compares evidence fields and banned families; it does not remotely interrogate the CLI. If the alias cannot resolve to the exact intended Hydrogen/Neon ID and effort, leave that tier unqualified rather than asserting compliance.
