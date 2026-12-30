use arguments
use backlog
use blockers
use output
use sync_json_text
use typed
use workspace

type Input = {keys: List[Str], values: Map[Str], remove_design: Bool}
type Order = {priority: Str, number: Str, ticket: backlog.Ticket}
type Gap = {attachment: Str, spacing: Str, section: Str}

proc invalid(message: Str) -> Error {
  backlog.TodoError.Invalid(message)
}

proc decode_input(command: Str) -> Result[List[sync_json_text.Token], Error] {
  let text = io.stdin_text()?
  if text.trim() == "" {
    return Err(invalid(f"no JSON on stdin: pipe a ticket object, for example todo {command} --json - < ticket.json; see todo {command} --help"))
  }
  if let message = sync_json_text.python_error(text) { return Err(invalid(message)) }
  sync_json_text.tokens(text)
}

proc validate(data: List[sync_json_text.Token], partial: Bool) -> Result[Input, Error] {
  return Err(invalid("input must be a JSON object")) when data[0].kind != "{"
  let members = sync_json_text.members(data, 0)
  let keys = [member.key for member in members]
  if "blocked_by" in keys { return Err(invalid("blocked_by: change blockers with todo block and todo unblock")) }
  let unknown = [key for key in keys if !(key in backlog.REQUIRED_NEW) and key != "design"]
  if !unknown.is_empty() {
    return Err(invalid("unknown field: " + unknown.join(separator: ", ")))
  }
  if !partial {
    let missing = [key for key in backlog.REQUIRED_NEW if !(key in keys)]
    if !missing.is_empty() { return Err(invalid("missing field: " + missing.join(separator: ", "))) }
  }
  var values: Map[Str] = {}
  var remove_design = false
  for member in members {
    let token = data[member.value]
    if member.key == "design" and partial and token.kind == "lit" and token.text == "null" {
      remove_design = true
      continue
    }
    if token.kind != "str" or token.text.trim() == "" or token.text.find("\n") != null or token.text.find("\r") != null {
      return Err(invalid(f"{member.key}: expected a nonempty single-line string"))
    }
    values = values.set(member.key, token.text)
  }
  for key in ["priority", "effort"] {
    if !(key in keys) { continue }
    let choices = if key == "priority" { backlog.PRIORITIES } else { backlog.EFFORTS }
    let value = values.get(key)?
    if !(value in choices) {
      return Err(invalid(f"{key}: {arguments.repr(value)} is not one of " + choices.join(separator: ", ")))
    }
  }
  Ok(Input(keys: keys, values: values, remove_design: remove_design))
}

proc sorted(tickets: List[backlog.Ticket]) -> Result[List[backlog.Ticket], Error] {
  let index = [Order(priority: ticket.values.get("priority")?, number: backlog.number(ticket.id), ticket: ticket) for ticket in tickets]
  let ranked = index |> sort-by { |item| {group: item.priority, length: item.number.byte_len(), number: item.number} }
  Ok([item.ticket for item in ranked])
}

proc with_gap(ticket: backlog.Ticket, gap: Str) -> backlog.Ticket {
  backlog.Ticket(id: ticket.id, values: ticket.values, keys: ticket.keys, blockers: ticket.blockers, raw: ticket.raw, gap: gap)
}

proc rendered(ticket: backlog.Ticket) -> Result[backlog.Ticket, Error] {
  Ok(backlog.Ticket(id: ticket.id, values: ticket.values, keys: ticket.keys, blockers: ticket.blockers,
                    raw: backlog.render(ticket)?, gap: ticket.gap))
}

proc with_blockers(ticket: backlog.Ticket, references: List[Str]) -> Result[backlog.Ticket, Error] {
  let keys = if references.is_empty() { [key for key in ticket.keys if key != "blocked_by"] } else if "blocked_by" in ticket.keys {
    ticket.keys
  } else { ticket.keys + ["blocked_by"] }
  rendered(backlog.Ticket(id: ticket.id, values: ticket.values, keys: keys, blockers: references, raw: "", gap: ticket.gap))
}

proc with_edits(ticket: backlog.Ticket, input: Input) -> Result[backlog.Ticket, Error] {
  var keys = ticket.keys
  var values = ticket.values
  for key in input.keys {
    if key == "design" and input.remove_design {
      keys = [entry for entry in keys if entry != key]
      values = values.remove(key)
    } else {
      if !(key in keys) { keys = keys + [key] }
      values = values.set(key, input.values.get(key)?)
    }
  }
  rendered(backlog.Ticket(id: ticket.id, values: values, keys: keys, blockers: ticket.blockers, raw: "", gap: ticket.gap))
}

# A ticket heading owns its body through the next ticket or explicit H1/H2
# section. Section headings inside fenced examples are ordinary content.
proc gap_parts(gap: Str) -> Result[Gap, Error] {
  let boundaries = regex.compile("(?m)^ {0,3}(?:`{3,}|~{3,}|#{1,2}[ \t]+)[^\n]*")?
  let fences = regex.compile("^ {0,3}(`{3,}|~{3,})(.*)$")?
  var fence = ""
  var section_start = gap.byte_len()
  for found in boundaries.find(gap) {
    let delimiter = fences.captures(found.text)
    if !delimiter.is_empty() {
      let marker = delimiter[1]
      if fence == "" {
        fence = marker
      } else if marker.starts_with(fence) and delimiter[2].trim() == "" {
        fence = ""
      }
    } else if fence == "" {
      section_start = found.start
      break
    }
  }
  let body = gap.byte_slice(0, section_start)
  let section = gap.byte_slice(section_start)
  if body.trim() == "" { return Ok(Gap(attachment: "", spacing: body, section:)) }
  # Keep one newline with a nonempty body; the other blank lines belong to
  # the original slot, not the ticket. A terminal body may lack a newline.
  let trailing = regex.compile("(?:\n[ \t]*)+\\z")?.find(body)
  let end = if trailing.is_empty() { body.byte_len() } else { trailing[0].start + 1 }
  Ok(Gap(attachment: body.byte_slice(0, end), spacing: body.byte_slice(end), section:))
}

proc save(location: Path, head: Str, tickets: List[backlog.Ticket], footer: Str) -> Result[Unit, Error] {
  let gaps = [gap_parts(ticket.gap)? for ticket in tickets]
  var attachments: Map[Str] = {}
  for i in range(0, tickets.len()) {
    attachments = attachments.set(tickets[i].id, gaps[i].attachment)
  }
  let ordered = sorted(tickets)?
  let parts = collect {
    for i in range(0, ordered.len()) {
      let attachment = attachments.get(ordered[i].id)?
      let slot = gaps[i].spacing + gaps[i].section
      let separator = if attachment != "" and !attachment.ends_with("\n") and !slot.starts_with("\n") and (i + 1 < ordered.len() or slot != "" or footer != "") { "\n" } else { "" }
      yield ordered[i].raw + attachment + separator + slot
    }
  }
  let text = head + parts.join(separator: "") + footer
  # A blank line ends at its newline; indentation on the next nonblank
  # line belongs to the attachment, including nested lists and code examples.
  let normalized = regex.compile("\n(?:[ \t]*\n)+(?:[ \t]*\\z)?")?.replace(text, with: "\n\n")
  let mode = fs.stat(location, follow_symlinks: true)?.mode.bit_and(4095)
  let directory = fs.open_root(location.dirname())?
  directory.write_atomic(Path(location.basename()).require(RelPath)?, normalized, mode: mode)
}

proc require_id(options: arguments.Options) -> Result[Str, Error] {
  if let id = options.id { return Ok(id) }
  Err(invalid("missing ticket ID"))
}

proc update(location: Path, data: backlog.Backlog, options: arguments.Options, stdin: List[sync_json_text.Token]) -> Result[Int, Error] {
  var head = data.head
  var tickets = data.tickets
  # A final explicit section is a footer, not an attachment or a slot that
  # moves into the ticket list when a record is added or closed.
  var footer = ""
  if !tickets.is_empty() {
    let last = tickets.len() - 1
    let parts = gap_parts(tickets[last].gap)?
    footer = parts.section
    tickets[last] = with_gap(tickets[last], parts.attachment + parts.spacing)
  }
  if options.command == "fmt" {
    save(location, head, tickets, footer)?
    return Ok(0)
  }
  if options.command == "add" {
    let input = validate(stdin, false)?
    let record = rendered(backlog.Ticket(id: f"{data.prefix}-{data.next}", values: input.values, keys: input.keys,
                                          blockers: [], raw: "", gap: "\n"))?
    let header = backlog.header_pattern()?.captures(head)[0]
    head = f"Prefix: {data.prefix}\nNext: {backlog.increment(data.next)}\n" + head.byte_slice(header.byte_len())
    if !tickets.is_empty() {
      let last = tickets.len() - 1
      if !tickets[last].gap.ends_with("\n\n") {
        tickets[last] = with_gap(tickets[last], tickets[last].gap + "\n")
      }
    }
    save(location, head, tickets + [record], footer)?
    print (output.ticket(record)?)
    return Ok(0)
  }
  let id = require_id(options)?
  let matches = [i for i in range(0, tickets.len()) if tickets[i].id == id]
  return Err(invalid(f"{id}: ticket not found")) when matches.is_empty()
  let index = matches[0]
  var record = tickets[index]
  if options.command == "close" {
    if index == 0 {
      head = head + record.gap
    } else {
      let previous = tickets[index - 1]
      tickets[index - 1] = with_gap(previous, previous.gap + record.gap)
    }
    tickets = [ticket for ticket in tickets if ticket.id != id]
    let dependents = [ticket.id for ticket in tickets if id in ticket.blockers]
    for i in range(0, tickets.len()) {
      if tickets[i].id in dependents {
        tickets[i] = with_blockers(tickets[i], [blocker for blocker in tickets[i].blockers if blocker != id])?
      }
    }
    save(location, head, tickets, footer)?
    if !dependents.is_empty() {
      let local = blockers.local_source(location, data, tickets)
      let unblocked = [output.quote(ticket.id)? for ticket in tickets if ticket.id in dependents and blockers.ready(local, ticket)?]
      print (output.object([output.member("closed", id)?, output.Member(name: "unblocked", encoded: output.array(unblocked, 2))], 0))
    }
    return Ok(0)
  }
  let reference = options.blocker
  if options.command == "block" {
    backlog.validate_blocker(reference)?
    if reference in record.blockers {
      print (output.ticket(record)?)
      return Ok(0)
    }
    let local = blockers.local_source(location, data, tickets)
    let resolution = blockers.resolve(reference, local, local)?
    if let detail = blockers.problem(resolution, local) { return Err(invalid(f"{id}: blocker {reference} {detail}")) }
    let cycle = blockers.chain(resolution, local, id)?
    if !cycle.is_empty() {
      let route = ([id] + cycle).join(separator: " -> ")
      return Err(invalid(f"{id}: blocker {reference} would form the cycle {route}"))
    }
    record = with_blockers(record, record.blockers + [reference])?
  } else if options.command == "unblock" {
    return Err(invalid(f"{id}: not blocked by {reference}")) when !(reference in record.blockers)
    record = with_blockers(record, [current for current in record.blockers if current != reference])?
  } else {
    record = with_edits(record, validate(stdin, true)?)?
  }
  tickets[index] = record
  save(location, head, tickets, footer)?
  print (output.ticket(record)?)
  Ok(0)
}

proc inspect(location: Path, data: backlog.Backlog, options: arguments.Options) -> Result[Int, Error] {
  let command = options.command
  let tickets = data.tickets
  if command in ["check", "fmt"] {
    let order = [ticket.id for ticket in sorted(tickets)?]
    var errors = if order == [ticket.id for ticket in tickets] { [] } else { ["tickets are not ordered by priority and ID"] }
    if command == "check" and ![ticket for ticket in tickets if !ticket.blockers.is_empty()].is_empty() {
      errors = errors + blockers.errors(blockers.local_source(location, data, tickets), tickets)?
    }
    if command == "check" and options.as_json {
      print (output.check(errors)?)
      return Ok(if errors.is_empty() { 0 } else { 1 })
    }
    return Err(invalid(errors.join(separator: "\n"))) when !errors.is_empty()
    return Ok(0)
  }
  if command == "tree" {
    io.write_stdout(blockers.tree(blockers.local_source(location, data, tickets), tickets, options.id, options.as_json)?)?
    return Ok(0)
  }
  let priorities = if command == "list" and options.priority != "" { options.priority.split(",") } else { backlog.PRIORITIES }
  if ![priority for priority in priorities if !(priority in backlog.PRIORITIES)].is_empty() {
    return Err(invalid("invalid priority filter"))
  }
  var selected = [ticket for ticket in tickets if ticket.values.get("priority")? in priorities]
  if command == "ready" {
    let local = blockers.local_source(location, data, tickets)
    selected = [ticket for ticket in selected if blockers.ready(local, ticket)?]
  }
  print (output.list_tickets(data.prefix, data.next, selected)?)
  Ok(0)
}

proc lock_for(location: Path) -> Result[FsLock, Error] {
  let directory = location.dirname()
  let git = run.capture --text git -C $directory rev-parse --git-path todo.lock
  let name = if git.status.exited_with(0) { git.stdout.trim() } else { ".todo.lock" }
  let lock_file = if name.starts_with("/") { Path(name) } else { fp"{directory}/{name}" }
  fs.lock(lock_file)
}

proc show_markdown(id: Str, filename: Str?, tool_root: Path) -> Result[Int, Error] {
  let shown = workspace.show(id, filename, tool_root)?
  let ticket = shown.ticket
  let root_member = output.member("repository_root", shown.root.display())?
  print (output.object([root_member] + output.fields(ticket, ["id"] + ticket.keys, 0)?, 0))
  Ok(0)
}

proc execute(options: arguments.Options, tool_root: Path) -> Result[Int, Error] {
  if options.filename == null {
    let checkout = typed.nearest()?
    if options.command == "show" {
      let id = require_id(options)?
      let nearby = if let root = checkout { workspace.is_kind(fp"{root}/work/tickets/{id}.json", "file") } else { workspace.has_ticket(id)? }
      if !nearby {
        if typed.show_elsewhere(id, tool_root)? { return Ok(0) }
        return show_markdown(id, null, tool_root)
      }
    }
    if let root = checkout { return typed.execute(root, options, tool_root) }
  }
  return Err(invalid("close takes --json only for tickets in work/tickets")) when options.command == "close" and options.json_input
  if options.command == "show" { return show_markdown(require_id(options)?, options.filename, tool_root) }
  let stdin = if options.command in ["add", "edit"] { decode_input(options.command)? } else { [] }
  let name = options.filename ?? ""
  let location = workspace.locate(if name == "" { "TODO.md" } else { name })?
  if options.command in ["add", "edit", "block", "unblock", "close"] or (options.command == "fmt" and !options.check_only) {
    let lease = lock_for(location)?
    let status = update(location, backlog.parse(backlog.read(location)?)?, options, stdin)
    fs.unlock(lease)?
    return status
  }
  inspect(location, backlog.parse(backlog.read(location)?)?, options)
}

const VERSION = "0.1.0"
const FOOTER_MARK = "Maintained by Joshua Li:"

proc print_version(tool_root: Path) -> Result[Unit, Error] {
  io.write_stdout(f"todo {VERSION} (source tree)\n")?
  if !unix.isatty(1) { return Ok() }
  let reference = arguments.reference(fp"{tool_root}/tools/todo/src", "")?
  let at = reference.find(FOOTER_MARK) ?? 0
  io.write_stdout("\n" + reference.byte_slice(at))
}

proc main() -> Result[Int, Error] {
  let tool_root = Path(args[0])
  let invocation = arguments.parse(args[1..args.len()])?
  let options = invocation.options
  if invocation.help or invocation.error != "" {
    let reference = arguments.reference(fp"{tool_root}/tools/todo/src", options.command)?
    if invocation.help {
      io.write_stdout(reference)?
      return Ok(0)
    }
    let program = if options.command == "" { "todo" } else { "todo " + options.command }
    eprint (if options.command == "" { "usage: todo [-h] [--file NAME] COMMAND ..." } else { reference.split("\n")[0] })
    eprint f"{program}: error: {invocation.error}"
    eprint "Run `todo -h` for the full reference."
    return Ok(2)
  }
  if invocation.version or options.command == "version" {
    print_version(tool_root)?
    return Ok(0)
  }
  match execute(options, tool_root) {
    Ok(code) => Ok(code)
    Err(failure) => {
      if options.command == "check" and options.as_json {
        print (output.check([failure.message])?)
      } else {
        for line in failure.message.split("\n") { eprint f"todo: {line}" }
      }
      Ok(1)
    }
  }
}

match main() {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"todo: {failure.message}"
    exit 1
  }
}
