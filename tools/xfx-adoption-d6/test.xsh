##! Verifies the isolated XFX/XD D6 fixture: its bounded worker run, the documented session record fields,
##! namespace isolation from the caller HOME and the production bridge journal, and the cancel path.

use xsh_test

const SESSION_ID = rx"^usrw_[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$"
const REVISION = rx"^[0-9a-f]{40}$"
const SECRETS = [
  "OPENROUTER_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY", "OPENCODE_API_KEY", "USR_CONTRIBUTOR_MODE",
  "USR_BRIDGE_OWNER_ID", "USR_BRIDGE_OWNER_GENERATION", "USR_NATIVE_PARENT", "USR_DELEGATION", "GIT_DIR", "GIT_WORK_TREE",
  "GIT_INDEX_FILE", "XFX_STATE_HOME", "XD_STATE_HOME",
]

let source = fp"{args[0]}".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

pure at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else if found == null { "" } else { json.encode(found) ?? "" }
}

pure shown(value: Any) -> Str {
  json.encode(value) ?? ""
}

proc fingerprint_dir(root: Path, relative: Str) -> Result[List[Str], Error] {
  let place = if relative == "" { root } else { root / relative }
  let names = [entry.name for entry in fs.children(place)?] |> sort
  var found: List[Str] = []
  for name in names {
    let rel = if relative == "" { name } else { f"{relative}/{name}" }
    let path = root / rel
    let info = fs.stat(path, follow_symlinks: false)?
    if info.kind == "dir" {
      found += [f"{rel}/"]
      found += fingerprint_dir(root, rel)?
    } else {
      found += [f"{rel} {info.kind} {info.size} {info.mtime_ns}"]
    }
  }
  Ok(found)
}

proc fingerprint(location: Path) -> Result[List[Str], Error] {
  if !(location.exists() ?? false) { return Ok(["<absent>"]) }
  fingerprint_dir(location, "")
}

proc runtime_cache() -> Result[Str, Error] {
  let given = env.get_or("XFX_D6_RUNTIME_CACHE", "") ?? ""
  if given != "" { return Ok(given) }
  let home = env.get("HOME")?
  let xdg = env.get_or("XDG_CACHE_HOME", f"{home}/.cache") ?? f"{home}/.cache"
  Ok(f"{xdg}/usr-xsh")
}

proc fixture_env(outer: Path, cache: Str) -> Map[Str] {
  {
    HOME: outer.display(), XDG_CACHE_HOME: f"{outer}/.cache", XDG_STATE_HOME: f"{outer}/.local/state",
    SYNC_XSH_CACHE: cache, XFX_D6_RUNTIME_CACHE: cache,
  }
}

proc run_fixture(scenario: Str, outer: Path, cache: Str, ns: Str = "") -> Result[xsh_test.Run, Error] {
  let overlay = fixture_env(outer, cache)
  let drop = [name for name in [@SECRETS, "XSH_MODULE_PATH"] if name not in overlay]
  let run_script = (source / "tools/xfx-adoption-d6/run.sh").display()
  var words = ["/bin/sh", run_script, "--scenario", scenario]
  if ns != "" { words += [ns] }
  xsh_test.exec(words, source, overlay:, drop:)
}

proc production_state_dir(repo: Path) -> Result[Path, Error] {
  let ran = xsh_test.exec(["git", "-C", repo.display(), "rev-parse", "--path-format=absolute", "--git-common-dir"], source)?
  xsh_test.same_int(f"git common dir: {ran.err}", ran.code, 0)?
  Ok(fp"{ran.out.trim()}".parent() / ".work/worker-bridge")
}

proc outer_home() -> Result[Path, Error] {
  let outer = temp / "outer-home"
  for directory in [outer / ".local/bin", outer / ".local/state/xfx", outer / ".local/state/xd", outer / ".cache/usr-xsh"] {
    directory.mkdir(parents: true)?
  }
  xsh_test.write_exec(outer / ".local/bin/fx", "#!/bin/sh\n: >\"$(dirname \"$0\")/../../outer-called\"\n")
  (outer / ".local/state/xfx/sentinel").write("outer xfx state\n")?
  (outer / ".local/state/xd/sentinel").write("outer xd state\n")?
  (outer / ".cache/usr-xsh/sentinel").write("outer cache\n")?
  Ok(outer)
}

proc summary_of(ran: xsh_test.Run, scenario: Str) -> Result[Map[Any], Error] {
  xsh_test.same_int(f"{scenario} fixture exit: {ran.err}", ran.code, 0)?
  json.decode(ran.out)?.require(Map[Any])
}

proc check_record_fields(summary: Map[Any], record: Map[Any], ns: Path) -> Result[Unit, Error] {
  let id = at(summary, ["session_id"])
  let state = ns / "home/repository/.work/worker-bridge"
  xsh_test.expect(SESSION_ID.matches(id), f"session id: {id}")?
  xsh_test.same("record id", at(record, ["id"]), id)?
  xsh_test.expect(json.get(record, ["schema_version"], null) == 3, f"schema_version: {shown(record)}")?
  xsh_test.same("record cwd", at(record, ["cwd"]), f"{ns}/home/repository/.work/wt/lane")?
  xsh_test.same("record title", at(record, ["title"]), "Lane")?
  xsh_test.same("record task", at(record, ["task"]), "D6 isolated fixture task\n")?
  xsh_test.same("record tier", at(record, ["tier"]), "worker")?
  xsh_test.same("record backend", at(record, ["backend"]), "fx")?
  xsh_test.same("record lane branch", at(record, ["lane_branch"]), "lane-a")?
  xsh_test.same("record admitting parent", at(record, ["admitting_parent"]), "xd-d6-fixture")?
  xsh_test.expect(json.get(record, ["owner"], null) == null, "a CLI admission must not record an owner")?
  xsh_test.expect(json.get(record, ["attempts"], null) == 1, "record attempts")?
  xsh_test.expect(json.get(record, ["cancel_requested"], false) == false, "unexpected cancel_requested")?
  xsh_test.expect(REVISION.matches(at(record, ["scope", "base_revision"])), "scope base_revision")?
  xsh_test.same("scope writable_paths", shown(json.get(record, ["scope", "writable_paths"], null)), "[\"src/\"]")?
  xsh_test.same("scope acceptance_proof", at(record, ["scope", "acceptance_proof"]), "fixture bounded worker meets its acceptance")?
  xsh_test.expect(json.get(record, ["scope", "attempt_limit"], null) == 1, "scope attempt_limit")?
  xsh_test.same("scope stop_on", at(record, ["scope", "stop_on"]), "scope expansion; new dependency")?
  xsh_test.same("plan kind", at(record, ["plan", "kind"]), "fx-fallback")?
  xsh_test.same("plan fx provider", at(record, ["plan", "fx", "provider"]), "opencode-go")?
  xsh_test.same("plan fx model", at(record, ["plan", "fx", "model"]), "deepseek-v4.1-flash")?
  xsh_test.same("plan fx effort", at(record, ["plan", "fx", "effort"]), "high")?
  xsh_test.same("plan fx runtime", at(record, ["plan", "fx", "runtimeVersion"]), "0.0.21")?
  xsh_test.same("plan gateway provider", at(record, ["plan", "fxGateway", "provider"]), "gateway")?
  xsh_test.same("plan gateway model", at(record, ["plan", "fxGateway", "model"]), "deepseek/deepseek-v4.1-flash-1214")?
  xsh_test.same("plan gateway effort", at(record, ["plan", "fxGateway", "effort"]), "high")?
  xsh_test.same("plan gateway runtime", at(record, ["plan", "fxGateway", "runtimeVersion"]), "0.0.21")?
  xsh_test.expect(at(record, ["plan", "codex", "model"]) != "" and at(record, ["plan", "codex", "effort"]) != "", "plan codex pin")?
  let pi_plan = json.get(record, ["plan", "pi"])?.require(List[Any])?
  xsh_test.same_int("plan Pi ladder length", pi_plan.len(), 3)?
  xsh_test.same("plan first Pi", at(record, ["plan", "pi", 0, "providerID"]), "opencode-go")?
  xsh_test.same("plan terminal Pi", at(record, ["plan", "pi", 2, "providerID"]), "openrouter")?
  xsh_test.same("execution kind", at(record, ["execution", "kind"]), "process")?
  xsh_test.same("execution executor", at(record, ["execution", "executor"]), "fx")?
  xsh_test.same("execution selection provider", at(record, ["execution", "selection", "provider"]), "opencode-go")?
  xsh_test.same("execution selection model", at(record, ["execution", "selection", "model"]), "deepseek-v4.1-flash")?
  xsh_test.same("execution selection effort", at(record, ["execution", "selection", "effort"]), "high")?
  xsh_test.same("execution selection runtime", at(record, ["execution", "selection", "runtimeVersion"]), "0.0.21")?
  let output = at(record, ["execution", "run", "output"])
  xsh_test.expect(output.starts_with(f"{state}/") and output.ends_with(".fx.json"), f"run output: {output}")?
  xsh_test.same("run errors", at(record, ["execution", "run", "errors"]), f"{output}.stderr")?
  let run_pid = json.get(record, ["execution", "run", "pid"], 0).require(Int) ?? 0
  xsh_test.expect(run_pid > 0, "run pid")?
  xsh_test.expect(at(record, ["execution", "run", "proc_start"]) != "", "run proc_start")?
  xsh_test.expect(at(record, ["execution", "run", "started_at"]) != "", "run started_at")?
  xsh_test.same("command_run", shown(json.get(record, ["command_run"], null)), shown(json.get(record, ["execution", "run"], null)))?

  let job = json.read(fp"{output}.job.json")?.require(Map[Any])?
  let fx_home = at(job, ["fxHome"])
  xsh_test.expect(fx_home.starts_with(f"{state}/"), f"job fxHome: {fx_home}")?
  xsh_test.same("job transport", at(job, ["transport"]), "acp")?
  xsh_test.same("job executable", at(job, ["executable"]), f"{ns}/home/.local/bin/fx")?
  xsh_test.same("job args", shown(json.get(job, ["args"], null)),
                shown(["acp", "--provider", "opencode-go", "--model", "deepseek-v4.1-flash", "--effort", "high", "--log-file", f"{output}.acp.log"]))?
  xsh_test.same("job selection", shown(json.get(job, ["selection"], null)), shown(json.get(record, ["plan", "fx"], null)))?
  xsh_test.same("job HOME", at(job, ["env", "HOME"]), f"{ns}/home")?
  xsh_test.same("job FX_HOME", at(job, ["env", "FX_HOME"]), fx_home)?
  xsh_test.same("job TMPDIR", at(job, ["env", "TMPDIR"]), f"{state}")?
  xsh_test.same("job USR_SCOPED_WORKER", at(job, ["env", "USR_SCOPED_WORKER"]), "1")?
  let job_env = json.get(job, ["env"])?.require(Map[Any])?
  for key in [key for {key} in job_env] {
    xsh_test.expect(key in ["HOME", "PATH", "SHELL", "FX_AUTO_UPGRADE", "FX_DISABLE_KEYCHAIN", "FX_HERDR", "FX_SOUND", "FX_MAX_AGENT_STEPS",
                             "USR_SCOPED_WORKER", "GIT_EDITOR", "GIT_SEQUENCE_EDITOR", "GIT_MERGE_AUTOEDIT", "FX_HOME", "TMPDIR"],
                    f"unexpected worker environment member: {key}")?
  }
  xsh_test.same("job env_files", shown(json.get(job, ["env_files"], null)), "{}")?
  xsh_test.same_int("job fxHome mode", fs.stat(fp"{fx_home}", follow_symlinks: false)?.mode.bit_and(0o777), 0o700)?
  for name in ["settings.json", "hooks.json"] {
    xsh_test.same_int(f"{name} mode", fs.stat(fp"{fx_home}/{name}", follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  }
  let settings = json.read(fp"{fx_home}/settings.json")?.require(Map[Any])?
  for pair in [["bash", "ask"], ["shell", "ask"], ["terminal", "ask"], ["edit", "allow"], ["subagent", "deny"], ["web_fetch", "deny"]] {
    xsh_test.same(f"permission {pair[0]}", at(settings, ["permission", pair[0]]), pair[1])?
  }
  xsh_test.same("experimental hooks", at(settings, ["experimental", "hooks"]), "true")?
  xsh_test.expect(json.get(settings, ["max_agent_steps"], null) == 1000, "max_agent_steps")?
  xsh_test.same("settings provider", at(settings, ["provider"]), "opencode-go")?
  xsh_test.same("hooks.json", fp"{fx_home}/hooks.json".read_text()?, (source / "dotfiles/base/.fx/hooks.json").read_text()?)?

  let native = json.read(fp"{output}.native.json")?.require(Map[Any])?
  xsh_test.same("native nonce", at(native, ["nonce"]), at(job, ["nonce"]))?
  xsh_test.same("native session", at(native, ["session_id"]), "acp-native")?
  xsh_test.expect(json.get(native, ["supervisor_pid"], null) == json.get(record, ["execution", "run", "pid"], null), "native supervisor pid")?
  let child_pid = json.get(native, ["child_pid"], 0).require(Int) ?? 0
  xsh_test.expect(child_pid > 0, "native child pid")?
  let log = json.decode(fp"{fx_home}/sessions/v2/acp-native/log.jsonl".read_text()?.split("\n")[0])?.require(Map[Any])?
  xsh_test.same("native log v", at(log, ["v"]), "1")?
  xsh_test.same("native log kind", at(log, ["kind"]), "session_created")?
  xsh_test.same("native log id", at(log, ["id"]), "acp-native")?
  xsh_test.same("native log workspace", at(log, ["workspace"]), f"{ns}/home/repository/.work/wt/lane")?
  xsh_test.same("native log role", at(log, ["role"]), "root")?

  let receipt = json.read(fp"{output}")?.require(Map[Any])?
  xsh_test.expect(json.get(receipt, ["schema"], null) == 2, "receipt schema")?
  xsh_test.same("receipt transport", at(receipt, ["transport"]), "acp")?
  xsh_test.same("receipt nonce", at(receipt, ["nonce"]), at(job, ["nonce"]))?
  xsh_test.same("receipt session", at(receipt, ["session_id"]), "acp-native")?
  xsh_test.same("receipt reason", at(receipt, ["reason"]), "end_turn")?
  xsh_test.same("receipt termination", at(receipt, ["termination"]), "verified")?
  xsh_test.expect("PROOF fixture\nACCEPTANCE: met" in at(receipt, ["final_text"]), "receipt final text")?
  Ok()
}

proc check_namespace(summary: Map[Any], outer: Path, outer_before: List[Str], production_before: List[Str],
                     policy_before: Str, harnesses_before: Str) -> Result[Unit, Error] {
  let ns = fp"{at(summary, ["namespace"])}"
  let base = (source / ".work/tmp").resolve()?
  xsh_test.expect(at(summary, ["namespace"]).starts_with(base.display() + "/"), f"namespace {ns} is outside .work/tmp")?
  xsh_test.same("production journal", fingerprint(production_state_dir(source)?)?.join("\n"), production_before.join("\n"))?
  xsh_test.same("outer home", fingerprint(outer)?.join("\n"), outer_before.join("\n"))?
  xsh_test.expect(!(temp / "outer-called").exists()?, "the outer HOME fx command ran")?
  xsh_test.same("source policy", (source / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex(), policy_before)?
  xsh_test.same("source harnesses", (source / "harnesses.json").read_bytes()?.sha256().hex(), harnesses_before)?
  xsh_test.expect(at(summary, ["production_journal_unchanged"]) == "true" and at(summary, ["source_checkout_unchanged"]) == "true", "summary isolation fields")?
  let state = ns / "home/repository/.work/worker-bridge"
  let record = json.read(fp"{at(summary, ["record"])}")?.require(Map[Any])?
  let lease = state / f".active-worktree-{bytes.from_text(at(record, ["cwd"])).sha256().hex()}"
  xsh_test.expect(!lease.exists()?, "worktree lease remains after the worker ended")?
  xsh_test.expect(!(state / f"{at(summary, ["session_id"])}.json.lock").exists()?, "session lock remains after the worker ended")?
  xsh_test.expect("acp " in ((ns / "home/.local/state/xfx/acp-invoked").read_text() ?? ""), "candidate XFX state marker")?
  xsh_test.expect((ns / "home/.local/state/xd/state-marker").exists()?, "candidate XD state marker")?
  Ok()
}

proc end_turn(cache: Str) -> Result[Unit, Error] {
  let outer = outer_home()?
  let outer_before = fingerprint(outer)?
  let production_before = fingerprint(production_state_dir(source)?)?
  let policy_before = (source / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex()
  let harnesses_before = (source / "harnesses.json").read_bytes()?.sha256().hex()
  let ns_path = temp / "ns-end-turn"
  ns_path.mkdir(parents: true)?
  let ran = run_fixture("end-turn", outer, cache, ns_path.display())?
  let summary = summary_of(ran, "end-turn")?
  xsh_test.same("scenario", at(summary, ["scenario"]), "end-turn")?
  xsh_test.same("state", at(summary, ["status"]), "succeeded")?
  xsh_test.same("admission", at(summary, ["admission_status"]), "admitted")?
  xsh_test.same("lease", at(summary, ["lease_released"]), "true")?
  let ns = fp"{at(summary, ["namespace"])}"
  let record_path = fp"{at(summary, ["record"])}"
  xsh_test.same_int("record mode", fs.stat(record_path, follow_symlinks: false)?.mode.bit_and(0o777), 0o600)?
  let record = json.read(record_path)?.require(Map[Any])?
  check_record_fields(summary, record, ns)?
  check_namespace(summary, outer, outer_before, production_before, policy_before, harnesses_before)?
  Ok()
}

proc cancel_path(cache: Str) -> Result[Unit, Error] {
  let outer = outer_home()?
  let outer_before = fingerprint(outer)?
  let production_before = fingerprint(production_state_dir(source)?)?
  let policy_before = (source / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex()
  let harnesses_before = (source / "harnesses.json").read_bytes()?.sha256().hex()
  let ns_path = temp / "ns-cancel"
  ns_path.mkdir(parents: true)?
  let ran = run_fixture("cancel", outer, cache, ns_path.display())?
  let summary = summary_of(ran, "cancel")?
  xsh_test.same("scenario", at(summary, ["scenario"]), "cancel")?
  xsh_test.same("state", at(summary, ["status"]), "cancelled")?
  xsh_test.same("lease", at(summary, ["lease_released"]), "true")?
  xsh_test.same("receipt reason", at(summary, ["receipt_reason"]), "cancelled")?
  let ns = fp"{at(summary, ["namespace"])}"
  let record = json.read(fp"{at(summary, ["record"])}")?.require(Map[Any])?
  xsh_test.expect(json.get(record, ["cancel_requested"], false) == true, "cancel_requested was not recorded")?
  xsh_test.same("cancel interrupted", at(summary, ["cancel_receipt", "interrupted"]), "true")?
  xsh_test.same("cancel session", at(summary, ["cancel_receipt", "session_id"]), at(summary, ["session_id"]))?
  check_namespace(summary, outer, outer_before, production_before, policy_before, harnesses_before)?
  Ok()
}

proc refuses_outside(temp: Path, cache: Str) -> Result[Unit, Error] {
  let outer = outer_home()?
  let bad = temp.parent().parent() / "outside-xfx-d6-namespace"
  xsh_test.expect(!bad.exists()?, "the outside test path already exists")?
  let ran = run_fixture("end-turn", outer, cache, bad.display())?
  xsh_test.same_int(f"outside exit: {ran.err}", ran.code, 2)?
  xsh_test.expect(!bad.exists()?, "the refused namespace was created")?
  xsh_test.has("outside message", ran.err, "namespace must be under")
}

let cache = runtime_cache()?
var failures = 0
if !xsh_test.report("end-turn-session-record-and-isolation", end_turn(cache)) { failures += 1 }
if !xsh_test.report("cancel-session-record-and-isolation", cancel_path(cache)) { failures += 1 }
if !xsh_test.report("namespace-outside-work-tmp-is-refused", refuses_outside(temp, cache)) { failures += 1 }
exit 1 when failures > 0
print "3 cases passed"
