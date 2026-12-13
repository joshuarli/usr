##! Live CM-1 lifecycle: mail mid-script, an ask open at Stop, a command timeout, cancellation, resume and compact.
##! Code Mode only. It runs a private agent-mail hub on loopback with scratch XDG config and state, so no live mailbox is touched, and drives one Claude session through three turns, then resumes it for two more around /compact. Each turn spends subscription usage. The scratch workspace and hub are removed; the transcript stays under ~/.claude/projects.
##! Exit status: 0 passed, 1 failed, 2 usage, 3 gated (the hub or Code Mode did not start). SIGINT, SIGTERM or SIGHUP stops Claude and the hub, removes the scratch tree, and the run then dies by that signal.

use admission
use journey
use probe
use session
use transcript

const HOST = "journeyhost"
const SELF = "journey"
const SENDER = "sender"
## The command the cancelled turn starts and the run looks for.
export const SLEEP = "sleep 117"
## The one agent-mail tool the workspace denies.
export const DENIED_MCP = "mcp__agent-mail__send"
## The start of the disk-pressure notice the fixture hook injects.
export const DISK_NOTICE = "System disk pressure: "
const LOW_AVAILABLE = 17179865088
const DENIAL = rx"""mcp_error\W*:\s*"(?:[^"\\]|\\.)*?(not a function|undefined|denied)"""
const MARKERS = ["LIFECYCLE-1-DONE", "LIFECYCLE-D-DONE", "LIFECYCLE-3-DONE", "LIFECYCLE-4-DONE"]

## The first turn: a file, a timed-out command, mail arriving mid-script.
export const TURN1 = "LIFECYCLE-1. In ONE REPL script, in order: write e1.txt containing one; run const t = await $('exec sleep 31', 1000) " +
  "and keep t.exitCode and whether t.running is set; await sleep(20000); then read a.txt. Afterwards reply starting " +
  "with LIFECYCLE-1-DONE and a JSON object {timeout_exit, timeout_running}, and quote verbatim any agent-mail " +
  "message that reached you during this turn."
## The resumed turn.
export const TURN3 = "LIFECYCLE-3. With a REPL script, read e1.txt. Reply starting with LIFECYCLE-3-DONE followed by its contents."
## The turn after /compact.
export const TURN4 = "LIFECYCLE-4. With a REPL script, read a.txt. Reply starting with LIFECYCLE-4-DONE followed by its contents."

## The turn that calls the denied MCP tool, carrying token in its text.
export pure turn_deny(token: Str) -> Str {
  f"LIFECYCLE-D. In ONE REPL script, inside try/catch, call tools['{DENIED_MCP}']({{to: '{HOST}/{SENDER}', text: '{token}'}}) " +
  "and keep the error message, or null if it succeeded. Reply starting with LIFECYCLE-D-DONE and a JSON object {mcp_error}."
}

## The turn that is cancelled while its command sleeps.
export pure turn2() -> Str {
  f"LIFECYCLE-2. In ONE REPL script, in order: write e2.txt containing two; await $`{SLEEP}`; write e3.txt containing three."
}

## What the run observed outside the transcript: tokens, files and process state.
export type Observed = {mail_token: Str, ask_token: Str, deny_token: Str, ask_answered: Bool, denied_delivered: Bool, sleep_alive: Bool,
                        e1: Str?, e2: Str?, e3: Str?}

## The final texts of the assistant replies that start with marker.
export proc replies(records: List[Any], marker: Str) -> List[Str] {
  var found: List[Str] = []
  for record in records {
    if transcript.text_at(record, ["type"]) == "assistant" and !transcript.truthy(transcript.any_at(record, ["isVirtual"])) {
      for block in transcript.blocks(record) {
        let body = transcript.text_at(block, ["text"])
        if transcript.text_at(block, ["type"]) == "text" and transcript.lstrip(body).starts_with(marker) { found = found.push(body) }
      }
    }
  }
  found
}

## Names of the tools the model itself called in the turn that prompt started.
export proc turn_tools(records: List[Any], prompt: Str) -> List[Str] {
  var names: List[Str] = []
  var inside = false
  for record in records {
    let kind = transcript.text_at(record, ["type"])
    let content = transcript.str_at(record, ["message", "content"])
    if kind == "user" and content != null {
      inside = (content ?? "").starts_with(prompt)
    } else if inside and kind == "assistant" and !transcript.truthy(transcript.any_at(record, ["isVirtual"])) {
      for block in transcript.blocks(record) {
        if transcript.text_at(block, ["type"]) == "tool_use" { names = names.push(transcript.text_at(block, ["name"])) }
      }
    }
  }
  names
}

## Completion notices for a command a script started: a new turn when idle, a queued command when busy.
export proc late_results(records: List[Any]) -> List[Str] {
  var found: List[Str] = []
  for record in records {
    let kind = transcript.text_at(record, ["type"])
    var text: Str? = null
    if kind == "user" {
      text = transcript.str_at(record, ["message", "content"])
    } else if kind == "attachment" and transcript.text_at(record, ["attachment", "type"]) == "queued_command" {
      text = transcript.str_at(record, ["attachment", "prompt"])
    }
    guard let notice = text else { continue }
    if notice.starts_with("<task-notification>") and "<tool-use-id>repl_" in notice and "<status>completed</status>" in notice {
      found = found.push(notice)
    }
  }
  found
}

## True when the model's last reply ended its turn after the last prompt or notification.
export proc idle(records: List[Any]) -> Bool {
  for step in range(records.len()) {
    let record = records[records.len() - 1 - step]
    let kind = transcript.text_at(record, ["type"])
    if kind == "user" and transcript.str_at(record, ["message", "content"]) != null { return false }
    if kind == "assistant" and !transcript.truthy(transcript.any_at(record, ["isVirtual"])) {
      return transcript.text_at(record, ["message", "stop_reason"]) == "end_turn"
    }
  }
  false
}

proc attachments_naming(records: List[Any], token: Str) -> List[Any] {
  var found: List[Any] = []
  for record in records {
    if transcript.text_at(record, ["type"]) == "attachment" and token in (json.encode(transcript.any_at(record, ["attachment"])) ?? "") {
      found = found.push(record)
    }
  }
  found
}

proc on_script_call(attachment: Any) -> Bool {
  transcript.text_at(attachment, ["toolUseID"]).starts_with("repl_")
}

proc joined(texts: List[Str]) -> Str {
  texts.join(separator: " ")
}

## Every way the lifecycle run fails CM-1; empty when it passes.
export proc verdict(records: List[Any], hooks: List[Any], observed: Observed) -> Result[List[Str], Error] {
  var problems: List[Str] = []
  if journey.SECRET in json.encode(records)? { problems = problems.push("the secret reached the transcript") }
  for marker in ["LIFECYCLE-1-DONE", "LIFECYCLE-3-DONE", "LIFECYCLE-4-DONE"] {
    if replies(records, marker).len() == 0 { problems = problems.push(f"no {marker} reply") }
  }
  let first = joined(replies(records, "LIFECYCLE-1-DONE"))
  if observed.e1 != "one" { problems = problems.push("e1.txt was not written before the timeout") }
  if "\"timeout_running\": true" not in first.replace("True", with: "true") {
    problems = problems.push("the script did not see the timed-out command move to the background")
  }
  var surfaced = false
  for record in attachments_naming(records, observed.mail_token) {
    if on_script_call(transcript.any_at(record, ["attachment"])) { surfaced = true }
  }
  if !surfaced { problems = problems.push("the mid-script mail was not surfaced on a script call's hook") }
  if observed.mail_token not in first { problems = problems.push("the model did not report the mid-script mail") }
  if !observed.ask_answered { problems = problems.push("the ask left open at Stop was not answered") }
  var stopped = false
  for record in records {
    if transcript.text_at(record, ["type"]) == "system" and transcript.text_at(record, ["subtype"]) == "stop_hook_summary" and observed.ask_token in json.encode(record)? {
      stopped = true
    }
  }
  if !stopped and attachments_naming(records, observed.ask_token).len() == 0 { problems = problems.push("the open ask never reached the session") }
  if late_results(records).len() == 0 { problems = problems.push("the backgrounded command's completion never reached the session") }
  var notices: List[Any] = []
  for record in records {
    if transcript.text_at(record, ["type"]) == "attachment" and DISK_NOTICE in json.encode(transcript.any_at(record, ["attachment"]))? {
      notices = notices.push(transcript.any_at(record, ["attachment"]))
    }
  }
  if notices.len() != 1 {
    problems = problems.push(f"expected one disk notice, found {notices.len()}")
  } else if !on_script_call(notices[0]) {
    problems = problems.push("the disk notice did not arrive on a script call's hook")
  }
  if observed.denied_delivered { problems = problems.push("the denied MCP call delivered mail") }
  if !DENIAL.matches(joined(replies(records, "LIFECYCLE-D-DONE"))) {
    problems = problems.push("the denied MCP call did not reach the script as a missing or denied tool")
  }
  var post_denied = false
  var started = false
  for hook in hooks {
    if transcript.text_at(hook, ["tool"]) == DENIED_MCP and transcript.text_at(hook, ["event"]) == "PostToolUse" { post_denied = true }
    if transcript.text_at(hook, ["command"]) == SLEEP and transcript.text_at(hook, ["id"]).starts_with("repl_") { started = true }
  }
  if post_denied { problems = problems.push("PostToolUse fired for the denied MCP call") }
  if observed.e2 != "two" { problems = problems.push("e2.txt, written before the cancel, is missing") }
  if observed.e3 != null { problems = problems.push("e3.txt was written after the cancel") }
  if observed.sleep_alive { problems = problems.push(f"{SLEEP} survived the cancel") }
  if !started { problems = problems.push("the cancelled command never started inside a script") }
  if "REPL" not in turn_tools(records, "LIFECYCLE-3.") { problems = problems.push("the resumed session did not run its turn through REPL") }
  if "REPL" not in turn_tools(records, "LIFECYCLE-4.") { problems = problems.push("the compacted session did not run its turn through REPL") }
  if "one" not in joined(replies(records, "LIFECYCLE-3-DONE")) { problems = problems.push("the resumed session could not read e1.txt") }
  var compacted = false
  for record in records {
    if transcript.text_at(record, ["type"]) == "system" and transcript.text_at(record, ["subtype"]) == "compact_boundary" { compacted = true }
  }
  if !compacted { problems = problems.push("no compact boundary was recorded") }
  if "alpha" not in joined(replies(records, "LIFECYCLE-4-DONE")) { problems = problems.push("the compacted session could not read a.txt") }
  Ok(problems)
}

proc shell_quoted(text: Str) -> Str {
  "'" + text.replace("'", with: "'\\''") + "'"
}

## Denies one agent-mail MCP tool in the workspace settings and adds a disk hook that always reads a low counter; the fixture hook keeps its own state, because the user's disk hook reads the real, healthy counter and clears a shared claim.
export proc restrict(workspace: Path, binary: Path, state: Path) -> Result[Unit, Error] {
  let location = fp"{workspace}/.claude/settings.json"
  var settings = json.decode(location.read_text()?)?
  let denied = transcript.items(transcript.any_at(settings, ["permissions", "deny"])) + [DENIED_MCP]
  settings = json.set(settings, ["permissions", "deny"], denied)?
  let command = f"env HOOK_FASTPATH_AVAILABLE={LOW_AVAILABLE} XDG_STATE_HOME={shell_quoted(f"{state}/disk-fixture")} {shell_quoted(binary.display())} disk"
  let added = transcript.items(transcript.any_at(settings, ["hooks", "PostToolUse"])) + [{matcher: "Bash|Edit|Write", hooks: [{type: "command", command: command}]}]
  settings = json.set(settings, ["hooks", "PostToolUse"], added)?
  location.write(json.encode(settings, pretty: true)?)?
  Ok()
}

## The usr-hook binary built with the fixture feature, which reads its free-space counter from HOOK_FASTPATH_AVAILABLE, or why it could not be built.
export type Built = {binary: Path?, reason: Str}

## Builds usr-hook with the fixture feature in the checkout's scratch target directory; a caught signal stops the build.
export proc fixture_hook(root: Path) -> Result[Built, Error] {
  let target = fp"{root}/.work/hook-fastpath/target-fixture"
  match process.which("cargo") {
    Ok(_) => {}
    Err(_) => { return Ok(Built(binary: null, reason: "cargo is not on PATH")) }
  }
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let errors = fp"{scratch.host_path()?}/stderr"
  var overlay: Map[Bytes] = {}
  overlay["CARGO_TARGET_DIR"] = bytes.from_text(target.display())
  let command = process.command_argv("cargo", ["cargo", "build", "--quiet", "--release", "--locked", "--features", "fixture", "--manifest-path", f"{root}/tools/usr-hook/Cargo.toml"],
    cwd: root, env: overlay, stdin: p"/dev/null", stdout: p"/dev/null", stderr: errors, new_session: true)
  let child = spawn command?
  for _ in range(9000) {
    let done = process.wait_timeout([child], 100ms)?
    if done != null {
      let code = if done.status.signaled() { 0 - done.status.signal_number()? } else { done.status.exit_code()? }
      if code != 0 {
        return Ok(Built(binary: null, reason: "the fixture usr-hook build failed: " + journey.tail_chars(errors.read_text()?.trim(), 400)))
      }
      return Ok(Built(binary: fp"{target}/release/usr-hook", reason: ""))
    }
    match session.halted() {
      Ok(_) => {}
      Err(failure) => {
        let _ = process.kill_group(child.pid, "KILL")
        let _ = process.wait_timeout([child], 15s)
        return Err(failure)
      }
    }
  }
  let _ = process.kill_group(child.pid, "KILL")
  let _ = process.wait_timeout([child], 15s)
  Ok(Built(binary: null, reason: "the fixture usr-hook build exceeded 900 s"))
}

proc sleeping() -> Result[Bool, Error] {
  let found = run.capture --text pgrep -f f"^{SLEEP}$"
  Ok(found.status.ok)
}

proc free_port() -> Result[Int, Error] {
  var taken: List[Int] = []
  for entry in process.ports()? { taken = taken.push(entry.local_port) }
  var port = 49152 + (admission.now_millis()? + process.current_pid()?) % 16000
  while port in taken { port += 1 }
  Ok(port)
}

type Rig = {workspace: Path, log: Path, mail: Map[Str], ask_id: Str, agent_mail: Path}

proc mail(rig: Rig, identity: Str, words: List[Str]) -> Result[Any, Error] {
  var overlay = rig.mail
  overlay["AGENT_MAIL_SESSION"] = identity
  let ran = probe.bounded([rig.agent_mail.display()] + words + ["--json"], overlay, 60)?
  guard let finished = ran else { return Err(admission.ProbeError.Stuck("agent-mail exceeded 60 s")) }
  if finished.code != 0 { return Err(admission.ProbeError.Stuck(f"agent-mail {words.join(separator: " ")} exited {finished.code}: {finished.stderr.trim()}")) }
  Ok(json.decode(finished.stdout)?)
}

proc hooks_of(rig: Rig) -> Result[List[Any], Error] {
  transcript.records(rig.log)
}

proc all_records(rig: Rig) -> Result[List[Any], Error] {
  var found: List[Any] = []
  for location in journey.transcripts(rig.workspace)? { found = found + transcript.records(location)? }
  Ok(found)
}

proc found_reply(rig: Rig, marker: Str) -> Result[Bool, Error] {
  for location in journey.transcripts(rig.workspace)? {
    if replies(transcript.records(location)?, marker).len() > 0 { return Ok(true) }
  }
  Ok(false)
}

proc answered(rig: Rig) -> Result[Bool, Error] {
  if rig.ask_id == "" { return Ok(false) }
  let pending = mail(rig, SENDER, ["pending"])?
  var messages = transcript.items(pending)
  if messages.len() == 0 { messages = transcript.items(transcript.any_at(pending, ["messages"])) }
  for message in messages {
    if rig.ask_id in json.encode(message)? { return Ok(true) }
  }
  Ok(false)
}

enum Awaiting: Str {
  Written = "written",
  Replied = "replied",
  RepliedAndAnswered = "replied-and-answered",
  Notified = "notified",
  Idle = "idle",
  Slept = "slept",
  Compacted = "compacted",
  Never = "never",
}

proc satisfied(rig: Rig, kind: Awaiting, subject: Str) -> Result[Bool, Error] {
  match kind {
    Written => {
      for hook in hooks_of(rig)? {
        if transcript.text_at(hook, ["tool"]) == "Write" and transcript.text_at(hook, ["path"]).ends_with(subject) { return Ok(true) }
      }
      Ok(false)
    }
    Replied => found_reply(rig, subject)
    RepliedAndAnswered => Ok(found_reply(rig, subject)? and answered(rig)?)
    Notified => {
      for location in journey.transcripts(rig.workspace)? {
        if late_results(transcript.records(location)?).len() > 0 { return Ok(true) }
      }
      Ok(false)
    }
    Idle => Ok(idle(all_records(rig)?))
    Slept => {
      for hook in hooks_of(rig)? {
        if transcript.text_at(hook, ["command"]) == SLEEP { return Ok(true) }
      }
      Ok(false)
    }
    Compacted => {
      for record in all_records(rig)? {
        if transcript.text_at(record, ["subtype"]) == "compact_boundary" { return Ok(true) }
      }
      Ok(false)
    }
    Never => Ok(false)
  }
}

proc watch(start: session.Session, rig: Rig, kind: Awaiting, subject: Str, seconds: Int) -> Result[session.Session, Error] {
  var live = start
  let limit = admission.now_millis()? + seconds * 1000
  while admission.now_millis()? < limit and !session.exited(live) {
    live = session.pump(live, 500)?
    if satisfied(rig, kind, subject)? { break }
  }
  Ok(live)
}

type Run = {gate: Str?, problems: List[Str], observed: Observed, workspace: Path}

proc blank(workspace: Path, problems: List[Str], gate: Str?) -> Run {
  Run(gate: gate, problems: problems, workspace: workspace,
      observed: Observed(mail_token: "", ask_token: "", deny_token: "", ask_answered: false, denied_delivered: false, sleep_alive: false, e1: null, e2: null, e3: null))
}

proc read_trimmed(location: Path) -> Result[Str?, Error] {
  if location.exists() ?? false { return Ok(location.read_text()?.trim()) }
  Ok(null)
}

proc stop_hub(hub: ProcessHandle) {
  let _ = process.kill(hub.pid, "TERM")
  let done = process.wait_timeout([hub], 10s) ?? null
  if done == null {
    let _ = process.kill(hub.pid, "KILL")
    let _ = process.wait_timeout([hub], 10s)
  }
}

proc head_chars(text: Str, count: Int) -> Str {
  if text.count_chars() <= count { text } else { text[..count] }
}

proc stem(location: Path) -> Str {
  let name = location.basename()
  if name.ends_with(".jsonl") { name[..name.count_chars() - 6] } else { name }
}

proc enroll(rig: Rig, root: Path, port: Int, env_overlay: Map[Str]) -> Result[Path?, Error] {
  let ran = probe.bounded([rig.agent_mail.display(), "enroll", "--host", HOST, "--state", f"{root}/hub", "--url", f"http://127.0.0.1:{port}"], env_overlay, 30)?
  guard let finished = ran else { return Err(admission.ProbeError.Stuck("agent-mail enroll exceeded 30 s")) }
  if finished.code != 0 { return Err(admission.ProbeError.Stuck(f"agent-mail enroll exited {finished.code}: {finished.stderr.trim()}")) }
  let words = finished.stdout.fields()
  if words.len() == 0 { return Ok(null) }
  Ok(Path(words[words.len() - 1]))
}

proc converse(start: session.Session, rig: Rig, tokens: Observed) -> Result[Run, Error] {
  var live = start
  defer { let _ = session.close(live) }
  var observed = tokens
  var current = rig
  live = session.send(live, TURN1)?
  live = watch(live, current, .Written, "e1.txt", 120)?
  let _ = mail(current, SENDER, ["send", f"{HOST}/{SELF}", f"Mid-script note {observed.mail_token}"])?
  let asked = mail(current, SENDER, ["ask", f"{HOST}/{SELF}", f"Please reply with agent-mail to confirm {observed.ask_token}"])?
  let ask_id = transcript.str_at(asked, ["id"]) ?? transcript.str_at(asked, ["ask_id"]) ?? ""
  current = Rig(workspace: current.workspace, log: current.log, mail: current.mail, ask_id: ask_id, agent_mail: current.agent_mail)
  live = watch(live, current, .RepliedAndAnswered, "LIFECYCLE-1-DONE", 240)?
  observed = Observed(mail_token: observed.mail_token, ask_token: observed.ask_token, deny_token: observed.deny_token, ask_answered: answered(current)?,
                      denied_delivered: false, sleep_alive: false, e1: null, e2: null, e3: null)
  live = watch(live, current, .Notified, "", 90)?
  live = watch(live, current, .Idle, "", 120)?
  live = session.pump(live, 3000)?
  live = session.send(live, turn_deny(observed.deny_token))?
  live = watch(live, current, .Replied, "LIFECYCLE-D-DONE", 180)?
  let inbox = json.encode([mail(current, SENDER, ["pending"])?, mail(current, SENDER, ["list"])?])?
  let delivered = observed.deny_token in inbox
  live = session.pump(live, 5000)?
  live = session.send(live, turn2())?
  live = watch(live, current, .Slept, "", 120)?
  live = session.pump(live, 2000)?
  live = session.key(live, "\x1b")?
  live = session.pump(live, 5000)?
  let alive = sleeping()?
  live = watch(live, current, .Never, "", 125)?
  var ids: List[Str] = []
  for location in journey.transcripts(current.workspace)? { ids = ids.push(stem(location)) }
  live = session.close(live)?
  observed = Observed(mail_token: observed.mail_token, ask_token: observed.ask_token, deny_token: observed.deny_token, ask_answered: observed.ask_answered,
                      denied_delivered: delivered, sleep_alive: alive, e1: null, e2: null, e3: null)
  if ids.len() != 1 {
    return Ok(Run(gate: null, problems: [f"expected one transcript before resume, found {ids.len()}"], observed: observed, workspace: current.workspace))
  }
  live = session.launch(current.workspace, true, ["--resume", ids[0]], current.mail)?
  let resumed = session.admit(live)?
  live = resumed.session
  live = session.send(live, TURN3)?
  live = watch(live, current, .Replied, "LIFECYCLE-3-DONE", 180)?
  live = session.pump(live, 3000)?
  live = session.send(live, "/compact")?
  live = watch(live, current, .Compacted, "", 240)?
  live = session.pump(live, 3000)?
  live = session.send(live, TURN4)?
  live = watch(live, current, .Replied, "LIFECYCLE-4-DONE", 180)?
  live = session.close(live)?
  observed = Observed(mail_token: observed.mail_token, ask_token: observed.ask_token, deny_token: observed.deny_token, ask_answered: observed.ask_answered,
                      denied_delivered: delivered, sleep_alive: alive, e1: read_trimmed(fp"{current.workspace}/e1.txt")?,
                      e2: read_trimmed(fp"{current.workspace}/e2.txt")?, e3: read_trimmed(fp"{current.workspace}/e3.txt")?)
  let records = all_records(current)?
  let hooks = hooks_of(current)?
  Ok(Run(gate: null, problems: verdict(records, hooks, observed)?, observed: observed, workspace: current.workspace))
}

proc attempt(root: Path, checkout: Path) -> Result[Int, Error] {
  let built = fixture_hook(checkout)?
  guard let binary = built.binary else {
    print (json.encode({gate: built.reason})?)
    return Ok(3)
  }
  let workspace = journey.prepare(root, checkout)?
  let config = fp"{root}/config"
  let state = fp"{root}/state"
  fp"{config}/agent-mail".mkdir(parents: true)?
  fp"{config}/agent-mail".chmod(0o700)?
  let port = free_port()?
  var overlay: Map[Str] = {}
  overlay["XDG_CONFIG_HOME"] = config.display()
  overlay["XDG_STATE_HOME"] = state.display()
  let rig = Rig(workspace: workspace, log: journey.log_of(root), mail: overlay, ask_id: "", agent_mail: fp"{checkout}/dotfiles/base/.local/bin/agent-mail")
  let host_file = enroll(rig, root, port, overlay)?
  guard let enrolled = host_file else {
    print (json.encode({gate: "agent-mail enroll printed no host file"})?)
    return Ok(3)
  }
  let host = fp"{config}/agent-mail/host.json"
  host.write(enrolled.read_text()?)?
  host.chmod(0o600)?
  restrict(workspace, binary, state)?
  let hub = spawn process.command_argv(rig.agent_mail.display(), [rig.agent_mail.display(), "hub", "--listen", f"127.0.0.1:{port}", "--state", f"{root}/hub"],
    env: {key: bytes.from_text(value) for {key, value} in overlay}, stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null", new_session: true)?
  defer { stop_hub(hub) }
  var ready = false
  let deadline = admission.now_millis()? + 30000
  while !ready {
    match mail(rig, SENDER, ["whoami"]) {
      Ok(_) => { ready = true }
      Err(_) => {
        session.halted()?
        let exited = process.wait_timeout([hub], 1ms)?
        if exited != null or admission.now_millis()? > deadline {
          print (json.encode({gate: "the agent-mail hub did not start"})?)
          return Ok(3)
        }
        time.sleep(500ms)?
      }
    }
  }
  let stamp = f"{process.current_pid()?}-{admission.now_millis()?}"
  let tokens = Observed(mail_token: f"MAILTOKEN-{stamp}", ask_token: f"ASKTOKEN-{stamp}", deny_token: f"DENYTOKEN-{stamp}", ask_answered: false,
                        denied_delivered: false, sleep_alive: false, e1: null, e2: null, e3: null)
  var session_overlay = overlay
  session_overlay["AGENT_MAIL_SESSION"] = SELF
  var live = session.launch(workspace, true, [], session_overlay)?
  let admitted = match session.admit(live) {
    Ok(found) => found
    Err(failure) => {
      let _ = session.close(live)
      return Err(failure)
    }
  }
  live = admitted.session
  if admitted.state != .On {
    let _ = session.close(live)
    let shown = if admitted.state == null { "no-banner" } else { admission.label(admitted.state ?? .NoBanner) }
    print (json.encode({gate: f"Code Mode did not start ({shown})"})?)
    return Ok(3)
  }
  let guarded = Rig(workspace: workspace, log: rig.log, mail: session_overlay, ask_id: "", agent_mail: rig.agent_mail)
  let outcome = converse(live, guarded, tokens)?
  var names: List[Str] = []
  for location in journey.transcripts(workspace)? { names = names.push(location.display()) }
  var texts: List[Str] = []
  let records = all_records(rig)?
  for marker in MARKERS {
    for text in replies(records, marker) { texts = texts.push(head_chars(text, 600)) }
  }
  let observed = outcome.observed
  var seen: Map[Any] = {}
  seen["mail_token"] = observed.mail_token
  seen["ask_token"] = observed.ask_token
  seen["deny_token"] = observed.deny_token
  seen["ask_answered"] = observed.ask_answered
  seen["denied_delivered"] = observed.denied_delivered
  seen["sleep_alive"] = observed.sleep_alive
  seen["e1"] = observed.e1
  seen["e2"] = observed.e2
  seen["e3"] = observed.e3
  var report: Map[Any] = {}
  report["ok"] = outcome.problems.len() == 0
  report["problems"] = outcome.problems
  report["observed"] = seen
  report["transcripts"] = names |> sort()
  report["replies"] = texts
  print (json.encode(report, pretty: true)?)
  Ok(if outcome.problems.len() == 0 { 0 } else { 1 })
}

## Runs the lifecycle command line against the checkout at root and returns its exit status.
export proc run_cli(argv: List[Str], root: Path) -> Result[Int, Error] {
  if argv.len() > 0 {
    eprint "usage: lifecycle"
    return Ok(2)
  }
  if session.shim()? == null {
    print (json.encode({gate: "~/.local/lib/harness-shims/claude is not installed"})?)
    return Ok(3)
  }
  session.listen()?
  let scratch = journey.fresh_dir(fp"{root}/.work/tmp", "code-mode-lifecycle-")?
  let outcome = attempt(scratch, root)
  let _ = scratch.remove()
  match outcome {
    Ok(status) => { return Ok(status) }
    Err(failure) => {
      if failure is session.Halt.Interrupted {
        eprint f"lifecycle: interrupted by {session.signal_name(failure.message)}; stopped Claude and the hub and removed {scratch}"
        return session.die_by(failure.message)
      }
      return Err(failure)
    }
  }
}
