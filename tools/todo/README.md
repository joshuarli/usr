# todo

`todo` works on the nearest backlog, in the current directory or an ancestor within the same Git checkout. Where that directory has `work/tickets/`, the backlog is its typed records; otherwise it is `TODO.md`. The nearer one always wins, so a worktree of a converted repository never reads the primary checkout's old `TODO.md`. A directory holding both `work/tickets/` and `TODO.md` has two backlog authorities and every command fails until the stray `TODO.md` is removed: a converted repository keeps one authority, and GitHub issues are never a mirror of typed tickets.

## Typed tickets

```sh
todo ready
todo show ABC-12
printf '%s' '{"title":"Name the problem","priority":"P2","scope":["src"],"problem":"...","recommendation":"...","done_when":["make test passes"]}' | todo add --json -
printf '%s' '{"depends_on":[{"repo":"OWNER/REPO","id":"ABC-3"}]}' | todo edit ABC-12 --json -
printf '%s' '{"revision":"FULL-COMMIT-ID","verified":"make test passes"}' | todo close ABC-12 --json -
```

`list`, `ready`, `show` and `check` use the [work reader](../work/README.md), which decides what is ready and why not. `add`, `edit` and `close` pass their JSON to [intake](../work/README.md#ticket-intake), the only writer, which wants a clean `work/`: commit each change before the next one. To cancel or reopen a ticket, call intake directly. These are real typed packets, but reading one reserves nothing: claim managed work first. Before parking work on an owner, put the canonical decision ID for the exact blocked work in its ticket. `block`, `unblock`, `tree` and `fmt` have no typed form: set `depends_on`, `capabilities` or `decision_ids`, and read the reasons in `show`.

`add` takes the next number after every ticket in this checkout, the published default branch and the deleted `TODO.md`'s `Next`, so an ID closed before the conversion is not reused. It needs the full Git history and `origin/HEAD`, and refuses without them. Two branches can still pick the same number; Git then reports a conflict on the ticket file, and the later one files again.

## Markdown backlogs

`--file NAME`, given before the subcommand, selects another backlog file name, such as `todo --file TODO-DESLOP.md list --json`; it is a file name, not a path, and each backlog keeps its own prefix and `Next`. Create a backlog with `Prefix: ABC` and `Next: 1` on separate lines before filing its first ticket. The prefix is three or four uppercase letters. IDs never reuse a number. `todo -h`, or `todo` with no arguments, prints the full reference: every command with its options and an example.

`todo show CHB-10` also works outside the owning repository. It checks the nearest backlog first, then searches the typed tickets and root `TODO*.md` backlogs of checkouts at `~/repos/REPO`, `~/repos/OWNER/REPO` and this tool's own. Set `TODO_REPOS_ROOT` to another absolute workspace directory. The older `REPOMOD_ROOT` remains a fallback. Discovery skips hidden directories, including `.work` worktrees, and follows repository symlinks once. Multiple matching global records fail with the candidate paths. Explicit `--file NAME` selects only the nearest named backlog. Show validates the requested record, so malformed unrelated tickets do not prevent reading it. Other commands operate on the selected local backlog.

```sh
todo list --json
todo list --priority P1,P2 --json
todo ready --json
todo tree
todo tree ABC-2 --json
todo show ABC-1 --json
todo add --json - < ticket.json
todo edit ABC-1 --json - < changes.json
todo block ABC-2 ABC-1
todo block ABC-2 'owner: approve the storage budget'
todo unblock ABC-2 ABC-1
todo close ABC-1
todo check --json
todo fmt --check
todo fmt
todo version
```
`todo --version` and `todo version` print `todo VERSION (source tree)`. On a terminal they add the maintainer footer once; redirected output is the single line. `-v` is not a version alias.


List returns compact records; show returns all fields, preceded by `repository_root`, the absolute owning Git checkout root. Outside Git, this is the backlog's directory. Both plain show and `show --json` emit valid JSON, and ticket paths remain relative to that root. Add accepts a JSON object with `priority`, `title`, `area`, `where`, `problem`, `recommendation`, `acceptance`, `fix_with`, and `effort`, plus optional `design`. Tickets filed before `acceptance` existed stay valid without it; `edit` can add it. Values are nonempty single-line strings; priority is P0–P4 and effort is S, M, or L. Area is free text. Edit accepts a subset of these fields; `"design": null` removes the optional design. Add and edit print the resulting record as JSON; edit rejects `blocked_by`, which block and unblock own. Check reports malformed records, naming the ticket, file line, and field for an unknown field, a field that does not start its own line, or a field outside the field block; duplicate IDs, a non-monotonic Next value, and priority/ID ordering. Invalid input exits nonzero without writing.

## Blockers

A ticket may end its field block with `- **Blocked by:** ABC-1, laputa-systems/xsh:XSH-4, xsh#66, owner: approve the storage budget`. Blockers are separated by a comma and a space, and each is one of:

- `ID`, a ticket in this backlog;
- `OWNER/REPO:ID`, a ticket in another repository's backlog;
- `[OWNER/]REPO#N`, a GitHub issue or pull request;
- `owner: TEXT`, `hardware: TEXT` or `external: TEXT`, a condition no backlog tracks, such as an owner decision. TEXT contains no comma.

The field is optional. A backlog without it lists, shows, checks, formats and changes exactly as before. Show prints the field as a `blocked_by` list. `todo block ID BLOCKER` appends a blocker and `todo unblock ID BLOCKER` removes one; both print the record, and unblock drops the field with its last blocker. Block refuses a blocker that would form a cycle, a ticket that is closed or never existed, and an ID with another backlog's prefix; a blocker already listed changes nothing. Unblock fails when the ticket does not list the blocker.

An `OWNER/REPO:ID` blocker resolves through a checkout at `~/repos/OWNER/REPO`, or at `~/repos/REPO` for personal repositories, whose `origin` remote names OWNER/REPO; `TODO_REPOS_ROOT` (or the legacy fallback `REPOMOD_ROOT`) replaces `~/repos`. The ticket is read from that checkout's root `TODO*.md` backlog with the ID's prefix, as it stands on disk. Without such a checkout the blocker is unresolved. Issues are always unresolved, because the tool does not use the network. Each blocker has one status:

| Status | Meaning |
| --- | --- |
| `open` | a ticket still in its backlog, or a condition |
| `closed` | an ID below its backlog's `Next` that is no longer listed |
| `unknown` | any other ID: one at or above `Next`, or one with another prefix |
| `unresolved` | an issue, or a ticket in a repository with no matching checkout or backlog |

`todo ready` prints the `list` record shape for tickets whose blockers are all closed. Open, unknown and unresolved blockers all block, so a ticket waiting on a condition stays off the list until someone unblocks it.

`todo tree ID` prints ID and, indented two spaces per level, what blocks it. Without ID it prints a tree for each ticket that has blockers and blocks no other ticket in this backlog, then for any ticket only reachable through a cycle. Open tickets read `ID · priority · title` and conditions read as written. Other blockers carry `(closed)`, `(unknown)` or `(unresolved)`. A ticket whose blockers were already printed carries `(see above)`, and a ticket that closes a cycle carries `(cycle)`. A backlog without blockers prints nothing. `todo tree --json` prints `{"roots": [...]}`; each node has `ref`, `kind` (`ticket`, `issue`, `owner`, `hardware` or `external`) and `status`, plus `priority` and `title` for an open ticket, `blocked_by` with its child nodes, and `repeated` or `cycle` set to true in place of children.

Closing a ticket also removes it from the Blocked by fields of this backlog. When any ticket listed it, close prints `{"closed": ID, "unblocked": [...]}`, naming the tickets whose blockers are now all closed; otherwise it prints nothing. Other repositories keep their references, which their own `todo check` reports as closed.

Check also fails on a malformed Blocked by field, a closed or unknown blocker, and a cycle through this backlog, including one that passes through another repository's backlog. It reads other checkouts only for `OWNER/REPO:ID` blockers.

Plain text and fenced examples after a ticket’s fields belong to that ticket until the next ticket or a level-one or level-two heading outside a fence. Formatting and priority changes move that body with its ticket. Explicit inter-ticket sections remain in their original slots; a final explicit section remains the footer, including when tickets are added or closed. Bare terminal prose belongs to the last ticket: give a standalone footer its own `##` heading to keep it at the end. Closing a ticket retains its non-field text in the preceding gap (or preamble if it was first).

Changes use a lock covering the read–modify–write transaction and an atomic replacement in the backlog directory. Git checkouts keep the lock in their worktree-specific Git directory; other directories use `.todo.lock`. The lock serializes cooperating processes in one checkout, not different worktrees. A single integrator owns cross-worktree changes. The tool preserves text outside ticket fields and retains unchanged ticket text; every write collapses runs of blank lines to one, and formatting orders tickets by priority and ID. It does not commit changes or determine whether work is complete.

## Launcher and checks

`sh sync links` links the base-layer [todo launcher](../../dotfiles/base/.local/bin/todo) into `~/.local/bin`. The launcher uses the dotfiles checkout’s pinned XSH runtime. [tools/todo/run.sh](run.sh) invokes the same launcher for use from the checkout, directly or with `sh`.

Run `TMPDIR="$PWD/.work/tmp" sh tools/todo/tests/parity.sh` from the checkout root to replay the recorded CLI outputs and file changes and verify concurrent ticket allocation. The benchmark’s `todo-list`, `todo-check`, and `todo-add` workloads also use the base-layer launcher.
