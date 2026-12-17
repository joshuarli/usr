##! Durable agent mail store operations, recovery and snapshots.

use mail_lib
use mail_json

## An empty mutable map of string keys to dynamic values.
export proc empty_map() -> Map[Any] {
  var table: Map[Any] = {}
  table
}

proc roster_from_value(value: Any) -> Result[Map[Str, Float], Error] {
  var roster: Map[Str, Float] = {}
  if value == null {
    return Ok(roster)
  }
  let table = match mail_lib.as_map(value) {
    Ok(found) => found
    Err(failure) => { return Err(failure) }
  }
  for key in table.keys() {
    let name = match mail_lib.as_string(key, "roster key") {
      Ok(text) => text
      Err(failure) => { return Err(failure) }
    }
    let raw = match table.get(key) {
      Ok(found) => found
      Err(_) => { return Err(mail_lib.MailError.MissingKey("'roster'")) }
    }
    if raw is Float {
      roster[name] = match raw.require(Float) {
        Ok(number) => number
        Err(_) => { return Err(mail_lib.MailError.TypeMismatch("roster timestamp")) }
      }
    } else if raw is Int {
      roster[name] = match raw.require(Int) {
        Ok(number) => number.float()
        Err(_) => { return Err(mail_lib.MailError.TypeMismatch("roster timestamp")) }
      }
    } else {
      return Err(mail_lib.MailError.TypeMismatch("roster timestamp"))
    }
  }
  Ok(roster)
}

proc roster_value(roster: Map[Str, Float]) -> Map[Any] {
  var table: Map[Any] = {}
  for key in roster.keys() {
    match roster.get(key) {
      Ok(value) => { table[key] = value }
      Err(_) => {}
    }
  }
  table
}

proc mailbox_path(root: Path, address: Str) -> Result[Path, Error] {
  let normalized = mail_lib.validate_identity(address)?
  let parts = normalized.split("/")
  Ok(root / "mailboxes" / parts[0] / parts[1])
}

proc store_read_bytes(store: mail_lib.Store, path: Path, use_snapshots: Bool) -> Result[Bytes?, Error] {
  if use_snapshots {
    if let snapshots = store.snapshots {
      let key = path.display()
      if key in snapshots {
        match snapshots.get(key) {
          Ok(value) => { return Ok(value) }
          Err(_) => {}
        }
      }
      return Ok(null)
    }
  }
  if !path_exists(path)? {
    return Ok(null)
  }
  Ok(path.read_bytes()?)
}

proc path_exists(path: Path) -> Result[Bool, Error] {
  match path.exists() {
    Ok(found) => Ok(found)
    Err(_) => Ok(false)
  }
}

proc store_read_json(store: mail_lib.Store, path: Path, default: Any, use_snapshots: Bool) -> Result[Any, Error] {
  let data = store_read_bytes(store, path, use_snapshots)?
  if data == null {
    return Ok(default)
  }
  let packed = data ?? bytes.from_text("")
  let text = packed.utf8()?
  mail_lib.decode_json_text(text)
}

proc store_messages(store: mail_lib.Store, address: Str, use_snapshots: Bool) -> Result[List[Any], Error] {
  let mailbox = mailbox_path(store.root, address)?
  let path = mailbox / "messages.jsonl"
  let data = store_read_bytes(store, path, use_snapshots)?
  if data == null {
    return Ok([])
  }
  let packed = data ?? bytes.from_text("")
  if packed.len() == 0 {
    return Ok([])
  }
  let text = packed.utf8()?
  let lines = text.split("\n")
  var messages: List[Any] = []
  var index = 0
  while index < lines.len() {
    let line = lines[index]
    if line == "" and index == lines.len() - 1 {
      break
    }
    let parsed = mail_lib.decode_json_text(line)?
    messages = messages.push(parsed)
    index += 1
  }
  Ok(messages)
}

proc store_append_message(root: Path, address: Str, message: Map[Any], delay_ms: Int) -> Result[Map[Any], Error] {
  let mailbox = mailbox_path(root, address)?
  let path = mailbox / "messages.jsonl"
  mail_lib.private_dir(mailbox)?
  var existing: List[Any] = []
  if path_exists(path)? {
    let data = path.read_bytes()?
    let text = data.utf8()?
    let lines = text.split("\n")
    var index = 0
    while index < lines.len() {
      let line = lines[index]
      if line == "" and index == lines.len() - 1 {
        break
      }
      existing = existing.push(mail_lib.decode_json_text(line)?)
      index += 1
    }
  }
  let sequence = existing.len() + 1
  var updated = message
  updated["sequence"] = sequence
  let previous = if path_exists(path)? { path.read_bytes()? } else { bytes.from_text("") }
  let line = mail_json.compact(updated)? + "\n"
  let payload = bytes.concat([previous, bytes.from_text(line)])
  mail_lib.atomic_write(path, payload, delay_ms)?
  Ok(updated)
}

proc store_write_json(path: Path, value: Any, delay_ms: Int) -> Result[Unit, Error] {
  let text = mail_json.compact(value)?
  mail_lib.atomic_write(path, bytes.from_text(text), delay_ms)?
  Ok()
}

## Recover a pending ask transaction into its mailbox and ask table.
export proc store_recover(root: Path, delay_ms: Int = 0) -> Result[Unit, Error] {
  let path = root / "transaction.json"
  let transaction_raw = mail_lib.read_json_file(path, null)?
  if transaction_raw == null {
    return Ok()
  }
  let transaction = mail_lib.as_map(transaction_raw)?
  let id_value = mail_lib.required_field(transaction, "id")?
  let ask_id = mail_lib.as_string(id_value, "id")?
  let message_raw = mail_lib.required_field(transaction, "message")?
  if message_raw != null {
    let message = mail_lib.as_map(message_raw)?
    let to = mail_lib.string_field(message, "to")?
    let message_id = mail_lib.string_field(message, "id")?
    let existing = store_messages_disk(root, to)?
    var found = false
    for item in existing {
      let table = mail_lib.as_map(item)?
      let item_id = mail_lib.string_field(table, "id")?
      if item_id == message_id {
        found = true
      }
    }
    if !found {
      let _ = store_append_message(root, to, message, delay_ms)?
    }
  }
  let asks_path = root / "asks.json"
  let asks_raw = mail_lib.read_json_file(asks_path, empty_map())?
  let asks_original = mail_lib.as_map(asks_raw)?
  var asks = asks_original
  let ask = mail_lib.required_field(transaction, "ask")?
  asks[ask_id] = ask
  store_write_json(asks_path, asks, delay_ms)?
  path.remove()?
  fs.sync_path(root)?
  Ok()
}

proc store_messages_disk(root: Path, address: Str) -> Result[List[Any], Error] {
  let mailbox = mailbox_path(root, address)?
  let path = mailbox / "messages.jsonl"
  if !path_exists(path)? {
    return Ok([])
  }
  let data = path.read_bytes()?
  if data.len() == 0 {
    return Ok([])
  }
  let text = data.utf8()?
  let lines = text.split("\n")
  var messages: List[Any] = []
  var index = 0
  while index < lines.len() {
    let line = lines[index]
    if line == "" and index == lines.len() - 1 {
      break
    }
    messages = messages.push(mail_lib.decode_json_text(line)?)
    index += 1
  }
  Ok(messages)
}

proc commit_ask(root: Path, ask_id: Str, ask: Map[Any], message: Map[Any]?, delay_ms: Int) -> Result[Any, Error] {
  var transaction: Map[Any] = {}
  transaction["id"] = ask_id
  transaction["ask"] = ask
  transaction["message"] = if message != null { message } else { null }
  store_write_json(root / "transaction.json", transaction, delay_ms)?
  store_recover(root, delay_ms)?
  match message {
    null => Ok(null)
    value => Ok(value)
  }
}

proc read_aliases(store: mail_lib.Store, use_snapshots: Bool) -> Result[Map[Any], Error] {
  let raw = store_read_json(store, store.root / "aliases.json", empty_map(), use_snapshots)?
  mail_lib.as_map(raw)
}

proc resolve_address(store: mail_lib.Store, address: Str, use_snapshots: Bool) -> Result[Str, Error] {
  let normalized = mail_lib.validate_identity(address)?
  let parts = normalized.split("/")
  let host = parts[0]
  let session = parts[1]
  let aliases = read_aliases(store, use_snapshots)?
  if !(host in aliases) {
    return Ok(host + "/" + session)
  }
  let host_value = match aliases.get(host) {
    Ok(value) => value
    Err(_) => { return Ok(host + "/" + session) }
  }
  let host_aliases = mail_lib.as_map(host_value)?
  if !(session in host_aliases) {
    return Ok(host + "/" + session)
  }
  let mapped = match host_aliases.get(session) {
    Ok(value) => value
    Err(_) => { return Ok(host + "/" + session) }
  }
  let resolved = mail_lib.as_string(mapped, "alias")?
  Ok(host + "/" + resolved)
}

proc new_message(actor: Str, recipient: Str, kind: Str, text: Str) -> Result[Map[Any], Error] {
  var message: Map[Any] = {}
  message["id"] = mail_lib.random_uuid_hex()?
  message["from"] = actor
  message["to"] = recipient
  message["type"] = kind
  message["text"] = text
  message["time"] = mail_lib.current_seconds()
  Ok(message)
}

proc copy_map(source: Map[Any]) -> Map[Any] {
  var copy: Map[Any] = {}
  for key in source.keys() {
    match source.get(key) {
      Ok(value) => { copy[key] = value }
      Err(_) => {}
    }
  }
  copy
}

## Handle one store operation in the given snapshot or disk view.
export proc store_handle(store: mail_lib.Store, host: Str, data: Map[Any], use_snapshots: Bool, delay_ms: Int = 0) -> Result[mail_lib.Outcome, Error] {
  let identity_raw = mail_lib.required_field(data, "identity")?
  let identity_text = mail_lib.as_string(identity_raw, "identity")?
  let actor = mail_lib.validate_identity(identity_text)?
  let actor_parts = actor.split("/")
  if actor_parts[0] != host {
    return Err(mail_lib.MailError.Access("identity belongs to another host"))
  }
  let op_raw = mail_lib.required_field(data, "op")?
  let op = if op_raw is Str { match op_raw.require(Str) { Ok(text) => text, Err(_) => "" } } else { "" }
  var roster = copy_float_roster(store.roster)
  roster[actor] = mail_lib.current_seconds()
  let asks_raw = store_read_json(store, store.root / "asks.json", empty_map(), use_snapshots)?
  let asks_original = mail_lib.as_map(asks_raw)?
  if op == "whoami" {
    var result: Map[Any] = {}
    result["identity"] = actor
    return Ok(mail_lib.Outcome(result: result, roster: roster))
  }
  if op == "list" {
    let threshold = mail_lib.current_seconds() - 86400.0
    var result: List[Any] = []
    for key in roster.keys() {
      let seen = match roster.get(key) {
        Ok(value) => value
        Err(_) => 0.0
      }
      if seen >= threshold {
        var row: Map[Any] = {}
        row["identity"] = key
        row["last_seen"] = seen
        result = result.push(row)
      }
    }
    return Ok(mail_lib.Outcome(result: result, roster: roster))
  }
  if op == "name" {
    let alias_raw = mail_lib.required_field(data, "alias")?
    let alias_text = mail_lib.as_string(alias_raw, "alias")?
    let alias = mail_lib.validate_name(alias_text)?
    let aliases = read_aliases(store, use_snapshots)?
    var host_aliases: Map[Any] = {}
    if host in aliases {
      let existing = match aliases.get(host) {
        Ok(value) => value
        Err(_) => empty_map()
      }
      host_aliases = mail_lib.as_map(existing)?
    }
    let session = actor_parts[1]
    if alias in host_aliases {
      let mapped = match host_aliases.get(alias) {
        Ok(value) => value
        Err(_) => null
      }
      let mapped_text = mail_lib.as_string(mapped, "alias")?
      if mapped_text != session {
        return Err(mail_lib.MailError.Invalid("alias already in use"))
      }
    }
    if alias != session {
      let mailbox_dir = match mailbox_path(store.root, host + "/" + alias) {
        Ok(path) => path
        Err(_) => store.root
      }
      let exists = path_exists(mailbox_dir)?
      if exists or host + "/" + alias in roster {
        return Err(mail_lib.MailError.Invalid("alias conflicts with an identity"))
      }
    }
    host_aliases[alias] = session
    var aliases_updated = aliases
    aliases_updated[host] = host_aliases
    store_write_json(store.root / "aliases.json", aliases_updated, delay_ms)?
    var result: Map[Any] = {}
    result["identity"] = actor
    result["alias"] = host + "/" + alias
    return Ok(mail_lib.Outcome(result: result, roster: roster))
  }
  if op == "send" or op == "ask" {
    let to_raw = mail_lib.required_field(data, "to")?
    let to_text = mail_lib.as_string(to_raw, "to")?
    let recipient = resolve_address(store, to_text, use_snapshots)?
    let text_raw = mail_lib.required_field(data, "text")?
    if !(text_raw is Str) {
      return Err(mail_lib.MailError.Invalid("text is required"))
    }
    let text = match text_raw.require(Str) {
      Ok(value) => value
      Err(_) => ""
    }
    if text.is_empty() {
      return Err(mail_lib.MailError.Invalid("text is required"))
    }
    let message = new_message(actor, recipient, op, text)?
    if op == "ask" {
      var ask: Map[Any] = {}
      ask["from"] = actor
      ask["to"] = recipient
      ask["text"] = text
      ask["status"] = "open"
      let message_id = mail_lib.string_field(message, "id")?
      let result = commit_ask(store.root, message_id, ask, message, delay_ms)?
      return Ok(mail_lib.Outcome(result: result, roster: roster))
    }
    let stored = store_append_message(store.root, recipient, message, delay_ms)?
    return Ok(mail_lib.Outcome(result: stored, roster: roster))
  }
  if op == "reply" or op == "cancel" {
    let id_raw = mail_lib.required_field(data, "id")?
    var ask_id = ""
    var have_id = false
    if id_raw is Str {
      ask_id = match id_raw.require(Str) {
        Ok(value) => value
        Err(_) => ""
      }
      have_id = true
    }
    var ask: Map[Any] = {}
    if !have_id or !(ask_id in asks_original) {
      return Err(mail_lib.MailError.Invalid("ask is missing or closed"))
    }
    let ask_raw = match asks_original.get(ask_id) {
      Ok(value) => value
      Err(_) => null
    }
    ask = mail_lib.as_map(ask_raw)?
    let status_raw = mail_lib.required_field(ask, "status")?
    let status = mail_lib.as_string(status_raw, "status")?
    if status != "open" {
      return Err(mail_lib.MailError.Invalid("ask is missing or closed"))
    }
    let expected_key = if op == "reply" { "to" } else { "from" }
    let owner_raw = mail_lib.required_field(ask, expected_key)?
    let owner = mail_lib.as_string(owner_raw, "owner")?
    if actor != owner {
      return Err(mail_lib.MailError.Access("not authorized for ask"))
    }
    var result: Map[Any] = {}
    var transaction_message: Map[Any]? = null
    if op == "reply" {
      let text_raw = mail_lib.required_field(data, "text")?
      if !(text_raw is Str) {
        return Err(mail_lib.MailError.Invalid("text is required"))
      }
      let text = match text_raw.require(Str) {
        Ok(value) => value
        Err(_) => ""
      }
      if text.is_empty() {
        return Err(mail_lib.MailError.Invalid("text is required"))
      }
      let from_raw = mail_lib.required_field(ask, "from")?
      let asker = mail_lib.as_string(from_raw, "from")?
      result["id"] = mail_lib.random_uuid_hex()?
      result["from"] = actor
      result["to"] = asker
      result["type"] = "reply"
      result["reply_to"] = ask_id
      result["text"] = text
      result["time"] = mail_lib.current_seconds()
      transaction_message = result
    } else {
      result["id"] = ask_id
      result["status"] = "cancelled"
    }
    var updated_ask = copy_map(ask)
    updated_ask["status"] = if op == "reply" { "replied" } else { "cancelled" }
    let _ = commit_ask(store.root, ask_id, updated_ask, transaction_message, delay_ms)?
    return Ok(mail_lib.Outcome(result: result, roster: roster))
  }
  if op == "open_asks" {
    var result: List[Any] = []
    for key in asks_original.keys() {
      let ask = mail_lib.as_map(asks_original.get(key)?)?
      let to = mail_lib.string_field(ask, "to")?
      let status = mail_lib.string_field(ask, "status")?
      if to == actor and status == "open" {
        var row = copy_map(ask)
        row["id"] = mail_lib.as_string(key, "ask id")?
        result = result.push(row)
      }
    }
    return Ok(mail_lib.Outcome(result: result, roster: roster))
  }
  if op == "pending" {
    let mailbox = match mailbox_path(store.root, actor) {
      Ok(path) => path
      Err(failure) => { return Err(failure) }
    }
    let cursor_raw = store_read_json(store, mailbox / "cursor.json", 0, use_snapshots)?
    let after_raw = if mail_lib.has_field(data, "after") {
      let value = mail_lib.required_field(data, "after")?
      value
    } else {
      cursor_raw
    }
    if !(after_raw is Int) {
      return Err(mail_lib.MailError.Invalid("invalid cursor"))
    }
    let after = match after_raw.require(Int) {
      Ok(value) => value
      Err(_) => { return Err(mail_lib.MailError.Invalid("invalid cursor")) }
    }
    if after < 0 {
      return Err(mail_lib.MailError.Invalid("invalid cursor"))
    }
    let all = store_messages(store, actor, use_snapshots)?
    var result: List[Any] = []
    var last_sequence = after
    for item in all {
      let message = mail_lib.as_map(item)?
      let sequence_raw = mail_lib.required_field(message, "sequence")?
      let sequence = mail_lib.as_int(sequence_raw, "sequence")?
      if sequence > after {
        result = result.push(item)
        last_sequence = sequence
      }
    }
    let ack = mail_lib.python_truthy(mail_lib.field_or(data, "ack", null))
    if ack and result.len() > 0 {
      if !(cursor_raw is Int) {
        return Err(mail_lib.MailError.TypeMismatch("cursor must be an integer"))
      }
      let cursor = match cursor_raw.require(Int) {
        Ok(value) => value
        Err(_) => 0
      }
      let next = if last_sequence > cursor { last_sequence } else { cursor }
      store_write_json(mailbox / "cursor.json", next, delay_ms)?
    }
    return Ok(mail_lib.Outcome(result: result, roster: roster))
  }
  Err(mail_lib.MailError.Invalid("unknown operation"))
}

proc copy_float_roster(source: Map[Str, Float]) -> Map[Str, Float] {
  var copy: Map[Str, Float] = {}
  for key in source.keys() {
    match source.get(key) {
      Ok(value) => { copy[key] = value }
      Err(_) => {}
    }
  }
  copy
}

proc store_read_impl(store: mail_lib.Store, host: Str, data: Map[Any], unstable_before: Int) -> Result[mail_lib.Outcome, Error] {
  var unstable = unstable_before
  var attempt = 0
  while attempt < 8 {
    let generation = store.generation
    let outcome = store_handle(store, host, data, true, 0)?
    if unstable > 0 {
      unstable -= 1
    } else if generation == store.generation {
      return Ok(outcome)
    }
    attempt += 1
  }
  Err(mail_lib.MailError.Conflict("store is changing; retry the read"))
}

## Read one operation from the stable snapshot view, retrying while the store changes.
export proc store_read(store: mail_lib.Store, host: Str, data: Map[Any]) -> Result[mail_lib.Outcome, Error] {
  store_read_impl(store, host, data, 0)
}

## Read with a set number of simulated successful commits before a stable view.
export proc store_read_churn(store: mail_lib.Store, host: Str, data: Map[Any], unstable_before: Int) -> Result[mail_lib.Outcome, Error] {
  store_read_impl(store, host, data, unstable_before)
}

proc roster_parse(value: Any) -> Result[Map[Str, Float], Error] {
  roster_from_value(value)
}

## Capture all regular files under root as the pre-write read view.
export proc store_snapshot(root: Path) -> Result[Map[Str, Bytes], Error] {
  var snapshots: Map[Str, Bytes] = {}
  let walker = fs.walk(root, gitignore: false, stat: true, hidden: true)?
  for entry in walker {
    if entry.kind == "file" {
      snapshots[entry.path.display()] = entry.path.read_bytes()?
    }
  }
  Ok(snapshots)
}

## Initialize a store, creating its private root and recovering any transaction.
export proc store_open(root: Path) -> Result[mail_lib.Store, Error] {
  mail_lib.private_dir(root)?
  let roster_raw = mail_lib.read_json_file(root / "roster.json", empty_map())?
  let roster = roster_from_value(roster_raw)?
  let lock = mail_lib.lock_exclusive(root / "lock")?
  defer { let _ = fs.unlock(lock) }
  store_recover(root, 0)?
  Ok(mail_lib.Store(root: root, roster: roster, roster_saved: null, generation: 0, snapshots: null))
}

## Update a store record's roster in place after a read.
export proc store_with_roster(store: mail_lib.Store, roster: Map[Str, Float]) -> mail_lib.Store {
  mail_lib.Store(root: store.root, roster: roster, roster_saved: store.roster_saved, generation: store.generation, snapshots: store.snapshots)
}

## Serialize a roster for the worker request.
export proc roster_to_value(roster: Map[Str, Float]) -> Map[Any] {
  roster_value(roster)
}

## Parse a roster passed to the worker.
export proc roster_from_json_value(value: Any) -> Result[Map[Str, Float], Error] {
  roster_parse(value)
}

## The classified result of one worker write operation.
export type WriteOutcome = {ok: Bool, result: Any, error_kind: Str, error_message: Str, roster: Map[Str, Float], roster_saved: Bool}

proc classify_failure(failure: Error) -> Str {
  if failure is mail_lib.MailError.Access {
    return "access"
  }
  if failure is mail_lib.MailError.Conflict {
    return "conflict"
  }
  if failure is mail_lib.MailError.Invalid {
    return "invalid"
  }
  if failure is mail_lib.MailError.MissingKey {
    return "missing"
  }
  if failure is mail_lib.MailError.TypeMismatch {
    return "type"
  }
  "hostio"
}

proc update_actor_roster(roster_in: Map[Str, Float], host: Str, data: Map[Any]) -> Map[Str, Float] {
  let actor_value = mail_lib.field_or(data, "identity", null)
  if actor_value is Str {
    let actor_text = match actor_value.require(Str) {
      Ok(text) => text
      Err(_) => ""
    }
    match mail_lib.validate_identity(actor_text) {
      Ok(actor) => {
        if actor.split("/")[0] == host {
          var updated = copy_float_roster(roster_in)
          updated[actor] = mail_lib.current_seconds()
          return updated
        }
      }
      Err(_) => {}
    }
  }
  copy_float_roster(roster_in)
}

## Run one locked recoverable write and classify its failure for the hub process.
export proc store_write_outcome(root: Path, host: Str, data: Map[Any], roster_in: Map[Str, Float], roster_due: Bool, delay_ms: Int = 0) -> Result[WriteOutcome, Error] {
  let lock = match mail_lib.lock_exclusive(root / "lock") {
    Ok(held) => held
    Err(failure) => {
      return Ok(WriteOutcome(ok: false, result: null, error_kind: classify_failure(failure), error_message: f"{failure.message}", roster: copy_float_roster(roster_in), roster_saved: false))
    }
  }
  defer { let _ = fs.unlock(lock) }
  match store_recover(root, delay_ms) {
    Ok(_) => {}
    Err(failure) => {
      return Ok(WriteOutcome(ok: false, result: null, error_kind: classify_failure(failure), error_message: f"{failure.message}", roster: copy_float_roster(roster_in), roster_saved: false))
    }
  }
  let store = mail_lib.Store(root: root, roster: copy_float_roster(roster_in), roster_saved: null, generation: 0, snapshots: null)
  match store_handle(store, host, data, false, delay_ms) {
    Ok(outcome) => {
      var saved = false
      if roster_due {
        match store_write_json(root / "roster.json", roster_value(outcome.roster), delay_ms) {
          Ok(_) => { saved = true }
          Err(failure) => {
            return Ok(WriteOutcome(ok: false, result: null, error_kind: "hostio", error_message: f"{failure.message}", roster: outcome.roster, roster_saved: false))
          }
        }
      }
      Ok(WriteOutcome(ok: true, result: outcome.result, error_kind: "", error_message: "", roster: outcome.roster, roster_saved: saved))
    }
    Err(failure) => {
      let roster = update_actor_roster(roster_in, host, data)
      Ok(WriteOutcome(ok: false, result: null, error_kind: classify_failure(failure), error_message: f"{failure.message}", roster: roster, roster_saved: false))
    }
  }
}

## Merge two in-memory roster views, keeping the newest timestamp per identity.
export proc merge_rosters(left: Map[Str, Float], right: Map[Str, Float]) -> Map[Str, Float] {
  var merged = copy_float_roster(left)
  for key in right.keys() {
    let incoming = match right.get(key) {
      Ok(value) => value
      Err(_) => 0.0
    }
    var keep = true
    if key in merged {
      match merged.get(key) {
        Ok(existing) => {
          if existing >= incoming {
            keep = false
          }
        }
        Err(_) => {}
      }
    }
    if keep {
      merged[key] = incoming
    }
  }
  merged
}
