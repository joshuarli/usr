##! Ends a process together with everything it started, including the runners that pi-subagents detaches into groups of their own.

use process_table

## A process of the tree, identified by its start time.
export type Member = {pid: Int, proc_start: Str, ppid: Int?, pgid: Int?}
## The processes found so far. UNPROVEN ones are alive but their start time cannot be read; GROUPS are led by a member.
export type Tree = {members: Map[Member], unproven: List[Int], groups: List[Int]}
## Whether everything ended, and the processes that were looked at.
export type Ended = {gone: Bool, tree: Tree}

enum Standing { Same, Unproven, Dead }

const TERM_GRACE_MS = 500
const KILL_VERIFY_MS = 500
const POLL = 25ms

proc standing(rows: List[process_table.Row], member: Member) -> Standing {
  return Dead when !(rows |> any { |row| row.pid == member.pid })
  let started = process_table.start_time(member.pid)
  if started == member.proc_start { Same } else if started == null { Unproven } else { Dead }
}

proc proven(tree: Tree, rows: List[process_table.Row]) -> List[Int] {
  [member.pid for {value: member} in tree.members if standing(rows, member) == Same]
}

proc grown(tree: Tree, rows: List[process_table.Row]) -> Tree {
  var members = tree.members
  var unproven = tree.unproven
  var seen = proven(tree, rows)
  var pending = seen
  while pending != [] {
    let children = [row for row in rows if row.parent in pending and row.pid not in seen]
    pending = [row.pid for row in children]
    seen += pending
    for row in children {
      continue when f"{row.pid}" in members
      if let started = process_table.start_time(row.pid) {
        members[f"{row.pid}"] = Member(pid: row.pid, proc_start: started, ppid: row.parent, pgid: row.group)
      } else {
        unproven += [row.pid]
      }
    }
  }
  Tree(members:, unproven:, groups: tree.groups)
}

# A process that exists but cannot be identified counts as alive, because calling it gone could report a cancellation that did not happen.
proc any_alive(tree: Tree, rows: List[process_table.Row]) -> Bool {
  return true when rows |> any { |row| row.pid in tree.unproven }
  for {value: member} in tree.members { return true when standing(rows, member) != Dead }
  false
}

# A group is signalled only once a proven member has been seen to lead it; from then on the group's ID cannot be reused while a member lives.
proc signalled(tree: Tree, name: Str) -> Tree {
  let rows = process_table.rows()
  let owned = proven(tree, rows)
  let led = [row.pid for row in rows if row.pid in owned and row.group == row.pid]
  let groups = [@tree.groups, @[pid for pid in led if pid not in tree.groups]]
  for pid in groups { let _ = process.kill_group(pid, signal: name) }
  for pid in owned { let _ = process.kill(pid, signal: name) }
  Tree(members: tree.members, unproven: tree.unproven, groups:)
}

# An empty process table means that the host does not say, so nothing is known to have ended.
proc settled(tree: Tree, limit_ms: Int) -> Ended {
  let deadline = time.now() + limit_ms
  var current = tree
  loop {
    let rows = process_table.rows()
    return Ended(gone: false, tree: current) when rows == []
    current = grown(current, rows)
    return Ended(gone: true, tree: current) when !any_alive(current, rows)
    return Ended(gone: false, tree: current) when time.now() >= deadline
    let _ = time.sleep(POLL)
  }
}

## Finds what is still alive of a process and its descendants, given those already known; null when nothing is, or when nothing can be proven.
export proc find(pid: Int, started: Str?, known: List[Member]) -> Tree? {
  return null when started == null
  var members = {[f"{member.pid}"]: member for member in known}
  if process_table.start_time(pid) == started { members[f"{pid}"] = Member(pid:, proc_start: started ?? "", ppid: null, pgid: null) }
  let rows = process_table.rows()
  let tree = grown(Tree(members:, unproven: [], groups: []), rows)
  if any_alive(tree, rows) { tree } else { null }
}

## Asks a tree to end, then kills what remains. A process whose recorded start time no longer matches is never signalled.
export proc end(tree: Tree) -> Ended {
  let asked = settled(signalled(tree, "TERM"), TERM_GRACE_MS)
  if asked.gone { asked } else { settled(signalled(asked.tree, "KILL"), KILL_VERIFY_MS) }
}
