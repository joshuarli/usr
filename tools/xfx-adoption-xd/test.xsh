##! Verifies the isolated XFX/XD durable-lane fixture: its default-off refusal, admitted drive, concurrent
##! claim refusal, xd-drive, outside observation and isolation from the caller HOME and production state.

use xsh_test

const SESSION_ID = rx"^usrw_[a-f0-9]{8}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{4}-[a-f0-9]{12}$"
const XD_SESSION = rx"^[0-9a-f]{32}$"
const SECRETS = [
  "OPENROUTER_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY", "OPENCODE_API_KEY", "USR_CONTRIBUTOR_MODE",
  "USR_BRIDGE_OWNER_ID", "USR_BRIDGE_OWNER_GENERATION", "USR_NATIVE_PARENT", "USR_DELEGATION", "GIT_DIR", "GIT_WORK_TREE",
  "GIT_INDEX_FILE", "XFX_STATE_HOME", "XD_STATE_HOME", "USR_XD_DELEGATE",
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

proc runtime_cache() -> Result[Str, Error] {
  let given = env.get_or("XFX_XD_RUNTIME_CACHE", "") ?? ""
  if given != "" { return Ok(given) }
  let home = env.get("HOME")?
  let xdg = env.get_or("XDG_CACHE_HOME", f"{home}/.cache") ?? f"{home}/.cache"
  Ok(f"{xdg}/usr-xsh")
}

proc fixture_env(outer: Path, cache: Str) -> Map[Str] {
  var overlay: Map[Str] = {
    HOME: outer.display(), XDG_CACHE_HOME: f"{outer}/.cache", XDG_STATE_HOME: f"{outer}/.local/state",
    SYNC_XSH_CACHE: cache, XFX_XD_RUNTIME_CACHE: cache,
    XFX_SRC: env.get("XFX_SRC")?, XD_SRC: env.get("XD_SRC")?,
  }
  let modules = env.get_or("XFX_MODULES", "") ?? ""
  if modules != "" { overlay["XFX_MODULES"] = modules }
  overlay
}

proc run_fixture(outer: Path, cache: Str, ns: Str = "", mode: Str = "") -> Result[xsh_test.Run, Error] {
  let overlay = fixture_env(outer, cache)
  let drop = [name for name in [@SECRETS, "XSH_MODULE_PATH"] if name not in overlay]
  let run_script = (source / "tools/xfx-adoption-xd/run.sh").display()
  var words = ["/bin/sh", run_script]
  if ns != "" or mode != "" { words += [ns] }
  if mode != "" { words += [mode] }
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
  xsh_test.write_exec(outer / ".local/bin/opencode", "#!/bin/sh\n: >\"$(dirname \"$0\")/../../outer-called\"\n")?
  (outer / ".local/state/xfx/sentinel").write("outer xfx state\n")?
  (outer / ".local/state/xd/sentinel").write("outer xd state\n")?
  (outer / ".cache/usr-xsh/sentinel").write("outer cache\n")?
  Ok(outer)
}

proc lane_case() -> Result[Unit, Error] {
  let cache = runtime_cache()?
  let outer = outer_home()?
  let outer_before = fingerprint(outer)?
  let production_before = fingerprint(production_state_dir(source)?)?
  let policy_before = (source / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex()
  let harnesses_before = (source / "harnesses.json").read_bytes()?.sha256().hex()

  let ns_path = temp / "ns"
  ns_path.mkdir(parents: true)?
  let ran = run_fixture(outer, cache, ns_path.display())?
  xsh_test.same_int(f"fixture exit: {ran.err}", ran.code, 0)?
  let summary = json.decode(ran.out)?.require(Map[Any])?
  xsh_test.same("fixture", at(summary, ["fixture"]), "xfx-xd")?
  xsh_test.expect(at(summary, ["default_off_refused"]) == "true" and at(summary, ["concurrent_refused"]) == "true", "refusal summary fields")?
  xsh_test.expect(at(summary, ["lease_released"]) == "true" and at(summary, ["source_checkout_unchanged"]) == "true", "lease and source summary fields")?
  xsh_test.expect(at(summary, ["production_journal_unchanged"]) == "true", "production journal summary field")?
  xsh_test.expect(json.get(summary, ["upstream_requests"], null) == 2, "upstream request count")?
  xsh_test.expect(json.get(summary, ["observed_tasks"], null) == 1, "observed task count")?
  let id = at(summary, ["session_id"])
  xsh_test.expect(SESSION_ID.matches(id), f"session id: {id}")?
  xsh_test.expect(XD_SESSION.matches(at(summary, ["xd_session"])), "xd session id")?
  let generation = json.get(summary, ["generation"], 0).require(Int) ?? 0
  let drive_generation = json.get(summary, ["drive_generation"], 0).require(Int) ?? 0
  xsh_test.expect(generation >= 1 and drive_generation > generation, "generation progression")?
  let ns = fp"{at(summary, ["namespace"])}"
  let base = (source / ".work/tmp").resolve()?
  xsh_test.expect(at(summary, ["namespace"]).starts_with(base.display() + "/"), f"namespace {ns} is outside .work/tmp")?
  let store = fp"{at(summary, ["store"])}"
  xsh_test.expect(store.exists() ?? false, "the XD store is missing")?
  let state = ns / "home/repository/.work/worker-bridge"
  let record_path = fp"{at(summary, ["record"])}"
  let receipt_path = fp"{at(summary, ["receipt"])}"
  let record = json.read(record_path)?.require(Map[Any])?
  xsh_test.same("record id", at(record, ["id"]), id)?
  xsh_test.same("record backend", at(record, ["backend"]), "xd")?
  xsh_test.same("record execution", at(record, ["execution", "kind"]), "xd")?
  xsh_test.same("record xd status", at(record, ["execution", "xd", "status"]), "done")?
  xsh_test.same("record xd verdict", at(record, ["execution", "xd", "verdict"]), "completed")?
  let receipt = json.read(receipt_path)?.require(Map[Any])?
  xsh_test.same("receipt session", at(receipt, ["session_id"]), id)?
  xsh_test.expect(json.get(receipt, ["generation"], null) == drive_generation, "receipt drive generation")?
  let names = ([entry.name for entry in fs.children(state)?] |> sort)
  let expected = ([f"{id}.json", f"{id}.xd.json", f"{at(summary, ["held_session_id"])}.json", f"{at(summary, ["held_session_id"])}.xd.json"] |> sort)
  xsh_test.same("state entries", json.encode(names)?, json.encode(expected)?)?
  let lease = state / f".active-worktree-{bytes.from_text(at(summary, ["worktree"])).sha256().hex()}"
  xsh_test.expect(!(lease.exists() ?? false), "the worktree lease remains")?
  xsh_test.same("production journal", fingerprint(production_state_dir(source)?)?.join("\n"), production_before.join("\n"))?
  xsh_test.same("outer home", fingerprint(outer)?.join("\n"), outer_before.join("\n"))?
  xsh_test.expect(!((temp / "outer-called").exists() ?? false), "the outer HOME opencode command ran")?
  xsh_test.same("source policy", (source / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex(), policy_before)?
  xsh_test.same("source harnesses", (source / "harnesses.json").read_bytes()?.sha256().hex(), harnesses_before)?
  Ok(())
}

proc refuses_outside() -> Result[Unit, Error] {
  let cache = runtime_cache()?
  let outer = outer_home()?
  let bad = temp.parent().parent() / "outside-xfx-xd-namespace"
  xsh_test.expect(!bad.exists()?, "the outside test path already exists")?
  let ran = run_fixture(outer, cache, bad.display())?
  xsh_test.same_int(f"outside exit: {ran.err}", ran.code, 2)?
  xsh_test.expect(!bad.exists()?, "the refused namespace was created")?
  xsh_test.has("outside message", ran.err, "namespace must be under")
}

proc delegate_case() -> Result[Unit, Error] {
  let cache = runtime_cache()?
  let outer = outer_home()?
  let outer_before = fingerprint(outer)?
  let production_before = fingerprint(production_state_dir(source)?)?
  let policy_before = (source / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex()
  let harnesses_before = (source / "harnesses.json").read_bytes()?.sha256().hex()

  let ns_path = temp / "ns-delegate"
  ns_path.mkdir(parents: true)?
  let ran = run_fixture(outer, cache, ns_path.display(), "delegate")?
  xsh_test.same_int(f"fixture exit: {ran.err}", ran.code, 0)?
  let summary = json.decode(ran.out)?.require(Map[Any])?
  xsh_test.same("fixture", at(summary, ["fixture"]), "xfx-xd-delegate")?
  for key in ["refused_scope_no_lane", "lease_committed", "concurrent_refused", "lease_released", "other_holder_refused",
              "wrong_release_ignored", "worker_record", "cancel_compensated", "crash_recovered", "owner_killed_recovered", "probe_lease_laws",
              "probe_takeover", "probe_worker_exit", "probe_worker_poll", "probe_launch_reconcile", "probe_stop_identity",
              "probe_old_epoch_worker"] {
    xsh_test.expect(at(summary, [key]) == "true", f"summary field {key}")?
  }
  let store = fp"{at(summary, ["store"])}"
  xsh_test.expect(store.exists() ?? false, "the XD store is missing")?
  let lease = at(summary, ["lease"])
  xsh_test.expect(lease.starts_with("w_") and lease.byte_len() == 50, f"the lease name: {lease}")?
  let id = at(summary, ["session_id"])
  xsh_test.expect(SESSION_ID.matches(id), f"session id: {id}")?
  xsh_test.expect(SESSION_ID.matches(at(summary, ["cancel_session_id"])), "cancel session id")?
  xsh_test.expect(SESSION_ID.matches(at(summary, ["crash_session_id"])), "crash session id")?
  let ns = fp"{at(summary, ["namespace"])}"
  let base = (source / ".work/tmp").resolve()?
  xsh_test.expect(ns.display().starts_with(base.display() + "/"), f"namespace {ns} is outside .work/tmp")?
  let names = ([entry.name for entry in fs.children(ns / "home/repository/.work/worker-bridge")?] |> sort)
  xsh_test.expect(f"{id}.json" in names, "the first session record is missing")?
  xsh_test.same("production journal", fingerprint(production_state_dir(source)?)?.join("\n"), production_before.join("\n"))?
  xsh_test.same("outer home", fingerprint(outer)?.join("\n"), outer_before.join("\n"))?
  xsh_test.same("source policy", (source / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex(), policy_before)?
  xsh_test.same("source harnesses", (source / "harnesses.json").read_bytes()?.sha256().hex(), harnesses_before)?
  Ok(())
}

var failures = 0
if !xsh_test.report("durable-lane-admission-lease-and-observation", lane_case()) { failures += 1 }
if !xsh_test.report("namespace-outside-work-tmp-is-refused", refuses_outside()) { failures += 1 }
if !xsh_test.report("xd-delegation-lease-worker-and-crash-recovery", delegate_case()) { failures += 1 }
exit 1 when failures > 0
print "3 cases passed"
