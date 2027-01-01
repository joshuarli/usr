##! Verifies the isolated replacement-configuration fixture: the branch defaults, the real pinned XFX archive,
##! the worker lifecycle over the replacement routes (commit, automatic compaction, sealed journal segment,
##! usage totals), the XD lane, the denied-executable traps and isolation from the caller HOME and production state.

use replacement_inputs
use xsh_test

const SESSION_ID = rx"^usrw_[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$"
const XD_SESSION = rx"^[0-9a-f]{32}$"
const MAX_LOG = 524288
const SECRETS = [
  "OPENROUTER_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY", "OPENCODE_API_KEY", "USR_CONTRIBUTOR_MODE",
  "USR_BRIDGE_OWNER_ID", "USR_BRIDGE_OWNER_GENERATION", "USR_NATIVE_PARENT", "USR_DELEGATION", "GIT_DIR", "GIT_WORK_TREE",
  "GIT_INDEX_FILE", "XFX_STATE_HOME", "XD_STATE_HOME", "XFX_MODULES", "FX_OPENCODE_SESSION", "XFX_BROKER_KEY",
]

let source = fp"{args[0]}".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

proc at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else if found == null { "" } else { json.encode(found) ?? "" }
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

proc fixture_env(outer: Path, inputs: replacement_inputs.Inputs) -> Map[Str] {
  var overlay: Map[Str] = {
    HOME: outer.display(), XDG_CACHE_HOME: f"{outer}/.cache", XDG_STATE_HOME: f"{outer}/.local/state",
    SYNC_XSH_CACHE: inputs.cache, XFX_XD_RUNTIME_CACHE: inputs.cache,
    XFX_SRC: inputs.xfx_src, XD_SRC: inputs.xd_src, XFX_REAL_ARTIFACT: inputs.artifact,
    XSH_PREPARED_CACHE: f"{temp}/prepared",
  }
  if inputs.modules != "" { overlay["XFX_MODULES"] = inputs.modules }
  overlay
}

proc run_fixture(outer: Path, inputs: replacement_inputs.Inputs, ns: Str = "") -> Result[xsh_test.Run, Error] {
  let overlay = fixture_env(outer, inputs)
  let drop = [name for name in [@SECRETS, "XSH_MODULE_PATH"] if name not in overlay]
  let run_script = (source / "tools/xfx-adoption-replacement/run.sh").display()
  var words = ["/bin/sh", run_script]
  if ns != "" { words += [ns] }
  xsh_test.exec(words, source, overlay:, drop:, limit: 600s)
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
  xsh_test.write_exec(outer / ".local/bin/fx", "#!/bin/sh\n: >\"$(dirname \"$0\")/../../outer-called\"\n")?
  xsh_test.write_exec(outer / ".local/bin/pi", "#!/bin/sh\n: >\"$(dirname \"$0\")/../../outer-called\"\n")?
  xsh_test.write_exec(outer / ".local/bin/codex", "#!/bin/sh\n: >\"$(dirname \"$0\")/../../outer-called\"\n")?
  (outer / ".local/state/xfx/sentinel").write("outer xfx state\n")?
  (outer / ".local/state/xd/sentinel").write("outer xd state\n")?
  (outer / ".cache/usr-xsh/sentinel").write("outer cache\n")?
  Ok(outer)
}

proc lane_case(inputs: replacement_inputs.Inputs) -> Result[Unit, Error] {
  let outer = outer_home()?
  let outer_before = fingerprint(outer)?
  let production_before = fingerprint(production_state_dir(source)?)?
  let policy_before = (source / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex()
  let harnesses_before = (source / "harnesses.json").read_bytes()?.sha256().hex()

  let ns_path = temp / "ns"
  ns_path.mkdir(parents: true)?
  let ran = run_fixture(outer, inputs, ns_path.display())?
  xsh_test.same_int(f"fixture exit: {ran.err}", ran.code, 0)?
  let summary = json.decode(ran.out)?.require(Map[Any])?
  xsh_test.same("fixture", at(summary, ["fixture"]), "xfx-replacement")?
  let ns = fp"{at(summary, ["namespace"])}"
  let base = (source / ".work/tmp").resolve()?
  xsh_test.expect(at(summary, ["namespace"]).starts_with(base.display() + "/"), f"namespace {ns} is outside .work/tmp")?

  for name in ["fx", "fx-worker", "pi", "codex", "codex-bridge-worker", "xfx-subscription"] {
    xsh_test.same(f"the shipped harnesses.json keeps {name} off", at(summary, ["source_switches", name]), "false")?
  }
  for name in ["xfx", "xfx-worker", "pi-codex-api"] {
    xsh_test.same(f"the shipped harnesses.json enables {name}", at(summary, ["source_switches", name]), "true")?
  }
  for name in ["fx", "fx-worker", "pi", "codex", "codex-bridge-worker", "xfx-subscription"] {
    xsh_test.same(f"the isolated harnesses.json keeps {name} off", at(summary, ["isolated_switches", name]), "false")?
  }
  for name in ["xfx", "xfx-worker", "pi-codex-api"] {
    xsh_test.same(f"the isolated harnesses.json keeps the shipped {name} on", at(summary, ["isolated_switches", name]), "true")?
  }
  xsh_test.same("the pinned runtime", at(summary, ["runtime"]), "0.0.21")?
  xsh_test.same("the plan kind", at(summary, ["plan_kind"]), "xfx-fallback")?
  xsh_test.same("the primary backend", at(summary, ["primary_backend"]), "pi")?
  xsh_test.same("the primary route availability", at(summary, ["primary_available"]), "false")?
  xsh_test.same("the fallback backend", at(summary, ["fallback_backend"]), "xfx")?
  xsh_test.same("the turn 1 usage", at(summary, ["turn1_usage"]), "300/30")?
  xsh_test.same("the turn 2 usage", at(summary, ["turn2_usage"]), "100/14")?
  xsh_test.same("the turn 3 usage", at(summary, ["turn3_usage"]), "100/14")?
  xsh_test.expect(json.get(summary, ["usage_rows_primary"], null) == 4, "the raw primary usage rows")?
  xsh_test.expect(json.get(summary, ["usage_rows_compaction"], null) == 2, "the raw compaction usage rows")?
  xsh_test.expect(json.get(summary, ["usage_rows_auxiliary"], null) == 0, "the raw auxiliary usage rows")?
  xsh_test.expect(json.get(summary, ["prompt_tokens_total"], null) == 500, "the prompt token total")?
  xsh_test.expect(json.get(summary, ["output_tokens_total"], null) == 58, "the output token total")?
  xsh_test.expect(json.get(summary, ["observed_prompt_tokens"], null) == 500, "the observed prompt token total")?
  xsh_test.expect(json.get(summary, ["observed_output_tokens"], null) == 58, "the observed output token total")?
  xsh_test.expect(json.get(summary, ["observed_primary"], null) == 4, "the observed primary rows")?
  xsh_test.expect(json.get(summary, ["observed_compaction"], null) == 2, "the observed compaction rows")?
  xsh_test.expect(json.get(summary, ["observed_compaction_entries"], null) == 2, "the observed compaction markers")?
  xsh_test.expect(json.get(summary, ["observed_summary_entries"], null) == 2, "the observed summary entries")?
  xsh_test.expect(json.get(summary, ["upstream_worker_prompt_tokens"], null) == 500, "the upstream worker prompt total")?
  xsh_test.expect(json.get(summary, ["upstream_worker_output_tokens"], null) == 58, "the upstream worker output total")?
  xsh_test.expect(json.get(summary, ["upstream_chat_requests"], null) == 7, "the upstream chat request count")?
  xsh_test.same("the sealed segments", at(summary, ["sealed_segments"]), "[\"000001.jsonl\"]")?
  xsh_test.expect(at(summary, ["trap_log_absent"]) == "true", "the trap log field")?
  xsh_test.expect(at(summary, ["lease_released"]) == "true" and at(summary, ["source_checkout_unchanged"]) == "true", "lease and source summary fields")?
  xsh_test.expect(at(summary, ["production_journal_unchanged"]) == "true", "production journal summary field")?

  let id = at(summary, ["worker_session"])
  let xfx_session = at(summary, ["xfx_session"])
  xsh_test.expect(SESSION_ID.matches(id), f"the worker session id: {id}")?
  xsh_test.expect(XD_SESSION.matches(xfx_session), f"the xfx session id: {xfx_session}")?
  xsh_test.expect(XD_SESSION.matches(at(summary, ["xd_session"])), "the xd driver session id")?
  let xd_generation = json.get(summary, ["xd_generation"], 0).require(Int) ?? 0
  let drive_generation = json.get(summary, ["xd_drive_generation"], 0).require(Int) ?? 0
  xsh_test.expect(xd_generation >= 1 and drive_generation > xd_generation, "the XD generation progression")?
  xsh_test.same("the xd status", at(summary, ["xd_status"]), "done")?

  # Re-read the namespace artifacts directly.
  let state = ns / "home/repository/.work/worker-bridge"
  let record = json.read(state / f"{id}.json")?.require(Map[Any])?
  xsh_test.same("the record id", at(record, ["id"]), id)?
  xsh_test.same("the record backend", at(record, ["backend"]), "xfx")?
  xsh_test.same("the record plan kind", at(record, ["plan", "kind"]), "xfx-fallback")?
  xsh_test.same("the record plan provider", at(record, ["plan", "xfx", "provider"]), "opencode-go")?
  xsh_test.same("the record tier", at(record, ["tier"]), "worker")?
  let xd_record = json.read(state / f"{at(summary, ["xd_worker_session"])}.json")?.require(Map[Any])?
  xsh_test.same("the xd record backend", at(xd_record, ["backend"]), "xd")?
  xsh_test.same("the xd record execution", at(xd_record, ["execution", "kind"]), "xd")?
  xsh_test.same("the xd record status", at(xd_record, ["execution", "xd", "status"]), "done")?
  xsh_test.same("the xd record verdict", at(xd_record, ["execution", "xd", "verdict"]), "completed")?
  let fx_home = fp"{at(summary, ["fx_home"])}"
  xsh_test.expect(fx_home.display().starts_with(state.display() + "/"), f"FX_HOME {fx_home} is outside the bridge state")?
  let session_dir = fx_home / f"sessions/v2/{xfx_session}"
  let sealed = session_dir / "segments/000001.jsonl"
  xsh_test.expect(sealed.exists() ?? false, "the sealed journal segment is missing")?
  let active = session_dir / "log.jsonl"
  xsh_test.expect(active.exists() ?? false, "the active journal segment is missing")?
  xsh_test.expect((fs.stat(active, follow_symlinks: false)?.size ?? 0) <= MAX_LOG, "the active journal segment exceeds the limit")?
  xsh_test.expect((fs.stat(sealed, follow_symlinks: false)?.size ?? 0) <= MAX_LOG, "the sealed journal segment exceeds the limit")?
  xsh_test.expect((fs.stat(sealed, follow_symlinks: false)?.size ?? 0) > 0, "the sealed journal segment is empty")?
  xsh_test.expect(!((ns / "traps.log").exists() ?? false), "the trap log exists after the run")?
  let store = fp"{at(summary, ["xd_store"])}"
  xsh_test.expect(store.exists() ?? false, "the XD store is missing")?
  for turn in ["receipt_turn1", "receipt_turn2", "receipt_turn3"] {
    xsh_test.expect(fp"{at(summary, [turn])}".exists() ?? false, f"the {turn} receipt is missing")?
  }
  let isolated_switches = json.read(ns / "checkout/harnesses.json")?.require(Map[Any])?
  xsh_test.same("the isolated checkout xfx", at(isolated_switches, ["xfx"]), "true")?
  xsh_test.same("the isolated checkout xfx-worker", at(isolated_switches, ["xfx-worker"]), "true")?
  xsh_test.same("the isolated checkout pi-codex-api", at(isolated_switches, ["pi-codex-api"]), "true")?
  xsh_test.same("the isolated checkout opencode-go", at(isolated_switches, ["opencode-go"]), "true")?
  xsh_test.same("the isolated checkout subagent-bridge", at(isolated_switches, ["subagent-bridge"]), "true")?
  xsh_test.same("the isolated checkout fx", at(isolated_switches, ["fx"]), "false")?
  xsh_test.same("the isolated checkout pi", at(isolated_switches, ["pi"]), "false")?
  xsh_test.same("the isolated checkout codex", at(isolated_switches, ["codex"]), "false")?

  xsh_test.same("the production bridge journal", fingerprint(production_state_dir(source)?)?.join("\n"), production_before.join("\n"))?
  xsh_test.same("the outer home", fingerprint(outer)?.join("\n"), outer_before.join("\n"))?
  xsh_test.expect(!((temp / "outer-called").exists() ?? false), "the outer HOME denied executable ran")?
  xsh_test.same("the source policy", (source / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex(), policy_before)?
  xsh_test.same("the source harnesses", (source / "harnesses.json").read_bytes()?.sha256().hex(), harnesses_before)?
  Ok(())
}

proc refuses_outside(inputs: replacement_inputs.Inputs) -> Result[Unit, Error] {
  let outer = outer_home()?
  let bad = temp.parent().parent() / "outside-xfx-replacement-namespace"
  xsh_test.expect(!bad.exists()?, "the outside test path already exists")?
  let ran = run_fixture(outer, inputs, bad.display())?
  xsh_test.same_int(f"outside exit: {ran.err}", ran.code, 1)?
  xsh_test.expect(!bad.exists()?, "the refused namespace was created")?
  xsh_test.has("outside message", ran.err, "namespace must be under")
}

let resolution = replacement_inputs.discover()?
if !resolution.ready {
  io.write_stderr(f"skip xfx-adoption-replacement: {resolution.reason}\n")?
  exit 0
}
let inputs = resolution.inputs
var failures = 0
if !xsh_test.report("replacement-configuration-worker-lifecycle-and-isolation", lane_case(inputs)) { failures += 1 }
if !xsh_test.report("namespace-outside-work-tmp-is-refused", refuses_outside(inputs)) { failures += 1 }
exit 1 when failures > 0
print "2 cases passed"
