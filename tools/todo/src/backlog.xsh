##! Parse and render the Markdown backlog.

## Report malformed todo input with its CLI diagnostic.
export error TodoError = Invalid

const TICKET_ID = "[A-Z]{3,4}-[1-9][0-9]*"
## Supported priorities in sort order.
export const PRIORITIES = ["P0", "P1", "P2", "P3", "P4"]
## Supported efforts in display order.
export const EFFORTS = ["S", "M", "L"]
const LABELS = ["Area", "Where", "Problem", "Recommendation", "Acceptance", "Fix with", "Effort", "Design", "Blocked by"]
const KEYS = ["area", "where", "problem", "recommendation", "acceptance", "fix_with", "effort", "design", "blocked_by"]
## Field names every ticket has, in diagnostic order.
export const REQUIRED = ["area", "effort", "fix_with", "priority", "problem", "recommendation", "title", "where"]
## Field names a new ticket needs, in diagnostic order. Older tickets may lack acceptance.
export const REQUIRED_NEW = ["acceptance", "area", "effort", "fix_with", "priority", "problem", "recommendation", "title", "where"]
const NAME = "[A-Za-z0-9_.-]+"
## Match named conditions with nonempty comma-free text.
export const CONDITION = "^(owner|hardware|external): ([^\\s,](?:[^,]*[^\\s,])?)\\z"

## A ticket with ordered output fields and its original Markdown.
export type Ticket = {id: Str, values: Map[Str], keys: List[Str], blockers: List[Str], raw: Str, gap: Str}
## The header and tickets in file order.
export type Backlog = {prefix: Str, next: Str, head: Str, tickets: List[Ticket]}
type Field = {label: Str, key: Str, value: Str, line: Int, raw: Str}
type Syntax = {heading: Regex, field: Regex, field_start: Regex}

## Match complete ticket headings.
export proc ticket_pattern() -> Result[Regex, Error] {
  regex.compile(f"(?m)^### ({TICKET_ID}) · (P[0-4]) · (.+)\n")
}

## Match the initial Prefix and Next lines.
export proc header_pattern() -> Result[Regex, Error] {
  regex.compile("\\APrefix: ([A-Z]{3,4})\nNext: ([1-9][0-9]*)\n")
}

## Match a checkout-qualified ticket ID.
export proc remote_pattern() -> Result[Regex, Error] {
  regex.compile(f"^({NAME})/({NAME}):({TICKET_ID})\\z")
}

## Match an issue or pull request reference.
export proc issue_pattern() -> Result[Regex, Error] {
  regex.compile(f"^(?:({NAME})/)?({NAME})#([1-9][0-9]*)\\z")
}

## Test the lexical form of a ticket ID.
export proc valid_id(id: Str) -> Result[Bool, Error] {
  Ok(regex.compile(f"^{TICKET_ID}\\z")?.matches(id))
}

## Reject malformed blockers before they enter the backlog.
export proc validate_blocker(blocker: Str) -> Result[Unit, Error] {
  if valid_id(blocker)? or regex.compile(CONDITION)?.matches(blocker) { return Ok() }
  let remote = remote_pattern()?.captures(blocker)
  let issue = issue_pattern()?.captures(blocker)
  let parts = if remote.is_empty() { issue } else { remote }
  if !parts.is_empty() and !(parts[1] in [".", ".."] or parts[2] in [".", ".."]) { return Ok() }
  Err(TodoError.Invalid(f"invalid blocker \"{blocker}\": expected ID, OWNER/REPO:ID, [OWNER/]REPO#N, or owner:, hardware: or external: and text without commas"))
}

proc blockers_from(value: Str) -> Result[List[Str], Error] {
  let blockers = value.split(", ")
  for blocker in blockers { validate_blocker(blocker)? }
  for blocker in blockers {
    return Err(TodoError.Invalid(f"duplicate blocker \"{blocker}\"")) when [entry for entry in blockers if entry == blocker].len() > 1
  }
  Ok(blockers)
}

## Read the decimal suffix of a valid ticket ID.
export pure number(id: Str) -> Str {
  id.split("-")[1]
}

## Compare canonical decimal numbers without imposing a machine integer limit.
export pure below(left: Str, right: Str) -> Bool {
  left.byte_len() < right.byte_len() or (left.byte_len() == right.byte_len() and left < right)
}

## Advance the allocator by one decimal ID.
export proc increment(value: Str) -> Str {
  let digits = value.split("")
  let numerals = "0123456789".split("")
  var end = digits.len()
  while end > 0 and digits[end - 1] == "9" { end = end - 1 }
  let zeroes = ["0" for index in range(end, digits.len())].join(separator: "")
  if end == 0 { return "1" + zeroes }
  let digit = [i for i in range(0, 9) if numerals[i] == digits[end - 1]][0]
  value.byte_slice(0, end - 1) + numerals[digit + 1] + zeroes
}

## Read backlog text with universal newline handling.
export proc read(location: Path) -> Result[Str, Error] {
  Ok(location.read_text()?.replace("\r\n", with: "\n").replace("\r", with: "\n"))
}

## Render a changed ticket in canonical field order.
export proc render(ticket: Ticket) -> Result[Str, Error] {
  let priority = ticket.values.get("priority")?
  let title = ticket.values.get("title")?
  let fields = collect {
    for index in range(0, KEYS.len()) {
      let key = KEYS[index]
      if key == "blocked_by" and !ticket.blockers.is_empty() {
        yield f"- **Blocked by:** {ticket.blockers.join(separator: ", ")}\n"
      } else if key in ticket.keys and key != "blocked_by" {
        let value = ticket.values.get(key)?
        yield f"- **{LABELS[index]}:** {value}\n"
      }
    }
  }
  Ok(f"### {ticket.id} · {priority} · {title}\n\n" + fields.join(separator: ""))
}

proc line_error(id: Str, line: Int, message: Str) -> Error {
  TodoError.Invalid(f"{id}: line {line}: {message}")
}

proc parse_ticket(heading: Str, body: Str, line: Int, prefix: Str, next_number: Str, seen: Set[Str], syntax: Syntax) -> Result[Ticket, Error] {
  let heading_parts = syntax.heading.captures(heading)
  let id = heading_parts[1]
  let lines = body.split("\n")
  let field_pattern = syntax.field
  let field_start = syntax.field_start
  var fields: List[Field] = []
  var keys = ["priority", "title"]
  var values: Map[Str] = {priority: heading_parts[2], title: heading_parts[3]}
  for index in range(0, lines.len() - 1) {
    let parts = field_pattern.captures(lines[index])
    if parts.is_empty() { continue }
    let label = parts[1]
    let key = KEYS[[position for position in range(0, LABELS.len()) if LABELS[position] == label][0]]
    return Err(TodoError.Invalid(f"{id}: duplicate {key}")) when key in keys
    fields = fields + [Field(label: label, key: key, value: parts[2], line: index, raw: lines[index] + "\n")]
    keys = keys + [key]
    values = values.set(key, parts[2])
  }
  return Err(line_error(id, line, "expected a blank line after the heading")) when lines[0] != ""
  var index = 1
  while index < lines.len() and lines[index].starts_with("- **") {
    let current = lines[index]
    let parts = field_start.captures(current)
    let name = if parts.is_empty() { [char for char in current.split("") |> take(40)].join(separator: "") } else { parts[1] }
    if !(name in LABELS) or !current.starts_with(f"- **{name}:**") {
      return Err(line_error(id, line + index, f"unknown field \"{name}\""))
    }
    return Err(line_error(id, line + index, f"expected \"- **{name}:** value\"")) when !field_pattern.matches(current)
    index = index + 1
  }
  let present = [field.label for field in fields if field.line < index]
  for position in range(1, index) {
    for found in field_start.find(lines[position]) {
      if found.start == 0 { continue }
      let label = field_start.captures(found.text)[1]
      if label in LABELS and !(label in ["Acceptance", "Design", "Blocked by"]) and !(label in present) {
        return Err(line_error(id, line + position, f"field \"{label}\" must start its own line"))
      }
    }
  }
  for position in range(index, lines.len()) {
    let parts = field_pattern.captures(lines[position])
    if !parts.is_empty() {
      return Err(line_error(id, line + position, f"field \"{parts[1]}\" outside the field block"))
    }
  }
  return Err(TodoError.Invalid(f"{id}: duplicate ID or wrong prefix")) when id in seen or !id.starts_with(prefix + "-")
  return Err(TodoError.Invalid(f"{id}: Next must exceed all ticket IDs")) when !below(number(id), next_number)
  if ![key for key in REQUIRED if !(key in keys)].is_empty() or !((values.get("effort") ?? "") in EFFORTS) {
    return Err(TodoError.Invalid(f"{id}: missing fields or invalid effort"))
  }
  let blockers = if "blocked_by" in keys {
    blockers_from(values.get("blocked_by")?) ?? { |failure| return Err(TodoError.Invalid(f"{id}: Blocked by: {failure.message}")) }
  } else { [] }
  let fields_text = "\n" + [field.raw for field in fields].join(separator: "")
  return Err(TodoError.Invalid(f"{id}: malformed ticket fields")) when !body.starts_with(fields_text)
  Ok(Ticket(id: id, values: values, keys: keys, blockers: blockers, raw: heading + fields_text,
            gap: body.byte_slice(fields_text.byte_len())))
}

## Validate a backlog while retaining ticket text and gaps.
export proc parse(text: Str, offset: Int = 0) -> Result[Backlog, Error] {
  let header = header_pattern()?.captures(text)
  return Err(TodoError.Invalid("expected Prefix and Next header")) when header.is_empty()
  let next_number = header[2]
  let syntax = Syntax(heading: ticket_pattern()?,
                      field: regex.compile("^- \\*\\*(" + LABELS.join(separator: "|") + "):\\*\\* (.+)\\z")?,
                      field_start: regex.compile("- \\*\\*([^*]+?):\\*\\*")?)
  let headings = syntax.heading.find(text)
  var tickets: List[Ticket] = []
  var seen: Set[Str] = set.empty()
  var line = offset + 1
  var previous_end = 0
  for index in range(0, headings.len()) {
    let heading = headings[index]
    let end = if index + 1 < headings.len() { headings[index + 1].start } else { text.byte_len() }
    line = line + text.byte_slice(previous_end, heading.end - previous_end).split("\n").len() - 1
    previous_end = heading.end
    let body = text.byte_slice(heading.end, end - heading.end)
    let ticket = parse_ticket(heading.text, body, line, header[1], next_number, seen, syntax)?
    tickets = tickets + [ticket]
    seen = seen.add(ticket.id)
  }
  let head_end = if headings.is_empty() { text.byte_len() } else { headings[0].start }
  let head = text.byte_slice(0, head_end)
  let stray = regex.compile("(?m)^### ")?
  if stray.matches(head) or ![ticket for ticket in tickets if stray.matches(ticket.gap)].is_empty() {
    return Err(TodoError.Invalid("malformed ticket heading"))
  }
  Ok(Backlog(prefix: header[1], next: next_number, head: head, tickets: tickets))
}

## Validate only the requested ticket and retain its original line numbers.
export proc lookup(location: Path, text: Str, id: Str) -> Result[Ticket?, Error] {
  let pattern = ticket_pattern()?
  let matches = [entry for entry in pattern.find(text) if pattern.captures(entry.text)[1] == id]
  return Ok(null) when matches.is_empty()
  return Err(TodoError.Invalid(f"{location}: {id}: duplicate ID")) when matches.len() > 1
  let header = header_pattern()?.captures(text)
  return Err(TodoError.Invalid(f"{location}: expected Prefix and Next header")) when header.is_empty()
  let heading = matches[0]
  let suffix = text.byte_slice(heading.end)
  let following = regex.compile("(?m)^### ")?.find(suffix)
  let end = if following.is_empty() { text.byte_len() } else { heading.end + following[0].start }
  let start = header[0] + "\n"
  let offset = text.byte_slice(0, heading.start).split("\n").len() - start.split("\n").len()
  let parsed = parse(start + text.byte_slice(heading.start, end - heading.start), offset) ?? { |failure|
    return Err(TodoError.Invalid(f"{location}: {failure.message}"))
  }
  Ok(parsed.tickets[0])
}
