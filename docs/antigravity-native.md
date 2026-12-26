# Antigravity native Neon / Helium tiers

Google AI Ultra. A top-level `agy` session delegates **exclusively** to native `invoke_subagent` with the tracked global `usr-*` agents. No Pi bridge, external coding harness or paid API fallback. Other harnesses keep their policies.

| Assignment | Intended model | Effort | Native agent | Custom-agent tier hint |
| --- | --- | --- | --- | --- |
| Interactive default | `gemini-helium-high` | `high` | primary session | n/a |
| Coordinator | `gemini-4-neon-medium` | `medium` | primary session | n/a |
| God | `gemini-4-neon-high` | `high` | primary session | n/a |
| scout | `gemini-helium-medium` | `medium` | `usr-scout` | `flash` |
| mechanic | `gemini-helium-low` | `low` | `usr-mechanic` | `flash` |
| worker | `gemini-helium-high` | `high` | `usr-worker` | `flash` |
| expert | `gemini-helium-xhigh` | `xhigh` | `usr-expert` | `flash` |

A bare `agy` invocation through the managed shim starts Helium High. Start `agy --model gemini-4-neon-medium` for coordination, or `agy --model gemini-4-neon-high` for explicit god mode. The `god` label is a direct parent-session mode, not a new bridge tier or a god subagent. Use `agy models` to verify availability on the authenticated account. Resume existing sessions without overriding their model.

Owner decision (2026-12-19): Helium replaces Hydrogen and all ordinary Neon allocations. Google's [launch announcement](https://blog.google/innovation-and-ai/models-and-research/gemini-models/introducing-gemini-helium/) reports lower latency and estimated coding cost; [Antigravity's model documentation](https://antigravity.google/docs/models/) lists low, medium, high and xhigh effort and a 512K context window. Exact subscription quota savings are unverified. Track accepted deliverables, wall time, retries and actual quota consumption using existing telemetry. No paid API fallback.

## CLI maintenance and discovery

Google publishes no musl build: on 2026-12-25 its update manifests for `linux_amd64_musl` and `linux_arm64_musl` answered 404, and its own installer refuses musl hosts. Alpine and other musl hosts therefore leave `agy` out of the default tools, and `sh sync tools agy` there fails with "official musl manifest is unavailable" instead of installing the glibc build. The installer for a musl archive is in place for when Google publishes one: it verifies the SHA-512, extracts the single CLI, checks ELF dynamic dependencies when readelf or llvm-readelf is available, and smoke-tests the CLI before installing. macOS and glibc Linux hosts keep `agy` as a default.

Existing installations use the upstream updater, not a repository binary pin. `sh sync tools agy` installs a missing client and otherwise keeps it. Run `agy update`, then `agy --version`, `agy login --status`, `agy models --json`, and `agy agents --json` on each host before qualifying a new release. `login --status` (CLI 1.5.28+) checks authentication without making a model request; `models` separately checks the account's model catalog. Keep the automatic updater enabled. The December 24 review found CLI 1.6.4 in the upstream [changelog](https://antigravity.google/docs/changelog/); rollout and installed host versions still need local confirmation. If a rollout has not reached a host, do not substitute another model or use paid API keys.

CLI 1.5.16+ discovers the canonical `~/.agents/skills/` directly. Do not recreate the former `~/.gemini/antigravity-cli/skills` symlink: that legacy directory has precedence over project skills. Review `sh sync plan` for retirement of the old owned link; preserve any foreign directory. Use `/skills` (and `/skills reload` after changes) to check that the canonical skills and any workspace override resolve correctly.

## Per-agent model selection limitation

The [documented native agent schema](https://antigravity.google/docs/subagents?tab=cli) supports only `model: inherit`, `flash`, or `pro`; there are no documented per-agent concrete model ID pins or effort fields. Thus `flash` and `pro` are **abstract hints, not hard model or effort pins**. The table expresses the desired routing, not verified child behavior. At the first invocation of each native agent, inspect the resolved child model and effort in `/agents` (select the child and open its details). CLI 1.5.3+ also exposes each child's model in status-line JSON; the detail view reports the full model and effort. Do not infer effort from a tier hint or from the parent model. If a child resolves to the wrong model or effort, or either cannot be observed, **block that lane** rather than silently accepting the fallback. Helium is required for all four native child tiers; Neon is reserved for coordinator and god primary sessions. Do not claim verified runtime tier compliance based only on the YAML file. The [CLI 1.6.2 changelog (December 22)](https://antigravity.google/docs/changelog/?tab=cli) adds subagent selection from the Gemini models enabled in the model picker when the parent uses Gemini on a personal account. This is stronger than the old tier-only runtime, but it does not document exact custom-agent frontmatter or per-child effort syntax. On an authenticated 1.6.4 host, inspect the exposed `invoke_subagent` model/effort parameters and custom-agent validation before attempting a pin; probe all four named roles with harmless bounded assignments and verify both resolved fields before changing the generator. Leave unsupported or unobservable lanes blocked; do not guess frontmatter.

Carbon is excluded from automated delegation and remains banned in the shared automatic model policy; `gemini-4-carbon-high` is an operator-only selection for unusual long-horizon challenges, requiring explicit owner direction. Google's [Neon model card](https://deepmind.google/models/model-cards/gemini-4-neon/) says Neon was adapted from Carbon, while [Antigravity's release announcement](https://antigravity.google/blog/gemini-4-neon-in-google-antigravity/) still identifies Carbon as particularly strong for deep long-running work. There is no evidence Carbon is strictly inferior in every task.

## Native orchestration

Give children explicit writable paths, a worktree when they will write, a decisive acceptance check and a stopping condition. Scouts are read-only. Mechanics perform narrow deterministic edits. Workers implement scoped deliverables. Experts independently review difficult architecture or correctness. The parent owns worktree isolation, review, rerun of decisive checks and integration; native subagents do not inherit the Pi bridge's admission enforcement or durable fallback accounting. No automatic downgrades on quota exhaustion.

The generated `~/.gemini/config/AGENTS.md` uses the lean contract with Neon/Helium role guidance and the existing native routing policy. The former always-on `rules/neon.md` is retired; confirm its owned link is removed by sync. Keep the default native prompts and scoped tool lists. The scout also explicitly disables automatic command execution; its tool list remains read-only.

Native Orchestrator mode remains opt-in only; `usr` owns fleet orchestration. No automatic model routing or fallback. Use `agy usage --json` to inspect actual subscription consumption.

After updating and pulling, review `sh sync plan`, resolve any conflicts, then run `sh sync` and start a fresh agy session. Antigravity rewrites its own untracked `~/.gemini/antigravity-cli/settings.json`; do not commit or overwrite that state. Inspect actual native child model identity and effort before relying on each tier.

## Evidence-based child attestation

On the actual authenticated host, obtain each native child's **resolved** concrete model, effective effort and evidence of one bounded tool call. Write a private JSON receipt (not a fabricated config-derived value) containing `harness`, `requested_model`, `observed_model`, `requested_effort`, `observed_effort`, `probe_ok` and `evidence` (path/identifier to the original host log); run `model-attest < receipt.json`. The validator only compares evidence fields and banned families; it does not remotely interrogate the CLI. If the alias cannot resolve to the exact intended Helium/Neon ID and effort, leave that tier unqualified rather than asserting compliance.

## Coordinator-launched headless lanes

Use Helium High for workers and Helium XHigh for experts. Reserve Neon Medium for coordinator sessions and Neon High for explicit god mode. Preserve work and report provider refusals; do not reroute around a refusal. Require independent review within the permitted scope.

## Running headless lanes

Spike evidence recorded on 2026-12-12 with `agy 1.5.30` on macOS and `threadripper`.

### Antigravity CLI (`agy -p`)

```sh
cd <worktree> && agy -p "<brief>" --model gemini-helium-high --output-format stream-json --print-timeout <dur>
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
