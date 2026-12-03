---
name: refresh
description: "Use for /refresh in usr: refresh harness configuration, model allocations, model-card guidance, and subscription economics; implement already-approved changes and report remaining decisions."
disable-model-invocation: true
metadata:
  opencode/autoinvoke: "false"
---

# Refresh usr

Refresh this repository's agent setup against current primary evidence. Read [AGENTS.md](../../../AGENTS.md), [dotfiles-health](../dotfiles-health/SKILL.md), and the [agent-config-refresh procedure](../agent-config-refresh/SKILL.md). Reuse their ownership, research, and verification rules; this skill adds the model and guidance review below.

**Authority:** An unqualified `/refresh` researches and recommends. Honor the current request's explicit implementation and publication authority without asking again for approved actions. A previous refresh, proposed plan, or available model grants no new authority. Complete authorized work while reporting blocked items separately.

## Procedure

1. **Establish the baseline.** Inspect the current revision, working tree, remote changes, `harnesses.json`, tracked parent settings, typed policy, and generated native profiles. Preserve unrelated work. Record each harness's enabled state separately from installation, authentication, and runtime qualification. Read the last relevant changes to establish the release-review window.

2. **Map the actual allocation.** For every configured harness, list the parent and each available native tier, including any exceptional tier. Keep shared-bridge routes separate. Record concrete model/provider IDs, effort, service tier, aliases, per-model overrides, and unspecified defaults. Distinguish configured, requested, and observed values. Flag identical worker/expert allocations, expired promotional pins, and unsupported selectors without assuming they are equivalent defects. Disabled routes remain disabled during discovery.

3. **Research current guidance.** Follow `agent-config-refresh` for vendor docs, installed-binary inspection, catalogs, and economics. Also read official system/model cards and model-specific prompting or migration guides for selected models and serious challengers. Date the evidence and distinguish vendor claims from our observations. Read current bans and owner constraints from their sources; do not maintain a second static roster here. Parallelize independent read-only research through `orchestrate` when useful.

4. **Reconcile behavior and cost.** Compare guidance with the contracts actually loaded by each model, including profile selection and fresh-session requirements. Propose the smallest justified instruction change; preserve native harness prompts, context and compaction settings, and owner preferences. Evaluate subscription headroom, model-weighted/shared limits, promotions, data-use terms, retries, acceptance, and wall time. Unknown quota stays unknown. Propose bounded same-task comparisons for uncertain effort or model changes. Startup prompts are live inference even when they cannot edit files; run them only under existing inference and spend authority.

5. **Decide concretely.** Classify findings as fix, controlled pilot, or keep. For each change, name the evidence, exact files or settings, expected benefit, tradeoff, and decisive check. Resolve documentation drift from current code. Present one reviewable proposal for decisions outside existing authority. A catalog addition or benchmark lead alone does not justify promotion.

6. **Implement and verify authorized changes.** Follow [policy ownership and generation](../../../tools/policy/README.md); claim the shared policy area before editing policy or regenerating its projections, and release it afterward. Edit authoritative sources and regenerate their projections. Apply `dotfiles-health` and the narrow relevant checks in [development checks](../../../docs/development.md), covering both bridge states when shared routing changes. Verify model identity and effective effort with real receipts only when host access and inference are authorized. Report unavailable checks accurately. Review and commit/publish under the granted authority, preserving concurrent changes. Host installation or `sh sync` requires its own authorization.

Fold lasting conclusions into the existing topic docs. Put dated investigation evidence and validation limits in the commit or PR record rather than adding a standalone audit archive. Keep this skill repo-local; update project invocation adapters with `node tools/skills/skills.ts generate --root .agents/skills` when its metadata changes.

**The test:** Recommendations have current evidence; approved changes preserve policy ownership and pass decisive checks; configured values never masquerade as runtime proof.

**Report:** Current allocation; fixes and unchanged selections; proposed pilots and exact remaining decisions; dated sources; changes and commit links; passed, failed, skipped, and host-only checks.
