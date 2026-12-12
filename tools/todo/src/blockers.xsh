##! Resolve blockers and walk the resulting graph of open tickets.

use backlog
use output
use workspace

## One backlog's identity and index. Remote records are validated on demand.
export type Source = {location: Path, repository: Str, prefix: Str, next: Str, ids: List[Str], text: Str, tickets: Map[backlog.Ticket]}

## One blocker observation in the context of the backlog that contains it.
export type Resolution = {kind: Str, status: Str, source: Source?, id: Str}

type Edge = {source: Source, id: Str}
type Visit = {key: Str, name: Str, local: Bool}
type Walk = {chain: List[Str], seen: Set[Str]}
type Cycles = {done: Set[Str], signatures: Set[Str], errors: List[Str]}
type Tree = {json: Str, lines: List[Str], expanded: Set[Str]}

## Index the already validated local backlog.
export proc local_source(location: Path, data: backlog.Backlog, tickets: List[backlog.Ticket]) -> Source {
  var indexed: Map[backlog.Ticket] = {}
  for ticket in tickets { indexed = indexed.set(ticket.id, ticket) }
  Source(location: location, repository: "", prefix: data.prefix, next: data.next,
         ids: [ticket.id for ticket in tickets], text: "", tickets: indexed)
}

proc remote_source(local: Source, owner: Str, repository: Str, prefix: Str) -> Result[Source?, Error] {
  if let directory = workspace.checkout(owner, repository)? {
    let local_file = local.location.resolve()?
    let header_pattern = backlog.header_pattern()?
    let ticket_pattern = backlog.ticket_pattern()?
    for candidate in workspace.backlogs(directory)? {
      if candidate.resolve()? == local_file {
        if local.prefix == prefix { return Ok(local) }
        continue
      }
      let text = backlog.read(candidate)?
      let header = header_pattern.captures(text)
      if header.is_empty() or header[1] != prefix { continue }
      let ids = [ticket_pattern.captures(heading.text)[1] for heading in ticket_pattern.find(text)]
      return Ok(Source(location: candidate, repository: owner + "/" + repository, prefix: prefix,
                       next: header[2], ids: ids, text: text, tickets: {}))
    }
  }
  Ok(null)
}

proc name(source: Source, id: Str) -> Str {
  if source.repository == "" { id } else { f"{source.repository}:{id}" }
}

proc status(source: Source, id: Str) -> Result[Str, Error] {
  return Ok("open") when id in source.ids
  if id.starts_with(source.prefix + "-") and backlog.below(backlog.number(id), source.next) { return Ok("closed") }
  Ok("unknown")
}

proc record(source: Source, id: Str) -> Result[backlog.Ticket, Error] {
  if source.repository == "" { return source.tickets.get(id) }
  if let found = backlog.lookup(source.location, source.text, id)? { return Ok(found) }
  Err(backlog.TodoError.Invalid(f"{id}: ticket not found"))
}

## Resolve a blocker using the containing backlog for unqualified IDs.
export proc resolve(blocker: Str, containing: Source, local: Source) -> Result[Resolution, Error] {
  let condition = regex.compile(backlog.CONDITION)?.captures(blocker)
  if !condition.is_empty() { return Ok(Resolution(kind: condition[1], status: "open", source: null, id: "")) }
  if backlog.issue_pattern()?.matches(blocker) {
    return Ok(Resolution(kind: "issue", status: "unresolved", source: null, id: ""))
  }
  let remote = backlog.remote_pattern()?.captures(blocker)
  if !remote.is_empty() {
    let id = remote[3]
    if let source = remote_source(local, remote[1], remote[2], id.split("-")[0])? {
      return Ok(Resolution(kind: "ticket", status: status(source, id)?, source: source, id: id))
    }
    return Ok(Resolution(kind: "ticket", status: "unresolved", source: null, id: id))
  }
  Ok(Resolution(kind: "ticket", status: status(containing, blocker)?, source: containing, id: blocker))
}

## Describe a closed or unknown ticket reference for validation.
export proc problem(observation: Resolution, local: Source) -> Str? {
  return null when !(observation.status in ["closed", "unknown"])
  if let source = observation.source {
    let detail = if observation.status == "closed" { "is closed" } else { "does not exist" }
    if source.repository != "" { return f"{detail} in {source.location}" }
    if !observation.id.starts_with(local.prefix + "-") {
      return detail + " in this backlog; name another repository's ticket as OWNER/REPO:ID"
    }
    return detail
  }
  null
}

## Determine whether all blockers are closed.
export proc ready(local: Source, ticket: backlog.Ticket) -> Result[Bool, Error] {
  for blocker in ticket.blockers {
    if resolve(blocker, local, local)?.status != "closed" { return Ok(false) }
  }
  Ok(true)
}

proc edges(edge: Edge, local: Source) -> Result[List[Edge], Error] {
  let ticket = record(edge.source, edge.id)?
  let found = collect {
    for blocker in ticket.blockers {
      let observation = resolve(blocker, edge.source, local)?
      if observation.status == "open" {
        if let source = observation.source { yield Edge(source: source, id: observation.id) }
      }
    }
  }
  Ok(found)
}

proc key(source: Source, id: Str) -> Str {
  source.location.display() + "\0" + id
}

proc find_chain(edge: Edge, local: Source, target: Str, seen: Set[Str]) -> Result[Walk, Error] {
  let current = key(edge.source, edge.id)
  let label = name(edge.source, edge.id)
  if current == target { return Ok(Walk(chain: [label], seen: seen)) }
  if current in seen { return Ok(Walk(chain: [], seen: seen)) }
  var visited = seen.add(current)
  for child in edges(edge, local)? {
    let found = find_chain(child, local, target, visited)?
    if !found.chain.is_empty() { return Ok(Walk(chain: [label] + found.chain, seen: found.seen)) }
    visited = found.seen
  }
  Ok(Walk(chain: [], seen: visited))
}

## Find the first blocking chain from an open blocker back to its target.
export proc chain(observation: Resolution, local: Source, target: Str) -> Result[List[Str], Error] {
  if observation.status == "open" {
    if let source = observation.source {
      let walk = find_chain(Edge(source: source, id: observation.id), local, key(local, target), set.empty())?
      return Ok(walk.chain)
    }
  }
  Ok([])
}

proc visit(edge: Edge, local: Source, stack: List[Visit], cycles: Cycles) -> Result[Cycles, Error] {
  let current = key(edge.source, edge.id)
  if current in cycles.done { return Ok(cycles) }
  for index in range(0, stack.len()) {
    if stack[index].key != current { continue }
    let loop_stack = stack[index..stack.len()]
    if [entry for entry in loop_stack if entry.local].is_empty() { return Ok(cycles) }
    let signature = ([entry.key for entry in loop_stack] |> sort()).join(separator: "\0")
    if signature in cycles.signatures { return Ok(cycles) }
    let label = loop_stack[0].name
    let route = ([entry.name for entry in loop_stack] + [label]).join(separator: " -> ")
    return Ok(Cycles(done: cycles.done, signatures: cycles.signatures.add(signature),
                     errors: cycles.errors + [f"{label}: blocking cycle {route}"]))
  }
  let active = stack + [Visit(key: current, name: name(edge.source, edge.id), local: edge.source.repository == "")]
  var state = cycles
  for child in edges(edge, local)? { state = visit(child, local, active, state)? }
  Ok(Cycles(done: state.done.add(current), signatures: state.signatures, errors: state.errors))
}

## List invalid references and cycles involving the selected backlog.
export proc errors(local: Source, tickets: List[backlog.Ticket]) -> Result[List[Str], Error] {
  let diagnostics = collect {
    for ticket in tickets {
      for blocker in ticket.blockers {
        if let detail = problem(resolve(blocker, local, local)?, local) {
          yield f"{ticket.id}: blocker {blocker} {detail}"
        }
      }
    }
  }
  var cycles = Cycles(done: set.empty(), signatures: set.empty(), errors: [])
  for id in local.ids { cycles = visit(Edge(source: local, id: id), local, [], cycles)? }
  Ok(diagnostics + cycles.errors)
}

proc node(blocker: Str, containing: Source, local: Source, ancestors: Set[Str], expanded: Set[Str], depth: Int) -> Result[Tree, Error] {
  let observation = resolve(blocker, containing, local)?
  let label = if let source = observation.source { name(source, observation.id) } else { blocker }
  let padding = ["  " for level in range(0, depth)].join(separator: "")
  let indent = 4 + depth * 4
  var members = [output.member("ref", label)?, output.member("kind", observation.kind)?, output.member("status", observation.status)?]
  var line = padding + label
  var children: List[Str] = []
  var visited = expanded
  if observation.status != "open" { line = line + f" ({observation.status})" }
  if observation.status == "open" {
    if let source = observation.source {
      let id = observation.id
      let ticket = record(source, id)?
      let priority = ticket.values.get("priority")?
      let title = ticket.values.get("title")?
      members = members + [output.member("priority", priority)?, output.member("title", title)?]
      line = line + f" · {priority} · {title}"
      let current = key(source, id)
      if !ticket.blockers.is_empty() {
        if current in ancestors {
          members = members + [output.Member(name: "cycle", encoded: "true")]
          line = line + " (cycle)"
        } else if current in expanded {
          members = members + [output.Member(name: "repeated", encoded: "true")]
          line = line + " (see above)"
        } else {
          visited = visited.add(current)
          var nodes: List[Str] = []
          for child in ticket.blockers {
            let entry = node(child, source, local, ancestors.add(current), visited, depth + 1)?
            visited = entry.expanded
            nodes = nodes + [entry.json]
            children = children + entry.lines
          }
          members = members + [output.Member(name: "blocked_by", encoded: output.array(nodes, indent + 2))]
        }
      }
    }
  }
  Ok(Tree(json: output.object(members, indent), lines: [line] + children, expanded: visited))
}

## Render one rooted tree or all blocking chains in the backlog.
export proc tree(local: Source, tickets: List[backlog.Ticket], root: Str?, as_json: Bool) -> Result[Str, Error] {
  let chains = [ticket.id for ticket in tickets if !ticket.blockers.is_empty()]
  var blocking: Set[Str] = set.empty()
  if root == null {
    for ticket in tickets {
      for edge in edges(Edge(source: local, id: ticket.id), local)? {
        if edge.source.repository == "" { blocking = blocking.add(edge.id) }
      }
    }
  }
  let roots = if let id = root {
    return Err(backlog.TodoError.Invalid(f"{id}: ticket not found")) when !(id in local.ids)
    [id]
  } else { [id for id in chains if !(id in blocking)] }
  let candidates = if root == null { roots + [id for id in chains if id in blocking] } else { roots }
  var expanded: Set[Str] = set.empty()
  var json_roots: List[Str] = []
  var lines: List[Str] = []
  for id in candidates {
    if !(id in roots) and key(local, id) in expanded { continue }
    let entry = node(id, local, local, set.empty(), expanded, 0)?
    expanded = entry.expanded
    json_roots = json_roots + [entry.json]
    lines = lines + entry.lines
  }
  if as_json {
    return Ok(output.object([output.Member(name: "roots", encoded: output.array(json_roots, 2))], 0) + "\n")
  }
  Ok(if lines.is_empty() { "" } else { lines.join(separator: "\n") + "\n" })
}
