##! Serialize CLI output with the established JSON ordering and escaping.

use backlog
use sync_json_text

## A JSON object member with an encoded value.
export type Member = {name: Str, encoded: Str}

proc padding(width: Int) -> Str {
  [" " for index in range(0, width)].join(separator: "")
}

## Encode a JSON string using ASCII escapes.
export proc quote(value: Str) -> Result[Str, Error] {
  sync_json_text.render_flat(sync_json_text.string(value), true)
}

## Render an ordered array at the given indentation.
export proc array(items: List[Str], indent: Int) -> Str {
  if items.is_empty() { return "[]" }
  let pad = padding(indent + 2)
  "[\n" + pad + items.join(separator: ",\n" + pad) + "\n" + padding(indent) + "]"
}

## Render an object in member order at the given indentation.
export proc object(items: List[Member], indent: Int) -> Str {
  if items.is_empty() { return "{}" }
  let pad = padding(indent + 2)
  let fields = [f"\"{item.name}\": {item.encoded}" for item in items]
  "{\n" + pad + fields.join(separator: ",\n" + pad) + "\n" + padding(indent) + "}"
}

## Encode a string-valued member.
export proc member(name: Str, value: Str) -> Result[Member, Error] {
  Ok(Member(name: name, encoded: quote(value)?))
}

## Project selected ticket fields in the requested order.
export proc fields(ticket: backlog.Ticket, keys: List[Str], indent: Int) -> Result[List[Member], Error] {
  let items = collect {
    for key in keys {
      if key == "blocked_by" {
        let encoded = [quote(blocker)? for blocker in ticket.blockers]
        yield Member(name: key, encoded: array(encoded, indent + 2))
      } else {
        let value = if key == "id" { ticket.id } else { ticket.values.get(key)? }
        yield member(key, value)?
      }
    }
  }
  Ok(items)
}

## Render a full ticket as JSON.
export proc ticket(ticket: backlog.Ticket) -> Result[Str, Error] {
  Ok(object(fields(ticket, ["id"] + ticket.keys, 0)?, 0))
}

## Render the compact check result.
export proc check(errors: List[Str]) -> Result[Str, Error] {
  let ok = if errors.is_empty() { "true" } else { "false" }
  let entries = [quote(message)? for message in errors]
  Ok("{\"ok\": " + ok + ", \"errors\": [" + entries.join(separator: ", ") + "]}")
}

## Render a compact listing as pretty JSON.
export proc list_tickets(prefix: Str, next_number: Str, tickets: List[backlog.Ticket]) -> Result[Str, Error] {
  let keys = ["id", "priority", "title", "area", "effort"]
  let rows = [object(fields(ticket, keys, 4)?, 4) for ticket in tickets]
  Ok(object([member("prefix", prefix)?, Member(name: "next", encoded: next_number),
             Member(name: "tickets", encoded: array(rows, 2))], 0))
}
