---
name: git-history-trim
description: "Use for /git-history-trim: audit large Git objects and prepare a backed-up history rewrite that removes obsolete or reproducible artifacts. Skip ordinary file deletion, routine Git maintenance, and secret incident response."
disable-model-invocation: true
metadata:
  opencode/autoinvoke: "false"
---

# Trim Git history

## Audit and back up

- Inventory the local and advertised remote refs, including branches, tags, notes and host-managed pull-request refs where present. Check for local-only work, active pull requests, releases, signed refs and published commit pins. Keep unrelated local state and worktrees intact.
- Rank objects by packed size and aggregate by path family. Trace renamed paths and shared blobs before using path or object filters. Check build, test, documentation and release consumers. Keep small evidence and unique inputs where useful. Where a generated file is still a verification input, preserve its replay, or present external archival as a separate decision with a tested restore path.
- Before rewriting, save a standalone mirror or full bundle outside disposable scratch and outside the target repository's object store. Capture expected remote object IDs and preserve any local-only history in scope. Restore the backup into an independent repository and verify its refs and connectivity. Save the location and restore steps with the report.

## Prepare and verify a candidate

- Rewrite in an isolated clone with an explicit allowlist of removal rules. Prefer exact paths, narrow historical path families or reviewed blob IDs over a size threshold. Keep the original checkout and remote available while reviewing the candidate. Preserve the original and rewritten ref IDs, commit mapping and exact filter for review and recovery.
- Check affected tips for intended changes, run targeted checks for any current consumer affected, and verify connectivity and reachability from the refs a normal clone fetches. Measure before and after from independent, comparably packed copies of the same ref scope. Report what forks, pull-request refs, other clones and host retention can still keep reachable.

## Publish only after confirmation

- Present the proposed removal, measured savings, backup and restore result, affected refs and implications for releases, signatures and commit pins. Ask for explicit confirmation of this exact candidate before force-pushing or performing destructive local cleanup.
- After confirmation, compare live remote refs to the recorded snapshot. If relevant refs drift, update the candidate and obtain confirmation again. Push only the approved writable refs with explicit per-ref leases and an atomic update when supported. Leave hosting rules and read-only refs alone unless separately authorized.
- Verify remote refs and the size of a fresh ordinary clone. Coordinate replacement of stale clones and recovery of local-only work without reintroducing old history. Keep the recovery backup available.

**Report:** Packed bytes before and after, removed and retained material, verification, backup location and recovery commands, ref scope and publication status.
