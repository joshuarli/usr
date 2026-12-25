use json_record as records

type Side = {root: Path, job: Str, output: Str, errors: Str, native: Str, events: Str, acp_log: Str, home: Str, exhaust: Str}
type Sides = {old: Side, new: Side}

var old_src = ""
var new_src = ""
var guard_dir = ""
var node_bin = "node"
var fixture_path = ""
var base_dir = ""
var xsh_run = ""
var xsh_lock = ""
var triple = ""
var modules_path = ""
var cache_dir = ""

proc expect(condition: Bool, message: Str) -> Result[Unit, Error] {
  if condition { Ok() } else { fail message }
}

proc parse_args(argv: List[Str]) -> Result[Unit, Error] {
  var index = 0
  while index < argv.len() {
    let flag = argv[index]
    if flag == "--verbose" {
      index += 1
      continue
    }
    if index + 1 >= argv.len() { fail f"missing value for {flag}" }
    let value = argv[index + 1]
    if flag == "--old" { old_src = value } else if flag == "--new" { new_src = value } else if flag == "--guard" { guard_dir = value } else if flag == "--node" { node_bin = value } else if flag == "--fixture" { fixture_path = value } else { fail f"unknown argument {flag}" }
    index += 2
  }
  if old_src == "" { fail "usage: fx_supervisors_test.xsh --old DIR [--guard DIR]" }
  Ok()
}

proc write_job(path: Str, job: Map[Any]) -> Result[Unit, Error] {
  fp"{path}".write(json.encode(job)?, mode: 0o600)?
  Ok()
}

proc side_of(base: Path, name: Str, which: Str) -> Result[Side, Error] {
  let root = base / name / which
  root.mkdir()?
  let home = root / "home"
  home.mkdir()?
  let output = root / "out.json"
  Ok(Side(root:, job: (root / "job.json").display(), output: output.display(), errors: (root / "err.log").display(),
          native: output.display() + ".native.json", events: (root / "events.ndjson").display(),
          acp_log: (root / "acp.log").display(), home: home.display(), exhaust: (root / "exhaust").display()))
}

proc sides_for(base: Path, name: Str) -> Result[Sides, Error] {
  Ok(Sides(old: side_of(base, name, "old")?, new: side_of(base, name, "new")?))
}

proc path_env() -> Map[Any] {
  var env: Map[Any] = {}
  env["PATH"] = "/usr/bin:/bin"
  env
}

proc process_job(side: Side, nonce: Str, executable: Str, args: List[Str], wall_ms: Int, env_map: Map[Any]) -> Map[Any] {
  var job: Map[Any] = {}
  job["nonce"] = nonce
  job["executable"] = executable
  job["args"] = args
  job["cwd"] = base_dir
  job["env"] = env_map
  job["wallMs"] = wall_ms
  job["output"] = side.output
  job["errors"] = side.errors
  job
}

proc acp_job(side: Side, nonce: Str, mode: Str, executable: Str, wall_ms: Int) -> Map[Any] {
  var env: Map[Any] = {}
  env["PATH"] = "/usr/bin:/bin"
  env["HOME"] = side.home
  env["FX_HOME"] = side.home
  var args: List[Str] = [mode, side.acp_log, side.home]
  var selection: Map[Any] = {}
  selection["provider"] = "fixture"
  selection["model"] = "fixture-model"
  selection["effort"] = "high"
  selection["runtimeVersion"] = "0.0.21"
  let tools: List[Str] = ["web_fetch"]
  let servers: List[Any] = []
  var exhaust: Map[Any] = {}
  exhaust["dir"] = side.home + "/sessions/v2"
  exhaust["retry_after_seconds"] = 10
  var job: Map[Any] = {}
  job["nonce"] = nonce
  job["executable"] = executable
  job["args"] = args
  job["cwd"] = base_dir
  job["env"] = env
  job["wallMs"] = wall_ms
  job["output"] = side.output
  job["errors"] = side.errors
  job["prompt"] = "fixture task"
  job["acp_log"] = side.acp_log
  job["events"] = side.events
  job["fxHome"] = side.home
  job["selection"] = selection
  job["ungated_tools"] = tools
  job["approve_shell"] = false
  job["mcp_servers"] = servers
  job["exhaustion"] = exhaust
  job
}

proc plan_for(old: Bool, script: Str, job_path: Str) -> Command {
  if old {
    process.command_argv(node_bin, [node_bin, "--experimental-strip-types", f"{old_src}/{script}", job_path])
  } else {
    var overlay: Map[Bytes] = {}
    overlay["XSH_MODULE_PATH"] = bytes.from_text(modules_path)
    overlay["TMPDIR"] = bytes.from_text(base_dir)
    overlay["SYNC_XSH_CACHE"] = bytes.from_text(cache_dir)
    process.command_argv("sh", ["sh", xsh_run, triple, xsh_lock, f"{new_src}/{script}", job_path], env: overlay)
  }
}

proc execute(old: Bool, script: Str, job_path: Str, label: Str, expected: Int) -> Result[Unit, Error] {
  let plan = plan_for(old, script, job_path)
  let finished = process.capture(plan, max_output: 2000000)?
  if !finished.status.exited() or finished.status.exit_code()? != expected {
    fail f"{label} supervisor failed: {finished.stderr.decode_lossy()}"
  }
  Ok()
}

proc execute_cancel(old: Bool, script: Str, job_path: Str, native_path: Str, label: Str) -> Result[Unit, Error] {
  let plan = plan_for(old, script, job_path)
  let started = spawn plan?
  let ready = false
  var found_ready = false
  let ready_until = (time.monotonic() ?? 0) + 10000000000
  while (time.monotonic() ?? ready_until) < ready_until {
    match process.wait_timeout([started], 0ms)? {
      null => ()
      else => { fail f"{label} supervisor ended before publishing native identity" }
    }
    if fp"{native_path}".exists()? {
      found_ready = true
      break
    }
    let _ = time.sleep(20ms)?
  }
  if !found_ready { let _ = process.kill(started.pid, "KILL"); fail f"{label} supervisor did not publish native identity" }
  let _ = process.kill(started.pid, "TERM")
  let stop_until = (time.monotonic() ?? 0) + 10000000000
  loop {
    match process.wait_timeout([started], 0ms)? {
      null => ()
      else => { return Ok() }
    }
    if (time.monotonic() ?? stop_until) >= stop_until {
      let _ = process.kill(started.pid, "KILL")
      fail f"{label} cancelled supervisor did not stop"
    }
    let _ = time.sleep(20ms)?
  }
  Ok()
}

proc normalize_receipt(text: Str) -> Result[Map[Any], Error] {
  let document = json.decode(text)?
  var doc = document.require(Map[Any])?
  let child = records.field(doc, "child_pid")
  if child != null {
    if !(child is Int) or (child ?? 0) <= 0 { fail "receipt child_pid is neither null nor a live pid" }
    doc["child_pid"] = 0
  }
  doc["supervisor_pid"] = 0
  Ok(doc)
}

proc declared_path(text: Str, path: List[Union[Str, Int]]) -> Str {
  match json.declared_keys(text, path) {
    Ok(keys) => keys.join(",")
    Err(_) => ""
  }
}

proc compare_receipts(old_side: Side, new_side: Side, label: Str) -> Result[Unit, Error] {
  let old_text = fp"{old_side.output}".read_text()?
  let new_text = fp"{new_side.output}".read_text()?
  var old_doc = normalize_receipt(old_text)?
  var new_doc = normalize_receipt(new_text)?
  let old_reason = records.text(old_doc, "reason") ?? ""
  let new_reason = records.text(new_doc, "reason") ?? ""
  if old_reason == "oversized" and new_reason == "oversized" {
    let old_out = records.text(old_doc, "stdout") ?? ""
    let new_out = records.text(new_doc, "stdout") ?? ""
    expect(old_out.byte_len() > 0 and old_out.byte_len() <= 1048576, f"{label}: old oversized stdout outside the bound")?
    expect(new_out.byte_len() > 0 and new_out.byte_len() <= 1048576, f"{label}: new oversized stdout outside the bound")?
    let shorter = if old_out.byte_len() < new_out.byte_len() { old_out.byte_len() } else { new_out.byte_len() }
    expect(old_out.byte_slice(0, shorter) == new_out.byte_slice(0, shorter), f"{label}: oversized stdout prefixes differ")?
    old_doc["stdout"] = "<oversized>"
    new_doc["stdout"] = "<oversized>"
  }
  let old_json = json.encode(old_doc)?
  let new_json = json.encode(new_doc)?
  if old_json != new_json {
    let old_stdout = records.text(old_doc, "stdout") ?? ""
    let new_stdout = records.text(new_doc, "stdout") ?? ""
    fail f"{label}: receipt mismatch stdout_bytes old={old_stdout.byte_len()} new={new_stdout.byte_len()}\nold={records.head(old_json, 3000)}\nnew={records.head(new_json, 3000)}"
  }
  let root_path: List[Union[Str, Int]] = []
  let old_keys = declared_path(old_text, root_path)
  let new_keys = declared_path(new_text, root_path)
  if old_keys != new_keys { fail f"{label}: receipt key order differs: {old_keys} vs {new_keys}" }
  let upath: List[Union[Str, Int]] = ["usage"]
  let ipath: List[Union[Str, Int]] = ["inclusive_usage"]
  let old_usage = old_doc.get("usage") ?? null
  let new_usage = new_doc.get("usage") ?? null
  if old_usage is Map[Any] and new_usage is Map[Any] {
    if declared_path(old_text, upath) != declared_path(new_text, upath) { fail f"{label}: usage key order differs" }
  }
  let old_inclusive = old_doc.get("inclusive_usage") ?? null
  let new_inclusive = new_doc.get("inclusive_usage") ?? null
  if old_inclusive is Map[Any] and new_inclusive is Map[Any] {
    if declared_path(old_text, ipath) != declared_path(new_text, ipath) { fail f"{label}: inclusive_usage key order differs" }
  }
  for side in [old_side, new_side] {
    let info = fs.stat(fp"{side.output}", follow_symlinks: true)?
    if info.kind != "file" or info.mode.bit_and(0o777) != 0o600 { fail f"{label}: receipt mode is not 0600" }
    if fp"{side.output}.tmp".exists()? { fail f"{label}: receipt temporary file remains" }
  }
  Ok()
}

proc normalize_native(text: Str) -> Result[Map[Any], Error] {
  let document = json.decode(text)?
  var doc = document.require(Map[Any])?
  let child = records.field(doc, "child_pid")
  if child != null { doc["child_pid"] = 0 }
  doc["supervisor_pid"] = 0
  Ok(doc)
}

proc compare_native(old_side: Side, new_side: Side, label: Str) -> Result[Unit, Error] {
  let old_exists = fp"{old_side.native}".exists()?
  let new_exists = fp"{new_side.native}".exists()?
  if old_exists != new_exists { fail f"{label}: native.json presence differs" }
  if !old_exists { return Ok() }
  let old_stat = fs.stat(fp"{old_side.native}", follow_symlinks: true)?
  let new_stat = fs.stat(fp"{new_side.native}", follow_symlinks: true)?
  if old_stat.kind != new_stat.kind { fail f"{label}: native.json kind differs" }
  if old_stat.kind == "dir" { return Ok() }
  if old_stat.mode.bit_and(0o777) != 0o600 or new_stat.mode.bit_and(0o777) != 0o600 { fail f"{label}: native.json mode is not 0600" }
  let old_text = fp"{old_side.native}".read_text()?
  let new_text = fp"{new_side.native}".read_text()?
  let old_json = json.encode(normalize_native(old_text)?)?
  let new_json = json.encode(normalize_native(new_text)?)?
  if old_json != new_json { fail f"{label}: native.json mismatch old={old_json} new={new_json}" }
  let root_path: List[Union[Str, Int]] = []
  if declared_path(old_text, root_path) != declared_path(new_text, root_path) { fail f"{label}: native.json key order differs" }
  Ok()
}

proc compare_errors(old_side: Side, new_side: Side, label: Str) -> Result[Unit, Error] {
  let old_exists = fp"{old_side.errors}".exists()?
  let new_exists = fp"{new_side.errors}".exists()?
  if old_exists != new_exists { fail f"{label}: error log presence differs" }
  if !old_exists { return Ok() }
  let old_stat = fs.stat(fp"{old_side.errors}", follow_symlinks: true)?
  let new_stat = fs.stat(fp"{new_side.errors}", follow_symlinks: true)?
  if old_stat.mode.bit_and(0o777) != 0o600 or new_stat.mode.bit_and(0o777) != 0o600 { fail f"{label}: error log mode is not 0600" }
  let old_bytes = fp"{old_side.errors}".read_bytes()?.hex()
  let new_bytes = fp"{new_side.errors}".read_bytes()?.hex()
  if old_bytes != new_bytes { fail f"{label}: error log differs" }
  Ok()
}

proc kind_of(path: Str) -> Result[Str, Error] {
  match fs.stat(fp"{path}", follow_symlinks: false) {
    Ok(info) => Ok(info.kind)
    Err(_) => Ok("missing")
  }
}

proc normalized_events(path: Str, label: Str) -> Result[Str, Error] {
  let kind = kind_of(path)?
  if kind == "missing" { return Ok("<absent>") }
  if kind == "dir" { return Ok("<dir>") }
  if kind != "file" { fail f"{label}: events path has kind {kind}" }
  let info = fs.stat(fp"{path}", follow_symlinks: true)?
  if info.mode.bit_and(0o777) != 0o600 { fail f"{label}: events log mode is not 0600" }
  let text = fp"{path}".read_text()?
  var lines: List[Str] = []
  for line in text.split("\n") {
    if line.trim() == "" { continue }
    let value = json.decode(line)?
    var map = value.require(Map[Any])?
    map = map.remove("at")
    lines += [json.encode(map)?]
  }
  Ok(lines.join("\n"))
}

proc compare_events(old_side: Side, new_side: Side, label: Str) -> Result[Unit, Error] {
  let old_events = normalized_events(old_side.events, label)?
  let new_events = normalized_events(new_side.events, label)?
  if old_events != new_events {
    fail f"{label}: event log mismatch\nold={records.head(old_events, 2000)}\nnew={records.head(new_events, 2000)}"
  }
  Ok()
}

proc run_pair(label: Str, old_script: Str, new_script: Str, old_job: Map[Any], new_job: Map[Any], sides: Sides, cancel: Bool, expected_code: Int = 0) -> Result[Unit, Error] {
  write_job(sides.old.job, old_job)?
  write_job(sides.new.job, new_job)?
  if cancel {
    execute_cancel(true, old_script, sides.old.job, sides.old.native, label + " old")?
    execute_cancel(false, new_script, sides.new.job, sides.new.native, label + " new")?
  } else {
    execute(true, old_script, sides.old.job, label + " old", expected_code)?
    execute(false, new_script, sides.new.job, label + " new", expected_code)?
  }
  compare_receipts(sides.old, sides.new, label)?
  compare_native(sides.old, sides.new, label)?
  compare_errors(sides.old, sides.new, label)?
  compare_events(sides.old, sides.new, label)?
  print f"ok {label}"
  Ok()
}

proc main() -> Result[Unit, Error] {
  parse_args(args)?
  let script = module.path() ?? p"fx_supervisors_test.xsh"
  let root = script.parent().parent().parent().parent()
  if new_src == "" { new_src = (root / "tools/subagent-bridge/src").display() }
  if fixture_path == "" { fixture_path = (root / "tools/subagent-bridge/test/fx-acp-fixture.sh").display() }
  if guard_dir == "" and !(fp"{new_src}/shell_guard.xsh".exists()?) {
    fail "shell_guard stub directory required on XSH_MODULE_PATH: pass --guard DIR under .work/tmp"
  }
  xsh_run = (root / "bootstrap/xsh-run").display()
  xsh_lock = (root / "bootstrap/xsh-runtime.lock").display()
  let host = system.uname()?
  let machine = if host.machine == "arm64" { "aarch64" } else { host.machine }
  triple = if host.sysname == "Darwin" { f"{machine}-apple-darwin" } else { f"{machine}-unknown-linux-musl" }
  modules_path = new_src + ":" + (root / "tools/policy").display()
  if guard_dir != "" { modules_path += ":" + guard_dir }
  let explicit_cache = env.get_or("SYNC_XSH_CACHE", "") ?? ""
  if explicit_cache != "" {
    cache_dir = explicit_cache
  } else {
    let xdg = env.get_or("XDG_CACHE_HOME", "") ?? ""
    if xdg != "" { cache_dir = xdg + "/usr-xsh" } else { cache_dir = (env.get_or("HOME", "") ?? "") + "/.cache/usr-xsh" }
  }
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let base = scratch.host_path()?
  base_dir = base.display()
  let old_process = "process-supervisor.ts"
  let new_process = "process_supervisor.xsh"
  let old_acp = "fx-acp-supervisor.ts"
  let new_acp = "fx_acp_supervisor.xsh"

  {
    let sides = sides_for(base, "process-exit")?
    let cmd = "printf 'out\\n'; printf 'err\\n' >&2; exit 3"
    let cargs: List[Str] = ["-c", cmd]
    let old_job = process_job(sides.old, "p-exit", "/bin/sh", cargs, 5000, path_env())
    let new_job = process_job(sides.new, "p-exit", "/bin/sh", cargs, 5000, path_env())
    run_pair("process-exit", old_process, new_process, old_job, new_job, sides, false)?
  }
  {
    let sides = sides_for(base, "process-deadline")?
    let sargs: List[Str] = ["30"]
    let old_job = process_job(sides.old, "p-deadline", "/bin/sleep", sargs, 300, path_env())
    let new_job = process_job(sides.new, "p-deadline", "/bin/sleep", sargs, 300, path_env())
    run_pair("process-deadline", old_process, new_process, old_job, new_job, sides, false)?
  }
  {
    let sides = sides_for(base, "process-cancel")?
    let sargs: List[Str] = ["30"]
    let old_job = process_job(sides.old, "p-cancel", "/bin/sleep", sargs, 5000, path_env())
    let new_job = process_job(sides.new, "p-cancel", "/bin/sleep", sargs, 5000, path_env())
    run_pair("process-cancel", old_process, new_process, old_job, new_job, sides, true)?
  }
  {
    let sides = sides_for(base, "process-spawn")?
    let empty: List[Str] = []
    let old_job = process_job(sides.old, "p-spawn", "/absent/fx-nope", empty, 1000, path_env())
    let new_job = process_job(sides.new, "p-spawn", "/absent/fx-nope", empty, 1000, path_env())
    run_pair("process-spawn", old_process, new_process, old_job, new_job, sides, false)?
  }
  {
    let sides = sides_for(base, "process-secret")?
    let empty: List[Str] = ["-c", "exit 0"]
    let absent = base_dir + "/absent-secret"
    var files: Map[Any] = {}
    files["SECRET"] = absent
    var old_job = process_job(sides.old, "p-secret", "/bin/sh", empty, 1000, path_env())
    var new_job = process_job(sides.new, "p-secret", "/bin/sh", empty, 1000, path_env())
    old_job["env_files"] = files
    new_job["env_files"] = files
    run_pair("process-secret", old_process, new_process, old_job, new_job, sides, false, 1)?
  }
  {
    let sides = sides_for(base, "process-supervision")?
    let _ = fp"{sides.old.native}".mkdir()
    let _ = fp"{sides.new.native}".mkdir()
    let sargs: List[Str] = ["30"]
    let old_job = process_job(sides.old, "p-supervision", "/bin/sleep", sargs, 5000, path_env())
    let new_job = process_job(sides.new, "p-supervision", "/bin/sleep", sargs, 5000, path_env())
    run_pair("process-supervision", old_process, new_process, old_job, new_job, sides, false)?
  }
  {
    let sides = sides_for(base, "process-oversized")?
    let awk_cmd = match process.which("awk") {
      Ok(found) => f"{found}"
      Err(_) => "awk"
    }
    let program = "BEGIN { for (i = 0; i < 11000; i++) printf \"xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx\"; fflush(); while (1) {} }"
    let aargs: List[Str] = [program]
    let old_job = process_job(sides.old, "p-oversized", awk_cmd, aargs, 3000, path_env())
    let new_job = process_job(sides.new, "p-oversized", awk_cmd, aargs, 3000, path_env())
    run_pair("process-oversized", old_process, new_process, old_job, new_job, sides, false)?
  }
  {
    let sides = sides_for(base, "process-exhausted")?
    let old_log_dir = sides.old.exhaust + "/sessions/v2"
    let new_log_dir = sides.new.exhaust + "/sessions/v2"
    let _ = fp"{old_log_dir}/s1".mkdir()
    let _ = fp"{new_log_dir}/s1".mkdir()
    let record = "{\"v\":1,\"seq\":2,\"ts\":1798200000000,\"kind\":\"item\",\"turn\":1,\"type\":\"model_call\",\"data\":{\"outcome\":\"failed\",\"failure\":\"rate_limited\",\"retry_after_s\":600}}"
    let old_file = old_log_dir + "/s1/log.jsonl"
    let new_file = new_log_dir + "/s1/log.jsonl"
    let old_cmd = "sleep 1; printf '%s\\n' '" + record + "' >> '" + old_file + "' && exec sleep 30"
    let new_cmd = "sleep 1; printf '%s\\n' '" + record + "' >> '" + new_file + "' && exec sleep 30"
    let old_args: List[Str] = ["-c", old_cmd]
    let new_args: List[Str] = ["-c", new_cmd]
    var old_job = process_job(sides.old, "p-exhausted", "/bin/sh", old_args, 15000, path_env())
    var new_job = process_job(sides.new, "p-exhausted", "/bin/sh", new_args, 15000, path_env())
    var old_watch: Map[Any] = {}
    old_watch["dir"] = old_log_dir
    old_watch["retry_after_seconds"] = 10
    var new_watch: Map[Any] = {}
    new_watch["dir"] = new_log_dir
    new_watch["retry_after_seconds"] = 10
    old_job["exhaustion"] = old_watch
    new_job["exhaustion"] = new_watch
    run_pair("process-exhausted", old_process, new_process, old_job, new_job, sides, false)?
  }

  let acp_cases = ["end_turn", "max_tokens", "max-turn", "refusal", "refused-step", "unknown-stop", "no-stop",
                   "stream-conflict", "permission", "policy", "pin_mismatch", "crash", "wrong-agent", "session-error",
                   "bad-session", "malformed", "supervision", "quota-refused", "quota-kept", "quota-error", "quota-auxiliary"]
  for mode in acp_cases {
    let label = "acp-" + mode
    let sides = sides_for(base, label)?
    let wall = if mode == "quota-refused" or mode == "quota-kept" or mode == "quota-error" or mode == "quota-auxiliary" { 15000 } else { 5000 }
    let old_job = acp_job(sides.old, label, mode, fixture_path, wall)
    let new_job = acp_job(sides.new, label, mode, fixture_path, wall)
    if mode == "supervision" {
      let _ = fp"{sides.old.events}".mkdir()
      let _ = fp"{sides.new.events}".mkdir()
    }
    run_pair(label, old_acp, new_acp, old_job, new_job, sides, false)?
  }
  for mode in ["deadline", "cancel"] {
    let label = "acp-" + mode
    let sides = sides_for(base, label)?
    let wall = if mode == "deadline" { 5000 } else { 5000 }
    let old_job = acp_job(sides.old, label, mode, fixture_path, wall)
    let new_job = acp_job(sides.new, label, mode, fixture_path, wall)
    run_pair(label, old_acp, new_acp, old_job, new_job, sides, mode == "cancel")?
  }
  {
    let label = "acp-spawn"
    let sides = sides_for(base, label)?
    let empty: List[Str] = []
    var old_job = acp_job(sides.old, label, "spawn", "/absent/fx-nope", 1000)
    var new_job = acp_job(sides.new, label, "spawn", "/absent/fx-nope", 1000)
    old_job["args"] = empty
    new_job["args"] = empty
    run_pair(label, old_acp, new_acp, old_job, new_job, sides, false)?
  }
  {
    let label = "acp-secret"
    let sides = sides_for(base, label)?
    var old_job = acp_job(sides.old, label, "end_turn", fixture_path, 1000)
    var new_job = acp_job(sides.new, label, "end_turn", fixture_path, 1000)
    var files: Map[Any] = {}
    files["SECRET"] = base_dir + "/absent-secret-acp"
    old_job["env_files"] = files
    new_job["env_files"] = files
    run_pair(label, old_acp, new_acp, old_job, new_job, sides, false, 1)?
  }
  print "fx_supervisors_test: all cases passed"
  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"fx_supervisors_test: {failure.message}"
    exit 1
  }
}
