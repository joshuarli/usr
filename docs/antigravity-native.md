# Antigravity native Neon / Helium tiers

Google AI Ultra. A top-level `agy` session delegates **exclusively** to native `invoke_subagent` with the tracked global `usr-*` agents. No Pi bridge, external coding harness or paid API fallback. Other harnesses keep their policies.

| Assignment | Intended model | Effort | Native agent | Custom-agent tier hint |
| --- | --- | --- | --- | --- |
| Main | `gemini-4-neon-high` | `high` | primary session | n/a |
| God | `gemini-4-neon-high` | `high` | primary session | n/a |
| scout | `gemini-helium-low` | `low` | `usr-scout` | `flash` |
| mechanic | `gemini-helium-low` | `low` | `usr-mechanic` | `flash` |
| worker | `gemini-4-neon-low` | `low` | `usr-worker` | `pro` |
| expert | `gemini-4-neon-medium` | `medium` | `usr-expert` | `pro` |

The `god` label is a direct parent-session mode; it does not create a new bridge tier or a god subagent. Start `agy --model gemini-4-neon-high` for normal or god-mode sessions; both now use the same model and effort. God mode is a task assignment, not a higher reasoning budget. Run `agy models` to verify model availability with the authenticated Google AI Ultra account; inspect `/agents` for the custom agent roster.

Helium replaces the previous Hydrogen scout/mechanic target on 2026-12-18. Google's [launch announcement](https://blog.google/innovation-and-ai/models-and-research/gemini-models/introducing-gemini-helium/) reports lower latency and estimated coding cost; [Antigravity's model documentation](https://antigravity.google/docs/models/) lists low, medium, high and xhigh effort and a 512K context window in Antigravity. Keep low effort for these narrow roles and retain Neon for worker, expert and parent sessions. Helium defaults to High (not Hydrogen's Medium), and the native `flash` selector has no documented exact effort override. The new child pins are intended targets, not live attestation: a child resolving to Hydrogen, Helium High, or any other unexpected model/effort must leave that lane unqualified. Before changing effort or promoting Helium to worker, compare representative scoped tasks against the existing allocation on the authenticated account: acceptance, elapsed time, and actual subscription quota consumption. Google's reported savings at Medium and speed/quality results at Extra High do not establish the same benefit at Low. Keep the direct parent and worker/expert Neon targets unchanged until that comparison.

## CLI maintenance and discovery

Existing installations use the upstream updater, not a repository binary pin. `sh sync tools agy` installs a missing client and otherwise keeps it. Run `agy update`, then `agy --version`, `agy login --status`, `agy models --json`, and `agy agents --json` on each host before qualifying a new release. `login --status` (CLI 1.5.28+) checks authentication without making a model request; `models` separately checks the account's model catalog. Keep the automatic updater enabled. If a rollout has not reached a host, do not substitute another model or use paid API keys.

CLI 1.5.16+ discovers the canonical `~/.agents/skills/` directly. Do not recreate the former `~/.gemini/antigravity-cli/skills` symlink: that legacy directory has precedence over project skills. Review `sh sync plan` for retirement of the old owned link; preserve any foreign directory. Use `/skills` (and `/skills reload` after changes) to check that the canonical skills and any workspace override resolve correctly.

## Per-agent model selection limitation

The [documented native agent schema](https://antigravity.google/docs/subagents?tab=cli) supports only `model: inherit`, `flash`, or `pro`; there are no documented per-agent concrete model ID pins or effort fields. Thus `flash` and `pro` are **abstract hints, not hard model or effort pins**. The table expresses the desired routing, not verified child behavior. At the first invocation of each native agent, inspect the resolved child model and effort in `/agents` (select the child and open its details). CLI 1.5.3+ also exposes each child's model in status-line JSON; the detail view reports the full model and effort. Do not infer effort from a tier hint or from the parent model. If a child resolves to the wrong model or effort, or either cannot be observed, **block that lane** rather than silently accepting the fallback. Helium is reserved for scout and mechanic; Neon is required for worker and expert. Do not claim verified runtime tier compliance based only on the YAML file. When exact native pinning is documented, migrate after testing on a live host.

Carbon is excluded from automated delegation and remains banned in the shared automatic model policy; `gemini-4-carbon-high` is an operator-only selection for unusual long-horizon challenges, requiring explicit owner direction. Google's [Neon model card](https://deepmind.google/models/model-cards/gemini-4-neon/) says Neon was adapted from Carbon, while [Antigravity's release announcement](https://antigravity.google/blog/gemini-4-neon-in-google-antigravity/) still identifies Carbon as particularly strong for deep long-running work. There is no evidence Carbon is strictly inferior in every task.

## Native orchestration

Give children explicit writable paths, a worktree when they will write, a decisive acceptance check and a stopping condition. Scouts are read-only. Mechanics perform narrow deterministic edits. Workers implement scoped deliverables. Experts independently review difficult architecture or correctness. The parent owns worktree isolation, review, rerun of decisive checks and integration; native subagents do not inherit the Pi bridge's admission enforcement or durable fallback accounting. No automatic downgrades on quota exhaustion.

The small `~/.gemini/config/rules/neon.md` rule tunes evidence-grounded use without pretending to replace the model's built-in instructions. Keep the default native prompts and scoped tool lists. The scout also explicitly disables automatic command execution; its tool list remains read-only.

The user may explicitly select Orchestrator mode: CLI 1.5.14+ allows paid Pro/Ultra accounts to choose planner, executor and their effort levels in `/model` (Tab opens executor selection). A Neon High planner with Helium Low executor is a candidate for bounded comparison, not a replacement for the four intended tiers. `/swarm`, `/teamwork`, remote agents and automatic model routing remain opt-in experiments: they do not establish our exact tier pins or worktree acceptance contract. Use `agy usage --json` (1.5.22+) to inspect quota before a controlled comparison; do not purchase API credits or promote a new default without acceptance and quota evidence.

After updating and pulling, review `sh sync plan`, resolve any conflicts, then run `sh sync` and start a fresh agy session. Antigravity rewrites its own untracked `~/.gemini/antigravity-cli/settings.json`; do not commit or overwrite that state. Inspect actual native child model identity and effort before relying on each tier.

## Evidence-based child attestation

On the actual authenticated host, obtain each native child's **resolved** concrete model, effective effort and evidence of one bounded tool call. Write a private JSON receipt (not a fabricated config-derived value) containing `harness`, `requested_model`, `observed_model`, `requested_effort`, `observed_effort`, `probe_ok` and `evidence` (path/identifier to the original host log); run `model-attest < receipt.json`. The validator only compares evidence fields and banned families; it does not remotely interrogate the CLI. If the alias cannot resolve to the exact intended Helium/Neon ID and effort, leave that tier unqualified rather than asserting compliance.

## Coordinator-launched headless lanes (Codex vs Antigravity Neon)

Owner decisions (2026-12-12) for when a coordinator (such as a Claude Code session) delegates work to external CLI lanes:

- **Most difficult work:** Use `agy` with `gemini-4-neon-medium`. Neon XHigh and `god` reasoning budgets are overkill.
- **Security-adjacent work:** Route clearly security-adjacent tasks (sandboxing, setuid helpers, symlink races, fault injection) to `gemini-4-neon-medium` up front.
- **Codex safety-filter fallback:** When a Codex CLI lane is tripped by its safety filter, move the work to `agy` on `gemini-4-neon-medium`.
- **Independent review:** For security-sensitive changes, use the other harness as the independent reviewer. On the same `buildlib` cache code during the 2026-12-12 spike, a Neon Medium review reported three high-severity race findings that a Codex expert review had not (still being verified at the time of writing).
- **Relation to native tier pins:** This is a routing rule for coordinator-launched headless lanes; it does not change any harness's native subagent tier pins. Top-level `agy` sessions keep the `usr-*` table above, and top-level Codex sessions keep their native subagent pins.

### Codex safety filter (`turn.failed`)

Codex CLI lanes can terminate with `"This content was flagged for possible cybersecurity risk..."` (`turn.failed`). Resuming that thread with any message fails the same way, so the thread is unusable.

- **Observed triggers (2026-12-12):** kernel filesystem journal qualification with injected flush failures and crash cuts; cache-hardening work on symlink races and time-of-check/time-of-use (TOCTOU).
- **Recovery:** The lane's commits survive in the worktree. Push them, then continue in a fresh thread (prefer `agy` with `gemini-4-neon-medium`) with a neutral brief describing the current state.

## Running headless lanes

Spike evidence recorded on 2026-12-12 with `agy 1.5.30` on macOS and `threadripper`.

### Antigravity CLI (`agy -p`)

```sh
cd <worktree> && agy -p "<brief>" --model gemini-4-neon-medium --output-format stream-json --dangerously-skip-permissions --print-timeout <dur>
```

- **Working directory:** `agy` has no `-C` flag; `cd` into the worktree first. `AGENTS.md` in the working directory is honored.
- **Model and effort:** Effort is encoded in the model ID; adding a conflicting `--effort` is rejected before any work (fails closed).
- **JSON event stream (`--output-format stream-json`):**
  - `init`: `conversation_id`, `model`, `cwd`, `tools`, `permission_mode`
  - `step_update`: text deltas and per-step usage
  - `result`: `status`, `response`, `num_turns`, `usage`
- **Resume:** Pass `--conversation <id>` using the `conversation_id` from `init`.
- **Quota and hosts:** `agy usage` shows quota. On 2026-12-12 the same CLI version (`1.5.30`) and quota were available on `threadripper`.
- **Observed speed (2026-12-12 spike):** a small fix-test-commit task finished in 28 s on Neon High; a read-only security review finished in 212 s on Neon Medium.
- **Known gaps and brief requirements:**
  - **Model attestation:** the `init` event only echoes the requested model, and there is no per-step served-model field. Record headless `agy` lanes as `"requested <model>"` unless a stronger check exists.
  - **Auto-approved tool surface:** with `--dangerously-skip-permissions`, the tool surface includes browser control, web search, image generation, scheduling, and messaging, all auto-approved. Briefs name the tools a lane has no reason to use, such as messaging and scheduling.
  - **No sandbox:** the owner trusts Codex and `agy` lanes (2026-12-12), so lanes run unsandboxed with `--dangerously-skip-permissions`; `--sandbox` is not used.

### Codex CLI (`codex exec`) for comparison

```sh
codex exec -C <dir> -m <model> -c model_reasoning_effort=<e> --json -o <last.md> - < brief
```

- **Resume:** `codex exec resume <thread_id>`.
- **Served-model verification:** Inspect `~/.codex/sessions/**/rollout-*-<thread_id>.jsonl` for the served model.
