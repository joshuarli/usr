---
name: single-source-of-truth
description: "Apply when the same fact, closed set, default, or limit is defined in more than one place, when the same logic, envelope, or structural pattern repeats across modules and one owner could serve all callers, or when adding a setting or a helper others must adopt. Skip a constant used once, locally, and single-use code."
---

# Single Source of Truth

Facts and logic may have many consumers but one owner. Copies multiply every future fix.

- **Merge what must evolve together, not code that looks alike.** A wire model and a domain model are different contracts. Centralize the mapping between them instead. Do not merge two `30`s because the literals match. Paths with no consumer belong to `dead-code-archaeology`.
- **Name the authority** (the type, a declarative schema, a registry, the database schema, an upstream spec) and derive everything else one way. Never circular, and never make generated output the authority when its input exists.
- **A "keep in sync" comment is an alarm.** Remove the synchronization work. Where the copy is irreducible (language boundary, public protocol, docs), add a test that fails loudly when they drift, and let its name and failure message state the authoritative side and why the copy exists. Never a comment.
- **Prefer a readable declaration to metaprogramming.** Do not build a generator to remove three harmless lines.
- **If existing copies disagree, investigate.** Do not silently pick one.
- **Settings are policy with one typed home.** Classify first: runtime setting, application policy, protocol constant, local constant. Protocol constants stay with the format that owns them. A setting has one default. Read raw sources (CLI, env, config files) once at one boundary, resolve precedence there, and pass typed values with units (`Duration`, `NonZero*`). Reject invalid combinations at construction. Build no `constants` drawer and no mutable global configuration.

## Repeated logic

- **Survey before centralizing.** Group repeats with `file:line` evidence: what repeats, how many sites, lines saved. Rank by sites times churn risk. A justified no-op is valid; do not manufacture edits.
- **Batch coherently.** Each batch names its concrete benefit, the invariant it preserves, and its smallest regression check. One batch is one owner module plus all its callers plus existing tests. Complete the batch; never leave half-migrated callers.
- **Name one owner.** The helper lives where its responsibility lives: I/O with I/O, retry with the transport, rendering with the presenter. Never a `utils`, `shared`, or `common` drawer, and never a new layer for a single caller. Respect owning-module rules in repo instructions.
- **Preserve the contract.** Signatures and keyword names, error messages, omission-versus-null semantics, ordering and duplicates, resource and lock lifetimes, cancellation, and performance stay identical unless the owner authorized a change. A copy that swallows errors stays swallowing.
- **Absorb only what every caller repeats** (`api-surface-and-module-boundaries`). Caller-specific policy (prefixes, envelopes, retry counts, sort orders) stays with the caller or becomes an explicit parameter, never a hidden default. No config knobs, flags, or speculative generality for one case.
- **Treat a new export as a commitment.** Follow `api-surface-and-module-boundaries` for the shared helper's name, parameters, and placement. Trace affected callers with `blast-radius` before widening scope.
- **Verify each batch** with the narrowest check covering every touched call site, then rescan the diff for accidental contracts, churn, and obsolete code.

**The test:** add one variant or setting, or fix one bug. Exactly one place changes and every caller follows, or a test names the intentional duplicate.

Afterward, search for each retired copy and spelling and classify what remains. Preserve existing defaults and precedence unless asked to change them.

When `mdtool` is installed, use `mdtool dups` to find repeated documentation blocks; otherwise compare the relevant documentation sections manually and search distinctive phrases with `rg -n`.

**Report:** each fact or repeated group with its new owner and lines removed; intentional duplicates and the drift test or reason that keeps each; authorized contract changes; checks run and gaps.
