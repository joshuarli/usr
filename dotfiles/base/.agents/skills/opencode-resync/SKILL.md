---
name: opencode-resync
description: "Use for /opencode-resync to repoint OpenCode's native model after a free model is retired: verify the replacement's exposed efforts, update the policy source and top-level config, regenerate projections, and verify. Skip when no model ID changed."
disable-model-invocation: true
metadata:
  opencode/autoinvoke: "false"
---

# OpenCode resync

Repoint affected OpenCode native tiers when a free model is retired or replaced. Explicit-only: a dead model ID breaks its assigned agents, and guessing a replacement silently degrades the lane.

## Constraints

- The OpenCode native path never uses `pi-subagent-bridge`. Scout, mechanic, worker and expert run as native OpenCode subagents on the official client; free Zen models reject headless SDK traffic with `429 FreeUsageLimitError`. Do not route through the bridge or spoof the client's `User-Agent` to work around it.
- Scout and mechanic use `opencode/hy4-flash-free` at `high`; worker and expert use `opencode-go/deepseek-v4.1-flash` at `high`. Request only variants the model actually exposes: an unsupported effort silently falls back to the model default in OpenCode, which is a misconfiguration, not a tier. HY4 Flash Free exposes `none` and `high`; `none` is not in the policy `Effort` type and cannot be assigned without a contract change.
- Scout and mechanic have generated paid failover agents (`scout-paid` and `mechanic-paid`) from `OPENCODE_NATIVE.failover`, pinned to `opencode-go/hy4-flash` at `high` (the same `tencent/hy4-flash` base model, which exposes `none` and `high`). A free-tier launch that fails before any work with `FreeUsageLimitError` relaunches the same brief at the same tier and effort on that paid agent; never improvise another model or harness.
- Rejected free models: `opencode/tidepool-alpha-free` (alpha, unproven), `opencode/beam-free` and `opencode/flint-40b-free` (poor quality in review). `opencode/deepseek-v4.1-flash-free` exposes `low`/`high`/`max` but not `medium`; it is an alternative if an `expert#max` lane is required. Never pick by release date or name alone.
- Free `opencode/` (Console/Zen) models require the official client. `opencode-go/` is headless-capable and also serves the native worker/expert tiers. Do not change provider or Contributor data-use terms as a side effect of replacing a retired model.

On 2026-12-02, the [upstream catalog](https://github.com/anomalyco/models.dev/blob/dev/providers/opencode/models/beam-free.toml) marks Beam Free deprecated. The [current Console list](https://opencode.ai/docs/console/models/) offers HY4 Flash Free temporarily with zero retention and no training; [its effort catalog](https://github.com/anomalyco/models.dev/blob/dev/providers/opencode/models/hy4-flash-free.toml) exposes `none` and `high`. Refresh these sources on the next resync; a public listing does not prove account availability or live invocation.

## Procedure

1. List the live catalog with `opencode models` and confirm status and effort variants for each `opencode/*-free` candidate. Drop deprecated or retired entries, then check repo evidence for quality (existing pins and benchmark notes) before comparing by capability.
2. Claim the shared policy area with `make policy-claim`, then change only affected `OPENCODE_NATIVE.models.<tier>` fields (and the matching `OPENCODE_NATIVE.failover` paid pin when a free tier has a paid same-model failover) in `tools/pi-subagent-bridge/src/policy.ts`. Leave other tiers, failover entries and `efforts` unchanged unless their pin or effort is also retired or the owner requests the change.
3. Change the root `"model"` in `dotfiles/base/.config/opencode/opencode.json` only if it uses the retired ID. `make generate` rewrites only `agents.<tier>.model` and the generated paid failover agent entries, never the root field. The DeepSeek Go parent is independent of the free scout/mechanic pins.
4. Run `make generate`. It refreshes `policy.generated.json`, the four tier agent pins, the generated paid failover agents for scout and mechanic, the generated policy blocks in `orchestrate`, `AGENTS.md` and lean instructions, and `docs/subagents.html`. Keep derived prose in generators such as `tools/policy/subagent-visualization.ts` tied to `POLICY.opencode`; never paste a literal model ID into generated output.
5. Leave historical prose alone. `docs/pi.md`'s "Why Zen is not a pin" names the model that was once pinned to establish the headless-429 finding, and does not establish the current OpenCode native pin.
6. Review the generated diff and run `rg <old-model>`; no stale ID may remain in active config or generated files. Update the candidate list in this skill when the free lineup changes.
7. Run the focused checks, release the policy claim with `make policy-release`, and commit the change. `sh sync plan` previews home sync; do not run `sh sync` unless asked.

## Verification

- `make check-generated`
- `node --test tools/policy/generate.test.ts`
- `node tools/skills/skills.ts check` and `node tools/skills/skills.ts check --root .agents/skills`, plus `python3 -I tools/skills/test_usage.py` and `python3 -I dotfiles/skills-campaign-test.py` when this skill's metadata or index entry changed
- `python3 -I dotfiles/orchestrate-test.py`
- `python3 -I dotfiles/base/.local/bin/mdtool check --untracked` on changed Markdown
- Live proof needs a fresh OpenCode session: confirm `/model` shows the new ID and that each native tier agent reports the expected `model#effort`. A catalog entry alone is not proof the lane loads.

**Report:** name the old and new model, which effort variants the model exposes and how tiers map onto them, the rejected alternatives and the evidence behind the choice, checks and results, any stale reference deliberately kept as historical, and whether live OpenCode proof was performed.
