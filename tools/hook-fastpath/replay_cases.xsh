##! Case tables, fixture setup, output and state oracles, and single-case execution for the hook-fastpath replay.

use replay_common as rc

## The oracle rule applied to a hook's standard output.
export type Rule = {kind: Str, event: Str = "", prefix: Str = "", items: List[Str] = [], ascii: Bool = false, deny: Str = ""}

## A state assertion after one hook run.
export type StateRule = {kind: Str, session: Str = "", path: Str = "", names: List[Str] = [], fresh: Bool = false, minimum: Int = 0, changed: Bool = false, expected: Int = 0}

## One hook conformance case.
export type Case = {
  name: Str,
  component: Str,
  event: Str,
  output: Rule,
  exit_code: Int = 0,
  stderr_kind: Str = "empty",
  stderr_text: Str = "",
  files_kind: Str = "none",
  files_names: List[Str] = [],
  files_paths: List[Str] = [],
  files_session: Str = "",
  states: List[StateRule] = [],
  requests: Int? = null,
  available: Int? = null,
  env: Map[Str] = {},
  mailbox: Str = "none",
  session: Str = "",
  fallback: Bool = false,
  native_only: Bool = false,
  wrap: Str = "none",
  env_mode: Str = "normal",
  payload_kind: Str = "event",
  payload_event: Str = "",
  payload_fields: Any = null,
  payload_arg: Str = "",
  payload_raw: Bytes = b"",
}

type ModeCheck = {path: Str, mode: Int}

## A command mutation applied to one component by the oracle's negative tests.
export type Mutation = {component: Str, mode: Str, text: Str = ""}

const CONFIG = ".config/agent-mail/host.json"
const CORRUPT = b"\x7fELF\x02\x01\x01\x00truncated"
const STALE_LINE = b"\n# changed after the usr-hook release\n"
## Disk notice prefix.
export const DISK_PREFIX = "System disk pressure: "
## Disk notice availability text.
export const DISK_NEEDLE = "15.99 GiB available"
const STANDARDS_PREFIX = "Coding standards now apply to this session's edits: "
const UNICODE_TEXT = "héllo ✓ 😀 日本語"
const ESCAPES_TEXT = "quote \" backslash \\ tab \t bell \u{7} del \u{7f}\nsecond line"
const PATCH_UPDATE = "*** Begin Patch\n*** Update File: run.sh\n@@\n-echo hi\n+echo bye\n*** End Patch\n"
const PATCH_MULTI = "*** Begin Patch\n*** Add File: new.rs\n+fn main() {}\n*** Update File: run.sh\n@@\n-echo hi\n+echo bye\n*** End Patch\n"
const MAIL_MESSAGE = "send from fixture/sender ["

## Builds a silent output rule.
export proc silent_rule() -> Rule { Rule(kind: "silent") }
## Builds an additional-context output rule.
export proc context_rule(event: Str, needles: List[Str], prefix: Str = "") -> Rule { Rule(kind: "context", event: event, prefix: prefix, items: needles) }
## Builds a coding-standards notice output rule.
export proc standards_rule(event: Str, names: List[Str]) -> Rule { Rule(kind: "standards", event: event, items: names) }
proc standards_for_rule(event: Str, pairs: List[Str]) -> Rule { Rule(kind: "standards_for", event: event, items: pairs) }
proc blocked_rule(prefix: Str, needles: List[Str], ascii: Bool = false) -> Rule { Rule(kind: "blocked", prefix: prefix, items: needles, ascii: ascii) }
proc shellrule_rule(name: Str) -> Rule { Rule(kind: "shellrule_denied", deny: name) }
proc guard_rule() -> Rule { Rule(kind: "guard_block") }
proc listed_rule(event: Str, texts: List[Str]) -> Rule { Rule(kind: "listed", event: event, items: texts, ascii: true) }
proc once_rule(event: Str, texts: List[Str]) -> Rule { Rule(kind: "once", event: event, items: texts) }

proc disk_dir() -> Str {
  let host = system.hostname() ?? ""
  ".local/state/usr-disk-pressure/" + (rc.sha256_text(host)[0..16])
}

proc standards_dir(session: Str, agent: Str = "") -> Str {
  ".cache/standards-hook/" + rc.sha256_text(session + "\u{0}" + agent)
}

proc mail_key(session: Str) -> Str {
  ".local/state/agent-mail/" + rc.sha256_text(rc.MAIL_HOST + "/" + session)
}

proc own(world: rc.World) -> Str {
  rc.basename(world.root.display())
}

proc recorded(world: rc.World) -> Str {
  match (world.root / "session").read_text() {
    Ok(text) => text
    Err(_) => ""
  }
}

proc who(session: Str, world: rc.World) -> Str {
  if session == "@own" {
    own(world)
  } else if session == "@recorded" {
    recorded(world)
  } else {
    session
  }
}

proc ascii_bytes(data: Bytes) -> Bool {
  for index in range(data.len()) {
    if (data.byte_at(index) ?? 0) >= 128 {
      return false
    }
  }
  true
}

proc count_byte(data: Bytes, value: Int) -> Int {
  var total = 0
  for index in range(data.len()) {
    if (data.byte_at(index) ?? -1) == value {
      total += 1
    }
  }
  total
}

proc bytes_startswith(data: Bytes, prefix: Bytes) -> Bool {
  data.len() >= prefix.len() and data[..prefix.len()] == prefix
}

proc map_get_any(table: Map[Any], key: Str) -> Any {
  match table.get(key) {
    Ok(value) => value
    Err(_) => null
  }
}

proc map_get_bytes(table: Map[Bytes], key: Str) -> Bytes? {
  match table.get(key) {
    Ok(value) => value
    Err(_) => null
  }
}

proc map_keys_exact(table: Map[Any], expected: List[Str]) -> Bool {
  if table.len() != expected.len() {
    return false
  }
  for key in expected {
    if !(key in table) {
      return false
    }
  }
  true
}

proc sorted_strings(values: List[Str]) -> List[Str] {
  values |> sort()
}

proc show_json(value: Any) -> Str {
  match json.encode(value) {
    Ok(text) => text
    Err(_) => "?"
  }
}

proc hook_json(stdout: Bytes) -> Result[Map[Any], Error] {
  let text = match stdout.utf8() {
    Ok(value) => value
    Err(_) => { return Err(rc.invalid("output is not one JSON document")) }
  }
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(_) => { return Err(rc.invalid("output is not one JSON document")) }
  }
  rc.as_object(decoded, "hook output")
}

proc text_field(data: Map[Any], key: Str) -> Result[Str, Error] {
  let value = map_get_any(data, key)
  if !(value is Str) {
    return Err(rc.invalid(f"{key} is not a string"))
  }
  Ok(value.require(Str) ?? "")
}

proc context_text(stdout: Bytes, event: Str) -> Result[Str, Error] {
  let data = hook_json(stdout)?
  if !map_keys_exact(data, ["hookSpecificOutput"]) {
    let shown = show_json(data.keys())
        return Err(rc.invalid(f"unexpected hook output keys: {shown}"))
  }
  let output = rc.as_object(map_get_any(data, "hookSpecificOutput"), "hookSpecificOutput")?
  if !map_keys_exact(output, ["hookEventName", "additionalContext"]) {
    let shown = show_json(output.keys())
        return Err(rc.invalid(f"unexpected hookSpecificOutput keys: {shown}"))
  }
  let event_name = text_field(output, "hookEventName")?
  if event_name != event {
    let shown = show_json(event_name)
    let wanted = show_json(event)
    return Err(rc.invalid(f"hookEventName {shown}, expected {wanted}"))
  }
  text_field(output, "additionalContext")
}

proc regex_capture_names(text: Str, pattern: Str) -> Result[List[Str], Error] {
  let re = regex.compile(pattern)?
  let found = re.find(text)
  var out: List[Str] = []
  for hit in found {
    let caps = re.captures(hit.text)
    if caps.len() > 1 {
      out = out.push(caps[1])
    }
  }
  Ok(out)
}

proc regex_capture_pairs(text: Str, pattern: Str) -> Result[List[Str], Error] {
  let re = regex.compile(pattern)?
  let found = re.find(text)
  var out: List[Str] = []
  for hit in found {
    let caps = re.captures(hit.text)
    if caps.len() > 2 {
      out = out.push(caps[1])
      out = out.push(caps[2])
    }
  }
  Ok(out)
}

proc escape_regex(text: Str) -> Str {
  var out = ""
  for char in text {
    if char in "\\.^$*+?()[]{}|" {
      out = out + "\\"
    }
    out = out + char
  }
  out
}

proc check_ascii_only(stdout: Bytes, rule: Rule) -> Result[Unit, Error] {
  if rule.ascii and !ascii_bytes(stdout) {
    return Err(rc.invalid("hook output is not ASCII"))
  }
  Ok()
}

## Validates hook stdout against an output rule.
export proc check_output_rule(rule: Rule, stdout: Bytes) -> Result[Unit, Error] {
  match rule.kind {
    "silent" => {
      if !stdout.trim().is_empty() {
        return Err(rc.invalid(f"expected no output, got {stdout.len()} bytes"))
      }
      Ok()
    }
    "context" => {
      let text = context_text(stdout, rule.event)?
      if !text.starts_with(rule.prefix) {
        return Err(rc.invalid("additionalContext lacks the expected notice"))
      }
      for needle in rule.items {
        if !(needle in text) {
          return Err(rc.invalid("additionalContext lacks the expected notice"))
        }
      }
      Ok()
    }
    "standards" => {
      let text = context_text(stdout, rule.event)?
      let found = regex_capture_names(text, "`([a-z0-9-]+)` \\(")?
      if !text.starts_with(STANDARDS_PREFIX) or sorted_strings(found) != sorted_strings(rule.items) {
        let shown = show_json(sorted_strings(found))
        let wanted = show_json(sorted_strings(rule.items))
        return Err(rc.invalid(f"standards {shown}, expected {wanted}"))
      }
      Ok()
    }
    "standards_for" => {
      let text = context_text(stdout, rule.event)?
      let found = regex_capture_pairs(text, "`([a-z0-9-]+)` \\([^)]*\\.md, for ([^)]*)\\)")?
      if found != rule.items {
        let shown = show_json(found)
        let wanted = show_json(rule.items)
        return Err(rc.invalid(f"standards {shown}, expected {wanted}"))
      }
      Ok()
    }
    "blocked" => {
      check_ascii_only(stdout, rule)?
      let data = hook_json(stdout)?
      if !map_keys_exact(data, ["decision", "reason"]) or map_get_any(data, "decision") != "block" {
        let shown = show_json(data.keys())
        return Err(rc.invalid(f"expected a block decision, got {shown}"))
      }
      let reason = text_field(data, "reason")?
      if !reason.starts_with(rule.prefix) {
        return Err(rc.invalid("block reason differs"))
      }
      for needle in rule.items {
        if !(needle in reason) {
          return Err(rc.invalid("block reason differs"))
        }
      }
      Ok()
    }
    "shellrule_denied" => {
      let edit_tool = "your edit tool (Edit, apply_patch or edit_file)"
      let replacements: Map[Str] = {egrep: "rg", fgrep: "rg", jq: "jaq", "pkill -f": "spkill PATTERN", "sed -i": edit_tool, "perl -i": edit_tool, yes: "printf 'y\\n'", "Google Chrome": "the isolated Helium over CDP at http://127.0.0.1:9222"}
      let instead = replacements[rule.deny]
      let data = hook_json(stdout)?
      if !map_keys_exact(data, ["hookSpecificOutput"]) {
        let shown = show_json(data.keys())
        return Err(rc.invalid(f"unexpected hook output keys: {shown}"))
      }
      let output = rc.as_object(map_get_any(data, "hookSpecificOutput"), "hookSpecificOutput")?
      if !map_keys_exact(output, ["hookEventName", "permissionDecision", "permissionDecisionReason"]) {
        let shown = show_json(output.keys())
        return Err(rc.invalid(f"unexpected hookSpecificOutput keys: {shown}"))
      }
      if map_get_any(output, "hookEventName") != "PreToolUse" or map_get_any(output, "permissionDecision") != "deny" {
        return Err(rc.invalid("shell rule did not deny the PreToolUse call"))
      }
      let reason = text_field(output, "permissionDecisionReason")?
      if !reason.starts_with(f"Use {instead} instead of {rule.deny}:") {
        return Err(rc.invalid(f"deny reason does not name {instead} for {rule.deny}"))
      }
      Ok()
    }
    "guard_block" => {
      let data = hook_json(stdout)?
      if !map_keys_exact(data, ["decision", "reason"]) or map_get_any(data, "decision") != "block" or map_get_any(data, "reason") != rc.GUARD_REASON {
        return Err(rc.invalid("guard output is not the policy block decision"))
      }
      Ok()
    }
    "listed" => {
      check_ascii_only(stdout, rule)?
      if count_byte(stdout, 10) != 1 {
        return Err(rc.invalid("hook output is not one line"))
      }
      let text = context_text(stdout, rule.event)?
      var pattern = ""
      var first = true
      for item in rule.items {
        let segment = escape_regex(MAIL_MESSAGE) + "[0-9a-f]{32}" + escape_regex("]: " + item)
        if !first {
          pattern = pattern + "\n"
        }
        pattern = pattern + segment
        first = false
      }
      let re = regex.compile("^" + pattern + "$")?
      if !re.matches(text) {
        return Err(rc.invalid("additionalContext is not the expected messages in order"))
      }
      Ok()
    }
    "once" => {
      let raw_text = match stdout.utf8() {
        Ok(value) => value
        Err(_) => { return Err(rc.invalid("hook output is not text")) }
      }
      var seen: List[Str] = []
      for line in raw_text.lines() {
        let text = context_text(bytes.from_text(line), rule.event)?
        for entry in text.split("\n") {
          let marker = "]: "
          let at = entry.find(marker)
          if at == null {
            return Err(rc.invalid("additionalContext entry lacks a message"))
          }
          let offset = at ?? 0
          seen = seen.push(entry[offset + marker.count_chars()..])
        }
      }
      let found = sorted_strings(seen)
      let expected = sorted_strings(rule.items)
      if found != expected {
        let shown = show_json(found)
        let wanted = show_json(expected)
        return Err(rc.invalid(f"delivered each of {wanted} exactly once, got {shown}"))
      }
      Ok()
    }
    else => Err(rc.invalid("unknown output rule: " + rule.kind))
  }
}

## Checks hook stderr against the case expectation.
export proc check_stderr(case: Case, data: Bytes) -> Bool {
  if case.stderr_kind == "empty" {
    data.len() == 0
  } else if case.stderr_kind == "refusal" {
    data == bytes.from_text("agent-mail: " + case.stderr_text + "\n")
  } else if case.stderr_kind == "refusal_prefix" {
    bytes_startswith(data, bytes.from_text("agent-mail: " + case.stderr_text)) and count_byte(data, 10) == 1
  } else {
    false
  }
}

proc expected_files(case: Case, world: rc.World) -> Result[List[Str], Error] {
  match case.files_kind {
    "none" => Ok([])
    "paths" => Ok(case.files_paths)
    "config_only" => Ok([CONFIG])
    "disk" => {
      var out: List[Str] = []
      for name in case.files_names {
        out = out.push(f"{disk_dir()}/{name}")
      }
      Ok(out)
    }
    "mail_holds" => {
      var out: List[Str] = [CONFIG]
      let key = mail_key(who(case.files_session, world))
      for suffix in case.files_names {
        out = out.push(key + suffix)
      }
      Ok(out)
    }
    else => Err(rc.invalid("unknown files rule: " + case.files_kind))
  }
}

proc any_number(value: Any) -> Float? {
  if value is Int {
    match value.require(Int) {
      Ok(number) => return number.float()
      Err(_) => return null
    }
  }
  if value is Float {
    match value.require(Float) {
      Ok(number) => return number
      Err(_) => return null
    }
  }
  null
}

proc check_state_rule(rule: StateRule, world: rc.World, before: Map[Bytes], after: Map[Bytes]) -> Result[Unit, Error] {
  match rule.kind {
    "unchanged" => {
      if after != before {
        return Err(rc.invalid("state changed"))
      }
      Ok()
    }
    "notice_claimed" => {
      let key = f"{disk_dir()}/notice.json"
      let after_value = match map_get_bytes(after, key) {
        null => { return Err(rc.invalid("notice claim is missing")) }
        value => value
      }
      if !rule.fresh {
        let before_value = match map_get_bytes(before, key) {
          null => { return Err(rc.invalid("notice claim is missing before")) }
          value => value
        }
        if before_value != after_value {
          return Err(rc.invalid("suppressed notice rewrote the shared claim"))
        }
        return Ok()
      }
      let after_bytes = after_value ?? b""
      let text = match after_bytes.utf8() {
        Ok(value) => value
        Err(_) => { return Err(rc.invalid("notice claim is not UTF-8")) }
      }
      let decoded = match json.decode(text) {
        Ok(value) => value
        Err(_) => { return Err(rc.invalid("notice claim is not JSON")) }
      }
      let data = rc.as_object(decoded, "notice")?
      let version = map_get_any(data, "version")
      let notified = any_number(map_get_any(data, "notified_at"))
      let now = time.now().float() / 1000.0
      if !(version is Int) or (version.require(Int) ?? 0) != 1 or notified == null {
        return Err(rc.invalid("notice claim is not a fresh version 1 timestamp"))
      }
      let stamp = notified ?? 0.0
      let age = now - stamp
      if age < 0.0 or age >= 60.0 {
        return Err(rc.invalid("notice claim is not a fresh version 1 timestamp"))
      }
      Ok()
    }
    "announced" => {
      let value = match map_get_bytes(after, rule.path) {
        null => { return Err(rc.invalid(f"announced state is missing: {rule.path}")) }
        data => data
      }
      let value_bytes = value ?? b""
      let text = match value_bytes.utf8() {
        Ok(found) => found
        Err(_) => { return Err(rc.invalid("announced state is not text")) }
      }
      let found = sorted_strings(text.words())
      let expected = sorted_strings(rule.names)
      if found != expected {
        let shown = show_json(found)
        let wanted = show_json(expected)
        return Err(rc.invalid(f"announced set {shown}, expected {wanted}"))
      }
      Ok()
    }
    "cursor" => {
      let key = mail_key(who(rule.session, world)) + ".json"
      let value = match map_get_bytes(after, key) {
        null => { return Err(rc.invalid("cursor is missing")) }
        data => data
      }
      let value_bytes = value ?? b""
      let decoded = match value_bytes.utf8() {
        Ok(text) => json.decode(text) ?? null
        Err(_) => null
      }
      if !(decoded is Int) {
        let shown = show_json(decoded)
        return Err(rc.invalid(f"cursor {shown} did not advance"))
      }
      let number = decoded.require(Int) ?? 0
      if number < rule.minimum {
        return Err(rc.invalid(f"cursor {number} did not advance"))
      }
      if !rule.changed and map_get_bytes(before, key) != map_get_bytes(after, key) {
        return Err(rc.invalid("cursor moved without delivery"))
      }
      Ok()
    }
    "unchanged_cursor" => {
      let key = mail_key(who(rule.session, world)) + ".json"
      if map_get_bytes(before, key) != map_get_bytes(after, key) {
        return Err(rc.invalid("a cursor the reference rejects was rewritten"))
      }
      Ok()
    }
    "private_state" => {
      let key = mail_key(who(rule.session, world))
      let checks: List[ModeCheck] = [{path: ".local/state", mode: 0o700}, {path: ".local/state/agent-mail", mode: 0o700}, {path: key + ".lock", mode: 0o600}]
      for check in checks {
        let path = world.home / check.path
        let info = match fs.stat(path) {
          Ok(value) => value
          Err(_) => { return Err(rc.invalid(f"{check.path} is missing")) }
        }
        let found = info.mode.bit_and(0o777)
        if found != check.mode {
          return Err(rc.invalid(f"{check.path} has mode {found}, expected {check.mode}"))
        }
      }
      if key + ".json" in after {
        let info = match fs.stat(world.home / (key + ".json")) {
          Ok(value) => value
          Err(_) => { return Err(rc.invalid("cursor is not private")) }
        }
        if info.mode.bit_and(0o777) != 0o600 {
          return Err(rc.invalid("cursor is not private"))
        }
      }
      Ok()
    }
    "connections" => {
      if let flaky = world.flaky {
        let text = match flaky.count_file.read_text() {
          Ok(value) => value
          Err(_) => "0"
        }
        let seen = match text.trim().parse_int() {
          Ok(value) => value
          Err(_) => 0
        }
        rc.stop_proxy(flaky)
        if seen != rule.expected {
          return Err(rc.invalid(f"{seen} connections to the hub front, expected {rule.expected}"))
        }
        Ok()
      } else {
        Err(rc.invalid("no flaky proxy was started"))
      }
    }
    else => Err(rc.invalid("unknown state rule: " + rule.kind))
  }
}

proc files_in_repo(world: rc.World) -> Result[Unit, Error] {
  let _ = rc.world_write(world, "tool.py", "x = 1\n")?
  let _ = rc.world_write(world, "notes.txt", "notes\n")?
  let _ = rc.world_write(world, "run.sh", "echo hi\n")?
  Ok()
}

proc copy_file_exact(source: Path, dest: Path) -> Result[Unit, Error] {
  dest.parent().mkdir(parents: true)?
  let data = source.read_bytes()?
  let info = fs.stat(source)?
  dest.write(data, mode: info.mode.bit_and(0o777))?
  Ok()
}

proc mini_edit(edit: Str, mini: Path) -> Result[Unit, Error] {
  let standards = mini / rc.STANDARDS_RELATIVE
  if edit == "python_append" {
    let path = standards / "python.md"
    let text = path.read_text()?
    path.write(text + "- an added rule\n")?
  } else if edit == "retarget_python" {
    let path = standards / "python.md"
    let text = path.read_text()?
    let changed = rc.replace_first(text, "paths = [\"*.py\", \"*.pyi\"", "paths = [\"*.txt\", \"*.py\", \"*.pyi\"")
    path.write(changed)?
  } else if edit == "add_standard" {
    let source = standards / "swift.md"
    let original = source.read_text()?
    let extra = original.replace("name = \"swift\"", with: "name = \"extra\"").replace("paths = [\"*.swift\"]", with: "paths = [\"*.txt\"]")
    let changed = extra.replace("\"Sources/Bylaws/Rule.swift\", \"Package.swift\", \"Tests/BylawsTests/RuleTests.swift\"", with: "\"a.txt\"").replace("\"README.md\", \"Sources/shim.c\", \"Package.resolved\"", with: "\"a.c\"")
    (standards / "extra.md").write(changed)?
  } else if edit == "drop_manifest" {
    (mini / rc.STANDARDS_MANIFEST).unlink()?
  }
  Ok()
}

proc mini_repo(world: rc.World, edit: Str) -> Result[Unit, Error] {
  let mini = world.root / "mini"
  for relative in rc.MINI {
    let source = rc.root_path() / relative
    copy_file_exact(source, mini / relative)?
  }
  let standards_source = rc.root_path() / rc.STANDARDS_RELATIVE
  let standards_dest = mini / rc.STANDARDS_RELATIVE
  standards_dest.parent().mkdir(parents: true)?
  let _ = fs.copy_tree(standards_source, standards_dest)?
  let link = world.home / ".local/bin/standards"
  link.unlink()?
  fs.symlink(mini / "dotfiles/base/.local/bin/standards", link)?
  mini_edit(edit, mini)?
  Ok()
}

proc announce_python(world: rc.World) -> Result[Unit, Error] {
  files_in_repo(world)?
  let path = world.home / standards_dir("s1")
  path.parent().mkdir(parents: true)?
  path.write("python\n")?
  Ok()
}

proc aged_state(world: rc.World, name: Str, days: Int) -> Result[Unit, Error] {
  announce_python(world)?
  let path = world.home / ".cache/standards-hook" / name
  path.write("old\n")?
  let stamp_ns = (time.now() - (days * 86400 * 1000)) * 1000000
  fs.set_times(path, atime_ns: stamp_ns, mtime_ns: stamp_ns)?
  Ok()
}

proc write_repo_file(world: rc.World, relative: Str, content: Bytes) -> Result[Unit, Error] {
  files_in_repo(world)?
  let path = world.repo / relative
  path.parent().mkdir(parents: true)?
  path.write(content)?
  Ok()
}

proc standards_setup(world: rc.World, name: Str) -> Result[rc.World, Error] {
  if name == "standards/first-match" or name == "standards/relative-path" or name == "standards/no-match" or name == "standards/apply-patch" or name == "standards/missing-file" or name == "standards/no-session" or name == "standards/failure-event" or name == "standards/malformed" or name == "standards/null-agent" {
    files_in_repo(world)?
  } else if name == "standards/announced-repeat" or name == "standards/other-agent" or name == "standards/other-session" {
    announce_python(world)?
  } else if name == "standards/multiple-paths" {
    write_repo_file(world, "new.rs", bytes.from_text("fn main() {}\n"))?
  } else if name == "standards/content-match" {
    write_repo_file(world, "tool.py", bytes.from_text("import argparse\n"))?
  } else if name == "standards/content-no-match" {
    write_repo_file(world, "tool.py", bytes.from_text("x = 'unsafely'\nargparser = 1\n"))?
  } else if name == "standards/nul-reads-as-empty" {
    write_repo_file(world, "tool.py", b"import argparse\n\x00")?
  } else if name == "standards/non-ascii-path" {
    write_repo_file(world, "café.py", bytes.from_text("x = 1\n"))?
  } else if name == "standards/non-ascii-text" {
    write_repo_file(world, "tool.py", bytes.from_text("x = 'café'\n"))?
  } else if name == "standards/oversized" {
    write_repo_file(world, "tool.py", bytes.from_text(rc.repeat_text("x = 1\n", 200000)))?
  } else if name == "standards/symlinked-file" {
    files_in_repo(world)?
    (world.repo / "real").mkdir()?
    let _ = rc.world_write(world, "real/impl.py", "x = 1\n")?
    fs.symlink(Path("real/impl.py"), world.repo / "link.txt")?
  } else if name == "standards/prunes-with-notice" {
    aged_state(world, "stale", 8)?
    (world.home / ".cache/standards-hook/recent").write("")?
  } else if name == "standards/keeps-old-state-without-notice" {
    aged_state(world, "stale", 8)?
  } else if name == "standards/state-is-directory" {
    announce_python(world)?
    let state = world.home / standards_dir("s1")
    state.unlink()?
    state.mkdir()?
  } else if name == "standards/rules-edited-body" {
    files_in_repo(world)?
    mini_repo(world, "python_append")?
  } else if name == "standards/rules-edited-trigger" {
    files_in_repo(world)?
    mini_repo(world, "retarget_python")?
  } else if name == "standards/rules-added" {
    files_in_repo(world)?
    mini_repo(world, "add_standard")?
  } else if name == "standards/rules-manifest-missing" {
    files_in_repo(world)?
    mini_repo(world, "drop_manifest")?
  } else if name == "standards/rules-manifest-current-copy" {
    files_in_repo(world)?
    mini_repo(world, "none")?
  }
  Ok(world)
}

proc write_disk_notice(world: rc.World, numeric_stamp: Bool, stamp: Int, text: Str) -> Result[Unit, Error] {
  let directory = world.home / disk_dir()
  directory.mkdir(parents: true)?
  directory.chmod(0o700)?
  let path = directory / "notice.json"
  if numeric_stamp {
    let value = (time.now().float() / 1000.0) + stamp.float()
    var data: Map[Any] = {}
    data = data.set("version", 1)
    data = data.set("notified_at", value)
    path.write((json.encode(data) ?? "") + "\n")?
  } else {
    path.write(text)?
  }
  Ok()
}

proc disk_setup(world: rc.World, name: Str) -> Result[rc.World, Error] {
  if name == "disk/low-claimed" {
    write_disk_notice(world, true, -60, "")?
  } else if name == "disk/low-claim-expired" {
    write_disk_notice(world, true, -1860, "")?
  } else if name == "disk/low-corrupt-claim" {
    write_disk_notice(world, false, 0, "{not json")?
  } else if name == "disk/recovered" {
    write_disk_notice(world, true, -60, "")?
  } else if name == "disk/bom-claim" {
    var data: Map[Any] = {}
    data = data.set("version", 1)
    data = data.set("notified_at", (time.now().float() / 1000.0) + 0.0)
    write_disk_notice(world, false, 0, "\u{FEFF}" + (json.encode(data) ?? ""))?
  }
  Ok(world)
}

proc disk_cases() -> List[Case] {
  let tool: Map[Any] = {tool_name: "Bash", tool_input: {command: "ls"}}
  let tool_agent: Map[Any] = {tool_name: "Bash", tool_input: {command: "ls"}, agent_id: "a1"}
  let tool_agent_empty: Map[Any] = {tool_name: "Bash", tool_input: {command: "ls"}, agent_id: ""}
  let notice = context_rule("PostToolUse", [DISK_NEEDLE], DISK_PREFIX)
  let session_notice = context_rule("SessionStart", [DISK_NEEDLE], DISK_PREFIX)
  let failure_notice = context_rule("PostToolUseFailure", [DISK_NEEDLE], DISK_PREFIX)
  let claimed = StateRule(kind: "notice_claimed", fresh: true)
  let not_fresh = StateRule(kind: "notice_claimed", fresh: false)
  let claimed_files = ["notice.json", "notice.lock"]
  var out: List[Case] = []
  out = out.push(Case(name: "disk/healthy", component: "disk", event: "PostToolUse", output: silent_rule(), payload_fields: tool, available: rc.HEALTHY))
  out = out.push(Case(name: "disk/low-first", component: "disk", event: "PostToolUse", output: notice, payload_fields: tool, files_kind: "disk", files_names: claimed_files, states: [claimed], available: rc.LOW))
  out = out.push(Case(name: "disk/low-session-start", component: "disk", event: "SessionStart", output: session_notice, files_kind: "disk", files_names: claimed_files, states: [claimed], available: rc.LOW))
  out = out.push(Case(name: "disk/low-failure-event", component: "disk", event: "PostToolUseFailure", output: failure_notice, payload_fields: tool, files_kind: "disk", files_names: claimed_files, states: [claimed], available: rc.LOW))
  out = out.push(Case(name: "disk/low-claimed", component: "disk", event: "PostToolUse", output: silent_rule(), payload_fields: tool, files_kind: "disk", files_names: claimed_files, states: [not_fresh], available: rc.LOW))
  out = out.push(Case(name: "disk/low-claim-expired", component: "disk", event: "PostToolUse", output: notice, payload_fields: tool, files_kind: "disk", files_names: claimed_files, states: [claimed], available: rc.LOW))
  out = out.push(Case(name: "disk/low-corrupt-claim", component: "disk", event: "PostToolUse", output: notice, payload_fields: tool, files_kind: "disk", files_names: claimed_files, states: [claimed], available: rc.LOW))
  out = out.push(Case(name: "disk/recovered", component: "disk", event: "PostToolUse", output: silent_rule(), payload_fields: tool, files_kind: "disk", files_names: ["notice.lock"], available: rc.HEALTHY))
  out = out.push(Case(name: "disk/scoped-worker", component: "disk", event: "PostToolUse", output: silent_rule(), payload_fields: tool, available: rc.LOW, env: {USR_SCOPED_WORKER: "1"}))
  out = out.push(Case(name: "disk/subagent", component: "disk", event: "PostToolUse", output: silent_rule(), payload_fields: tool_agent, available: rc.LOW))
  out = out.push(Case(name: "disk/unknown-event", component: "disk", event: "PostToolUse", output: silent_rule(), payload_event: "Stop", available: rc.LOW))
  out = out.push(Case(name: "disk/malformed", component: "disk", event: "PostToolUse", output: silent_rule(), payload_kind: "raw", payload_raw: b"{not json", available: rc.LOW, fallback: true))
  out = out.push(Case(name: "disk/nan-low", component: "disk", event: "PostToolUse", output: silent_rule(), payload_kind: "raw", payload_raw: b"{\"hook_event_name\": \"PostToolUse\", \"x\": NaN}", available: rc.LOW, fallback: true))
  out = out.push(Case(name: "disk/agent-id-empty", component: "disk", event: "PostToolUse", output: notice, payload_fields: tool_agent_empty, files_kind: "disk", files_names: claimed_files, states: [claimed], available: rc.LOW))
  out = out.push(Case(name: "disk/bom-claim", component: "disk", event: "PostToolUse", output: silent_rule(), payload_fields: tool, files_kind: "disk", files_names: claimed_files, states: [not_fresh], available: rc.LOW, fallback: true))
  let oversized_fields: Map[Any] = {hook_event_name: "PostToolUse", pad: rc.repeat_text("x", 1048576)}
  out = out.push(Case(name: "disk/oversized", component: "disk", event: "PostToolUse", output: silent_rule(), payload_fields: oversized_fields, available: rc.LOW))
  out
}

proc standards_cases() -> List[Case] {
  let own = standards_dir("s1")
  let other = standards_dir("s1", "a1")
  let peer = standards_dir("s2")
  let stale = ".cache/standards-hook/stale"
  let recent = ".cache/standards-hook/recent"
  let patch = PATCH_UPDATE
  let python_notice = standards_rule("PostToolUse", ["python"])
  let silent = silent_rule()
  let announced_own_python = StateRule(kind: "announced", path: own, names: ["python"])
  let unchanged = StateRule(kind: "unchanged")
  var out: List[Case] = []
  out = out.push(Case(name: "standards/first-match", component: "standards", event: "PostToolUse", output: python_notice, payload_kind: "abs_path", payload_arg: "tool.py", files_kind: "paths", files_paths: [own], states: [announced_own_python]))
  let relative_fields: Map[Any] = {tool_name: "Write", tool_input: {file_path: "tool.py"}}
  out = out.push(Case(name: "standards/relative-path", component: "standards", event: "PostToolUse", output: python_notice, payload_fields: relative_fields, files_kind: "paths", files_paths: [own], states: [announced_own_python]))
  out = out.push(Case(name: "standards/announced-repeat", component: "standards", event: "PostToolUse", output: silent, payload_kind: "abs_path", payload_arg: "tool.py", files_kind: "paths", files_paths: [own], states: [unchanged]))
  let other_agent_fields: Map[Any] = {agent_id: "a1"}
  out = out.push(Case(name: "standards/other-agent", component: "standards", event: "PostToolUse", output: python_notice, payload_kind: "abs_path", payload_arg: "tool.py", payload_fields: other_agent_fields, files_kind: "paths", files_paths: [own, other], states: [StateRule(kind: "announced", path: other, names: ["python"])]))
  let other_session_fields: Map[Any] = {session_id: "s2"}
  out = out.push(Case(name: "standards/other-session", component: "standards", event: "PostToolUse", output: python_notice, payload_kind: "abs_path", payload_arg: "tool.py", payload_fields: other_session_fields, files_kind: "paths", files_paths: [own, peer], states: [StateRule(kind: "announced", path: peer, names: ["python"])]))
  out = out.push(Case(name: "standards/no-match", component: "standards", event: "PostToolUse", output: silent, payload_kind: "abs_path", payload_arg: "notes.txt", files_kind: "none"))
  let patch_fields: Map[Any] = {tool_name: "apply_patch", tool_input: {command: patch}}
  out = out.push(Case(name: "standards/apply-patch", component: "standards", event: "PostToolUse", output: standards_rule("PostToolUse", ["portability", "shell"]), payload_fields: patch_fields, files_kind: "paths", files_paths: [own], states: [StateRule(kind: "announced", path: own, names: ["portability", "shell"])]))
  let multi_fields: Map[Any] = {tool_name: "apply_patch", tool_input: {file_path: "tool.py", command: PATCH_MULTI}}
  out = out.push(Case(name: "standards/multiple-paths", component: "standards", event: "PostToolUse", output: standards_for_rule("PostToolUse", ["portability", "run.sh", "python", "tool.py", "rust", "new.rs", "shell", "run.sh"]), payload_fields: multi_fields, files_kind: "paths", files_paths: [own], states: [StateRule(kind: "announced", path: own, names: ["portability", "python", "rust", "shell"])]))
  out = out.push(Case(name: "standards/content-match", component: "standards", event: "PostToolUse", output: standards_rule("PostToolUse", ["cli-interrupt", "design-cli", "python"]), payload_kind: "abs_path", payload_arg: "tool.py", files_kind: "paths", files_paths: [own], states: [StateRule(kind: "announced", path: own, names: ["cli-interrupt", "design-cli", "python"])]))
  out = out.push(Case(name: "standards/content-no-match", component: "standards", event: "PostToolUse", output: python_notice, payload_kind: "abs_path", payload_arg: "tool.py", files_kind: "paths", files_paths: [own], states: [announced_own_python]))
  out = out.push(Case(name: "standards/nul-reads-as-empty", component: "standards", event: "PostToolUse", output: python_notice, payload_kind: "abs_path", payload_arg: "tool.py", files_kind: "paths", files_paths: [own], states: [announced_own_python]))
  let non_ascii_fields: Map[Any] = {tool_name: "Write", tool_input: {file_path: "café.py"}}
  out = out.push(Case(name: "standards/non-ascii-path", component: "standards", event: "PostToolUse", output: standards_for_rule("PostToolUse", ["python", "café.py"]), payload_fields: non_ascii_fields, files_kind: "paths", files_paths: [own], states: [announced_own_python]))
  out = out.push(Case(name: "standards/non-ascii-text", component: "standards", event: "PostToolUse", output: python_notice, payload_kind: "abs_path", payload_arg: "tool.py", files_kind: "paths", files_paths: [own], states: [announced_own_python], fallback: true))
  out = out.push(Case(name: "standards/oversized", component: "standards", event: "PostToolUse", output: python_notice, payload_kind: "abs_path", payload_arg: "tool.py", files_kind: "paths", files_paths: [own], states: [announced_own_python], fallback: true))
  let symlink_fields: Map[Any] = {tool_name: "Edit", tool_input: {file_path: "link.txt"}}
  out = out.push(Case(name: "standards/symlinked-file", component: "standards", event: "PostToolUse", output: standards_for_rule("PostToolUse", ["python", "real/impl.py"]), payload_fields: symlink_fields, files_kind: "paths", files_paths: [own], states: [announced_own_python]))
  out = out.push(Case(name: "standards/missing-file", component: "standards", event: "PostToolUse", output: silent, payload_kind: "abs_path", payload_arg: "gone.py", files_kind: "none"))
  out = out.push(Case(name: "standards/no-session", component: "standards", event: "PostToolUse", output: silent, payload_kind: "no_session", files_kind: "none"))
  out = out.push(Case(name: "standards/failure-event", component: "standards", event: "PostToolUse", output: silent, payload_kind: "abs_path", payload_event: "PostToolUseFailure", payload_arg: "tool.py", files_kind: "none"))
  out = out.push(Case(name: "standards/malformed", component: "standards", event: "PostToolUse", output: silent, payload_kind: "raw", payload_raw: b"{not json", files_kind: "none", fallback: true))
  let null_agent_fields: Map[Any] = {agent_id: null}
  let none_agent = standards_dir("s1", "None")
  out = out.push(Case(name: "standards/null-agent", component: "standards", event: "PostToolUse", output: python_notice, payload_kind: "abs_path", payload_arg: "tool.py", payload_fields: null_agent_fields, files_kind: "paths", files_paths: [none_agent], states: [StateRule(kind: "announced", path: none_agent, names: ["python"])], fallback: true))
  out = out.push(Case(name: "standards/prunes-with-notice", component: "standards", event: "PostToolUse", output: python_notice, payload_kind: "abs_path", payload_arg: "tool.py", payload_fields: other_session_fields, files_kind: "paths", files_paths: [own, peer, recent], states: [StateRule(kind: "announced", path: peer, names: ["python"])]))
  out = out.push(Case(name: "standards/keeps-old-state-without-notice", component: "standards", event: "PostToolUse", output: silent, payload_kind: "abs_path", payload_arg: "tool.py", files_kind: "paths", files_paths: [own, stale], states: [unchanged]))
  out = out.push(Case(name: "standards/state-is-directory", component: "standards", event: "PostToolUse", output: silent, payload_kind: "abs_path", payload_arg: "tool.py", files_kind: "none", fallback: true))
  out = out.push(Case(name: "standards/rules-edited-body", component: "standards", event: "PostToolUse", output: python_notice, payload_kind: "abs_path", payload_arg: "tool.py", files_kind: "paths", files_paths: [own], states: [announced_own_python], fallback: true))
  out = out.push(Case(name: "standards/rules-edited-trigger", component: "standards", event: "PostToolUse", output: python_notice, payload_kind: "abs_path", payload_arg: "notes.txt", files_kind: "paths", files_paths: [own], states: [announced_own_python], fallback: true))
  out = out.push(Case(name: "standards/rules-added", component: "standards", event: "PostToolUse", output: standards_rule("PostToolUse", ["extra"]), payload_kind: "abs_path", payload_arg: "notes.txt", files_kind: "paths", files_paths: [own], states: [StateRule(kind: "announced", path: own, names: ["extra"])], fallback: true))
  out = out.push(Case(name: "standards/rules-manifest-missing", component: "standards", event: "PostToolUse", output: python_notice, payload_kind: "abs_path", payload_arg: "tool.py", files_kind: "paths", files_paths: [own], states: [announced_own_python], fallback: true))
  out = out.push(Case(name: "standards/rules-manifest-current-copy", component: "standards", event: "PostToolUse", output: python_notice, payload_kind: "abs_path", payload_arg: "tool.py", files_kind: "paths", files_paths: [own], states: [announced_own_python]))
  out
}

proc cursor_rule(session: Str, minimum: Int, changed: Bool) -> StateRule {
  StateRule(kind: "cursor", session: session, minimum: minimum, changed: changed)
}

proc unchanged_cursor_rule(session: Str) -> StateRule {
  StateRule(kind: "unchanged_cursor", session: session)
}

proc private_state_rule(session: Str) -> StateRule {
  StateRule(kind: "private_state", session: session)
}

proc connections_rule(expected: Int) -> StateRule {
  StateRule(kind: "connections", expected: expected)
}

proc mail_cases() -> List[Case] {
  let payload_fields: Map[Any] = {tool_name: "Bash", tool_input: {command: "ls"}}
  let prompt_fields: Map[Any] = {prompt: "go"}
  let hub = "hub"
  var out: List[Case] = []
  out = out.push(Case(name: "mail/unconfigured", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, requests: 0, session: "m-unconfigured"))
  out = out.push(Case(name: "mail/unconfigured-prompt", component: "mail", event: "UserPromptSubmit", output: silent_rule(), payload_fields: prompt_fields, requests: 0, session: "m-unconfigured"))
  out = out.push(Case(name: "mail/unconfigured-stop", component: "mail", event: "Stop", output: silent_rule(), requests: 0, session: "m-unconfigured"))
  out = out.push(Case(name: "mail/empty", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-empty", files_names: [".lock"], states: [private_state_rule("m-empty")], requests: 1, mailbox: hub, session: "m-empty"))
  out = out.push(Case(name: "mail/home-defaults", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-home", files_names: [".lock"], states: [private_state_rule("m-home")], requests: 1, mailbox: hub, session: "m-home", env: {XDG_CONFIG_HOME: "", XDG_STATE_HOME: ""}))
  out = out.push(Case(name: "mail/ignores-payload", component: "mail", event: "PostToolUse", output: silent_rule(), payload_kind: "raw", payload_raw: b"{not json", files_kind: "mail_holds", files_session: "m-garbage", files_names: [".lock"], requests: 1, mailbox: hub, session: "m-garbage"))
  out = out.push(Case(name: "mail/ready", component: "mail", event: "PostToolUse", output: context_rule("PostToolUse", [MAIL_MESSAGE, "]: hello ready"]), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-ready", files_names: [".lock", ".json"], states: [cursor_rule("m-ready", 1, true), private_state_rule("m-ready")], requests: 1, mailbox: hub, session: "m-ready"))
  out = out.push(Case(name: "mail/delivered-repeat", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-repeat", files_names: [".lock", ".json"], states: [cursor_rule("m-repeat", 1, false)], requests: 1, mailbox: hub, session: "m-repeat"))
  out = out.push(Case(name: "mail/prompt-ready", component: "mail", event: "UserPromptSubmit", output: context_rule("UserPromptSubmit", ["]: hello prompt"]), payload_fields: prompt_fields, files_kind: "mail_holds", files_session: "m-prompt", files_names: [".lock", ".json"], states: [cursor_rule("m-prompt", 1, true)], requests: 1, mailbox: hub, session: "m-prompt"))
  out = out.push(Case(name: "mail/multiple", component: "mail", event: "PostToolUse", output: listed_rule("PostToolUse", ["first", "second", "third"]), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "@own", files_names: [".lock", ".json"], states: [cursor_rule("@own", 3, true)], requests: 1, mailbox: hub, env_mode: "alone"))
  out = out.push(Case(name: "mail/non-ascii", component: "mail", event: "PostToolUse", output: listed_rule("PostToolUse", [UNICODE_TEXT]), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "@own", files_names: [".lock", ".json"], states: [cursor_rule("@own", 1, true)], requests: 1, mailbox: hub, env_mode: "alone"))
  out = out.push(Case(name: "mail/escapes", component: "mail", event: "PostToolUse", output: listed_rule("PostToolUse", [ESCAPES_TEXT]), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "@own", files_names: [".lock", ".json"], states: [cursor_rule("@own", 1, true)], requests: 1, mailbox: hub, env_mode: "alone"))
  out = out.push(Case(name: "mail/between-tool-calls", component: "mail", event: "PostToolUse", output: context_rule("PostToolUse", ["]: hello between"]), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "@own", files_names: [".lock", ".json"], states: [cursor_rule("@own", 1, true)], requests: 4, mailbox: hub, wrap: "sequence", env_mode: "alone"))
  out = out.push(Case(name: "mail/concurrent", component: "mail", event: "PostToolUse", output: once_rule("PostToolUse", ["one", "two", "three"]), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "@own", files_names: [".lock", ".json"], states: [cursor_rule("@own", 3, true)], requests: 4, mailbox: hub, wrap: "concurrently", env_mode: "alone"))
  out = out.push(Case(name: "mail/stop-open-ask", component: "mail", event: "Stop", output: blocked_rule("Unanswered asks:\n", [" from fixture/sender: question"]), files_kind: "mail_holds", files_session: "m-ask", files_names: [], requests: 1, mailbox: hub, session: "m-ask"))
  out = out.push(Case(name: "mail/stop-open-asks", component: "mail", event: "Stop", output: blocked_rule("Unanswered asks:\n", [": first", ": héllo ✓"], true), files_kind: "mail_holds", files_session: "m-asks", files_names: [], requests: 1, mailbox: hub, session: "m-asks"))
  out = out.push(Case(name: "mail/stop-clear", component: "mail", event: "Stop", output: silent_rule(), files_kind: "mail_holds", files_session: "m-stop", files_names: [], requests: 1, mailbox: hub, session: "m-stop"))
  out = out.push(Case(name: "mail/hub-unreachable", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-down", files_names: [".lock"], exit_code: 1, stderr_kind: "refusal_prefix", stderr_text: "", requests: 0, mailbox: "unreachable", session: "m-down"))
  out = out.push(Case(name: "mail/unauthorized", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-auth", files_names: [".lock"], exit_code: 1, stderr_kind: "refusal", stderr_text: "unauthorized", requests: 1, mailbox: hub, session: "m-auth"))
  out = out.push(Case(name: "mail/negative-cursor", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-neg", files_names: [".lock", ".json"], states: [unchanged_cursor_rule("m-neg")], exit_code: 1, stderr_kind: "refusal", stderr_text: "invalid cursor", requests: 1, mailbox: hub, session: "m-neg"))
  out = out.push(Case(name: "mail/hub-busy-then-ok", component: "mail", event: "PostToolUse", output: context_rule("PostToolUse", ["]: hello busy"]), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-busy", files_names: [".lock", ".json"], states: [cursor_rule("m-busy", 1, true), connections_rule(2)], requests: 1, mailbox: hub, session: "m-busy"))
  out = out.push(Case(name: "mail/hub-busy-twice", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-busy2", files_names: [".lock"], states: [connections_rule(2)], exit_code: 1, stderr_kind: "refusal", stderr_text: "store is changing; retry the read", requests: 0, mailbox: hub, session: "m-busy2"))
  out = out.push(Case(name: "mail/hub-hangs-up-then-ok", component: "mail", event: "PostToolUse", output: context_rule("PostToolUse", ["]: hello again"]), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-hangup", files_names: [".lock", ".json"], states: [cursor_rule("m-hangup", 1, true), connections_rule(2)], requests: 1, mailbox: hub, session: "m-hangup"))
  out = out.push(Case(name: "mail/hub-hangs-up-twice", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-hangup2", files_names: [".lock"], states: [connections_rule(2)], exit_code: 1, stderr_kind: "refusal", stderr_text: "Remote end closed connection without response", requests: 0, mailbox: hub, session: "m-hangup2"))
  out = out.push(Case(name: "mail/stop-busy-then-ok", component: "mail", event: "Stop", output: blocked_rule("Unanswered asks:\n", [": question"]), files_kind: "mail_holds", files_session: "m-stopbusy", files_names: [], states: [connections_rule(2)], requests: 1, mailbox: hub, session: "m-stopbusy"))
  out = out.push(Case(name: "mail/unset-session", component: "mail", event: "PostToolUse", output: context_rule("PostToolUse", ["]: hello unset"]), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "@recorded", files_names: [".lock", ".json"], states: [cursor_rule("@recorded", 1, true), private_state_rule("@recorded")], requests: 2, mailbox: hub, wrap: "under", env_mode: "under"))
  out = out.push(Case(name: "mail/unset-session-nearest", component: "mail", event: "PostToolUse", output: context_rule("PostToolUse", ["]: hello nested"]), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "@recorded", files_names: [".lock", ".json"], states: [cursor_rule("@recorded", 1, true)], requests: 2, mailbox: hub, wrap: "under", env_mode: "under"))
  out = out.push(Case(name: "mail/https-reference", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-tls", files_names: [".lock"], exit_code: 1, stderr_kind: "refusal_prefix", stderr_text: "", requests: 0, mailbox: hub, session: "m-tls", fallback: true))
  out = out.push(Case(name: "mail/insecure-credential", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, files_kind: "config_only", exit_code: 1, stderr_kind: "refusal_prefix", stderr_text: "insecure credential: ", requests: 0, mailbox: hub, session: "m-insecure", fallback: true))
  out = out.push(Case(name: "mail/invalid-session", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, files_kind: "config_only", exit_code: 1, stderr_kind: "refusal", stderr_text: "invalid name", requests: 0, mailbox: hub, session: "bad session", fallback: true))
  out = out.push(Case(name: "mail/corrupt-cursor", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-corrupt", files_names: [".lock", ".json"], states: [unchanged_cursor_rule("m-corrupt")], exit_code: 1, stderr_kind: "refusal", stderr_text: "Expecting value: line 1 column 1 (char 0)", requests: 0, mailbox: hub, session: "m-corrupt", fallback: true))
  out = out.push(Case(name: "mail/non-numeric-cursor", component: "mail", event: "PostToolUse", output: silent_rule(), payload_fields: payload_fields, files_kind: "mail_holds", files_session: "m-text", files_names: [".lock", ".json"], states: [unchanged_cursor_rule("m-text")], exit_code: 1, stderr_kind: "refusal", stderr_text: "invalid cursor", requests: 1, mailbox: hub, session: "m-text", fallback: true))
  out
}

proc guard_event_case(name: Str, tool_name: Str, tool_input: Any, rule: Rule, fallback: Bool = false) -> Case {
  var fields: Map[Any] = {}
  fields = fields.set("tool_name", tool_name)
  fields = fields.set("tool_input", tool_input)
  Case(name: "guard/" + name, component: "guard", event: "PreToolUse", output: rule, payload_kind: "event", payload_fields: fields, fallback: fallback)
}

proc guard_raw_case(name: Str, payload: Bytes, rule: Rule, fallback: Bool, env: Map[Str] = {}) -> Case {
  Case(name: "guard/" + name, component: "guard", event: "PreToolUse", output: rule, payload_kind: "raw", payload_raw: payload, fallback: fallback, env: env)
}

proc guard_cases() -> List[Case] {
  let allow = silent_rule()
  let block = guard_rule()
  let nan_payload = b"{\"tool_name\": \"exec\", \"tool_input\": {\"command\": \"subagent-bridge\"}, \"x\": NaN}"
  var out: List[Case] = []
  out = out.push(guard_event_case("ordinary", "exec", {command: "ls -la"}, allow))
  out = out.push(guard_event_case("direct", "exec", {command: "subagent-bridge status"}, block))
  out = out.push(guard_event_case("absolute-path", "exec", {command: "/opt/bin/subagent-bridge run"}, block))
  out = out.push(guard_event_case("wrapped-shell", "exec", {command: "sh -c 'subagent-bridge status'"}, block))
  out = out.push(guard_event_case("wrapper-chain", "exec", {command: "env FOO=1 nohup subagent-bridge run"}, block))
  out = out.push(guard_event_case("env-split", "exec", {command: "env -S 'subagent-bridge run'"}, block))
  out = out.push(guard_event_case("sudo-user", "exec", {command: "sudo -u root subagent-bridge status"}, block))
  out = out.push(guard_event_case("after-separator", "exec", {command: "cd /src && subagent-bridge status"}, block))
  out = out.push(guard_event_case("eval", "exec", {command: "eval subagent-bridge status"}, block))
  out = out.push(guard_event_case("wrapped-path", "exec", {command: "sh -lc '/opt/bin/subagent-bridge status'"}, block))
  out = out.push(guard_event_case("quoted-concatenation", "exec", {command: "subagent-\"bridge\" status"}, block))
  out = out.push(guard_event_case("escaped-concatenation", "exec", {command: "subagent\\-bridge status"}, block))
  out = out.push(guard_event_case("nested-quotes", "exec", {command: "sh -c \"subagent-'bridge' run\""}, block))
  out = out.push(guard_event_case("eval-split-quote", "exec", {command: "eval \"subagent-'\" \"'bridge\""}, allow))
  out = out.push(guard_event_case("unclosed-quote", "exec", {command: "echo 'subagent-bridge"}, allow))
  out = out.push(guard_event_case("block-before-unclosed-quote", "exec", {command: "subagent-bridge; echo 'x"}, block))
  out = out.push(guard_event_case("comment", "exec", {command: "ls #; subagent-bridge"}, allow))
  out = out.push(guard_event_case("argument-mention", "exec", {command: "rg subagent-bridge docs"}, allow))
  out = out.push(guard_event_case("echo-mention", "exec", {command: "echo \"subagent-bridge\""}, allow))
  out = out.push(guard_event_case("spaced-name", "exec", {command: "subagent- bridge"}, allow))
  out = out.push(guard_event_case("dollar-quote", "exec", {command: "subagent-$'bridge'"}, allow))
  out = out.push(guard_event_case("unicode", "exec", {command: "echo héllo 😀 && ls"}, allow))
  out = out.push(guard_event_case("large-command", "exec", {command: "echo " + rc.repeat_text("x", 262144)}, allow))
  out = out.push(guard_event_case("text-input", "write_to_process", {text_input: "subagent-bridge status\n"}, block))
  out = out.push(guard_event_case("bytes-input", "write_to_process", {bytes_input: "subagent-bridge run\n"}, block))
  out = out.push(guard_event_case("mcp-tool-name", "mcp__subagent-bridge__run_subagent", {}, block))
  out = out.push(guard_event_case("mcp-tool-name-newline", "mcp__subagent_bridge\n", {}, block))
  out = out.push(guard_event_case("mcp-call-server", "mcp_call_tool", {server: "subagent_bridge", tool: "run"}, block))
  out = out.push(guard_event_case("mcp-call-tool-field", "mcp_call_tool", {server: "x", tool_name: "mcp__subagent-bridge__run"}, block))
  out = out.push(guard_event_case("mcp-other-server", "mcp_call_tool", {server: "agent-mail", tool: "send"}, allow))
  out = out.push(guard_event_case("mcp-prefix-only", "mcp__subagent-bridgex__run", {}, allow))
  out = out.push(guard_raw_case("null-tool-name", b"{\"tool_name\": null, \"tool_input\": {\"command\": \"subagent-bridge\"}}", allow, false))
  out = out.push(guard_raw_case("string-tool-input", b"{\"tool_name\": \"exec\", \"tool_input\": \"subagent-bridge\"}", allow, false))
  out = out.push(guard_raw_case("list-mcp-input", b"{\"tool_name\": \"mcp_call_tool\", \"tool_input\": [\"subagent_bridge\"]}", allow, false))
  var command_list: List[Any] = ["subagent-bridge"]
  var non_string_input: Map[Any] = {}
  non_string_input = non_string_input.set("command", command_list)
  out = out.push(guard_event_case("non-string-command", "exec", non_string_input, allow))
  let deep = bytes.concat([b"{\"tool_name\": \"exec\", \"tool_input\": {\"command\": \"ls\"}, \"x\": ", bytes.from_text(rc.repeat_text("[", 200) + rc.repeat_text("]", 200)), b"}"])
  out = out.push(guard_raw_case("deep-nesting", deep, allow, true))
  out = out.push(guard_raw_case("nan", nan_payload, allow, true))
  out = out.push(guard_raw_case("invalid-utf8", b"{\"tool_name\": \"exec\", \"tool_input\": {\"command\": \"ls \xff\"}}", allow, true))
  out = out.push(guard_raw_case("malformed", b"{not json", allow, true))
  out = out.push(guard_raw_case("non-object", b"[]", allow, false))
  out = out.push(Case(name: "guard/nan-missing-tmpdir", component: "guard", event: "PreToolUse", output: allow, payload_kind: "raw", payload_raw: nan_payload, fallback: true, env: {TMPDIR: "/nonexistent/tmp"}))
  out
}

proc bash_fields(command: Str, description: Str = "") -> Map[Any] {
  var input: Map[Any] = {command: command}
  if description != "" {
    input = input.set("description", description)
  }
  var fields: Map[Any] = {tool_name: "Bash", tool_input: input}
  fields
}

proc bash_case(name: Str, command: Str, rule: Rule, description: Str = "") -> Case {
  Case(name: "shellrule/" + name, component: "shellrule", event: "PreToolUse", output: rule, payload_kind: "event", payload_fields: bash_fields(command, description), native_only: true)
}

proc event_case(name: Str, fields: Map[Any], rule: Rule) -> Case {
  Case(name: "shellrule/" + name, component: "shellrule", event: "PreToolUse", output: rule, payload_kind: "event", payload_fields: fields, native_only: true)
}

proc raw_case(name: Str, payload: Bytes, rule: Rule) -> Case {
  Case(name: "shellrule/" + name, component: "shellrule", event: "PreToolUse", output: rule, payload_kind: "raw", payload_raw: payload, native_only: true)
}

proc shellrule_cases() -> List[Case] {
  let allow = silent_rule()
  var out: List[Case] = []
  out = out.push(bash_case("grep", "grep -rn TODO src", allow))
  out = out.push(bash_case("egrep", "egrep 'a|b' file", shellrule_rule("egrep")))
  out = out.push(bash_case("fgrep", "fgrep -x line file", shellrule_rule("fgrep")))
  out = out.push(bash_case("find", "find . -name '*.rs'", allow, "list sources"))
  out = out.push(bash_case("jq", "jq .name package.json", shellrule_rule("jq")))
  out = out.push(bash_case("absolute-path", "/usr/bin/egrep foo file", shellrule_rule("egrep")))
  out = out.push(bash_case("after-cd", "cd tools && egrep foo file", shellrule_rule("egrep")))
  out = out.push(bash_case("after-semicolon", "make test; fgrep foo file", shellrule_rule("fgrep")))
  out = out.push(bash_case("after-newline", "ls\njq . file.json", shellrule_rule("jq")))
  out = out.push(bash_case("after-pipeline-end", "ls | wc -l && egrep foo file", shellrule_rule("egrep")))
  out = out.push(bash_case("env-assignment", "LC_ALL=C egrep foo file", shellrule_rule("egrep")))
  out = out.push(bash_case("sudo", "sudo -u root fgrep foo /etc", shellrule_rule("fgrep")))
  out = out.push(bash_case("env-wrapper", "env -i egrep foo file", shellrule_rule("egrep")))
  out = out.push(bash_case("sh-c", "sh -c 'egrep foo file'", shellrule_rule("egrep")))
  out = out.push(bash_case("bash-lc-chain", "bash -lc \"cd x && fgrep foo file\"", shellrule_rule("fgrep")))
  out = out.push(bash_case("eval", "eval jq . file.json", shellrule_rule("jq")))
  out = out.push(bash_case("if-condition", "if egrep -q foo file; then echo yes; fi", shellrule_rule("egrep")))
  out = out.push(bash_case("subshell", "(cd x && egrep foo file)", shellrule_rule("egrep")))
  out = out.push(bash_case("egrep-feeding-pipe", "egrep foo file | wc -l", shellrule_rule("egrep")))
  out = out.push(bash_case("jq-before-unclosed-quote", "jq . file.json; echo 'x", shellrule_rule("jq")))
  out = out.push(bash_case("pkill-full", "cd x && pkill -9 -f 'qemu-system.*stats'", shellrule_rule("pkill -f")))
  out = out.push(bash_case("pkill-exact", "pkill -x server", allow))
  out = out.push(bash_case("yes-background", "for i in 1 2 3; do yes > /dev/null & done", shellrule_rule("yes")))
  out = out.push(bash_case("yes-word", "echo yes", allow))
  out = out.push(bash_case("google-chrome-path", "BROWSER='/Applications/Google Chrome.app/Contents/MacOS/Google Chrome' make test", shellrule_rule("Google Chrome")))
  out = out.push(bash_case("google-chrome-word", "rg 'Google Chrome' docs", allow))
  out = out.push(bash_case("sed-in-place", "sed -i.bak 's/a/b/' file", shellrule_rule("sed -i")))
  out = out.push(bash_case("perl-in-place", "cd x && perl -pi -e 's/a/b/' file", shellrule_rule("perl -i")))
  out = out.push(bash_case("sed-print", "sed -n '10,20p' file", allow))
  out = out.push(bash_case("pipe-filter-grep", "git log --oneline | grep -c fix", allow))
  out = out.push(bash_case("pipe-filter-jq", "curl -s https://example.test | jq .", allow))
  out = out.push(bash_case("pipe-filter-find", "cd x && ls | find . -name a", allow))
  out = out.push(bash_case("pipe-filter-stderr", "make 2>&1 |& grep error", allow))
  out = out.push(bash_case("pipe-filter-chain", "cat file | head -3 | grep x | wc -l", allow))
  out = out.push(bash_case("pipe-filter-newline", "cat file |\n  grep x", allow))
  out = out.push(bash_case("rg-argument", "rg grep docs", allow))
  out = out.push(bash_case("rg-pattern", "rg -n 'find|jq' docs", allow))
  out = out.push(bash_case("git-grep", "git grep -n foo", allow))
  out = out.push(bash_case("git-c-grep", "git -C repo grep foo", allow))
  out = out.push(bash_case("subcommand-find", "docker run --rm busybox find /", allow))
  out = out.push(bash_case("subcommand-find-gh", "gh extension find", allow))
  out = out.push(bash_case("echo-mention", "echo \"find . -name a\"", allow))
  out = out.push(bash_case("quoted-pattern", "printf '%s\\n' 'grep foo'", allow))
  out = out.push(bash_case("heredoc-body", "cat <<EOF > notes.txt\ngrep foo\nfind .\nEOF", allow))
  out = out.push(bash_case("commit-message", "git commit -m \"$(cat <<'EOF'\nfix: find the grep\nEOF\n)\"", allow))
  out = out.push(bash_case("command-lookup", "command -v grep", allow))
  out = out.push(bash_case("comment", "ls # grep foo", allow))
  out = out.push(bash_case("unclosed-quote", "echo 'grep foo", allow))
  out = out.push(bash_case("ordinary", "ls -la", allow))
  out = out.push(event_case("non-bash-tool", {tool_name: "Edit", tool_input: {command: "grep foo"}}, allow))
  out = out.push(event_case("non-string-command", {tool_name: "Bash", tool_input: {command: ["grep", "foo"]}}, allow))
  out = out.push(event_case("string-tool-input", {tool_name: "Bash", tool_input: "grep foo"}, allow))
  out = out.push(raw_case("malformed", b"{not json", allow))
  out
}

proc resource_case(name: Str, event: Str, fields: Map[Any]) -> Case {
  Case(name: "resource/" + name, component: "resource", event: event, output: silent_rule(), payload_kind: "event", payload_fields: fields, native_only: true)
}

proc resource_cases() -> List[Case] {
  [resource_case("tool", "PostToolUse", bash_fields("ls")),
   resource_case("tool-failure", "PostToolUseFailure", bash_fields("exit 3")),
   resource_case("session-start", "SessionStart", {source: "startup"}),
   resource_case("prompt", "UserPromptSubmit", {prompt: "hi"}),
   Case(name: "resource/malformed", component: "resource", event: "PostToolUse", output: silent_rule(), payload_kind: "raw", payload_raw: b"{not json", native_only: true)]
}

## Returns every fixture case in component order.
export proc cases() -> List[Case] {
  disk_cases() + standards_cases() + mail_cases() + guard_cases() + shellrule_cases() + resource_cases()
}

proc event_payload(event_name: Str, world: rc.World, fields: Any) -> Result[Bytes, Error] {
  var data: Map[Any] = {hook_event_name: event_name, session_id: "s1", cwd: world.repo.display()}
  if fields != null {
    let table = match fields.require(Map[Any]) {
      Ok(value) => value
      Err(_) => { return Err(rc.invalid("payload fields are not an object")) }
    }
    for key in table.keys() {
      data = data.set(key, table[key])
    }
  }
  Ok(bytes.from_text(json.encode(data)?))
}

## Builds the stdin payload for a case.
export proc case_payload(case: Case, world: rc.World) -> Result[Bytes, Error] {
  if case.payload_kind == "raw" {
    return Ok(case.payload_raw)
  }
  if case.payload_kind == "event" {
    let event_name = if case.payload_event == "" { case.event } else { case.payload_event }
    return event_payload(event_name, world, case.payload_fields)
  }
  if case.payload_kind == "abs_path" {
    let event_name = if case.payload_event == "" { case.event } else { case.payload_event }
    var data: Map[Any] = {hook_event_name: event_name, session_id: "s1", cwd: world.repo.display(), tool_name: "Edit"}
    var input: Map[Any] = {}
    input = input.set("file_path", (world.repo / case.payload_arg).display())
    data = data.set("tool_input", input)
    if case.payload_fields != null {
      let table = match case.payload_fields.require(Map[Any]) {
        Ok(value) => value
        Err(_) => { return Err(rc.invalid("payload fields are not an object")) }
      }
      for key in table.keys() {
        data = data.set(key, table[key])
      }
    }
    return Ok(bytes.from_text(json.encode(data)?))
  }
  if case.payload_kind == "no_session" {
    var input: Map[Any] = {}
    input = input.set("file_path", (world.repo / "tool.py").display())
    var data: Map[Any] = {hook_event_name: "PostToolUse", cwd: world.repo.display(), tool_name: "Edit"}
    data = data.set("tool_input", input)
    return Ok(bytes.from_text(json.encode(data)?))
  }
  Err(rc.invalid("unknown payload kind: " + case.payload_kind))
}

proc build_agent_script() -> Str {
  r"""if args.is_empty() {
  eprint "fixture agent: missing command"
  exit 2
}
var names: List[Str] = []
for i in range(args.len() - 1) { names = names.push(args[i]) }
let command = args[args.len() - 1]
if !names.is_empty() {
  let agents_dir = env.get_or("FIXTURE_AGENTS", "")?
  let link = Path(agents_dir) / names[0]
  let script = env.get_or("FIXTURE_SCRIPT", "")?
  var argv = [link.display(), script]
  for i in range(1, names.len()) { argv = argv.push(names[i]) }
  argv = argv.push(command)
  let cmd = process.command_argv(link.display(), argv, stdin: p"/dev/stdin", stdout: p"/dev/stdout", stderr: p"/dev/stderr")
  match process.run(cmd) {
    Ok(status) => {
      let code = status.exit_code() ?? 1
      exit code
    }
    Err(error) => { eprint $error.message; exit 1 }
  }
}
let pid = process.current_pid()?
let temp = fs.tempdir()?
defer { let _ = temp.close() }
let table = temp.host_path()? / "ps"
let ps_env: Map[Bytes] = {LC_ALL: bytes.from_text("C")}
let ps_cmd = process.command_argv("ps", ["ps", "-axo", "pid=,ppid=,lstart=,comm="], env: ps_env, stdin: p"/dev/null", stdout: table, stderr: p"/dev/null", timeout: 10s)
let ps_status = process.run(ps_cmd)?
let ps_code = ps_status.exit_code() ?? 1
if ps_code != 0 { exit 1 }
let row = regex.compile("^\\s*(\\d+)\\s+(\\d+)\\s+(\\S+\\s+\\S+\\s+\\d+\\s+\\S+\\s+\\d+)\\s+(.+?)\\s*$")?
let content = table.read_text()?
var session = ""
for line in content.split("\n") {
  let hit = row.find(line)
  if hit.is_empty() { continue }
  let caps = row.captures(line)
  if (caps[1].parse_int() ?? -1) == pid {
    let digest = hash.sha256(bytes.from_text(caps[3])).hex()[0..16]
    let parts = caps[4].split("/")
    session = parts[parts.len() - 1] + "-" + f"{pid}" + "-" + digest
    break
  }
}
if session == "" { eprint "fixture agent is not in the process table"; exit 1 }
let record = env.get_or("FIXTURE_RECORD", "")?
let _ = Path(record).write(session)?
let message = env.get_or("FIXTURE_MESSAGE", "")?
if message != "" {
  let mail = env.get_or("FIXTURE_MAIL", "")?
  let path_text = env.get_or("PATH", "/usr/bin:/bin")?
  let path_parts = path_text.split(":")
  let sender_path = if path_parts.len() > 1 { path_parts[1..].join(separator: ":") } else { path_text }
  let mail_env: Map[Bytes] = {AGENT_MAIL_SESSION: bytes.from_text("sender"), PATH: bytes.from_text(sender_path)}
  let mail_cmd = process.command_argv(mail, [mail, "send", "fixture/" + session, message, "--json"], env: mail_env, stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null", timeout: 30s)
  let mail_status = process.run(mail_cmd)?
  let mail_code = mail_status.exit_code() ?? 1
  if mail_code != 0 { exit 1 }
}
let shell_cmd = process.command_argv("/bin/sh", ["/bin/sh", "-c", command], stdin: p"/dev/stdin", stdout: p"/dev/stdout", stderr: p"/dev/stderr")
match process.run(shell_cmd) {
  Ok(status) => {
    let code = status.exit_code() ?? 1
    exit code
  }
  Err(error) => { eprint $error.message; exit 1 }
}
"""
}

proc configure_host(world: rc.World, changes: Map[Str]) -> Result[Unit, Error] {
  let path = world.home / CONFIG
  let decoded = json.decode(path.read_text()?)?
  var data = rc.as_object(decoded, "host config")?
  for key in changes.keys() {
    data = data.set(key, changes[key])
  }
  path.write(json.encode(data)?)?
  Ok()
}

proc uncounted(world: rc.World) -> Unit {
  let _ = world.python_log.remove()
}

proc post_texts(world: rc.World, session: Str, kind: Str, texts: List[Str]) -> Result[Unit, Error] {
  for text in texts {
    rc.world_mail(world, "sender", [kind, f"{rc.MAIL_HOST}/{who(session, world)}", text])?
  }
  uncounted(world)
  Ok()
}

proc seed_cursor(world: rc.World, session: Str, text: Str) -> Result[Unit, Error] {
  let directory = world.home / ".local/state/agent-mail"
  directory.mkdir(parents: true)?
  directory.chmod(0o700)?
  let path = world.home / (mail_key(session) + ".json")
  path.write(text)?
  Ok()
}

proc via_flaky(world: rc.World, script: List[Str]) -> Result[rc.World, Error] {
  if let hub = world.hub {
    let flaky = rc.start_proxy(world.root, hub.proxy.port, script)?
    configure_host(world, {url: f"http://127.0.0.1:{flaky.port}"})?
    Ok({...world, flaky: flaky})
  } else {
    Err(rc.invalid("world has no hub"))
  }
}

proc under_setup(world: rc.World, nested: Bool) -> Result[Unit, Error] {
  let agents = world.root / "agents"
  agents.mkdir(parents: true)?
  let exe = rc.xsh_exe()?
  let real = match exe.resolve() {
    Ok(found) => found
    Err(_) => exe
  }
  fs.symlink(real, agents / "claude")?
  if nested {
    fs.symlink(real, agents / "codex")?
  }
  (world.root / "agent.xsh").write(build_agent_script())?
  Ok()
}

proc delivered_setup(world: rc.World, session: Str, text: Str) -> Result[Unit, Error] {
  post_texts(world, session, "send", [text])?
  var env_map = world.env
  env_map = env_map.set("AGENT_MAIL_SESSION", session)
  let first = rc.execute_outcome(rc.shell_argv("agent-mail hook PostToolUse"), b"{}", env_map, world.repo)?
  if first.exit_code != 0 {
    return Err(rc.invalid(f"delivered setup hook exited {first.exit_code}"))
  }
  check_output_rule(context_rule("PostToolUse", [text]), first.stdout)?
  uncounted(world)
  Ok()
}

proc mail_setup(world: rc.World, name: Str) -> Result[rc.World, Error] {
  if name == "mail/ready" {
    post_texts(world, "m-ready", "send", ["hello ready"])?
  } else if name == "mail/delivered-repeat" {
    delivered_setup(world, "m-repeat", "hello repeat")?
  } else if name == "mail/prompt-ready" {
    post_texts(world, "m-prompt", "send", ["hello prompt"])?
  } else if name == "mail/multiple" {
    post_texts(world, "@own", "send", ["first", "second", "third"])?
  } else if name == "mail/non-ascii" {
    post_texts(world, "@own", "send", [UNICODE_TEXT])?
  } else if name == "mail/escapes" {
    post_texts(world, "@own", "send", [ESCAPES_TEXT])?
  } else if name == "mail/concurrent" {
    post_texts(world, "@own", "send", ["one", "two", "three"])?
  } else if name == "mail/stop-open-ask" {
    post_texts(world, "m-ask", "ask", ["question"])?
  } else if name == "mail/stop-open-asks" {
    post_texts(world, "m-asks", "ask", ["first", "héllo ✓"])?
  } else if name == "mail/unauthorized" {
    configure_host(world, {token: "not-the-token"})?
  } else if name == "mail/negative-cursor" {
    seed_cursor(world, "m-neg", "-1")?
  } else if name == "mail/hub-busy-then-ok" {
    post_texts(world, "m-busy", "send", ["hello busy"])?
    return via_flaky(world, ["503"])
  } else if name == "mail/hub-busy-twice" {
    return via_flaky(world, ["503", "503"])
  } else if name == "mail/hub-hangs-up-then-ok" {
    post_texts(world, "m-hangup", "send", ["hello again"])?
    return via_flaky(world, ["close"])
  } else if name == "mail/hub-hangs-up-twice" {
    return via_flaky(world, ["close", "close"])
  } else if name == "mail/stop-busy-then-ok" {
    post_texts(world, "m-stopbusy", "ask", ["question"])?
    return via_flaky(world, ["503"])
  } else if name == "mail/unset-session" {
    under_setup(world, false)?
  } else if name == "mail/unset-session-nearest" {
    under_setup(world, true)?
  } else if name == "mail/https-reference" {
    let port = rc.free_port()?
    configure_host(world, {url: f"https://127.0.0.1:{port}"})?
  } else if name == "mail/insecure-credential" {
    (world.home / CONFIG).chmod(0o644)?
  } else if name == "mail/corrupt-cursor" {
    seed_cursor(world, "m-corrupt", "not json{")?
  } else if name == "mail/non-numeric-cursor" {
    seed_cursor(world, "m-text", "\"abc\"")?
  }
  Ok(world)
}

proc setup_case(case: Case, world: rc.World) -> Result[rc.World, Error] {
  if case.component == "disk" {
    disk_setup(world, case.name)
  } else if case.component == "standards" {
    standards_setup(world, case.name)
  } else if case.component == "mail" {
    mail_setup(world, case.name)
  } else {
    Ok(world)
  }
}

proc under_chain(name: Str) -> List[Str] {
  if name == "mail/unset-session-nearest" {
    ["claude", "codex"]
  } else {
    ["claude"]
  }
}

proc sender_command() -> Str {
  f"PATH=\"${{PATH#*:}}\" AGENT_MAIL_SESSION=sender {shlex.quote(rc.mail_launcher().display())} send \"fixture/$FIXTURE_TARGET\" \"hello between\" --json > /dev/null"
}

proc wrap_command(case: Case, command: Str) -> Str {
  if case.wrap == "sequence" {
    let sender = sender_command()
    f"( {command} ) && {sender} && ( {command} ) && ( {command} )"
  } else if case.wrap == "concurrently" {
    var parts: List[Str] = []
    for _ in range(4) {
      parts = parts.push(f"( {command} ) &")
    }
    parts.join(separator: " ") + " wait"
  } else if case.wrap == "under" {
    let chain = under_chain(case.name)
    let rest = if chain.len() > 1 { " " + chain[1] } else { "" }
    f"exec \"$FIXTURE_AGENTS/{chain[0]}\" \"$FIXTURE_SCRIPT\"{rest} {shlex.quote(command)}"
  } else {
    command
  }
}

## Builds the hook command for a case and variant.
export proc case_command(case: Case, variant: Str) -> Result[Str, Error] {
  var command = if variant in ["reference", "candidate"] {
    rc.reference_command(case.component, case.event)
  } else {
    rc.production_command(case.component, case.event)?
  }
  if case.available != null {
    command = rc.counters_command(command)?
  }
  Ok(wrap_command(case, command))
}

## Builds the environment for a case.
export proc case_environment(case: Case, world: rc.World) -> Result[Map[Str], Error] {
  var values = world.env
  if case.available != null {
    values = values.set("HOOK_FASTPATH_DISK_REFERENCE", rc.disk_reference())
    values = values.set("HOOK_FASTPATH_AVAILABLE", f"{case.available ?? 0}")
  }
  if case.session != "" {
    values = values.set("AGENT_MAIL_SESSION", case.session)
  }
  for key in case.env.keys() {
    values = values.set(key, case.env[key])
  }
  if case.env_mode == "alone" {
    let id = own(world)
    values = values.set("AGENT_MAIL_SESSION", id)
    values = values.set("FIXTURE_TARGET", id)
  } else if case.env_mode == "under" {
    values = values.set("FIXTURE_AGENTS", (world.root / "agents").display())
    values = values.set("FIXTURE_SCRIPT", (world.root / "agent.xsh").display())
    values = values.set("FIXTURE_RECORD", (world.root / "session").display())
    let message = if case.name == "mail/unset-session" { "hello unset" } else { "hello nested" }
    values = values.set("FIXTURE_MESSAGE", message)
    values = values.set("FIXTURE_MAIL", (world.home / ".local/bin/agent-mail").display())
  }
  Ok(values)
}

## Applies a mutation descriptor to a component command.
export proc apply_mutation(mutation: Mutation?, case: Case, command: Str) -> Result[Str, Error] {
  if mutation == null {
    return Ok(command)
  }
  let spec = mutation ?? Mutation(component: "", mode: "")
  if case.component != spec.component {
    return Ok(command)
  }
  if spec.mode == "replace" {
    Ok(spec.text)
  } else if spec.mode == "prefix" {
    Ok(spec.text + command)
  } else if spec.mode == "append" {
    Ok(command + spec.text)
  } else {
    Err(rc.invalid("unknown mutation mode: " + spec.mode))
  }
}

## Prepares a scratch world for a case and a chosen world directory name.
export proc prepare_case_named(case: Case, world_name: Str, root: Path, hub: rc.Hub, native: Path?, label: Str) -> Result[rc.World, Error] {
  let dir_name = world_name.replace("/", with: "-") + label
  var world = rc.new_world(root / dir_name, hub, native)?
  if case.mailbox != "none" {
    let url = if case.mailbox == "unreachable" {
      f"http://127.0.0.1:{rc.free_port()?}"
    } else {
      null
    }
    rc.enroll(world, url)?
  }
  world = setup_case(case, world)?
  Ok(world)
}

## Prepares a scratch world for a case.
export proc prepare_case(case: Case, root: Path, hub: rc.Hub, native: Path?, label: Str) -> Result[rc.World, Error] {
  prepare_case_named(case, case.name, root, hub, native, label)
}

proc stale_reference(world: rc.World, component: Str) -> Result[Unit, Error] {
  if component == "mail" {
    let checkout = world.root / "checkout"
    let launcher = checkout / rc.LINKS[".local/bin/agent-mail"]
    launcher.parent().mkdir(parents: true)?
    let source = (rc.root_path() / rc.LINKS[".local/bin/agent-mail"]).read_bytes()?
    launcher.write(bytes.concat([source, STALE_LINE]), mode: 0o755)?
    fs.symlink(rc.root_path() / "tools", checkout / "tools")?
    fs.symlink(rc.root_path() / "bootstrap", checkout / "bootstrap")?
    let installed = world.home / ".local/bin/agent-mail"
    installed.unlink()?
    fs.symlink(launcher, installed)?
  } else if component == "guard" {
    let checkout = world.root / "checkout"
    let relative = ".config/devin/hooks/subagent-bridge-guard"
    let edited = checkout / rc.LINKS[relative]
    edited.parent().mkdir(parents: true)?
    let source = (rc.root_path() / rc.LINKS[relative]).read_bytes()?
    edited.write(bytes.concat([source, STALE_LINE]), mode: 0o755)?
    let script_dest = checkout / (rc.LINKS[relative] + ".xsh")
    fs.symlink(rc.root_path() / (rc.LINKS[relative] + ".xsh"), script_dest)?
    fs.symlink(rc.root_path() / "bootstrap", checkout / "bootstrap")?
    let installed = world.home / relative
    installed.unlink()?
    fs.symlink(edited, installed)?
  } else {
    let checkout = world.root / "checkout"
    let relative = ".local/bin/agent-disk-pressure"
    let edited = checkout / rc.LINKS[relative]
    edited.parent().mkdir(parents: true)?
    let source = (rc.root_path() / rc.LINKS[relative]).read_bytes()?
    edited.write(bytes.concat([source, STALE_LINE]), mode: 0o755)?
    fs.symlink(rc.root_path() / "tools", checkout / "tools")?
    fs.symlink(rc.root_path() / "bootstrap", checkout / "bootstrap")?
    let installed = world.home / relative
    installed.unlink()?
    fs.symlink(edited, installed)?
  }
  Ok()
}

proc judge_case(case: Case, world: rc.World, result: rc.Outcome, before: Map[Bytes], after: Map[Bytes], requests: Int) -> Result[Unit, Error] {
  if result.exit_code != case.exit_code {
    return Err(rc.invalid(f"exit {result.exit_code}, expected {case.exit_code}"))
  }
  if !check_stderr(case, result.stderr) {
    return Err(rc.invalid(f"unexpected stderr ({result.stderr.len()} bytes): {result.stderr.decode_lossy().trim()}"))
  }
  check_output_rule(case.output, result.stdout)?
  let expected = expected_files(case, world)?
  let after_keys = after.keys() |> sort()
  let expected_keys = expected |> sort()
  if after_keys != expected_keys {
    let shown = show_json(after_keys)
    let wanted = show_json(expected_keys)
    return Err(rc.invalid(f"state files {shown} differ from the expected set {wanted}"))
  }
  for state in case.states {
    check_state_rule(state, world, before, after)?
  }
  if case.requests != null and requests != case.requests {
    return Err(rc.invalid(f"{requests} hub requests, expected {case.requests}"))
  }
  Ok()
}

## Runs one case variant and judges its observables.
export proc run_case(case: Case, root: Path, hub: rc.Hub, mutation: Mutation?, variant: Str, native: Path?, candidate: Path? = null) -> Result[rc.Outcome, Error] {
  var binary = native
  if variant == "corrupt-binary" {
    let corrupt = root / "corrupt-usr-hook"
    binary = corrupt
    if !(corrupt.exists()?) {
      corrupt.write(b"\x7fELF\x02\x01\x01\x00truncated", mode: 0o755)?
    }
  }
  let world_binary = if variant in ["native", "corrupt-binary", "stale-reference"] { binary } else { null }
  var world = prepare_case(case, root, hub, world_binary, "-" + variant)?
  if variant == "stale-reference" {
    stale_reference(world, case.component)?
  }
  if variant == "native" or variant == "stale-reference" {
    let program = if case.component == "mail" {
      let launcher_text = match rc.mail_launcher().read_text() {
        Ok(value) => value
        Err(_) => ""
      }
      if "xsh-run" in launcher_text or "uname -sm" in launcher_text { "uname" } else { "python3" }
    } else {
      "uname"
    }
    world = rc.count_starts(world, program)?
  }
  var active = case
  if case.native_only and variant != "native" {
    active = {...case, output: silent_rule()}
  }
  var command = case_command(case, variant)?
  command = apply_mutation(mutation, case, command)?
  let before = rc.world_files(world)?
  let requests_before = rc.world_requests(world)
  let payload = case_payload(case, world)?
  var env_map = case_environment(case, world)?
  let witness = world.root / "candidate-starts"
  if variant == "candidate" {
    if case.component != "disk" or case.available == null or candidate == null {
      return Err(rc.invalid("candidate requires a disk case and executable"))
    }
    let wrapper = world.root / "candidate-wrapper"
    let executable = candidate ?? p""
    wrapper.write("#!/bin/sh\nprintf x >> " + shlex.quote(witness.display()) + "\nexec " + shlex.quote(executable.display()) + " \"$@\"\n", mode: 0o755)?
    env_map = env_map.set("HOOK_FASTPATH_DISK_REFERENCE", wrapper.display())
  }
  let result = rc.execute_outcome(rc.shell_argv(command), payload, env_map, world.repo)?
  if variant == "candidate" {
    let starts = witness.read_text() ?? ""
    if starts != "x" { return Err(rc.invalid(f"candidate started {starts.byte_len()} times, expected 1")) }
  }
  if variant == "corrupt-binary" {
    if result.exit_code == 0 or result.stderr.len() == 0 or result.stdout.len() > 0 {
      return Err(rc.invalid(f"a corrupt usr-hook must fail loudly, got exit {result.exit_code}"))
    }
    let after_bad = rc.world_files(world)?
    if after_bad != before or rc.world_requests(world) != requests_before {
      return Err(rc.invalid("a corrupt usr-hook changed state"))
    }
    return Ok(result)
  }
  let after = rc.world_files(world)?
  judge_case(active, world, result, before, after, rc.world_requests(world) - requests_before)?
  if variant == "native" {
    let spawned = rc.python_spawns(world)
    let expected = if case.fallback { 1 } else { 0 }
    if spawned != expected {
      return Err(rc.invalid(f"native path started the reference {spawned} times, expected {expected}"))
    }
  }
  if variant == "stale-reference" and rc.python_spawns(world) != 1 {
    return Err(rc.invalid(f"usr-hook answered against a changed reference ({rc.python_spawns(world)} reference starts, expected 1)"))
  }
  Ok(result)
}

## Reports whether the host disk is below the pressure threshold.
export proc disk_low(world: rc.World) -> Result[Bool, Error] {
  let tool = world.home / ".local/bin/agent-disk-pressure"
  let argv = [tool.display(), "status"]
  let result = rc.execute_outcome(argv, b"", world.env, world.repo)?
  if result.exit_code != 0 and result.exit_code != 1 {
    return Err(rc.invalid("agent-disk-pressure status could not read the disk"))
  }
  Ok(result.exit_code == 1)
}
