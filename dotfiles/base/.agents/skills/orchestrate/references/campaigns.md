# Campaigns

A campaign is a backlog too large for one session. It succeeds by completing features: deliverables that work end to end with their named acceptance checks passing on the integration branch. Accepted product slices, landed one after another, are how it gets there. Busy agents, doc commits, audits, diagnostics, and steering notes are not progress.

Campaign mechanics never expand the authority grant.

## Default shape: parallel where files are disjoint

Run every ready slice that owns disjoint files at once, each writer in its own worktree, up to `perf-gate-ready -s` headroom and what the parent can review and integrate. Slices that share files, including shared contracts, schemas, indexes, and lockfiles, run serially, however large the backlog. A red integration branch pauses new lanes until it is green. Review and integration bound the width, and a slice parked unaccepted is worth nothing. Prefer finishing started features when they compete for capacity; release independent ready slices without waiting for unrelated work. Prioritize the critical path over keeping every lane busy.

A slice is one capability with one acceptance command that runs locally in minutes. If a deliverable's proof needs hardware, hosts, or services that are not available, split it. The local part is a slice. The rest goes on the doc's **Needs environment** list, which never blocks local work or the campaign's local completion.

## Prepare

- **Owner requirements versus tactics.** Record deliverables, contracts, required proof, and allowed effects. Ordering, width, and batching are the agent's to revise.
- **Measure the loop once.** Time the acceptance commands for the first slice. Build missing proof only for that slice, and expand only after a real slice has passed.
- **One roadmap.** Until a managed project's typed plan is qualified and adopted, `docs/roadmap.md` holds its active plan and `AGENTS.md` links to it. A repository with no current or planned work has a roadmap containing only its header. Each campaign is a section in it, and its items are sequenced and interleaved with other campaigns' items in the roadmap's one **Sequence**. Never create a separate campaign doc, status file, or handoff file. The roadmap follows [preflight's shape](../../campaign-preflight/references/procedure.md#shape-of-the-final-doc). Git history is the log. Never append checkpoints, handoffs, or rulings as new sections: rewrite **Status** in place.
- **Portfolio policy, when declared.** Use the project's documented catalog, holds, ownership and claims if it adopts them. Reconcile that record with the project plan when authorized. Otherwise use the project's own roadmap and assignments; no external checkout is required.
- **Qualified typed work.** For managed work, use real typed packets for filing, readiness, dispatch, execution, closure, resumption and acceptance within each capability's proven authority, and the existing claim mechanism for reservation. A read-only packet is not a claim or dispatch grant. Keep the existing authoritative tracker and claim mechanism until cutover is qualified; retire migrated Markdown only after its verified cutover. Do not maintain a shadow queue.
- **Owner attention.** For managed work, within established contracts, agents choose routine implementation details, libraries, test strategies, refactor approaches and engineering sequencing when established principles and existing authority already determine a reasonable answer. Owner decisions remain necessary for production or destructive mutations and deployments, security-sensitive policy and cryptographic acceptance, spending, credentials and accounts, significant product or architecture changes, and explicit holds or releases. Do not infer answers to existing decisions or lift holds.
- **Migrate legacy plans.** When you touch a repository that still has `docs/CAMPAIGN-*.md` or another standalone plan or handoff file, move its live content into the roadmap, repoint its links, and delete it in the same change. A completed campaign is rolled up as [Close or pause](#close-or-pause) describes, not migrated.

## Resume

"Resume the roadmap" and "resume the campaign" mean the same thing: continue from the roadmap's **Status**. Honor recorded owner holds and any portfolio pause the project declares; resume a paused campaign only on a new owner instruction. Read **Status**, reconcile it with `git worktree list`, `git branch --no-merged`, and the integration branch's checks, run the [steering checkpoint](#parent-steering-checkpoint), then start the next slice **Status** names. A named campaign narrows which **Sequence** items you pick; it does not have a separate handoff.

For a managed project whose typed resumption is qualified and adopted, resume from its authoritative ready and show records instead of a retired Markdown status. Reconcile claims and holds before starting. An unavailable or incomplete view blocks dependent work; continue independent work whose authority is established.

## Parent steering checkpoint

Run this after each accepted slice, on resume, and whenever a slice fails twice. It is a short decision, not an audit. Write it down only when the ruling changes, and then only by rewriting **Status**.

1. **What landed?** Name the accepted slices and finished features since the last checkpoint. If the answer is none, the method is wrong. Change it now instead of adding lanes or process.
2. **What limits delivery?** Pick one: implementation, a red check, integration conflicts, an unavailable environment, or an owner decision. Agent turn latency counts as implementation. Many small turns at a high reasoning effort can cost more wall time than every test run combined.
3. **Ruling.** Continue, narrow the slice, serialize lanes, fix one prerequisite, or park the slice with its cause and retry condition. Before owner-blocked parking or `Needs you`, create or reference the canonical decision ID for the exact blocked work in its ticket and handoff. If the record is unavailable, keep the work blocked and report the coverage gap separately; never invent an ID or infer approval.

| Signal | Response |
| --- | --- |
| No accepted slice in the last two checkpoints | Stop lanes. Finish the smallest open slice serially. |
| Lanes touch the same files | Serialize them. |
| Tests red on the integration branch | Fix them before any new slice. |
| Doc or tooling commits outnumber product commits | Freeze the doc and tooling. Deliver. |
| A slice needs an unavailable environment | Move it to **Needs environment**. Keep going. |
| Diagnosis, instrumentation, or profiling spans a checkpoint with no fix landed | Narrow to the smallest fix that passes acceptance, or park the slice with its evidence and move to the next feature. |
| A slice waits on a long build, transfer, or remote job | Work independent ready slices meanwhile. Check the job at the next checkpoint. |
| A reply would end with a known next step and nothing needed from the owner | Take the step if the campaign's authority covers it. |
| Many short turns, long time to first token | Batch reads, searches, and edits per turn, lower the child's reasoning effort for routine work, and give lanes larger, fully specified briefs. |
| Audits, checkpoints, handoffs, or doc rewrites dominate | Stop them. Rewrite **Status** once and deliver. |
| Checks dominate wall time | Run the narrowest acceptance command per slice, reuse evidence whose inputs are unchanged, and group wider suites at milestones. |
| Ready slices own disjoint files and headroom remains | Launch them now. |
| The owner asks about progress | Report finished features and landed slices only. |

## Run a slice

1. **Brief.** Give the item ID, base revision, owned and forbidden files, expected outcome, acceptance command, attempt limit, and known failed approaches.
2. **Launch.** A parallel writer gets a parent-owned worktree under `.work/wt/`. Run `perf-gate-ready -s` before adding width. Start each slice in a fresh child: a follow-up to a live child carries only review corrections to its own slice, because a child that keeps finished slices rereads their context on every turn.
3. **Integrate only green work.** Review the diff, merge it, and run the slice's acceptance command and the narrowest affected suite on the integrated tree. Reuse a child's evidence only when integration changed none of its inputs. Red work stays on its branch. It never lands on the integration branch as "provisional".
4. **Validate in groups when it is cheaper.** Compatible accepted slices can share one wider-suite run at a milestone. If the group fails, bisect, fix or revert the culprit, and rerun.
5. **Steer, then pick the next slice.** Follow the [worktree lifecycle](../SKILL.md#worktree-lifecycle).

### Proportionate verification

Choose checks from the diff and the affected consumers. Import, registration, schema, and generated-interface changes need execution checks; static success is not runtime proof. Reuse evidence only when the source revision, policy, dependencies, environment, and scope all match. Never add broad ignores, shrink coverage, or relabel an incomplete run to make a gate pass.

## Lane contract

- Own the slice's design within the brief, not acceptance policy. Report contradictions, misleading metrics, and shared blockers instead of working around them.
- Batch independent reads, searches, and edits into one turn. A slice that takes over a hundred turns is mis-sized or mis-briefed. Stop and report.
- Report the changed files, the exact commands and their results, and what is left for integration. The parent checks the evidence, not the claim.
- Shared files have one writer. Manifests, lockfiles, and registries need coordinator review. Dependencies need authorization.
- Use the project's declared claim or assignment mechanism. A competing claim blocks the lane. Renew and release your own lease through that mechanism; a project without one still needs disjoint assignments.

## Close or pause

Close a campaign when every local deliverable's acceptance passes. **Needs environment** items stay listed for the owner and do not hold the campaign open. Move what a future reader needs (rationale, invariants, decisions still in force) into the topic docs in domain terms, then delete the campaign's section and its **Sequence** items from the roadmap and update **Status**. The roadmap itself stays; with no work left, **Status** says `idle`.

In Codex, use [`codex-campaign-closeout`](codex-closeout.md) before retiring lanes.

Use campaign-winddown for the whole roadmap. For one campaign, record scope, reason, source, and resume condition in roadmap Status and in its declared portfolio record, if any.
