##! Read subscription quota usage from agent CLIs.

use observe

const VERSION = "0.1.0"
const FOOTER = "Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"
const BAR_WIDTH = 20
const RPC_DEADLINE = 35s
const XFX_PURPOSES = ["primary", "auxiliary", "compaction", "aborted", "interrupted"]
const XFX_STATUSES = ["completed", "aborted", "interrupted", "failed"]
const XFX_EVENT_NAME = rx"^[A-Za-z0-9_.-]{1,64}$"

type Provider = {name: Str, title: Str, binary: Str}
type Window = {label: Str, used: Any, reset: Any, scale: Float}
type XfxTotal = {known_sum: Int?, unknown_rows: Int}
type XfxAcc = {known: Int, unknown: Int, known_rows: Int}
type XfxRow = {purpose: Str, status: Str, input_tokens: Int?, output_tokens: Int?,
                reasoning_tokens: Int?, cache_read_tokens: Int?, cache_write_tokens: Int?}
type XfxPurposes = {primary: Int, auxiliary: Int, compaction: Int, aborted: Int, interrupted: Int}
type XfxStatuses = {completed: Int, aborted: Int, interrupted: Int, failed: Int}
type XfxReport = {sessions: Int, requests: Int, duplicates: Int, without_request_id: Int, purposes: XfxPurposes,
                  statuses: XfxStatuses, input_tokens: XfxTotal, output_tokens: XfxTotal, reasoning_tokens: XfxTotal,
                  cache_read_tokens: XfxTotal, cache_write_tokens: XfxTotal}
type XfxSubscription = {configured: Bool, plan_usage: Bool, entitlement_cached: Bool, entitlement_expired: Bool,
                        limits_known: Bool, last_code: Str?, last_kind: Str?}
type Captured = {code: Int, out: Str, err: Str, timed_out: Bool}
type Response = {code: Int, body: Str}
type Account = {email: Any, org: Any, token: Str}

error Failure = Failed

pure providers() -> List[Provider] {
  [
    Provider(name: "claude", title: "Claude Code", binary: "claude"),
    Provider(name: "codex", title: "Codex", binary: "codex"),
    Provider(name: "muse", title: "Muse Code", binary: "muse"),
    Provider(name: "dsh", title: "DeepSeek API", binary: "dsh"),
    Provider(name: "agy", title: "Antigravity", binary: "agy"),
    Provider(name: "opencode", title: "OpenCode Go", binary: "opencode"),
    Provider(name: "openrouter", title: "OpenRouter", binary: "curl"),
    Provider(name: "vercel", title: "Vercel AI Gateway", binary: "curl"),
    Provider(name: "openai", title: "OpenAI API", binary: "curl"),
    Provider(name: "xfx", title: "XFX", binary: "xfx"),
    Provider(name: "xfx-subscription", title: "XFX subscription", binary: "xfx"),
  ]
}

pure provider_names() -> List[Str] { [item.name for item in providers()] }

const OPENAI_ADMIN_KEYS = "https://platform.openai.com/settings/organization/admin-keys"

pure help_text() -> Str {
  let listed = [f"  usage {item.name}\n    Read {item.title} usage.\n" for item in providers()].join("")
  let examples = [f"  usage {item.name}\n" for item in providers()].join("")
  "usage: usage [claude|codex|muse|dsh|agy|opencode|openrouter|vercel|openai|xfx|xfx-subscription|routing]\n\nRead subscription quota usage from Claude Code, Codex,\nMuse Code, OpenCode Go, and Antigravity, plus the DeepSeek API credit\nbalance, OpenRouter spend, Vercel AI Gateway credits/Token Pass, the\nspend limits and month-to-date cost of the OpenAI key in vault CODEX_API_KEY, XFX\nsession token usage and XFX subscription plan limits. API credit balances,\nsession token totals and subscription plan limits are separate and never\nsummed; unknown limits are not zero. With no provider, print the delegation tier routes or XFX-native tier pins\nthen query installed CLIs and gateways with available credentials (environment\nor unlocked vault). These reads do not submit a model prompt. Claude Code uses\nits undocumented OAuth usage endpoint and does not refresh credentials.\nOpenCode Go queries its hosted usage endpoint with the stored OAuth\ncredential. XFX reads local session observations through the XFX CLI and\nnever prints prompts or credentials. XFX subscription reads trusted-side\nplan limits through the XFX CLI without a prompt or credential output.\nOpenAI needs an Admin API key in vault OPENAI_ADMIN_KEY; create one at\n" + OPENAI_ADMIN_KEYS + "\n\nFull reference: usage -h\n\nOptions:\n  -h, --help  show this reference\n  --version   print the name and version; on a terminal also the maintainer footer\n\nProviders:\n" + listed + "\nCommands:\n  usage routing\n    Print subagent-bridge routes or XFX-native tier pins from the generated model policy.\n  usage version\n    Print the name and version; on a terminal also the maintainer footer.\n\nExamples:\n" + examples + "  usage routing\n  usage version\n"
}

pure member(value: Any, key: Str) -> Any {
  match value.require(Map[Any]) {
    Ok(table) => table.get(key) ?? null
    Err(_) => null
  }
}

pure has_member(value: Any, key: Str) -> Bool {
  match value.require(Map[Any]) {
    Ok(table) => key in table
    Err(_) => false
  }
}

pure is_object(value: Any) -> Bool {
  match value.require(Map[Any]) {
    Ok(_) => true
    Err(_) => false
  }
}

pure text_of(value: Any) -> Str? {
  match value.require(Str) {
    Ok(text) => text
    Err(_) => null
  }
}

pure is_text(value: Any) -> Bool {
  match value.require(Str) {
    Ok(_) => true
    Err(_) => false
  }
}

pure text_value(value: Any) -> Str { text_of(value) ?? "" }

pure min_int(left: Int, right: Int) -> Int { if left < right { left } else { right } }

pure max_int(left: Int, right: Int) -> Int { if left > right { left } else { right } }

pure list_of(value: Any) -> List[Any]? {
  match value.require(List[Any]) {
    Ok(items) => items
    Err(_) => null
  }
}

pure bool_of(value: Any) -> Bool? {
  match value.require(Bool) {
    Ok(flag) => flag
    Err(_) => null
  }
}

pure int_of(value: Any) -> Int? {
  match value.require(Int) {
    Ok(whole) => whole
    Err(_) => null
  }
}

pure number_of(value: Any) -> Float? {
  if value == null { return null }
  match value.require(Bool) {
    Ok(_) => { return null }
    Err(_) => {}
  }
  match value.require(Int) {
    Ok(whole) => { return whole.float() }
    Err(_) => {}
  }
  match value.require(Float) {
    Ok(number) => number
    Err(_) => null
  }
}

pure truthy(value: Any) -> Bool {
  if value == null { return false }
  match value.require(Bool) {
    Ok(flag) => { return flag }
    Err(_) => {}
  }
  match value.require(Str) {
    Ok(text) => { return text != "" }
    Err(_) => {}
  }
  match value.require(List[Any]) {
    Ok(items) => { return items.len() > 0 }
    Err(_) => {}
  }
  match value.require(Map[Any]) {
    Ok(table) => { return table.len() > 0 }
    Err(_) => {}
  }
  match number_of(value) {
    null => true
    number => number != 0.0
  }
}

pure display_text(value: Any) -> Str {
  if value == null { return "None" }
  match value.require(Str) {
    Ok(text) => { return text }
    Err(_) => {}
  }
  match value.require(Bool) {
    Ok(flag) => { return if flag { "True" } else { "False" } }
    Err(_) => {}
  }
  match value.require(Int) {
    Ok(whole) => { return f"{whole}" }
    Err(_) => {}
  }
  match value.require(Float) {
    Ok(number) => { return number.format() }
    Err(_) => {}
  }
  match json.encode(value) {
    Ok(text) => text
    Err(_) => ""
  }
}

pure pad_end(text: Str, width: Int) -> Str {
  var padded = text
  var size = text.count_chars()
  while size < width {
    padded = padded + " "
    size += 1
  }
  padded
}

pure pad_number(number: Int, width: Int) -> Str {
  var text = f"{number}"
  while text.byte_len() < width { text = "0" + text }
  text
}

pure repeat_text(text: Str, count: Int) -> Str {
  [text for _ in range(count)].join("")
}

pure strip_prefix(text: Str, prefix: Str) -> Str {
  if text.starts_with(prefix) { text[prefix.byte_len()..] } else { text }
}

pure strip_suffix(text: Str, suffix: Str) -> Str {
  if suffix != "" and text.ends_with(suffix) { text[0..text.byte_len() - suffix.byte_len()] } else { text }
}

pure has_control(token: Str) -> Bool {
  for index in range(token.byte_len()) {
    let code = token.byte_at(index) ?? 0
    if code == 10 or code == 13 or code == 0 { return true }
  }
  false
}

pure round_half_even(number: Float) -> Int {
  let floor = match number.floor() {
    Ok(whole) => whole
    Err(_) => 0
  }
  let fraction = number - floor.float()
  if fraction > 0.5 { return floor + 1 }
  if fraction < 0.5 { return floor }
  if floor % 2 == 0 { floor } else { floor + 1 }
}

pure ceil_int(number: Float) -> Int {
  match number.ceil() {
    Ok(whole) => whole
    Err(_) => 0
  }
}

proc failure(message: Str) -> Error { Failure.Failed(message) }

proc stream_color(descriptor: Int) -> Bool {
  match env.get("NO_COLOR") {
    Ok(_) => { return false }
    Err(_) => {}
  }
  let forced = env.get(if descriptor == 1 { "USAGE_COLOR_OUT" } else { "USAGE_COLOR_ERR" }) ?? ""
  if forced == "1" { return true }
  if forced == "0" { return false }
  unix.isatty(descriptor)
}

proc color_for(text: Str, code: Str, descriptor: Int) -> Str {
  if !stream_color(descriptor) { return text }
  "\u{1b}[" + code + "m" + text + "\u{1b}[0m"
}

proc color(text: Str, code: Str) -> Str { color_for(text, code, 1) }

proc now_seconds() -> Float { time.now().float() / 1000.0 }

const ISO = rx"^(\d{4})-(\d{2})-(\d{2})(?:[T ](\d{2})(?::(\d{2})(?::(\d{2})(?:[.,](\d+))?)?)?(?:([+-])(\d{2})(?::?(\d{2})(?::?(\d{2}))?)?)?)?$"

proc int_group(found: List[Str], index: Int) -> Int {
  match found[index].parse_int() {
    Ok(number) => number
    Err(_) => 0
  }
}

proc iso_seconds(text: Str) -> Float? {
  let found = ISO.captures(text.replace("Z", with: "+00:00"))
  if found.len() == 0 { return null }
  let zoned = found[8] != ""
  let epoch = match time.from_calendar(int_group(found, 1), int_group(found, 2), int_group(found, 3), int_group(found, 4), int_group(found, 5), int_group(found, 6), zoned or found[8] == "") {
    Ok(nanoseconds) => nanoseconds
    Err(_) => { return null }
  }
  var shift = 0
  if zoned {
    shift = int_group(found, 9) * 3600 + int_group(found, 10) * 60 + int_group(found, 11)
    if found[8] == "-" { shift = 0 - shift }
  }
  var fraction = 0.0
  if found[7] != "" {
    match ("0." + found[7]).parse_float() {
      Ok(number) => { fraction = number }
      Err(_) => {}
    }
  }
  (epoch / 1000000000 - shift).float() + fraction
}

proc timestamp_seconds(timestamp: Any, scale: Float) -> Float? {
  if is_text(timestamp) { return iso_seconds(text_value(timestamp)) }
  guard let number = number_of(timestamp) else { return null }
  number / scale
}

proc local_time(seconds: Float) -> Str {
  let nanoseconds = (seconds * 1000000000.0).round()
  match nanoseconds {
    Ok(epoch) => match time.format(epoch, "%Y-%m-%d %H:%M %Z") {
      Ok(text) => text
      Err(_) => "unknown"
    }
    Err(_) => "unknown"
  }
}

proc reset_seconds(timestamp: Any, scale: Float) -> Float? {
  guard let target = timestamp_seconds(timestamp, scale) else { return null }
  target - now_seconds()
}

proc reset_delay(timestamp: Any, scale: Float) -> Str {
  guard let remaining = reset_seconds(timestamp, scale) else { return "unknown" }
  if remaining <= 0.0 { return "now" }
  let minutes = ceil_int(remaining / 60.0)
  let days = minutes / 1440
  let hours = minutes % 1440 / 60
  let rest = minutes % 60
  var parts: List[Str] = []
  if days > 0 { parts = parts.push(f"{days}d") }
  if hours > 0 { parts = parts.push(f"{hours}h") }
  if rest > 0 or parts.len() == 0 { parts = parts.push(f"{rest}m") }
  parts.join("")
}

pure duration_name(minutes: Any) -> Str? {
  guard let count = number_of(minutes) else { return null }
  if count <= 0.0 { return null }
  if count == 300.0 { return "5h" }
  if count == 10080.0 { return "7d" }
  let whole = match count.floor() {
    Ok(number) => number
    Err(_) => { return null }
  }
  let days = whole / 1440
  let hours = whole % 1440 / 60
  let rest = whole % 60
  var parts: List[Str] = []
  if days > 0 { parts = parts.push(f"{days}d") }
  if hours > 0 { parts = parts.push(f"{hours}h") }
  if rest > 0 or parts.len() == 0 { parts = parts.push(f"{rest}m") }
  parts.join(" ")
}

pure usage_color_code(value: Float) -> Str {
  if value >= 100.0 { return "31" }
  if value >= 80.0 { return "33" }
  "32"
}

proc usage_bar(value: Any) -> Str {
  guard let number = number_of(value) else { return "" }
  let filled = min_int(BAR_WIDTH, max_int(0, round_half_even(number / 100.0 * BAR_WIDTH.float())))
  color(repeat_text("█", filled) + repeat_text("░", BAR_WIDTH - filled), usage_color_code(number))
}

proc percentage_text(value: Any) -> Str {
  guard let number = number_of(value) else {
    return if value == null { color("unknown", "2") } else { display_text(value) }
  }
  color(number.format(1) + "% used", usage_color_code(number))
}

proc reset_urgency_color(timestamp: Any, scale: Float) -> Str {
  guard let remaining = reset_seconds(timestamp, scale) else { return "2" }
  if remaining < 86400.0 { return "38;5;208" }
  if remaining > 259200.0 { return "32" }
  "33"
}

proc window_line(label: Str, used: Any, reset: Any, scale: Float) -> Str {
  let delay = reset_delay(reset, scale)
  let reset_text = color("resets in " + delay, reset_urgency_color(reset, scale))
  let bar = usage_bar(used)
  if bar != "" { return f"  {label}: {bar} {percentage_text(used)}, {reset_text}" }
  f"  {label}: {percentage_text(used)}, {reset_text}"
}

proc aligned_windows(rows: List[Window]) -> List[Str] {
  var width = 0
  for row in rows { width = max_int(width, row.label.count_chars()) }
  [window_line(pad_end(row.label, width), row.used, row.reset, row.scale) for row in rows]
}

pure normalize_window_label(raw: Any, fallback: Str) -> Str {
  guard let text = text_of(raw) else { return fallback }
  if text.trim() == "" { return fallback }
  let token = text.trim().upper()
  if "WEEK" in token { return "7d" }
  if "MONTH" in token { return "30d" }
  for key in ["SESSION", "ROLLING", "HOURLY", "5H", "FIVE"] {
    if key in token { return "5h" }
  }
  if "DAY" in token or "DAILY" in token { return "24h" }
  let cleaned = strip_prefix(text.trim(), "USAGE_PERIOD_TYPE_").replace("_", with: " ").trim()
  if cleaned != "" { cleaned } else { fallback }
}

proc deadline_after(seconds: Int) -> Result[Int, Error] {
  Ok(time.monotonic()? + seconds * 1000000000)
}

proc run_captured(target: Str, arguments: List[Str], input: Str, seconds: Int) -> Result[Captured, Error] {
  let resolved = match process.which(target) {
    Ok(found) => found
    Err(_) => { return Err(Failure.Failed(f"cannot run {target}: No such file or directory")) }
  }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let temp = scratch.host_path()?
  let out = fp"{temp}/stdout"
  let err = fp"{temp}/stderr"
  let command = process.command_argv(resolved, [target] + arguments, stdin: bytes.from_text(input), stdout: out, stderr: err, timeout: seconds * 1s)
  match process.run(command) {
    Ok(status) => {
      let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
      Ok(Captured(code: code, out: out.read_text()?, err: err.read_text()?, timed_out: false))
    }
    Err(problem) => {
      if "timed out" in problem.message { return Ok(Captured(code: 0 - 1, out: "", err: "", timed_out: true)) }
      Err(problem)
    }
  }
}

pure curl_header(header: Str) -> Str {
  "header = \"" + header.replace("\\", with: "\\\\").replace("\"", with: "\\\"") + "\"\n"
}

proc http_get(service: Str, token_label: Str, request_label: Str, token: Str, extra: List[Str], url: Str) -> Result[Response, Error] {
  let curl = match process.which("curl") {
    Ok(found) => found
    Err(_) => { return Err(Failure.Failed(f"curl is required to verify {service}'s HTTPS certificate")) }
  }
  if has_control(token) { return Err(Failure.Failed(f"{token_label} contains invalid header characters")) }
  let headers = ["Accept: application/json", "Authorization: Bearer " + token] + extra + ["User-Agent: dotfiles-usage/1"]
  let config = [curl_header(header) for header in headers].join("")
  let arguments = ["-q", "--silent", "--show-error", "--connect-timeout", "5", "--max-time", "12", "--config", "-", "--write-out", "\\n%{http_code}", url]
  let result = run_captured(curl.display(), arguments, config, 60)?
  if result.timed_out or result.code != 0 {
    let detail = if result.err.trim() != "" { result.err.trim() } else { f"curl exited with status {result.code}" }
    return Err(Failure.Failed(f"{request_label} failed: {detail}"))
  }
  let pieces = result.out.split("\n")
  let status = pieces[pieces.len() - 1]
  if pieces.len() < 2 or status.byte_len() != 3 { return Err(Failure.Failed("curl returned an invalid HTTP response")) }
  let code = match status.parse_int() {
    Ok(number) => number
    Err(_) => { return Err(Failure.Failed("curl returned an invalid HTTP response")) }
  }
  Ok(Response(code: code, body: pieces[0..pieces.len() - 1].join("\n")))
}

proc decode_object(text: Str, invalid: Str, shape: Str) -> Result[Any, Error] {
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(_) => { return Err(Failure.Failed(invalid)) }
  }
  if !is_object(decoded) { return Err(Failure.Failed(shape)) }
  Ok(decoded)
}

proc json_object(value: Any, message: Str) -> Result[Any, Error] {
  if !is_object(value) { return Err(Failure.Failed(message)) }
  Ok(value)
}

proc write_all(descriptor: Int, data: Bytes) -> Result[Unit, Error] {
  var rest = data
  while rest.len() > 0 {
    let written = unix.write_fd(descriptor, rest)?
    rest = rest.slice(written)
  }
  Ok()
}

type Reply = {result: Any, rest: Bytes}

proc read_rpc_response(reader: Int, buffer: Bytes, request_id: Int, deadline: Int) -> Result[Reply, Error] {
  var pending = buffer
  while true {
    var at = 0
    var found = 0 - 1
    while at < pending.len() and found < 0 {
      if pending.byte_at(at) == 10 { found = at }
      at += 1
    }
    if found < 0 {
      let remaining = (deadline - time.monotonic()?) / 1000000
      if remaining <= 0 { return Err(Failure.Failed("timed out waiting for the CLI response")) }
      let events = unix.poll_fd(reader, ["readable"], remaining)?
      if events.len() == 0 { return Err(Failure.Failed("timed out waiting for the CLI response")) }
      let chunk = unix.read_fd(reader, 65536)?
      if chunk.len() == 0 { return Err(Failure.Failed("the CLI closed its protocol output")) }
      pending = bytes.concat([pending, chunk])
      continue
    }
    let line = pending.slice(0, found)
    pending = pending.slice(found + 1)
    let text = match line.utf8() {
      Ok(decoded) => decoded
      Err(_) => { return Err(Failure.Failed("the CLI returned invalid protocol JSON")) }
    }
    let message = match json.decode(text) {
      Ok(decoded) => decoded
      Err(_) => { return Err(Failure.Failed("the CLI returned invalid protocol JSON")) }
    }
    if !is_object(message) { return Err(Failure.Failed("the CLI returned a non-object protocol message")) }
    let identifier = number_of(member(message, "id"))
    if identifier == null or identifier != request_id.float() { continue }
    if has_member(message, "error") {
      return Err(Failure.Failed(text_of(member(member(message, "error"), "message")) ?? "request failed"))
    }
    return Ok(Reply(result: member(message, "result"), rest: pending))
  }
  Err(Failure.Failed("timed out waiting for the CLI response"))
}

proc rpc_seconds() -> Int {
  match (env.get("USAGE_RPC_TIMEOUT_SECONDS") ?? "35").parse_int() {
    Ok(seconds) => seconds
    Err(_) => 35
  }
}

proc stop_child(child: ProcessHandle) -> Result[Unit, Error] {
  match process.wait_timeout([child], 2s) {
    Ok(done) => {
      if done == null {
        let _ = child.cancel("TERM", 2s)
      }
    }
    Err(_) => {}
  }
  Ok()
}

proc query_rpc(name: Str, arguments: List[Str], method: Str, experimental: Bool) -> Result[Any, Error] {
  let resolved = match process.which(name) {
    Ok(found) => found
    Err(_) => { return Err(Failure.Failed(f"cannot run {name}: No such file or directory")) }
  }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let directory = scratch.host_path()?
  let into = fp"{directory}/in"
  let outof = fp"{directory}/out"
  let fifos = [into.display(), outof.display()]
  run mkfifo @fifos
  let deadline = deadline_after(rpc_seconds())?
  let reader = unix.open_fd(outof, false, true)?
  defer { let _ = unix.close_fd(reader) }
  let stub = unix.open_fd(into, false, true)?
  let writer = unix.open_fd(into, true)?
  defer { let _ = unix.close_fd(writer) }
  let child = spawn process.command_argv(resolved, [name] + arguments, stdin: into, stdout: outof, stderr: p"/dev/stderr", stderr_append: true)?
  let _ = unix.close_fd(stub)
  defer { let _ = stop_child(child) }
  let flag = if experimental { "true" } else { "false" }
  write_all(writer, bytes.from_text("{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"initialize\",\"params\":{\"clientInfo\":{\"name\":\"usage\",\"version\":\"1\"},\"capabilities\":{\"experimentalApi\":" + flag + "}}}\n"))?
  let first = read_rpc_response(reader, bytes.from_text(""), 1, deadline)?
  write_all(writer, bytes.from_text("{\"jsonrpc\":\"2.0\",\"method\":\"initialized\",\"params\":{}}\n"))?
  write_all(writer, bytes.from_text("{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"" + method + "\",\"params\":{}}\n"))?
  let second = read_rpc_response(reader, first.rest, 2, deadline)?
  Ok(second.result)
}

type ClaudeReport = {plan: Any, usage: Any}
type OpenCodeReport = {email: Any, org: Any, usage: Any}
type AgyReport = {report: Any, groups: Any}

proc operating_system() -> Str {
  let name = run.text uname -s
  name.trim()
}

proc normalize_nfc(text: Str) -> Result[Str, Error] {
  var ascii = true
  for index in range(text.byte_len()) {
    if (text.byte_at(index) ?? 0) >= 128 { ascii = false }
  }
  if ascii { return Ok(text) }
  let converted = run_captured("iconv", ["-f", "UTF-8-MAC", "-t", "UTF-8"], text, 10)?
  if converted.code != 0 { return Ok(text) }
  Ok(converted.out)
}

proc claude_service() -> Result[Str, Error] {
  let configured = env.get("CLAUDE_CONFIG_DIR") ?? ""
  let secure = env.get("CLAUDE_SECURESTORAGE_CONFIG_DIR") ?? ""
  let directory = if secure != "" { secure } else { configured }
  if directory == "" { return Ok("Claude Code-credentials") }
  let normalized = normalize_nfc(directory)?
  let digest = bytes.from_text(normalized).sha256().hex()
  Ok("Claude Code-credentials-" + digest[0..8])
}

proc read_claude_credentials() -> Result[Any, Error] {
  let platform_name = operating_system()
  var contents = ""
  if platform_name == "Darwin" {
    let service = claude_service()?
    if process.which("security") is Err(_) { return Err(Failure.Failed("macOS Keychain command `security` is unavailable")) }
    let result = run_captured("security", ["find-generic-password", "-s", service, "-w"], "", 600)?
    if result.timed_out or result.code != 0 { return Err(Failure.Failed("Claude Code OAuth credentials were not found in Keychain")) }
    contents = result.out
  } else if platform_name == "Linux" {
    let configured = env.get("CLAUDE_CONFIG_DIR") ?? ""
    let home = env.get("HOME") ?? ""
    let directory = if configured == "" { f"{home}/.claude" } else if configured == "~" { home } else if configured.starts_with("~/") { f"{home}/{configured[2..]}" } else { configured }
    let credential_path = fp"{directory}/.credentials.json"
    if !credential_path.exists()? { return Err(Failure.Failed("Claude Code OAuth credentials were not found")) }
    contents = match credential_path.read_text() {
      Ok(text) => text
      Err(problem) => { return Err(Failure.Failed(f"cannot read Claude Code credentials: {problem.message}")) }
    }
  } else {
    return Err(Failure.Failed("Claude Code subscription usage supports macOS and Linux"))
  }
  let credentials = match json.decode(contents) {
    Ok(value) => value
    Err(_) => { return Err(Failure.Failed("Claude Code credential store contains invalid JSON")) }
  }
  let oauth = member(credentials, "claudeAiOauth")
  if !is_object(oauth) or !is_text(member(oauth, "accessToken")) {
    return Err(Failure.Failed("Claude Code credential store has no OAuth subscription token"))
  }
  Ok(oauth)
}

proc claude_windows(result: Any) -> List[Window] {
  var windows: List[Window] = []
  let limits = list_of(member(result, "limits")) ?? []
  for item in limits {
    if !is_object(item) { continue }
    guard let percent = number_of(member(item, "percent")) else { continue }
    guard let kind = text_of(member(item, "kind")) else { continue }
    let model = member(member(item, "scope"), "model")
    var model_name = ""
    if is_text(model) {
      model_name = text_value(model)
    } else if is_object(model) {
      let display = member(model, "display_name")
      model_name = if truthy(display) { display_text(display) } else { if truthy(member(model, "id")) { display_text(member(model, "id")) } else { "" } }
    }
    var label = ""
    if kind == "session" {
      label = "5h"
    } else if kind == "weekly_all" {
      label = "7d"
    } else if kind == "weekly_scoped" and model_name != "" {
      label = "7d " + model_name
    } else {
      label = kind.replace("_", with: " ")
      if model_name != "" { label = label + " " + model_name }
    }
    windows = windows.push(Window(label: label, used: percent, reset: member(item, "resets_at"), scale: 1.0))
  }
  if windows.len() > 0 { return windows }
  match result.require(Map[Any]) {
    Err(_) => {}
    Ok(table) => {
      for {key: key, value: item} in table {
        var label = ""
        if key == "five_hour" {
          label = "5h"
        } else if key == "seven_day" {
          label = "7d"
        } else if key.starts_with("seven_day_") {
          label = "7d " + strip_prefix(key, "seven_day_").replace("_", with: " ")
        } else {
          continue
        }
        if !is_object(item) { continue }
        guard let percent = number_of(member(item, "utilization")) else { continue }
        windows = windows.push(Window(label: label, used: percent, reset: member(item, "resets_at"), scale: 1.0))
      }
    }
  }
  windows
}

proc query_claude() -> Result[ClaudeReport, Error] {
  let oauth = read_claude_credentials()?
  let token = text_value(member(oauth, "accessToken"))
  let response = http_get("Anthropic", "Claude Code OAuth token", "Claude usage request", token, ["anthropic-beta: oauth-2025-04-20"], "https://api.anthropic.com/api/oauth/usage")?
  if response.code == 401 or response.code == 403 { return Err(Failure.Failed("Anthropic rejected the OAuth token; open Claude Code to refresh the login")) }
  if response.code == 429 { return Err(Failure.Failed("Anthropic rate-limited the usage request; try again later")) }
  if response.code < 200 or response.code >= 300 { return Err(Failure.Failed(f"Anthropic usage endpoint returned HTTP {response.code}")) }
  let usage = decode_object(response.body, "Anthropic returned invalid usage JSON", "Anthropic returned an invalid usage response")?
  if claude_windows(usage).len() == 0 { return Err(Failure.Failed("Anthropic returned no recognized quota windows")) }
  Ok(ClaudeReport(plan: member(oauth, "subscriptionType"), usage: usage))
}

proc query_codex() -> Result[Any, Error] {
  let result = query_rpc("codex", ["app-server", "--stdio"], "account/rateLimits/read", true)?
  json_object(result, "Codex returned an invalid usage response")
}

proc muse_last_observed() -> Any {
  match query_rpc("muse", ["serve", "--no-session-log"], "usage/read", true) {
    Ok(value) => value
    Err(_) => null
  }
}

proc run_muse_usage() -> Result[Any, Error] {
  let result = match run_captured("muse", ["usage", "--json"], "", 20) {
    Ok(captured) => captured
    Err(problem) => { return Err(Failure.Failed(f"cannot run Muse usage: {problem.message}")) }
  }
  if result.timed_out { return Err(Failure.Failed("Muse usage request timed out after 20 seconds")) }
  if result.code != 0 {
    let detail = if result.err.trim() != "" { result.err.trim() } else if result.out.trim() != "" { result.out.trim() } else { "command failed" }
    return Err(Failure.Failed(detail))
  }
  let decoded = match json.decode(result.out) {
    Ok(value) => value
    Err(_) => { return Err(Failure.Failed("Muse returned invalid usage JSON")) }
  }
  if !is_object(decoded) { return Err(Failure.Failed("Muse returned an invalid usage response")) }
  Ok(decoded)
}

pure muse_allowance_complete(result: Any) -> Bool {
  let allowance = member(result, "allowance")
  if !is_object(allowance) { return false }
  number_of(member(member(allowance, "window"), "usedPercent")) != null or number_of(member(member(allowance, "weekly"), "usedPercent")) != null
}

proc muse_last_observed_usage() -> Any {
  let fallback = muse_last_observed()
  if is_object(fallback) and is_object(member(fallback, "usage")) { return fallback }
  null
}

pure muse_failure_reason(result: Any) -> Str {
  if is_object(result) {
    let primary = member(result, "reason")
    let reason = if truthy(primary) { primary } else { member(result, "hint") }
    let text = text_of(reason) ?? ""
    if text.trim() != "" {
      if text.trim() == "server_sent_no_usage" { return "Muse server sent no usage; this is usually transient, try again in a bit" }
      return text.trim()
    }
  }
  "Muse returned no subscription quota"
}

proc query_muse() -> Result[Any, Error] {
  var result: Any = null
  match run_muse_usage() {
    Ok(value) => { result = value }
    Err(problem) => {
      let observed = muse_last_observed_usage()
      if observed != null { return Ok(observed) }
      return Err(problem)
    }
  }
  if muse_allowance_complete(result) { return Ok(result) }
  time.sleep(2s)?
  match run_muse_usage() {
    Ok(retried) => {
      if muse_allowance_complete(retried) { return Ok(retried) }
      result = retried
    }
    Err(_) => {}
  }
  let observed = muse_last_observed_usage()
  if observed != null { return Ok(observed) }
  Err(Failure.Failed(muse_failure_reason(result)))
}

proc vault_secret() -> Result[Str, Error] {
  if process.which("vault") is Err(_) { return Err(Failure.Failed("set DEEPSEEK_API_KEY or install vault with that entry")) }
  let result = run_captured("vault", ["DEEPSEEK_API_KEY", "--", "sh", "-c", "printf %s \"$DEEPSEEK_API_KEY\""], "", 10)?
  if result.timed_out { return Err(Failure.Failed("vault timed out after 10 seconds")) }
  if result.code != 0 {
    return Err(Failure.Failed(if result.err.trim() != "" { result.err.trim() } else { "vault could not provide DEEPSEEK_API_KEY" }))
  }
  if result.out == "" { return Err(Failure.Failed("vault returned an empty DEEPSEEK_API_KEY")) }
  Ok(result.out)
}

proc read_deepseek_api_key() -> Result[Str, Error] {
  let token = env.get("DEEPSEEK_API_KEY") ?? ""
  if token != "" { return Ok(token) }
  vault_secret()
}

proc query_dsh() -> Result[Any, Error] {
  let token = read_deepseek_api_key()?
  let response = http_get("DeepSeek", "DeepSeek API key", "DeepSeek balance request", token, [], "https://api.deepseek.com/user/balance")?
  if response.code == 401 or response.code == 403 { return Err(Failure.Failed("DeepSeek rejected the API key")) }
  if response.code == 402 { return Err(Failure.Failed("DeepSeek reports insufficient API balance")) }
  if response.code == 429 { return Err(Failure.Failed("DeepSeek rate-limited the balance request; try again later")) }
  if response.code < 200 or response.code >= 300 { return Err(Failure.Failed(f"DeepSeek balance endpoint returned HTTP {response.code}")) }
  let decoded = match json.decode(response.body) {
    Ok(value) => value
    Err(_) => { return Err(Failure.Failed("DeepSeek returned invalid balance JSON")) }
  }
  if !is_object(decoded) or bool_of(member(decoded, "is_available")) == null { return Err(Failure.Failed("DeepSeek returned an invalid balance response")) }
  guard let balances = list_of(member(decoded, "balance_infos")) else { return Err(Failure.Failed("DeepSeek returned no balance information")) }
  for balance in balances {
    if !is_object(balance) { return Err(Failure.Failed("DeepSeek returned an invalid balance entry")) }
    for field in ["currency", "total_balance", "granted_balance", "topped_up_balance"] {
      if !is_text(member(balance, field)) { return Err(Failure.Failed("DeepSeek returned an invalid balance entry")) }
    }
  }
  Ok(decoded)
}

proc gateway_vault(name: Str) -> Result[Str, Error] {
  let result = run_captured("vault", ["get", name], "", 3)?
  if result.timed_out or result.code != 0 or result.out.trim() == "" {
    return Err(Failure.Failed(f"vault could not provide {name}"))
  }
  Ok(result.out.trim())
}

# An Admin API key in the environment would reach every worker started from it, so only vault may hold one.
pure gateway_names(provider: Str) -> List[Str] {
  match provider {
    "openrouter" => ["OPENROUTER_API_KEY"]
    "openai" => []
    else => ["VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY", "VERCEL_OIDC_TOKEN"]
  }
}

pure gateway_vault_names(provider: Str) -> List[Str] {
  match provider {
    "openrouter" => ["OPENROUTER_API_KEY"]
    "openai" => ["OPENAI_ADMIN_KEY"]
    else => ["VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY"]
  }
}

pure gateway_missing(provider: Str) -> Str {
  match provider {
    "openrouter" => "set OPENROUTER_API_KEY or unlock its vault entry"
    "openai" => f"an ordinary API key cannot read its own budget; create an Admin API key with the scopes api.usage.read and api.management.read at {OPENAI_ADMIN_KEYS} and store it with `vault set OPENAI_ADMIN_KEY`"
    else => "set AI_GATEWAY_API_KEY (or VERCEL_TOKEN_PASS_API_KEY / VERCEL_OIDC_TOKEN) or unlock the gateway vault entry"
  }
}

proc gateway_candidate(provider: Str) -> Bool {
  for name in gateway_names(provider) {
    if (env.get(name) ?? "") != "" { return true }
  }
  process.which("vault") is Ok(_)
}

proc gateway_key(provider: Str) -> Result[Str, Error] {
  let names = gateway_names(provider)
  for name in names {
    let token = env.get(name) ?? ""
    if token != "" { return Ok(token) }
  }
  if process.which("vault") is Ok(_) {
    for name in gateway_vault_names(provider) {
      match gateway_vault(name) {
        Ok(token) => { return Ok(token) }
        Err(_) => {}
      }
    }
  }
  Err(Failure.Failed(gateway_missing(provider)))
}

proc gateway_get(service: Str, token: Str, url: Str) -> Result[Response, Error] {
  http_get(service, service + " API key", service + " usage request", token, [], url)
}

proc gateway_json(service: Str, token: Str, url: Str) -> Result[Any, Error] { gateway_object(service, gateway_get(service, token, url)?) }

proc gateway_object(service: Str, response: Response) -> Result[Any, Error] {
  if response.code == 401 or response.code == 403 { return Err(Failure.Failed(f"{service} rejected the credential or denied usage access")) }
  if response.code == 429 { return Err(Failure.Failed(f"{service} rate-limited the usage request; try again later")) }
  if response.code < 200 or response.code >= 300 { return Err(Failure.Failed(f"{service} usage endpoint returned HTTP {response.code}")) }
  decode_object(response.body, service + " returned invalid usage JSON", service + " returned an invalid usage response")
}

proc money_number(value: Any) -> Float? {
  if is_text(value) {
    return match text_value(value).parse_float() {
      Ok(number) => number
      Err(_) => null
    }
  }
  number_of(value)
}

proc usd(value: Any) -> Str {
  guard let number = money_number(value) else { return "unknown" }
  "USD " + number.format(4)
}

type RouterReport = {key: Any, credits: Any, separate_credential: Bool}

proc query_openrouter(token: Str) -> Result[RouterReport, Error] {
  let response = gateway_json("OpenRouter", token, "https://openrouter.ai/api/v1/key")?
  let key = member(response, "data")
  if !is_object(key) or money_number(member(key, "usage")) == null {
    return Err(Failure.Failed("OpenRouter returned no recognized key usage"))
  }
  let management = env.get("OPENROUTER_MANAGEMENT_API_KEY") ?? ""
  let credits = match gateway_json("OpenRouter", if management != "" { management } else { token }, "https://openrouter.ai/api/v1/credits") {
    Ok(report) => member(report, "data")
    Err(_) => null
  }
  Ok(RouterReport(key: key, credits: credits, separate_credential: management != "" and management != token))
}

const OPENAI_URL = "https://api.openai.com/v1/organization"
const OPENAI_ID = rx"^[A-Za-z0-9_-]+$"
const OPENAI_REDACTED = rx"^(sk-[A-Za-z0-9_-]*)[.*]+([A-Za-z0-9_-]+)$"

type OpenAiKey = {project: Str, project_name: Str, id: Str, name: Str, redacted: Str, active: Bool, expires: Any, limit: Any}
type OpenAiBudget = {scope: Str, spent: Float, limit: Any}
type OpenAiReport = {key: OpenAiKey, budgets: List[OpenAiBudget], others: List[OpenAiBudget], admin: OpenAiKey?, month_end: Int}

proc openai_id(value: Any) -> Result[Str, Error] {
  let id = text_value(value)
  if OPENAI_ID.matches(id) { Ok(id) } else { Err(Failure.Failed("OpenAI returned an invalid object ID")) }
}

# Every object of a list that is paged by the last object ID.
proc openai_list(token: Str, path: Str) -> Result[List[Any], Error] {
  var found: List[Any] = []
  var after = ""
  while true {
    let page = gateway_json("OpenAI", token, f"{OPENAI_URL}/{path}?limit=100{after}")?
    guard let entries = list_of(member(page, "data")) else { return Err(Failure.Failed("OpenAI returned an invalid list")) }
    found += entries
    if bool_of(member(page, "has_more")) != true { return Ok(found) }
    let next = f"&after={openai_id(member(page, "last_id"))?}"
    if next == after { return Err(Failure.Failed("OpenAI returned the same list page twice")) }
    after = next
  }
  Ok(found)
}

proc openai_key(entry: Any, project: Str, project_name: Str) -> Result[OpenAiKey, Error] {
  Ok(OpenAiKey(project:, project_name:, id: openai_id(member(entry, "id"))?, name: text_of(member(entry, "name")) ?? "unnamed",
    redacted: text_value(member(entry, "redacted_value")), active: member(entry, "status") != "inactive", expires: member(entry, "expires_at"), limit: member(entry, "spend_limit")))
}

proc openai_keys(token: Str) -> Result[List[OpenAiKey], Error] {
  var found: List[OpenAiKey] = []
  for project in openai_list(token, "projects")? {
    let id = openai_id(member(project, "id"))?
    for entry in openai_list(token, f"projects/{id}/api_keys")? { found = found.push(openai_key(entry, id, text_of(member(project, "name")) ?? id)?) }
  }
  Ok(found)
}

# OpenAI names a key only by its redacted value.
pure openai_fits(key: OpenAiKey, secret: Str) -> Bool {
  let shown = OPENAI_REDACTED.captures(key.redacted)
  shown.len() > 0 and secret.starts_with(shown[1]) and secret.ends_with(shown[2])
}

# The Admin API key's own record, which a restricted key may be refused.
proc openai_admin(token: Str) -> OpenAiKey? {
  let entries = openai_list(token, "admin_api_keys") ?? { |_| return null }
  let keys = [openai_key(entry, "", "") ?? { |_| return null } for entry in entries]
  let found = [key for key in keys if openai_fits(key, token)]
  if found.len() == 1 { found[0] } else { null }
}

# A project or organization without a limit has no such object.
proc openai_limit(token: Str, path: Str) -> Result[Any, Error] {
  let response = gateway_get("OpenAI", token, f"{OPENAI_URL}/{path}")?
  if response.code == 404 { return Ok(null) }
  gateway_object("OpenAI", response)
}

proc query_openai(token: Str) -> Result[OpenAiReport, Error] {
  let secret = gateway_vault("CODEX_API_KEY")?
  let keys = openai_keys(token)?
  let fitting = [key for key in keys if openai_fits(key, secret)]
  if fitting.len() != 1 { return Err(Failure.Failed(f"{fitting.len()} keys that the Admin API key can see match vault CODEX_API_KEY; expected one")) }
  let key = fitting[0]
  let today = time.to_calendar_ms(time.now(), utc: true)?
  let start = time.from_calendar(today.year, today.month, 1, 0, 0, 0, true)? / 1000000000
  let month_end = time.from_calendar(today.year + today.month / 12, today.month % 12 + 1, 1, 0, 0, 0, true)? / 1000000000
  var by_key: Map[Float] = {}
  var by_project = 0.0
  var total = 0.0
  var after = ""
  while true {
    let page = gateway_json("OpenAI", token, f"{OPENAI_URL}/costs?start_time={start}&limit=31&group_by=project_id&group_by=api_key_id{after}")?
    guard let days = list_of(member(page, "data")) else { return Err(Failure.Failed("OpenAI returned invalid costs")) }
    for day in days {
      guard let results = list_of(member(day, "results")) else { return Err(Failure.Failed("OpenAI returned invalid costs")) }
      for result in results {
        let amount = member(result, "amount")
        let value = money_number(member(amount, "value"))
        if value == null or text_value(member(amount, "currency")).lower() != "usd" { return Err(Failure.Failed("OpenAI returned a cost that is not in USD")) }
        total += value
        if text_value(member(result, "project_id")) == key.project { by_project += value }
        let spender = text_value(member(result, "api_key_id"))
        by_key[spender] = (by_key.get(spender) ?? 0.0) + value
      }
    }
    if bool_of(member(page, "has_more")) != true { break }
    let cursor = text_value(member(page, "next_page"))
    if !rx"^[A-Za-z0-9_=-]+$".matches(cursor) or f"&page={cursor}" == after { return Err(Failure.Failed("OpenAI returned an invalid costs page")) }
    after = f"&page={cursor}"
  }
  Ok(OpenAiReport(key:, budgets: [
    OpenAiBudget(scope: "key", spent: by_key.get(key.id) ?? 0.0, limit: key.limit),
    OpenAiBudget(scope: "project", spent: by_project, limit: openai_limit(token, f"projects/{key.project}/spend_limit")?),
    OpenAiBudget(scope: "organization", spent: total, limit: openai_limit(token, "spend_limit")?),
  ], others: [OpenAiBudget(scope: f"other key {quoted(other.name)} of project {quoted(other.project_name)}", spent: by_key.get(other.id) ?? 0.0, limit: other.limit) for other in keys if other.active and other.id != key.id],
    admin: openai_admin(token), month_end:))
}

proc query_vercel(token: Str) -> Result[Any, Error] {
  let report = gateway_json("Vercel AI Gateway", token, "https://ai-gateway.vercel.sh/v1/credits")?
  if money_number(member(report, "balance")) == null and money_number(member(report, "total_used")) == null and !is_object(member(report, "token_pass")) {
    return Err(Failure.Failed("Vercel AI Gateway returned no recognized credit information"))
  }
  Ok(report)
}

proc agy_groups(result: Any) -> Any {
  if !is_object(result) { return null }
  let command = member(result, "command")
  if is_object(command) {
    let data = member(command, "data")
    if is_object(data) {
      let groups = member(data, "groups")
      if list_of(groups) != null { return groups }
    }
  }
  let structured = member(result, "structured_output")
  if is_object(structured) {
    let inner = member(structured, "data")
    let container = if is_object(inner) { inner } else { structured }
    let groups = member(container, "groups")
    if list_of(groups) != null { return groups }
  }
  null
}

proc query_agy() -> Result[AgyReport, Error] {
  let result = run_captured("agy", ["-p", "/usage", "--output-format", "json", "--print-timeout", "30s"], "", 35)?
  if result.timed_out { return Err(Failure.Failed("agy -p /usage timed out after 35 seconds")) }
  if result.code != 0 { return Err(Failure.Failed(if result.err.trim() != "" { result.err.trim() } else { "command failed" })) }
  let decoded = match json.decode(result.out) {
    Ok(value) => value
    Err(_) => { return Err(Failure.Failed("Antigravity returned invalid JSON")) }
  }
  if is_object(decoded) and member(decoded, "status") == "ERROR" {
    let failure_text = member(decoded, "error")
    let response = member(decoded, "response")
    let detail = if truthy(failure_text) { failure_text } else if truthy(response) { response } else { "usage read failed" }
    return Err(Failure.Failed(display_text(detail)))
  }
  let groups = agy_groups(decoded)
  var report: Any = null
  if is_object(decoded) {
    report = member(decoded, "response")
    if !is_text(report) {
      let structured = member(decoded, "structured_output")
      report = if is_text(structured) { structured } else { null }
    }
  }
  let blank = !is_text(report) or text_value(report).trim() == ""
  if blank and !truthy(groups) { return Err(Failure.Failed("Antigravity returned no quota report")) }
  Ok(AgyReport(report: report, groups: groups))
}

type OcWindow = {label: Str, percent: Float, reset: Any, status: Str}
proc read_opencode_account() -> Result[Any, Error] {
  let result = match run_captured("opencode", ["auth", "export"], "", 15) {
    Ok(captured) => captured
    Err(problem) => { return Err(Failure.Failed(f"cannot run OpenCode auth export: {problem.message}")) }
  }
  if result.timed_out { return Err(Failure.Failed("OpenCode auth export timed out")) }
  if result.code != 0 { return Err(Failure.Failed(if result.err.trim() != "" { result.err.trim() } else { "auth export failed" })) }
  let decoded = match json.decode(result.out) {
    Ok(value) => value
    Err(_) => { return Err(Failure.Failed("OpenCode auth export returned invalid JSON")) }
  }
  guard let entries = list_of(decoded) else { return Err(Failure.Failed("OpenCode auth export returned an invalid credential list")) }
  var fallback: Any = null
  for entry in entries {
    if !is_object(entry) { continue }
    if member(entry, "integrationID") != "opencode" { continue }
    let value = member(entry, "value")
    if !is_object(value) { continue }
    if !is_text(member(value, "access")) { continue }
    if truthy(member(entry, "active")) { return Ok(entry) }
    if fallback == null { fallback = entry }
  }
  if fallback == null { return Err(Failure.Failed("OpenCode Go login not found; run `opencode auth login`")) }
  Ok(fallback)
}

proc opencode_windows(result: Any) -> List[OcWindow] {
  let usage = member(result, "usage")
  var windows: List[OcWindow] = []
  if !is_object(usage) { return windows }
  for pair in [["rolling", "5h"], ["weekly", "7d"], ["monthly", "30d"]] {
    let window = member(usage, pair[0])
    if !is_object(window) { continue }
    guard let percent = number_of(member(window, "percent")) else { continue }
    windows = windows.push(OcWindow(label: pair[1], percent: percent, reset: member(window, "resetsAt"), status: text_of(member(window, "status")) ?? ""))
  }
  windows
}

proc query_opencode() -> Result[OpenCodeReport, Error] {
  let account = read_opencode_account()?
  let value = member(account, "value")
  let token = text_of(member(value, "access")) ?? ""
  let metadata = member(value, "metadata")
  let response = http_get("OpenCode", "OpenCode OAuth token", "OpenCode usage request", token, [], "https://opencode.ai/zen/go/v1/usage")?
  if response.code == 401 or response.code == 403 { return Err(Failure.Failed("OpenCode rejected the stored credential; run `opencode auth login` to refresh the login")) }
  if response.code == 429 { return Err(Failure.Failed("OpenCode rate-limited the usage request; try again later")) }
  if response.code < 200 or response.code >= 300 { return Err(Failure.Failed(f"OpenCode usage endpoint returned HTTP {response.code}")) }
  let result = decode_object(response.body, "OpenCode returned invalid usage JSON", "OpenCode returned an invalid usage response")?
  if opencode_windows(result).len() == 0 { return Err(Failure.Failed("OpenCode returned no recognized quota windows")) }
  let email = member(metadata, "email")
  let org = member(metadata, "orgName")
  Ok(OpenCodeReport(email: if is_text(email) { email } else { null }, org: if is_text(org) { org } else { null }, usage: member(result, "usage")))
}

proc heading(title: Str) -> Str { color(title, "1;36") }

proc no_quota() -> Str { "  " + color("no subscription quota returned", "33") }

proc render_codex(result: Any) -> List[Str] {
  var lines = [heading("Codex")]
  let buckets = member(result, "rateLimitsByLimitId")
  var bucket: Any = if is_object(buckets) { member(buckets, "codex") } else { null }
  if !truthy(bucket) { bucket = member(result, "rateLimits") }
  if !is_object(bucket) { return lines.push(no_quota()) }
  let plan = member(bucket, "planType")
  if truthy(plan) { lines = lines.push(f"  plan: {display_text(plan)}") }
  var rows: List[Window] = []
  for slot in ["primary", "secondary"] {
    let window = member(bucket, slot)
    if !is_object(window) { continue }
    var label = duration_name(member(window, "windowDurationMins")) ?? normalize_window_label(slot, slot)
    if label == "primary" { label = "5h" }
    if label == "secondary" { label = "7d" }
    rows = rows.push(Window(label: label, used: member(window, "usedPercent"), reset: member(window, "resetsAt"), scale: 1.0))
  }
  if rows.len() == 0 { return lines.push(no_quota()) }
  lines + aligned_windows(rows)
}

proc render_claude(report: ClaudeReport) -> List[Str] {
  var lines = [heading("Claude Code")]
  if truthy(report.plan) { lines = lines.push(f"  plan: {display_text(report.plan)}") }
  lines + aligned_windows(claude_windows(report.usage))
}

proc render_muse(result: Any) -> List[Str] {
  var lines = [heading("Muse Code")]
  let allowance = member(result, "allowance")
  if is_object(allowance) {
    let tier = member(allowance, "tier")
    if truthy(tier) { lines = lines.push(f"  plan: {display_text(tier)}") }
    var rows: List[Window] = []
    let current = member(allowance, "window")
    let weekly = member(allowance, "weekly")
    if is_object(current) and number_of(member(current, "usedPercent")) != null {
      rows = rows.push(Window(label: "5h", used: member(current, "usedPercent"), reset: member(current, "resetsAtMs"), scale: 1000.0))
    }
    if is_object(weekly) and number_of(member(weekly, "usedPercent")) != null {
      rows = rows.push(Window(label: "7d", used: member(weekly, "usedPercent"), reset: member(weekly, "resetsAtMs"), scale: 1000.0))
    }
    if rows.len() > 0 { return lines + aligned_windows(rows) }
    return lines.push(no_quota())
  }
  let usage = member(result, "usage")
  if !is_object(usage) { return lines.push(no_quota()) }
  if truthy(member(usage, "tier")) { lines = lines.push(f"  plan: {display_text(member(usage, "tier"))}") }
  lines = lines.push("  " + color("(last observed)", "2"))
  var rows: List[Window] = []
  let current = member(usage, "window")
  let weekly = member(usage, "weekly")
  if is_object(current) {
    let label = duration_name(member(current, "windowDurationMins")) ?? "current window"
    rows = rows.push(Window(label: label, used: member(current, "usedPercent"), reset: member(current, "resetsAtMs"), scale: 1000.0))
  }
  if is_object(weekly) {
    rows = rows.push(Window(label: "7d", used: member(weekly, "usedPercent"), reset: member(weekly, "resetsAtMs"), scale: 1000.0))
  }
  lines + aligned_windows(rows)
}

proc render_dsh(result: Any) -> List[Str] {
  var lines = [heading("DeepSeek API")]
  let available = truthy(member(result, "is_available"))
  let label = if available { "available for API requests" } else { "insufficient for API requests" }
  lines = lines.push("  " + color(label, if available { "32" } else { "31" }))
  for balance in list_of(member(result, "balance_infos")) ?? [] {
    lines = lines.push(f"  {display_text(member(balance, "currency"))}: {display_text(member(balance, "total_balance"))} total ({display_text(member(balance, "granted_balance"))} granted, {display_text(member(balance, "topped_up_balance"))} topped up)")
  }
  lines
}

proc render_openrouter(report: RouterReport) -> List[Str] {
  let key = report.key
  var lines = [heading("OpenRouter"), "  current API key (UTC periods, OpenRouter credits)"]
  for pair in [["usage_daily", "today"], ["usage_weekly", "this week"], ["usage_monthly", "this month"], ["usage", "lifetime"]] {
    lines = lines.push(f"  {pair[1]}: {usd(member(key, pair[0]))}")
  }
  let limit = member(key, "limit")
  if money_number(limit) != null {
    let reset = text_of(member(key, "limit_reset")) ?? "lifetime"
    lines = lines.push(f"  key cap ({reset}): {usd(limit)}; remaining: {usd(member(key, "limit_remaining"))}")
  } else if has_member(key, "limit") and limit == null {
    lines = lines.push("  key cap: none (other budgets may apply)")
  }
  let effective = member(key, "effective_budget")
  if money_number(member(effective, "remaining_usd")) != null {
    let scope = text_of(member(effective, "scope")) ?? "unknown"
    let reset = text_of(member(effective, "reset_interval")) ?? "lifetime"
    lines = lines.push(f"  effective budget ({scope}, {reset}): {usd(member(effective, "remaining_usd"))} remaining of {usd(member(effective, "limit_usd"))}")
    if member(effective, "resets_at") != null {
      lines = lines.push(f"  effective budget resets in {reset_delay(member(effective, "resets_at"), 1.0)}")
    }
  }
  let byok = money_number(member(key, "byok_usage"))
  if byok != null and byok > 0.0 {
    lines = lines.push(f"  external BYOK spend (separate): today {usd(member(key, "byok_usage_daily"))}, week {usd(member(key, "byok_usage_weekly"))}, month {usd(member(key, "byok_usage_monthly"))}, lifetime {usd(byok)}")
  }
  let free = member(key, "free_model_daily_requests")
  if number_of(member(free, "limit")) != null and number_of(member(free, "remaining")) != null {
    lines = lines.push(f"  free-model requests remaining today (tier counter): {display_text(member(free, "remaining"))} / {display_text(member(free, "limit"))}")
  }
  let total = money_number(member(report.credits, "total_credits"))
  let used = money_number(member(report.credits, "total_usage"))
  if total != null and used != null {
    lines = lines.push(f"  account credits remaining: {usd(total - used)}; lifetime spend: {usd(used)}")
    if report.separate_credential {
      lines = lines.push("  account credits read using separate management credential")
    }
  } else {
    lines = lines.push("  account credits: unavailable (may require OPENROUTER_MANAGEMENT_API_KEY)")
  }
  lines
}

pure quoted(text: Str) -> Str { json.encode(text) ?? "unnamed" }

# A key that ends within two weeks stands out.
proc openai_expiry(expires: Any) -> Str {
  guard let end = number_of(expires) else { return "never expires" }
  let left = end - now_seconds()
  if left <= 0.0 { return color(f"expired {local_time(end)}", "31") }
  let text = f"expires {local_time(end)} (in {reset_delay(expires, 1.0)})"
  if left < 1209600.0 { color(text, "33") } else { text }
}

proc openai_left(budget: OpenAiBudget) -> Float? {
  guard let cents = number_of(member(budget.limit, "threshold_amount")) else { return null }
  let left = cents / 100.0 - budget.spent
  if left > 0.0 { left } else { 0.0 }
}

proc openai_budget_line(budget: OpenAiBudget) -> Str {
  let spent = f"  {budget.scope} this month (UTC): {usd(budget.spent)} recorded"
  if budget.limit == null { return f"{spent}; no spend limit" }
  guard let left = openai_left(budget) else { return f"{spent}; spend limit unknown" }
  let blocked = if member(member(budget.limit, "enforcement"), "status") == "enforcing" { color("; blocking requests now", "31") } else { "" }
  f"{spent} of {usd((number_of(member(budget.limit, "threshold_amount")) ?? 0.0) / 100.0)}; estimated remaining: {usd(left)}{blocked}"
}

proc render_openai(report: OpenAiReport) -> List[Str] {
  let key = report.key
  let state = if key.active { "" } else { color("inactive, ", "31") }
  var lines = [heading("OpenAI API"), f"  vault CODEX_API_KEY is key {quoted(key.name)} of project {quoted(key.project_name)}: {state}{openai_expiry(key.expires)}"]
  lines += [openai_budget_line(budget) for budget in report.budgets]
  var tightest = ""
  var least = 0.0
  for budget in report.budgets {
    guard let left = openai_left(budget) else { continue }
    if tightest == "" or left < least {
      tightest = budget.scope
      least = left
    }
  }
  if tightest == "" {
    lines = lines.push("  " + color("no known hard cap: neither an OpenAI spend limit nor the bridge bounds what this key can spend", "31"))
  } else {
    lines += [
      f"  this key can spend about {usd(least)} more before the {tightest} limit; the month ends in {reset_delay(report.month_end, 1.0)}",
      "  at a limit OpenAI answers 429: a bridge turn stopped at its first request moves to the next route, a later one fails and keeps its edits",
    ]
  }
  lines += [openai_budget_line(budget) for budget in report.others]
  lines = lines.push(if report.admin == null { "  vault OPENAI_ADMIN_KEY: details unavailable" } else {
    f"  vault OPENAI_ADMIN_KEY is key {quoted(report.admin.name)}: {openai_expiry(report.admin.expires)}"
  })
  lines.push("  not reported by OpenAI: prepaid credit balance, auto-recharge, and what the admin key may change; recorded cost can lag")
}

proc render_vercel(report: Any) -> List[Str] {
  var lines = [heading("Vercel AI Gateway"), f"  team credits remaining: {usd(member(report, "balance"))}", f"  team lifetime AI Gateway credits used: {usd(member(report, "total_used"))}"]
  let pass = member(report, "token_pass")
  if is_object(pass) {
    lines = lines.push(f"  Token Pass remaining: {usd(member(pass, "remaining"))}; resets in {reset_delay(member(pass, "resets_at"), 1.0)}")
    let window = member(pass, "window")
    if is_object(window) {
      let limit = money_number(member(window, "limit"))
      let used = money_number(member(window, "used"))
      lines = lines.push(f"  Token Pass 5h window: {usd(used)} / {usd(limit)}")
      let reset = member(window, "resets_at")
      if reset == null and used == 0.0 {
        lines = lines.push("  5h window inactive; starts on first eligible request")
      } else if limit != null and limit > 0.0 and used != null {
        lines = lines.push(window_line("5h", used / limit * 100.0, reset, 1.0))
      }
    }
  }
  lines
}

proc xfx_token_acc_add(acc: XfxAcc, value: Int?) -> XfxAcc {
  if let number = value {
    return XfxAcc(known: acc.known + number, unknown: acc.unknown, known_rows: acc.known_rows + 1)
  }
  XfxAcc(known: acc.known, unknown: acc.unknown + 1, known_rows: acc.known_rows)
}

proc xfx_token_total(acc: XfxAcc) -> XfxTotal {
  XfxTotal(known_sum: if acc.known_rows == 0 { null } else { acc.known }, unknown_rows: acc.unknown)
}

proc xfx_token_text(total: XfxTotal) -> Str {
  if let sum = total.known_sum {
    if total.unknown_rows == 0 { return f"{sum}" }
    return f"{sum} ({total.unknown_rows} unknown)"
  }
  if total.unknown_rows == 0 { return "-" }
  f"unknown ({total.unknown_rows})"
}

proc xfx_optional_int(raw: Any, field: Str) -> Result[Int?, Error] {
  if !has_member(raw, field) { return Err(Failure.Failed(f"XFX telemetry request row is missing {field}")) }
  let value = member(raw, field)
  if value == null { return Ok(null) }
  match value.require(Int) {
    Ok(number) => Ok(number)
    Err(_) => Err(Failure.Failed(f"XFX telemetry request row has a non-integer {field}"))
  }
}

proc parse_xfx_row(raw: Any) -> Result[XfxRow, Error] {
  if !is_object(raw) { return Err(Failure.Failed("XFX telemetry returned an invalid request row")) }
  guard let purpose = text_of(member(raw, "purpose")) else {
    return Err(Failure.Failed("XFX telemetry request row has no purpose"))
  }
  if !(purpose in XFX_PURPOSES) { return Err(Failure.Failed(f"XFX telemetry request row has unknown purpose {purpose}")) }
  guard let status = text_of(member(raw, "status")) else {
    return Err(Failure.Failed("XFX telemetry request row has no status"))
  }
  if !(status in XFX_STATUSES) { return Err(Failure.Failed(f"XFX telemetry request row has unknown status {status}")) }
  Ok(XfxRow(purpose: purpose, status: status,
            input_tokens: xfx_optional_int(raw, "input_tokens")?, output_tokens: xfx_optional_int(raw, "output_tokens")?,
            reasoning_tokens: xfx_optional_int(raw, "reasoning_tokens")?,
            cache_read_tokens: xfx_optional_int(raw, "cache_read_tokens")?,
            cache_write_tokens: xfx_optional_int(raw, "cache_write_tokens")?))
}

proc run_xfx_telemetry(root: Str, document: Map[Any]) -> Result[Any, Error] {
  let runner = fp"{root}/tools/xfx-telemetry/run.sh"
  if !(runner.is_file() ?? false) { return Err(Failure.Failed(f"missing XFX telemetry runner: {runner.display()}")) }
  let payload = json.encode(document)?
  let result = run_captured("sh", [runner.display(), "--json", "-"], payload, 60)?
  if result.timed_out { return Err(Failure.Failed("XFX telemetry timed out")) }
  if result.code != 0 {
    let detail = result.err.trim()
    return Err(Failure.Failed(if detail != "" { detail } else { f"XFX telemetry exited with status {result.code}" }))
  }
  let decoded = match json.decode(result.out) {
    Ok(value) => value
    Err(_) => { return Err(Failure.Failed("XFX telemetry returned invalid JSON")) }
  }
  if text_of(member(decoded, "schema")) != "xfx.telemetry/v1" {
    return Err(Failure.Failed("XFX telemetry returned an unexpected report"))
  }
  Ok(decoded)
}

proc query_xfx() -> Result[XfxReport, Error] {
  let root = env.get("USAGE_ROOT") ?? ""
  if root == "" { return Err(Failure.Failed("usage must be started through its launcher")) }
  let home = env.get("HOME") ?? ""
  if home == "" { return Err(Failure.Failed("HOME is not set")) }
  let documents = match observe.documents(Path(home)) {
    Ok(found) => found
    Err(problem) => {
      if problem.message.starts_with("no XFX session store") {
        return Ok(XfxReport(sessions: 0, requests: 0, duplicates: 0, without_request_id: 0,
                            purposes: XfxPurposes(primary: 0, auxiliary: 0, compaction: 0, aborted: 0, interrupted: 0),
                            statuses: XfxStatuses(completed: 0, aborted: 0, interrupted: 0, failed: 0),
                            input_tokens: XfxTotal(known_sum: null, unknown_rows: 0),
                            output_tokens: XfxTotal(known_sum: null, unknown_rows: 0),
                            reasoning_tokens: XfxTotal(known_sum: null, unknown_rows: 0),
                            cache_read_tokens: XfxTotal(known_sum: null, unknown_rows: 0),
                            cache_write_tokens: XfxTotal(known_sum: null, unknown_rows: 0)))
      }
      return Err(Failure.Failed(problem.message), cause: problem)
    }
  }
  var seen: Map[Str] = {}
  var duplicates = 0
  var without_request_id = 0
  var requests = 0
  var completed = 0
  var aborted_status = 0
  var interrupted_status = 0
  var failed_status = 0
  var primary = 0
  var auxiliary = 0
  var compaction = 0
  var aborted = 0
  var interrupted = 0
  var input_acc = XfxAcc(known: 0, unknown: 0, known_rows: 0)
  var output_acc = XfxAcc(known: 0, unknown: 0, known_rows: 0)
  var reasoning_acc = XfxAcc(known: 0, unknown: 0, known_rows: 0)
  var read_acc = XfxAcc(known: 0, unknown: 0, known_rows: 0)
  var write_acc = XfxAcc(known: 0, unknown: 0, known_rows: 0)
  for item in documents {
    let telemetry = run_xfx_telemetry(root, item.document)?
    if let collapsed = int_of(member(member(telemetry, "duplicates"), "rows_collapsed")) { duplicates += collapsed }
    for raw in list_of(member(telemetry, "requests")) ?? [] {
      if !is_object(raw) { return Err(Failure.Failed("XFX telemetry returned an invalid request row")) }
      let canonical = json.encode(raw)?
      if let identifier = text_of(member(raw, "request_id")) {
        if identifier == "" { return Err(Failure.Failed("XFX telemetry returned an empty request_id")) }
        match seen.get(identifier) {
          Ok(previous) => {
            if previous != canonical {
              return Err(Failure.Failed(f"conflicting duplicate request_id {identifier} in XFX session usage"))
            }
            duplicates += 1
            continue
          }
          Err(_) => {}
        }
        seen[identifier] = canonical
      } else {
        without_request_id += 1
      }
      let row = parse_xfx_row(raw)?
      requests += 1
      match row.purpose {
        "primary" => { primary += 1 }
        "auxiliary" => { auxiliary += 1 }
        "compaction" => { compaction += 1 }
        "aborted" => { aborted += 1 }
        else => { interrupted += 1 }
      }
      match row.status {
        "completed" => { completed += 1 }
        "aborted" => { aborted_status += 1 }
        "interrupted" => { interrupted_status += 1 }
        else => { failed_status += 1 }
      }
      input_acc = xfx_token_acc_add(input_acc, row.input_tokens)
      output_acc = xfx_token_acc_add(output_acc, row.output_tokens)
      reasoning_acc = xfx_token_acc_add(reasoning_acc, row.reasoning_tokens)
      read_acc = xfx_token_acc_add(read_acc, row.cache_read_tokens)
      write_acc = xfx_token_acc_add(write_acc, row.cache_write_tokens)
    }
  }
  Ok(XfxReport(sessions: documents.len(), requests: requests, duplicates: duplicates,
               without_request_id: without_request_id,
               purposes: XfxPurposes(primary: primary, auxiliary: auxiliary, compaction: compaction, aborted: aborted,
                                     interrupted: interrupted),
               statuses: XfxStatuses(completed: completed, aborted: aborted_status, interrupted: interrupted_status,
                                     failed: failed_status),
               input_tokens: xfx_token_total(input_acc), output_tokens: xfx_token_total(output_acc),
               reasoning_tokens: xfx_token_total(reasoning_acc), cache_read_tokens: xfx_token_total(read_acc),
               cache_write_tokens: xfx_token_total(write_acc)))
}

proc render_xfx(report: XfxReport) -> List[Str] {
  let p = report.purposes
  let s = report.statuses
  var lines = [heading("XFX")]
  lines = lines.push(f"  sessions: {report.sessions}")
  lines = lines.push(f"  requests: {report.requests} (primary {p.primary}, auxiliary {p.auxiliary}, compaction {p.compaction}, aborted {p.aborted}, interrupted {p.interrupted})")
  lines = lines.push(f"  statuses: completed {s.completed}, aborted {s.aborted}, interrupted {s.interrupted}, failed {s.failed}")
  lines = lines.push(f"  input_tokens: {xfx_token_text(report.input_tokens)}")
  lines = lines.push(f"  output_tokens: {xfx_token_text(report.output_tokens)}")
  lines = lines.push(f"  reasoning_tokens: {xfx_token_text(report.reasoning_tokens)}")
  lines = lines.push(f"  cache_read_tokens: {xfx_token_text(report.cache_read_tokens)}")
  lines = lines.push(f"  cache_write_tokens: {xfx_token_text(report.cache_write_tokens)}")
  if report.duplicates > 0 { lines = lines.push(f"  duplicate requests collapsed: {report.duplicates}") }
  if report.without_request_id > 0 { lines = lines.push(f"  requests without request_id: {report.without_request_id}") }
  lines
}

proc xfx_required_bool(value: Any, field: Str) -> Result[Bool, Error] {
  if let flag = bool_of(value) { return Ok(flag) }
  Err(Failure.Failed(f"XFX subscription status has a missing or non-boolean {field}"))
}

proc parse_xfx_subscription(text: Str) -> Result[XfxSubscription, Error] {
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(_) => { return Err(Failure.Failed("XFX subscription status returned invalid JSON")) }
  }
  if !is_object(decoded) { return Err(Failure.Failed("XFX subscription status returned an invalid response")) }
  let configured = xfx_required_bool(member(decoded, "configured"), "configured")?
  let plan_usage = xfx_required_bool(member(decoded, "plan_usage"), "plan_usage")?
  let entitlement = member(decoded, "entitlement")
  if !is_object(entitlement) { return Err(Failure.Failed("XFX subscription status is missing entitlement")) }
  let cached = xfx_required_bool(member(entitlement, "cached"), "entitlement.cached")?
  let expired = xfx_required_bool(member(entitlement, "expired"), "entitlement.expired")?
  let limits = member(decoded, "limits")
  if !is_object(limits) { return Err(Failure.Failed("XFX subscription status is missing limits")) }
  let limits_known = xfx_required_bool(member(limits, "known"), "limits.known")?
  let raw_event = member(limits, "last_event")
  var last_code: Str? = null
  var last_kind: Str? = null
  if raw_event != null {
    if !is_object(raw_event) { return Err(Failure.Failed("XFX subscription status has an invalid limits.last_event")) }
    let code = text_of(member(raw_event, "code")) ?? ""
    if !XFX_EVENT_NAME.matches(code) { return Err(Failure.Failed("XFX subscription status has an invalid limits.last_event code")) }
    let kind = text_of(member(raw_event, "kind")) ?? ""
    if !XFX_EVENT_NAME.matches(kind) { return Err(Failure.Failed("XFX subscription status has an invalid limits.last_event kind")) }
    last_code = code
    last_kind = kind
  }
  Ok(XfxSubscription(configured: configured, plan_usage: plan_usage, entitlement_cached: cached,
                      entitlement_expired: expired, limits_known: limits_known, last_code: last_code,
                      last_kind: last_kind))
}

proc query_xfx_subscription() -> Result[XfxSubscription, Error] {
  if (env.get("HOME") ?? "") == "" { return Err(Failure.Failed("HOME is not set")) }
  let result = match run_captured("xfx", ["subscription", "status", "--json"], "", 20) {
    Ok(captured) => captured
    Err(problem) => { return Err(Failure.Failed(f"XFX subscription status cannot run: {problem.message}")) }
  }
  if result.timed_out { return Err(Failure.Failed("XFX subscription status timed out after 20 seconds")) }
  if result.code != 0 {
    return Err(Failure.Failed(f"XFX subscription status exited with status {result.code}"))
  }
  parse_xfx_subscription(result.out)
}

proc render_xfx_subscription(report: XfxSubscription) -> List[Str] {
  let configured = if report.configured { "yes" } else { "no" }
  let plan_usage = if report.plan_usage { "yes" } else { "no" }
  var entitlement = "uncached"
  if report.entitlement_cached {
    entitlement = if report.entitlement_expired { "cached (expired)" } else { "cached (fresh)" }
  }
  let limits = if report.limits_known { "known" } else { "unknown" }
  var lines = [heading("XFX subscription (plan limits)")]
  lines = lines.push(f"  configured: {configured}")
  lines = lines.push(f"  plan usage: {plan_usage}")
  lines = lines.push(f"  entitlement: {entitlement}")
  lines = lines.push(f"  limits: {limits}")
  if let code = report.last_code {
    let kind = report.last_kind ?? "unknown"
    lines = lines.push(f"  last plan-limit event: {code} ({kind})")
  }
  lines
}

proc agy_bucket_used(bucket: Any) -> Any {
  if !is_object(bucket) { return null }
  var remaining = member(bucket, "remaining_fraction")
  if remaining == null { remaining = member(bucket, "remainingFraction") }
  guard let fraction = number_of(remaining) else {
    for key in ["usedPercent", "used_percent", "percent", "usage_percent"] {
      let candidate = number_of(member(bucket, key))
      if candidate != null { return candidate }
    }
    return null
  }
  (1.0 - fraction) * 100.0
}

proc agy_bucket_reset(bucket: Any) -> Any {
  if !is_object(bucket) { return null }
  for key in ["reset_time", "resetTime", "resetsAt", "reset_at", "reset"] {
    let value = member(bucket, key)
    if value != null { return value }
  }
  null
}

proc agy_windows(report: AgyReport) -> List[Window] {
  var windows: List[Window] = []
  for entry in list_of(report.groups) ?? [] {
    if !is_object(entry) { continue }
    let raw_name = text_of(member(entry, "name")) ?? ""
    let name = raw_name.trim()
    for bucket in list_of(member(entry, "buckets")) ?? [] {
      if !is_object(bucket) { continue }
      let bucket_id = text_of(member(bucket, "id")) ?? "quota"
      let window_label = normalize_window_label(member(bucket, "window"), normalize_window_label(member(bucket, "name"), bucket_id))
      let label = if name != "" { window_label + " " + name } else { window_label }
      windows = windows.push(Window(label: label, used: agy_bucket_used(bucket), reset: agy_bucket_reset(bucket), scale: 1.0))
    }
  }
  if windows.len() > 0 { return windows }
  guard let text = text_of(report.report) else { return windows }
  if text.trim() == "" { return windows }
  for line in text.trim().lines() {
    if line.trim() == "" { continue }
    let parts = line.split("\t")
    if parts.len() < 4 { continue }
    let group_name = parts[0].trim()
    let bucket_name = parts[1].trim()
    var used: Any = null
    match strip_suffix(parts[2].trim(), "%").trim().parse_float() {
      Ok(number) => { used = 100.0 - number }
      Err(_) => {}
    }
    let window_label = normalize_window_label(bucket_name, if group_name != "" { group_name } else { bucket_name })
    let label = if group_name != "" { window_label + " " + group_name } else { window_label }
    let reset = parts[3].trim()
    windows = windows.push(Window(label: label, used: used, reset: if reset != "" { reset } else { null }, scale: 1.0))
  }
  windows
}

proc render_agy(report: AgyReport) -> List[Str] {
  let lines = [heading("Antigravity")]
  let windows = agy_windows(report)
  if windows.len() == 0 { return lines.push(no_quota()) }
  lines + aligned_windows(windows)
}

proc render_opencode(report: OpenCodeReport) -> List[Str] {
  var lines = [heading("OpenCode Go")]
  let email = text_of(report.email) ?? ""
  if email != "" {
    let org = text_of(report.org) ?? ""
    lines = lines.push("  account: " + (if org != "" { f"{email} ({org})" } else { email }))
  }
  var rows: List[Window] = []
  for window in opencode_windows(report) {
    let label = if window.status != "" and window.status != "ok" { f"{window.label} [{window.status}]" } else { window.label }
    rows = rows.push(Window(label: label, used: window.percent, reset: window.reset, scale: 1.0))
  }
  lines + aligned_windows(rows)
}

pure credit_float(value: Any) -> Float? {
  guard let number = number_of(value) else { return null }
  if number < 0.0 { 0.0 } else { number }
}

proc policy_field(table: Any, key: Str, context: Str) -> Result[Any, Error] {
  let object = match table.require(Map[Any]) {
    Ok(value) => value
    Err(_) => { return Err(Failure.Failed(f"{context} must be an object")) }
  }
  match object.get(key) {
    Ok(value) => Ok(value)
    Err(_) => Err(Failure.Failed(f"{context} is missing {key}"))
  }
}

proc policy_text(table: Any, key: Str, context: Str) -> Result[Str, Error] {
  let value = policy_field(table, key, context)?
  match value.require(Str) {
    Ok(text) => if text == "" { Err(Failure.Failed(f"{context} {key} is empty")) } else { Ok(text) }
    Err(_) => Err(Failure.Failed(f"{context} {key} must be a string"))
  }
}

proc policy_list(table: Any, key: Str, context: Str) -> Result[List[Any], Error] {
  let value = policy_field(table, key, context)?
  match value.require(List[Any]) {
    Ok(items) => Ok(items)
    Err(_) => Err(Failure.Failed(f"{context} {key} must be a list"))
  }
}

enum Executor: Str { Fx = "fx", Pi = "pi", Codex = "codex", Xfx = "xfx" }
enum Tier: Str { Scout = "scout", Mechanic = "mechanic", Worker = "worker", Expert = "expert" }
type Route = {executor: Executor, provider: Str, model: Str, effort: Str}

pure executor_name(executor: Executor) -> Str {
  match executor {
    Fx => "fx"
    Pi => "pi"
    Codex => "codex"
    Xfx => "xfx"
  }
}

pure tier_name(tier: Tier) -> Str {
  match tier {
    Scout => "scout"
    Mechanic => "mechanic"
    Worker => "worker"
    Expert => "expert"
  }
}

proc parse_executor(value: Str, context: Str) -> Result[Executor, Error] {
  match value {
    "fx" => Ok(.Fx)
    "pi" => Ok(.Pi)
    "codex" => Ok(.Codex)
    "xfx" => Ok(.Xfx)
    else => Err(Failure.Failed(f"{context} has unknown executor {value}"))
  }
}

proc parse_tier(value: Str, context: Str) -> Result[Tier, Error] {
  match value {
    "scout" => Ok(.Scout)
    "mechanic" => Ok(.Mechanic)
    "worker" => Ok(.Worker)
    "expert" => Ok(.Expert)
    else => Err(Failure.Failed(f"{context} has unknown tier {value}"))
  }
}

proc parse_route(value: Any, context: Str) -> Result[Route, Error] {
  let executor = parse_executor(policy_text(value, "executor", context)?, context)?
  let model = policy_text(value, "model", context)?
  let effort = policy_text(value, "effort", context)?
  let provider = match executor {
    Pi => policy_text(value, "providerID", context)?
    Fx => policy_text(value, "provider", context)?
    Xfx => policy_text(value, "provider", context)?
    Codex => ""
  }
  Ok(Route(executor: executor, provider: provider, model: model, effort: effort))
}

pure route_label(route: Route) -> Str {
  let target = if route.provider != "" { route.provider + "/" + route.model } else { route.model }
  f"{executor_name(route.executor)} {target} ({route.effort})"
}

pure switch_on(policy: Map[Any], name: Str, fallback: Bool) -> Bool {
  match policy.get("harnesses") {
    Ok(raw) => match raw.require(Map[Any]) {
      Ok(table) => match table.get(name) {
        Ok(flag) => match flag.require(Bool) {
          Ok(value) => value
          Err(_) => fallback
        }
        Err(_) => fallback
      }
      Err(_) => fallback
    }
    Err(_) => fallback
  }
}

proc routing_lines() -> Result[List[Str], Error] {
  let root = env.get("USAGE_ROOT") ?? ""
  if root == "" { return Err(Failure.Failed("usage must be started through its launcher")) }
  let location = fp"{root}/tools/policy/policy.generated.json"
  let text = match location.read_text() {
    Ok(content) => content
    Err(problem) => { return Err(Failure.Failed(f"cannot read {location.display()}: {problem.message}")) }
  }
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(problem) => { return Err(Failure.Failed(f"invalid JSON in {location.display()}: {problem.message}")) }
  }
  let policy = match decoded.require(Map[Any]) {
    Ok(table) => table
    Err(_) => { return Err(Failure.Failed(f"{location.display()} must be a JSON object")) }
  }
  let place = location.display()
  let raw_tiers = policy_list(policy, "tiers", place)?
  var tiers: List[Tier] = []
  for item in raw_tiers {
    match item.require(Str) {
      Ok(name) => { tiers = tiers.push(parse_tier(name, f"{place} tiers")?) }
      Err(_) => { return Err(Failure.Failed(f"{place} tiers must contain strings")) }
    }
  }
  if tiers.len() == 0 { return Err(Failure.Failed(f"{place} has no tiers")) }
  var width = 0
  for tier in tiers { width = max_int(width, tier_name(tier).count_chars()) }
  if !switch_on(policy, "subagent-bridge", true) {
    if !switch_on(policy, "xfx", false) {
      var lines = [heading("Native subagents")]
      for tier in tiers { lines = lines.push(f"  {pad_end(tier_name(tier), width)} native") }
      return Ok(lines)
    }
    let worker = policy_field(policy, "xfxWorker", place)?
    let table = policy_field(worker, "tiers", f"{place} xfxWorker")?
    var lines = [heading("XFX native subagents")]
    for tier in tiers {
      let name = tier_name(tier)
      let context = f"{place} xfxWorker.tiers.{name}"
      let pin = policy_field(table, name, f"{place} xfxWorker.tiers")?
      let provider = policy_text(pin, "provider", context)?
      let model = policy_text(pin, "model", context)?
      let effort = policy_text(pin, "effort", context)?
      lines = lines.push(f"  {pad_end(name, width)} xfx {provider}/{model} ({effort})")
    }
    return Ok(lines)
  }
  let routes = match policy_field(policy, "rootRoutes", place)?.require(Map[Any]) {
    Ok(table) => table
    Err(_) => { return Err(Failure.Failed(f"{place} rootRoutes must be an object")) }
  }
  var lines = [heading("Subagent Bridge")]
  for tier in tiers {
    let name = tier_name(tier)
    let raw = match routes.get(name) {
      Ok(value) => value
      Err(_) => { return Err(Failure.Failed(f"{place} rootRoutes is missing {name}")) }
    }
    let items = match raw.require(List[Any]) {
      Ok(found) => found
      Err(_) => { return Err(Failure.Failed(f"{place} rootRoutes.{name} must be a list")) }
    }
    if items.len() == 0 {
      lines = lines.push(f"  {pad_end(name, width)} disabled")
      continue
    }
    var labels: List[Str] = []
    var index = 0
    for item in items {
      labels = labels.push(route_label(parse_route(item, f"{place} rootRoutes.{name}[{index}]")?))
      index += 1
    }
    lines = lines.push(f"  {pad_end(name, width)} {labels.join(" -> ")}")
  }
  Ok(lines)
}

proc print_routing() -> Int {
  match routing_lines() {
    Ok(lines) => match io.write_stdout(lines.join("\n") + "\n") {
      Ok(_) => 0
      Err(_) => 1
    }
    Err(problem) => {
      let _ = io.write_stderr(f"usage: {problem.message}\n")
      1
    }
  }
}

type Outcome = {text: Str, failure: Str}
type Running = {item: Provider, out: Path, err: Path}

proc rendered(lines: List[Str]) -> Outcome { Outcome(text: lines.join("\n") + "\n", failure: "") }

proc failed(problem: Error) -> Outcome { Outcome(text: "", failure: problem.message) }

proc execute(name: Str, token: Str) -> Outcome {
  match name {
    "claude" => match query_claude() {
      Ok(report) => rendered(render_claude(report))
      Err(problem) => failed(problem)
    }
    "codex" => match query_codex() {
      Ok(report) => rendered(render_codex(report))
      Err(problem) => failed(problem)
    }
    "muse" => match query_muse() {
      Ok(report) => rendered(render_muse(report))
      Err(problem) => failed(problem)
    }
    "dsh" => match query_dsh() {
      Ok(report) => rendered(render_dsh(report))
      Err(problem) => failed(problem)
    }
    "agy" => match query_agy() {
      Ok(report) => rendered(render_agy(report))
      Err(problem) => failed(problem)
    }
    "openrouter" => match query_openrouter(token) {
      Ok(report) => rendered(render_openrouter(report))
      Err(problem) => failed(problem)
    }
    "vercel" => match query_vercel(token) {
      Ok(report) => rendered(render_vercel(report))
      Err(problem) => failed(problem)
    }
    "openai" => match query_openai(token) {
      Ok(report) => rendered(render_openai(report))
      Err(problem) => failed(problem)
    }
    "xfx" => match query_xfx() {
      Ok(report) => rendered(render_xfx(report))
      Err(problem) => failed(problem)
    }
    "xfx-subscription" => match query_xfx_subscription() {
      Ok(report) => rendered(render_xfx_subscription(report))
      Err(problem) => failed(problem)
    }
    else => match query_opencode() {
      Ok(report) => rendered(render_opencode(report))
      Err(problem) => failed(problem)
    }
  }
}

proc report_failure(item: Provider, message: Str) -> Unit {
  let _ = io.write_stderr(color_for(f"{item.title}: {message}", "1;31", 2) + "\n")
}

pure is_gateway(item: Provider) -> Bool {
  item.name in ["openrouter", "vercel", "openai"]
}

proc run_single(item: Provider) -> Int {
  var token = ""
  if is_gateway(item) {
    match gateway_key(item.name) {
      Ok(value) => { token = value }
      Err(problem) => {
        if (env.get("USAGE_AUTO_GATEWAY") ?? "") == "1" { return 3 }
        report_failure(item, problem.message)
        return 1
      }
    }
  }
  let outcome = execute(item.name, token)
  if outcome.failure != "" {
    report_failure(item, outcome.failure)
    return 1
  }
  let _ = io.write_stdout(outcome.text)
  0
}

proc fan_out(items: List[Provider]) -> Result[Int, Error] {
  let launcher = env.get("USAGE_LAUNCHER") ?? ""
  if launcher == "" { return Err(Failure.Failed("usage must be started through its launcher")) }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let directory = scratch.host_path()?
  var overlay: Map[Bytes] = {}
  overlay["USAGE_COLOR_OUT"] = bytes.from_text(if stream_color(1) { "1" } else { "0" })
  overlay["USAGE_COLOR_ERR"] = bytes.from_text(if stream_color(2) { "1" } else { "0" })
  overlay["USAGE_AUTO_GATEWAY"] = bytes.from_text("1")
  var running: List[Running] = []
  var handles: List[ProcessHandle] = []
  for item in items {
    let out = fp"{directory}/{item.name}.out"
    let err = fp"{directory}/{item.name}.err"
    let child = spawn process.command_argv("sh", ["sh", launcher, item.name], env: overlay, stdout: out, stderr: err)?
    running = running.push(Running(item: item, out: out, err: err))
    handles = handles.push(child)
  }
  var failures = 0
  var reported = 0
  while handles.len() > 0 {
    let done = process.wait_timeout(handles, 100ms)?
    guard let finished = done else { continue }
    let entry = running[finished.index]
    let code = if finished.status.signaled() { 1 } else { finished.status.exit_code()? }
    let text = entry.out.read_text()?
    let messages = entry.err.read_text()?
    if text != "" { io.write_stdout(text)? }
    if messages != "" { io.write_stderr(messages)? }
    if !(is_gateway(entry.item) and code == 3 and text == "" and messages == "") {
      reported += 1
      if code != 0 {
        failures += 1
        if messages == "" { report_failure(entry.item, f"exited with status {code}") }
      }
    }
    running = [running[index] for index in range(running.len()) if index != finished.index]
    handles = [handles[index] for index in range(handles.len()) if index != finished.index]
  }
  if reported == 0 {
    io.write_stderr("usage: no supported usage CLI or gateway credentials found\n")?
    return Ok(1)
  }
  Ok(if failures > 0 { 1 } else { 0 })
}

proc print_version() -> Int {
  let footer = if unix.isatty(1) { "\n" + FOOTER + "\n" } else { "" }
  match io.write_stdout(f"usage {VERSION} (source tree)\n" + (if footer != "" { footer } else { "" })) {
    Ok(_) => 0
    Err(_) => 1
  }
}

proc run_cli(argv: List[Str]) -> Int {
  if argv == ["--version"] or argv == ["version"] { return print_version() }
  let names = provider_names()
  if argv == ["-h"] or argv == ["--help"] or (argv.len() == 2 and (argv[0] in names or argv[0] == "routing") and (argv[1] == "-h" or argv[1] == "--help")) {
    match io.write_stdout(help_text() + "\n\n" + FOOTER + "\n") {
      Ok(_) => { return 0 }
      Err(_) => { return 1 }
    }
  }
  if argv == ["routing"] { return print_routing() }
  if argv.len() > 1 or (argv.len() == 1 and !(argv[0] in names)) {
    let _ = io.write_stderr(help_text())
    return 2
  }
  if argv.len() == 0 {
    let code = print_routing()
    if code != 0 { return code }
  }
  var candidates = providers()
  var selected = false
  if argv.len() == 1 {
    selected = true
    candidates = [item for item in providers() if item.name == argv[0]]
  }
  var available: List[Provider] = []
  for item in candidates {
    if is_gateway(item) {
      if selected { return run_single(item) }
      if gateway_candidate(item.name) { available = available.push(item) }
      continue
    }
    match process.which(item.binary) {
      Ok(_) => { available = available.push(item) }
      Err(_) => {
        if selected {
          let _ = io.write_stderr(f"usage: {item.binary} is not installed\n")
          return 1
        }
      }
    }
  }
  if available.len() == 0 {
    let _ = io.write_stderr("usage: no supported usage CLI or gateway credentials found\n")
    return 1
  }
  if available.len() == 1 and !is_gateway(available[0]) { return run_single(available[0]) }
  match fan_out(available) {
    Ok(code) => code
    Err(problem) => {
      let _ = io.write_stderr(f"usage: {problem.message}\n")
      1
    }
  }
}

exit run_cli(args)
