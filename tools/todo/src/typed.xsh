##! Serve typed ticket records through the todo commands. Intake remains the only writer.

use applet
use arguments
use backlog
use workspace

type Object = Map[Str, Any]
type Ref = {repo: Str, id: Str}
type Reason = {code: Str, ref: Ref}
type Readiness = {status: Str, reasons: List[Reason]}
type Row = {ref: Ref, title: Str, priority: Str?, state: Str, readiness: Readiness}
type Snapshot = {tickets: List[Row]}
type Allocation = {prefix: Str, next: Int}

proc invalid(message: Str) -> Error {
  backlog.TodoError.Invalid(message)
}

# A merge can bring in or carry the deletion, so read the backlog from every parent of a commit without it.
proc old_backlogs(root: Path) -> Result[List[Str], Error] {
  let live = fp"{root}/TODO.md"
  var found = if workspace.is_kind(live, "file") { [live.read_text()?] } else { [] }
  let removals = (run.text git -C $root log --full-history -m --diff-filter=D --format=%P --all -- TODO.md)?
  let parents = set.from([parent for line in removals.lines() for parent in line.split(" ") if parent != ""])
  for parent in parents {
    let previous = run.capture --text git -C $root show ${parent + ":TODO.md"}
    if previous.status.ok { found = found.push(previous.stdout) }
  }
  Ok(found)
}

# Git keeps no empty directory, so a converted checkout without tickets shows only a deleted TODO.md.
proc converted(directory: Path) -> Result[Bool, Error] {
  return Ok(true) when workspace.is_kind(fp"{directory}/work/tickets", "dir")
  Ok(workspace.has_git(directory) and !old_backlogs(directory)?.is_empty())
}

## A converted checkout keeps one backlog authority: `work/tickets/`. A
## `TODO.md` beside it carrying a backlog header is a second authority, so
## report it instead of picking one. A headerless stray carries no backlog
## and does not block.
export proc dual_authority(directory: Path) -> Result[Bool, Error] {
  if !workspace.is_kind(fp"{directory}/work/tickets", "dir") or !workspace.is_kind(fp"{directory}/TODO.md", "file") { return Ok(false) }
  Ok(!backlog.header_pattern()?.captures(fp"{directory}/TODO.md".read_text()?).is_empty())
}

## Find the converted checkout that is nearer than any Markdown backlog.
export proc nearest() -> Result[Path?, Error] {
  var directory = fs.cwd()?
  while true {
    if dual_authority(directory)? { return Err(invalid(f"{directory.display()}: both work/tickets/ and TODO.md exist; one backlog authority only: remove the stray TODO.md")) }
    if workspace.is_kind(fp"{directory}/TODO.md", "file") and !workspace.is_kind(fp"{directory}/work/tickets", "dir") { return Ok(null) }
    if converted(directory)? { return Ok(directory.resolve()?) }
    if workspace.has_git(directory) { return Ok(null) }
    let parent = directory.dirname()
    if parent == directory { return Ok(null) }
    directory = parent
  }
  Ok(null)
}

proc ticket_names(root: Path) -> Result[List[Str], Error] {
  return Ok([]) unless workspace.is_kind(fp"{root}/work/tickets", "dir")
  Ok([entry.name.byte_slice(0, entry.name.byte_len() - 5) for entry in fs.children(fp"{root}/work/tickets", ordered: true)? if entry.name.ends_with(".json")])
}

proc record(root: Path, id: Str) -> Result[Object, Error] {
  Ok(json.read(fp"{root}/work/tickets/{id}.json")?.require(Object)?)
}

proc repository(root: Path) -> Result[Str, Error] {
  let remote = run.capture --text git -C $root remote get-url origin
  let parts = rx"^(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)([^/]+/[^/]+?)(?:\.git)?$".captures(remote.stdout.trim())
  return Err(invalid("typed tickets need a GitHub origin remote")) when parts.is_empty()
  Ok(parts[1])
}

proc head(root: Path) -> Result[Str, Error] {
  Ok((run.text git -C $root rev-parse HEAD)?.trim())
}

proc snapshot(root: Path, tool_root: Path) -> Result[Snapshot, Error] {
  let runtime = applet.current_exe()?
  let decisions = fp"{root}/work/decisions"
  # The reader refuses a project without tickets, which is only an error where a decision still names one.
  return Ok(Snapshot(tickets: [])) when ticket_names(root)?.is_empty() and !workspace.is_kind(decisions, "dir")
  let extra = if workspace.is_kind(decisions, "dir") { ["--decisions", decisions.display()] } else { [] }
  let repo = repository(root)?
  let revision = head(root)?
  let result = run.capture --text XSH_PREPARED_CACHE=off $runtime fp"{tool_root}/tools/work/work.xsh" "--" snapshot-v2 --source $repo $revision fp"{root}/work/tickets" @extra
  return Err(invalid(result.stderr.trim())) unless result.status.ok
  Ok(json.decode(result.stdout)?.require(Snapshot)?)
}

# IDs closed before the cutover survive only in the old backlog's Next header.
proc allocation(root: Path) -> Result[Allocation, Error] {
  let shallow = (run.text git -C $root rev-parse --is-shallow-repository)?.trim()
  return Err(invalid("cannot allocate an ID in a shallow clone: closed IDs are only in the full history")) when shallow == "true"
  let known = run.capture --text git -C $root rev-parse --verify --quiet "refs/remotes/origin/HEAD^{commit}"
  return Err(invalid("cannot see the published tickets: run git remote set-head origin --auto")) unless known.status.ok
  let names = (run.text git -C $root ls-tree -r --name-only refs/remotes/origin/HEAD -- work/tickets)?
  let published = [name.split("/")[2].byte_slice(0, name.split("/")[2].byte_len() - 5) for name in names.lines() if name.ends_with(".json")]
  var prefix = ""
  var next = 1
  for text in old_backlogs(root)? {
    let header = backlog.header_pattern()?.captures(text)
    if header.is_empty() { continue }
    if prefix == "" { prefix = header[1] }
    let number = header[2].parse_int()?
    if header[1] == prefix and number > next { next = number }
  }
  # Intake's random IDs have 37 digits and do not take part in the sequence.
  let sequence = rx"^([A-Za-z][A-Za-z0-9_-]*)-([0-9]{1,9})$"
  for id in ticket_names(root)? + published {
    let parts = sequence.captures(id)
    if parts.is_empty() { continue }
    if prefix == "" { prefix = parts[1] }
    let number = parts[2].parse_int()?
    if parts[1] == prefix and number >= next { next = number + 1 }
  }
  return Err(invalid("no ticket prefix: capture the first ticket with tools/work/intake.xsh")) when prefix == ""
  Ok(Allocation(prefix:, next:))
}

proc intake(root: Path, tool_root: Path, action: Str, id: Str, patch: Str) -> Result[Unit, Error] {
  let runtime = applet.current_exe()?
  let expected = if action == "capture" { "-" } else { fp"{root}/work/tickets/{id}.json".read_bytes()?.sha256().hex() }
  let repo = repository(root)?
  let revision = head(root)?
  let result = env ({WORK_XSH: runtime.display()}) {
    run.capture --text $runtime fp"{tool_root}/tools/work/intake.xsh" "--" git $action $root $repo $revision $id $expected $patch
  }?
  return Err(invalid(result.stderr.trim())) unless result.status.ok
  Ok()
}

proc stdin_object() -> Result[Str, Error] {
  let text = io.stdin_text()?
  let _ = json.decode(text)?.require(Object)?
  Ok(text)
}

proc require_id(root: Path, options: arguments.Options) -> Result[Str, Error] {
  let id = options.id ?? ""
  return Err(invalid(f"{id}: invalid ticket ID")) unless rx"^[A-Za-z][A-Za-z0-9_-]*-[0-9]+$".matches(id)
  return Err(invalid(f"{id}: ticket not found")) unless workspace.is_kind(fp"{root}/work/tickets/{id}.json", "file")
  Ok(id)
}

proc print_record(root: Path, id: Str) -> Result[Unit, Error] {
  print ${json.encode({repository_root: root.display(), ticket: record(root, id)?})?}
  Ok()
}

proc show(root: Path, tool_root: Path, id: Str) -> Result[Unit, Error] {
  let rows = [row for row in snapshot(root, tool_root)?.tickets if row.ref.id == id]
  print ${json.encode({repository_root: root.display(), ticket: record(root, id)?, readiness: rows[0].readiness})?}
  Ok()
}

## Show a ticket recorded in one other checkout, or report that no typed record has the ID.
export proc show_elsewhere(id: Str, tool_root: Path) -> Result[Bool, Error] {
  let found = [root for root in workspace.repositories(tool_root)? if workspace.is_kind(fp"{root}/work/tickets/{id}.json", "file")]
  return Ok(false) when found.is_empty()
  return Err(invalid(f"{id}: ambiguous ticket ID: {[root.display() for root in found].join(separator: ", ")}")) when found.len() > 1
  show(found[0], tool_root, id)?
  Ok(true)
}

## Run one command against the checkout's typed tickets.
export proc execute(root: Path, options: arguments.Options, tool_root: Path) -> Result[Int, Error] {
  match options.command {
    "list" | "ready" => {
      let priorities = if options.priority == "" { [] } else { options.priority.split(",") }
      return Err(invalid("invalid priority filter")) unless [name for name in priorities if !(name in backlog.PRIORITIES)].is_empty()
      let rows = [row for row in snapshot(root, tool_root)?.tickets
        if row.state == "open" and (options.command == "list" or row.readiness.status == "ready") and (priorities.is_empty() or (row.priority ?? "") in priorities)]
      let ranked = rows |> sort-by { |row| {group: row.priority ?? "P9", length: row.ref.id.byte_len(), number: row.ref.id} }
      let tickets = [{id: row.ref.id, priority: row.priority, title: row.title, status: row.readiness.status, blocked_by: [reason.code + " " + reason.ref.id for reason in row.readiness.reasons]} for row in ranked]
      print ${json.encode({repository_root: root.display(), tickets: tickets})?}
    }
    "show" => show(root, tool_root, require_id(root, options)?)?
    "add" => {
      let patch = stdin_object()?
      let allocated = allocation(root)?
      let id = f"{allocated.prefix}-{allocated.next}"
      intake(root, tool_root, "capture", id, patch)?
      print_record(root, id)?
    }
    "edit" | "close" => {
      let id = require_id(root, options)?
      return Err(invalid("close needs --json - with revision (the full commit that did the work) and verified (what was checked)")) when options.command == "close" and !options.json_input
      intake(root, tool_root, options.command, id, stdin_object()?)?
      print_record(root, id)?
    }
    "check" => {
      let failure = match snapshot(root, tool_root) { Ok(_) => "", Err(error) => error.message }
      if options.as_json { print ${json.encode({ok: failure == "", errors: if failure == "" { [] } else { [failure] }})?} } else if failure != "" { return Err(invalid(failure)) }
      return Ok(if failure == "" { 0 } else { 1 })
    }
    else => return Err(invalid(f"{options.command} does not apply to work/tickets: change depends_on, capabilities or decision_ids with todo edit, and see blockers with todo show"))
  }
  Ok(0)
}
