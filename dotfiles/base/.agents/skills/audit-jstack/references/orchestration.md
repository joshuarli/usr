# Orchestration evidence

Read this to judge how agents were run (River Pilot, `subagent-bridge`, native subagents, XFX with XD), or to compare two ways of running them. Judge by accepted work and by what it cost the owner. Messages, threads and lanes are traffic, not progress.

## Measure River

Run [river-swarm.sql](river-swarm.sql) on the host that owns the store. It prints counts only, never message text.

```sh
sqlite3 -readonly -cmd '.parameter init' \
  -cmd ".parameter set @since '2026-12-22T00:00:00Z'" -cmd ".parameter set @until '2027-01-02T18:40:12Z'" \
  ~/.local/share/river-pilot/threads.sqlite < river-swarm.sql
```

- **Never scan `events` unindexed.** On a 29 GB store `select count(*) from events` did not finish in 60 seconds, while the file above took 5. Use `events_kind_thread` for one `kind` and `events_thread` for one thread, and sample by `seq`.
- **Qualify every `body`.** `peer_inbox`, `requests`, `items` and `threads` all have one. In a subquery a bare `body` binds to the inner table without an error, which once labelled every report from a child as a message between top-level threads.
- **Roles are read from current state.** A captain whose persistence was turned off, or who was deleted, counts as `other-top`, so coordinator cost is a lower bound.
- **Forks and second hosts are counted, not removed.** The first table shows both. The baseline store had neither. Model calls stay in `events` when River archives a thread, so archived history does not lower the token figures.
- **One request does not prove first-pass acceptance.** Parents also correct children with plain messages, and a dropped child looks the same as an accepted one. Sample outcomes before calling it quality.

For bridge jobs use the [bridge state](sessions.md#delegation-and-qualification-tooling), and for XFX the [structured records](sessions.md#data-all-read-only).

## Questions the numbers answer

| Question | Evidence | Change it suggests |
| --- | --- | --- |
| Who talks to whom? | Peer events by relation | Build only the channels in use |
| What do coordinators cost? | Calls times average input, chief and captains against the total | Shorter coordinator context, fewer wakes |
| Which wakes matter? | Watch digests and ticks against the actions that followed a sample | Narrower subscriptions, longer ticks |
| Does work stop early? | Nudges, and owner messages asking why something is idle | A wake source for that wait |
| What does the owner do by hand? | Typed messages by kind, leaving out relayed reviews | Give a repeated chore to an agent |

## Baseline

One macOS host, 2026-12-22 to 2027-01-02T18:40Z, 1,581 threads, nearly all on one DeepSeek model at `max`:

- **The swarm was a tree.** One chief, about a dozen persistent captains, and short-lived workers. 1,058 of 1,296 children got one request, and 795 of those heard nothing more from their parent. Siblings exchanged 4 messages. Top-level threads, mostly the chief and captains, exchanged about 4,800.
- **Watch digests were the largest event kind:** 8,289 of about 17,560, and 8,004 of them went to the chief, which subscribed to whole warps without naming events.
- **Coordinators used about a third of input tokens** (33%, sampled, about 98% cached), and 47% in the last two days of the window.
- **Open-task nudges fired 7 times.** Ticks (510) and reminders that agents set themselves (234) did the waking.
- **The owner typed 345 messages, 336 of them to the chief.** 187 were long, averaging about 4,900 characters, and most were reviews written elsewhere and pasted in for one project. The owner works this way by choice (2027-01-02): they use their own external reviewer and post reviews to the coordinator in batches for routing. Do not count it as effort to remove or propose a standing reviewer. Judge how the coordinator routed each finding.

## Compare two ways of running agents

1. **Name the one difference.** An arm is a runtime, a shape (tree, or peers on a shared interface), a wake rule, a worker lifetime and a model. Change one. River against the bridge with different models measures the model.
2. **Use real tickets.** Pick pairs of the same class and size from the backlog, and assign them to arms before reading either result. Do not invent work to fill an arm.
3. **Hold the contract fixed.** Scope, worktree ownership, acceptance proof, model bans and permissions are the same in every arm and stay with [orchestrate](../../orchestrate/SKILL.md). An arm changes how agents coordinate, never what they may do.
4. **Accept blind.** Someone other than the worker runs the acceptance proof, without being told the arm where that is practical.
5. **Record per ticket:** accepted or not, corrections after the first report, owner messages by kind (relayed reviews apart), coordinator and worker tokens, time from brief to acceptance, and time spent waiting with nothing running. Unknown stays unknown.
6. **Break it on purpose** in a disposable repository: stop the coordinator while workers run, fail CI after the agent went idle, let ten workers finish at once, and give two workers incompatible assumptions about one interface.
7. **Decide.** Adopt an arm when it accepts at least as much work with fewer owner messages (relayed reviews apart) or fewer tokens, and passes every failure drill. Under about 20 tickets, report a direction and not a verdict. Delete the losing path; do not keep both.

Live arms spend money and need the owner's approval first.
