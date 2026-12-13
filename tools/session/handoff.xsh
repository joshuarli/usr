##! Render a normalized session as the redacted Markdown handoff draft and write it privately.

use transcript

const EXCERPT_LIMIT = 1600
const PRIVATE_FILE = 384
const PRIVATE_DIRECTORY = 448

const BEARER = rx"(?i)\b(bearer\s+)[A-Za-z0-9._~+/=-]+"
const TOKEN = rx"\b(?:sk|pk|ghp|gho|ghu|ghs|ghr|xox[abp])[-_][A-Za-z0-9_-]{12,}\b"
const ACCESS_KEY = rx"\bAKIA[0-9A-Z]{16}\b"
const ASSIGNMENT = rx"(?i)\b(password|passwd|secret|token|api[_-]?key)\s*[:=]\s*\S+"

proc redact(value: Str) -> Str {
  let bearer = BEARER.replace(value, with: "$1[redacted]")
  let token = TOKEN.replace(bearer, with: "[redacted]")
  let access = ACCESS_KEY.replace(token, with: "[redacted]")
  ASSIGNMENT.replace(access, with: "$1[redacted]")
}

proc excerpt(value: Str) -> Str {
  let text = redact(value).trim()
  if text.count_chars() <= EXCERPT_LIMIT { return text }
  text[0..EXCERPT_LIMIT] + "\n[truncated]"
}

proc indented(value: Str) -> Str {
  excerpt(value).replace("\n", with: "\n  ")
}

proc last(events: List[transcript.Event], count: Int) -> List[transcript.Event] {
  if events.len() <= count { events } else { events[events.len() - count..events.len()] }
}

proc is_message(item: transcript.Event, role: Str) -> Bool {
  item.role == role and item.kind == transcript.Message
}

proc extent_text(extent: List[transcript.Member]) -> Str {
  let ordered = extent |> sort-by { |member| member.name }
  "{" + [f"\"{member.name}\": {member.encoded}" for member in ordered].join(separator: ", ") + "}"
}

## The Markdown draft for a session; source claims are labelled and no workspace check is implied.
export proc render(session: transcript.Transcript) -> Result[Str, Error] {
  let users = last([item for item in session.events if is_message(item, "user")], 3)
  let assistants = last([item for item in session.events if is_message(item, "assistant")], 3)
  let tools = last([item for item in session.events if item.kind == transcript.ToolCall], 8)
  let results = last([item for item in session.events if item.kind == transcript.ToolResult], 8)
  let harness = transcript.harness_name(session.harness)
  let relation = match session.relation {
    transcript.Root => "root"
    transcript.Child => "child"
    transcript.Subagent => "subagent"
  }
  var lines = [f"# Session handoff: {harness} {session.id}", "",
               "Generated from a local transcript. Source claims are not verification; reconcile the workspace before acting.",
               "", "## Goal and authority", ""]
  if users.is_empty() {
    lines = lines + ["- No user message was recorded."]
  } else {
    lines = lines + [f"- {indented(item.text)}" for item in users]
  }
  let place = if let workspace = session.workspace { if workspace != "" { f"- Workspace: `{workspace}`" } else { "- Workspace: unknown" } } else {
    "- Workspace: unknown"
  }
  let lineage = f"- Lineage: {relation}" + (if let parent = session.parent_id { if parent != "" { f" of `{parent}`" } else { "" } } else { "" })
  lines = lines + ["", "## Workspace", "", f"- Harness: `{harness}`", f"- Session: `{session.id}`",
                   f"- Transcript: `{session.transcript}`", place, lineage, f"- Extent: {extent_text(session.extent)}",
                   "- Unknowns: " + (if session.unknowns.is_empty() { "none" } else { session.unknowns.join(separator: "; ") }),
                   "", "## Decisions and evidence", ""]
  if assistants.is_empty() {
    lines = lines + ["- No assistant message was recorded."]
  } else {
    lines = lines + ["Source assistant messages, in order:", ""] + [f"- {indented(item.text)}" for item in assistants]
  }
  if !tools.is_empty() {
    lines = lines + ["", "Source tool calls, in order:", ""]
    for item in tools {
      let where = if item.script { " (inside a script)" } else { "" }
      lines = lines + [f"- `{item.tool ?? "unknown"}`{where}: {indented(item.text)}"]
    }
  }
  if !results.is_empty() {
    lines = lines + ["", "Source tool results, in order:", ""]
    for item in results {
      let status = (item.status ?? "reported") + (if item.script { " (inside a script)" } else { "" })
      lines = lines + [f"- {status}: {indented(item.text)}"]
    }
  }
  lines = lines + ["", "## Verified progress", "",
                   "No current-workspace check was run by this export. Verify the claims above with `git status`, the referenced files, and the relevant tests before continuing.",
                   "", "## Next action", ""]
  if assistants.is_empty() {
    lines = lines + ["No next action was recorded; recover it from the latest user message."]
  } else {
    lines = lines + [indented(assistants[assistants.len() - 1].text)]
  }
  Ok(lines.join(separator: "\n").trim() + "\n")
}

## Create a new private file holding the text, refusing to replace an existing path.
export proc write_private(destination: Path, text: Str) -> Result[Unit, Error] {
  if destination.exists() ?? false {
    return Err(transcript.SessionError.Failed(f"refusing to overwrite {destination.display()}"))
  }
  let parent = destination.dirname()
  let created = !(parent.exists() ?? false)
  match write_new(destination, parent, created, text) {
    Ok(_) => Ok()
    Err(error) => Err(transcript.SessionError.Failed(f"cannot write {destination.display()}: {error.message}"))
  }
}

proc write_new(destination: Path, parent: Path, created: Bool, text: Str) -> Result[Unit, Error] {
  if created {
    parent.mkdir(true)?
    parent.chmod(PRIVATE_DIRECTORY)?
  }
  let staged = fs.temp_sibling(destination)?
  defer { if staged.exists() ?? false { staged.remove()? } }
  staged.write(text, PRIVATE_FILE)?
  fs.fsync(staged)?
  fs.rename_noreplace(staged, destination)
}
