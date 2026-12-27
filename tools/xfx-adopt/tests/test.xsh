##! Tests for tools/xfx-adopt/adopt.xsh: copy-on-first-use adoption, canonical precedence, refusals, legacy history and real-artifact observation.

use view
use xsh_test

error TestError = Failed(message: Str)

let source = fp"{args[0]}".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let adopt_run = source / "tools/xfx-adopt/run.sh"
let session_launcher = source / "dotfiles/base/.local/bin/session-inspect"
let cleanup_launcher = source / "dotfiles/base/.local/bin/cleanup-sessions"
let golden_pi = source / "tools/session/fixtures/pi/session.jsonl"

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(TestError.Failed(detail)) when !condition
  Ok(())
}

proc fresh(name: Str) -> Result[Path, Error] {
  let location = temp / name
  location.mkdir(parents: true)?
  Ok(location)
}

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

proc caller_path() -> Str {
  let current = env.get("PATH") ?? "/usr/bin:/bin"
  let home = env.get("HOME") ?? ""
  if home != "" { f"{home}/.local/bin:{current}" } else { current }
}

proc env_prefix(home: Path, overlay: Map[Str] = {}) -> List[Str] {
  var words = ["/usr/bin/env", "-i", f"HOME={home}", f"PATH={caller_path()}", f"TMPDIR={temp}", f"SYNC_XSH_CACHE={xsh_cache()}", "XSH_PREPARED_CACHE=off", "USR_ADMISSION=off"]
  for {key, value} in overlay { words += [f"{key}={value}"] }
  words
}

proc run_adopt(home: Path, state: Str = "", legacy: Str = "", argv: List[Str] = [], overlay: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  var values = overlay
  if state != "" { values = values.set("XFX_STATE_HOME", state) }
  if legacy != "" { values = values.set("FX_HOME", legacy) }
  let words = env_prefix(home, values) + ["/bin/sh", adopt_run.display()] + argv
  xsh_test.exec(words, source, limit: 120s)
}

proc run_session(home: Path, words: List[Str], path_prefix: Str = "") -> Result[xsh_test.Run, Error] {
  var values: Map[Str] = {}
  if path_prefix != "" { values = values.set("PATH", f"{path_prefix}:{caller_path()}") }
  let argv = env_prefix(home, values) + ["/bin/sh", session_launcher.display()] + words
  xsh_test.exec(argv, source, limit: 120s)
}

proc run_cleanup(home: Path) -> Result[xsh_test.Run, Error] {
  let argv = env_prefix(home, {}) + ["/bin/sh", cleanup_launcher.display(), "--json"]
  xsh_test.exec(argv, source, limit: 120s)
}

proc parse_report(ran: xsh_test.Run) -> Result[Map[Any], Error] {
  let decoded = match json.decode(ran.out) {
    Ok(value) => value
    Err(failure) => { return Err(TestError.Failed(f"invalid JSON: {failure.message}: {ran.out}: {ran.err}")) }
  }
  if let record = view.fields(decoded) { return Ok(record) }
  Err(TestError.Failed("report is not an object: " + ran.out))
}

proc status_of(report: Map[Any], id: Str) -> Str? {
  for item in view.elements(view.member(report, "sessions")) {
    if view.text_member(item, "id") == id { return view.text_member(item, "status") }
  }
  null
}

proc reason_of(report: Map[Any], id: Str) -> Str? {
  for item in view.elements(view.member(report, "sessions")) {
    if view.text_member(item, "id") == id { return view.text_member(item, "reason") }
  }
  null
}

proc fingerprint(location: Path) -> Result[List[Str], Error] {
  if !(location.exists() ?? false) { return Ok(["<absent>"]) }
  var rows: List[Str] = []
  for row in fs.walk(location, gitignore: false, stat: true, hidden: true)? {
    let info = fs.stat(row.path, follow_symlinks: false)?
    let relative = row.path.relative_to(location).display()
    if row.kind == "file" {
      let digest = hash.sha256(row.path)?.hex()
      rows += [f"{relative} file {info.size} {info.mode.bit_and(0o777)} {info.mtime_ns} {digest}"]
    } else if row.kind == "dir" {
      rows += [f"{relative} dir {info.mode.bit_and(0o777)} {info.mtime_ns}"]
    } else if row.kind == "symlink" {
      rows += [f"{relative} symlink {info.mtime_ns}"]
    } else {
      rows += [f"{relative} {row.kind} {info.mtime_ns}"]
    }
  }
  Ok(rows |> sort-by .)
}

proc file_state(location: Path) -> Result[Str, Error] {
  if !(location.exists() ?? false) { return Ok("<absent>") }
  let info = fs.stat(location, follow_symlinks: false)?
  let digest = if info.kind == "file" { hash.sha256(location)?.hex() } else { "" }
  Ok(f"{info.kind} {info.size} {info.mode.bit_and(0o777)} {info.mtime_ns} {digest}")
}

proc sentinel(location: Path, text: Str) -> Result[Path, Error] {
  location.parent().mkdir(parents: true)?
  location.write(text)?
  Ok(location)
}

proc write_log(location: Path, lines: List[Str], mode: Int = 0o600) -> Result[Unit, Error] {
  location.parent().mkdir(parents: true)?
  location.write(lines.join(separator: "\n") + "\n", mode: mode)?
  Ok(())
}

proc legacy_lines(id: Str, workspace: Str, blob_name: Str) -> List[Str] {
  [
    f"""{{"v":1,"seq":1,"ts":1797536115571,"kind":"session_created","id":"{id}","workspace":"{workspace}","role":"root","host":"app"}}""",
    r"""{"v":1,"seq":2,"ts":1797536115571,"kind":"turn_started","turn":1}""",
    r"""{"v":1,"seq":3,"ts":1797536115571,"kind":"item","turn":1,"type":"user","data":{"text":"Before adoption"}}""",
    r"""{"v":1,"seq":4,"ts":1797536115572,"kind":"item","turn":1,"type":"assistant","data":{"text":"Pre-adoption answer"}}""",
    r"""{"v":1,"seq":5,"ts":1797536115574,"kind":"item","turn":1,"type":"tool_call","data":{"call_id":"c1","tool_name":"shell","arguments_json":"{\"command\":\"ls\"}"}}""",
    f"""{{"v":1,"seq":6,"ts":1797536115575,"kind":"item","turn":1,"type":"tool_result","data":{{"call_id":"c1","tool_name":"shell","status":"success","artifact_ref":"result-{blob_name}.txt","preview":"[preview]"}}}}""",
    r"""{"v":1,"seq":7,"ts":1797536115576,"kind":"turn_committed","turn":1}"""
  ]
}

proc write_legacy_session(legacy_home: Path, id: Str, workspace: Str) -> Result[Path, Error] {
  let directory = legacy_home / f"sessions/v2/{id}"
  let blobs = directory / "blobs"
  blobs.mkdir(parents: true)?
  (blobs / "abcdef0123456789").write("full pre-adoption result", mode: 0o600)?
  (directory / "lock").write("lock", mode: 0o600)?
  write_log(directory / "log.jsonl", legacy_lines(id, workspace, "abcdef0123456789"))?
  Ok(directory)
}

proc children_names(location: Path) -> Result[List[Str], Error] {
  if !(location.exists() ?? false) { return Ok([]) }
  let rows = fs.children(location, stat: true, ordered: true)?
  let names = [row.name for row in rows]
  Ok(names |> sort-by .)
}

proc write_script(location: Path, text: Str) -> Result[Unit, Error] {
  location.parent().mkdir(parents: true)?
  location.write(text, mode: 0o755)?
  Ok(())
}

proc fresh_adoption_is_verified_and_legacy_stays_intact() -> Result[Unit, Error] {
  let home = fresh("a-home")?
  let legacy = fresh("a-legacy")?
  let state = temp / "a-state"
  let id = "fxlegacy01"
  let directory = write_legacy_session(legacy, id, "/repo")?
  let pi = sentinel(home / ".pi/agent/sessions/p/s.jsonl", "pi history\n")?
  let codex = sentinel(home / ".codex/sessions/2026/12/20/rollout.jsonl", "codex history\n")?
  let xd = sentinel(home / ".local/state/xd/interactive.sqlite", "xd fixture")?
  let legacy_before = fingerprint(legacy)?
  let home_before = fingerprint(home)?
  let ran = run_adopt(home, state.display(), legacy.display(), ["--json"])?
  xsh_test.same_int(f"fresh adopt exit: {ran.err}", ran.code, 0)?
  let report = parse_report(ran)?
  xsh_test.same("copied", f"{view.integer(view.member(report, "copied")) ?? -1}", "1")?
  xsh_test.same("refused", f"{view.integer(view.member(report, "refused")) ?? -1}", "0")?
  xsh_test.same("state home", view.text_member(report, "state_home") ?? "", state.display())?
  xsh_test.same("legacy home", view.text_member(report, "legacy_home") ?? "", legacy.display())?
  xsh_test.same("status", status_of(report, id) ?? "", "copied")?
  let canonical = state / f"sessions/v2/{id}"
  xsh_test.same("log digest", hash.sha256(canonical / "log.jsonl")?.hex(), hash.sha256(directory / "log.jsonl")?.hex())?
  xsh_test.same("blob digest", hash.sha256(canonical / "blobs/abcdef0123456789")?.hex(),
                hash.sha256(directory / "blobs/abcdef0123456789")?.hex())?
  expect(!(kind_of(canonical / "lock") == "file"), "lock file must not be copied")?
  xsh_test.same_int("session dir mode", fs.stat(canonical)?.mode.bit_and(0o777) ?? 0, 0o700)?
  xsh_test.same_int("blobs dir mode", fs.stat(canonical / "blobs")?.mode.bit_and(0o777) ?? 0, 0o700)?
  xsh_test.same_int("log mode", fs.stat(canonical / "log.jsonl")?.mode.bit_and(0o777) ?? 0, 0o600)?
  xsh_test.same_int("blob mode", fs.stat(canonical / "blobs/abcdef0123456789")?.mode.bit_and(0o777) ?? 0, 0o600)?
  xsh_test.same("no temporary session left", children_names(state / "sessions/v2")?.join(separator: ","), id)?
  expect(fingerprint(legacy)? == legacy_before, "legacy FX files changed")?
  expect(fingerprint(home)? == home_before, "HOME changed despite overrides")?
  expect(file_state(pi)? != "<absent>" and file_state(codex)? != "<absent>" and file_state(xd)? != "<absent>", "sentinel missing")
}

proc kind_of(location: Path) -> Str {
  match fs.stat(location, follow_symlinks: false) {
    Ok(info) => info.kind
    Err(_) => "missing"
  }
}

proc rerun_is_already_and_leaves_canonical_untouched() -> Result[Unit, Error] {
  let home = fresh("b-home")?
  let legacy = fresh("b-legacy")?
  let state = fresh("b-state")?
  let id = "fxalready"
  let _ = write_legacy_session(legacy, id, "/repo")?
  let first = run_adopt(home, state.display(), legacy.display(), ["--json"])?
  xsh_test.same_int(f"first adopt: {first.err}", first.code, 0)?
  let canonical_before = fingerprint(state)?
  let legacy_before = fingerprint(legacy)?
  let second = run_adopt(home, state.display(), legacy.display(), ["--json"])?
  xsh_test.same_int(f"second adopt: {second.err}", second.code, 0)?
  let report = parse_report(second)?
  xsh_test.same("already status", status_of(report, id) ?? "", "already")?
  xsh_test.same_int("already count", view.integer(view.member(report, "already")) ?? -1, 1)?
  xsh_test.same_int("copied count", view.integer(view.member(report, "copied")) ?? -1, 0)?
  xsh_test.same("already reason", reason_of(report, id) ?? "", "identical canonical log exists")?
  expect(fingerprint(state)? == canonical_before, "second run changed canonical state")?
  expect(fingerprint(legacy)? == legacy_before, "second run changed legacy state")?
  xsh_test.same("canonical children", children_names(state / "sessions/v2")?.join(separator: ","), id)?
  Ok(())
}

proc canonical_compact_store_wins() -> Result[Unit, Error] {
  let home = fresh("c-home")?
  let legacy = fresh("c-legacy")?
  let state = fresh("c-state")?
  let id = "fxcompact"
  let _ = write_legacy_session(legacy, id, "/repo")?
  let canonical = state / f"sessions/v2/{id}"
  canonical.mkdir(parents: true)?
  (canonical / "checkpoint.json").write("canonical checkpoint\n")?
  let canonical_before = fingerprint(state)?
  let legacy_before = fingerprint(legacy)?
  let ran = run_adopt(home, state.display(), legacy.display(), ["--json"])?
  xsh_test.same_int(f"compact adopt exit: {ran.err}", ran.code, 0)?
  let report = parse_report(ran)?
  xsh_test.same("compact status", status_of(report, id) ?? "", "already")?
  xsh_test.same("compact reason", reason_of(report, id) ?? "", "canonical compact store exists")?
  expect(fingerprint(state)? == canonical_before, "canonical compact store changed")?
  expect(fingerprint(legacy)? == legacy_before, "legacy session changed")?
  expect(kind_of(canonical / "log.jsonl") == "missing", "legacy log was copied over the compact store")?
  Ok(())
}

proc existing_canonical_log_matches_or_refuses() -> Result[Unit, Error] {
  let home = fresh("d-home")?
  let legacy = fresh("d-legacy")?
  let state = fresh("d-state")?
  let same_id = "fxlogsames"
  let same_dir = write_legacy_session(legacy, same_id, "/repo")?
  let same_canonical = state / f"sessions/v2/{same_id}"
  same_canonical.mkdir(parents: true)?
  let log_bytes = (same_dir / "log.jsonl").read_text()?
  (same_canonical / "log.jsonl").write(log_bytes)?
  let same_before = fingerprint(state)?
  let legacy_before = fingerprint(legacy)?
  let same = run_adopt(home, state.display(), legacy.display(), ["--json"])?
  xsh_test.same_int(f"same log exit: {same.err}", same.code, 0)?
  let same_report = parse_report(same)?
  xsh_test.same("same log status", status_of(same_report, same_id) ?? "", "already")?
  xsh_test.same("same log reason", reason_of(same_report, same_id) ?? "", "identical canonical log exists")?
  expect(fingerprint(state)? == same_before, "identical canonical log changed")?
  expect(fingerprint(legacy)? == legacy_before, "legacy changed on identical canonical log")?

  let diff_id = "fxlogdiff"
  let _ = write_legacy_session(legacy, diff_id, "/repo")?
  let diff_canonical = state / f"sessions/v2/{diff_id}"
  diff_canonical.mkdir(parents: true)?
  (diff_canonical / "log.jsonl").write("{\"different\":true}\n")?
  let diff_before = fingerprint(state)?
  let diff_legacy_before = fingerprint(legacy)?
  let diff = run_adopt(home, state.display(), legacy.display(), ["--json"])?
  xsh_test.same_int("different canonical log exit", diff.code, 1)?
  let diff_report = parse_report(diff)?
  xsh_test.same("different log status", status_of(diff_report, diff_id) ?? "", "refused")?
  expect("canonical log differs" in (reason_of(diff_report, diff_id) ?? ""), "different log reason")?
  expect(fingerprint(state)? == diff_before, "diff canonical log overwritten")?
  expect(fingerprint(legacy)? == diff_legacy_before, "legacy changed on different canonical log")?
  Ok(())
}

proc interrupted_activation_and_failures_leave_no_canonical() -> Result[Unit, Error] {
  let home = fresh("e-home")?
  let legacy = fresh("e-legacy")?
  let state = fresh("e-state")?
  let v2 = state / "sessions/v2"
  v2.mkdir(parents: true)?
  let stale = v2 / ".fxstale.ABC123.tmp"
  stale.mkdir(parents: true)?
  (stale / "log.jsonl").write("{\"partial\":true}\n")?
  let id = "fxstale"
  let _ = write_legacy_session(legacy, id, "/repo")?
  let legacy_before = fingerprint(legacy)?
  let ran = run_adopt(home, state.display(), legacy.display(), ["--json"])?
  xsh_test.same_int(f"stale temp adopt exit: {ran.err}", ran.code, 0)?
  let report = parse_report(ran)?
  xsh_test.same("stale temp status", status_of(report, id) ?? "", "copied")?
  xsh_test.same("log digest after stale temp", hash.sha256(state / f"sessions/v2/{id}/log.jsonl")?.hex(),
                hash.sha256(legacy / f"sessions/v2/{id}/log.jsonl")?.hex())?
  xsh_test.same("stale temp and published session", children_names(v2)?.join(separator: ","), ".fxstale.ABC123.tmp,fxstale")?
  expect(fingerprint(legacy)? == legacy_before, "legacy changed after stale temp recovery")?

  let fail_id = "fxblobsymlink"
  let fail_dir = write_legacy_session(legacy, fail_id, "/repo")?
  let outside = sentinel(temp / "e-outside", "outside content")?
  let outside_before = file_state(outside)?
  let link = fail_dir / "blobs/leak"
  let _ = fs.symlink(outside, link)?
  let fail_legacy_before = fingerprint(legacy)?
  let fail_v2_before = children_names(v2)?
  let failed = run_adopt(home, state.display(), legacy.display(), ["--json"])?
  xsh_test.same_int("symlink session exit", failed.code, 1)?
  let failed_report = parse_report(failed)?
  xsh_test.same("symlink session status", status_of(failed_report, fail_id) ?? "", "refused")?
  expect("symlink" in (reason_of(failed_report, fail_id) ?? ""), "symlink refusal reason")?
  expect(kind_of(v2 / fail_id) == "missing", "failed copy left a canonical session")?
  xsh_test.same("failed copy temp cleaned", children_names(v2)?.join(separator: ","), fail_v2_before.join(separator: ","))?
  expect(file_state(outside)? == outside_before, "symlink target changed")?
  expect(fingerprint(legacy)? == fail_legacy_before, "legacy changed on failed copy")?
  link.remove()?
  let rerun = run_adopt(home, state.display(), legacy.display(), ["--json"])?
  xsh_test.same_int(f"retry after symlink removal: {rerun.err}", rerun.code, 0)?
  xsh_test.same("retry status", status_of(parse_report(rerun)?, fail_id) ?? "", "copied")?

  let ro_id = "fxreadonly"
  let _ = write_legacy_session(legacy, ro_id, "/repo")?
  let ro_state = fresh("e-ro-state")?
  let ro_v2 = ro_state / "sessions/v2"
  ro_v2.mkdir(parents: true)?
  ro_v2.chmod(0o500)?
  let ro = run_adopt(home, ro_state.display(), legacy.display(), ["--json"])?
  ro_v2.chmod(0o700)?
  xsh_test.same_int("read-only v2 exit", ro.code, 1)?
  let ro_report = parse_report(ro)?
  xsh_test.same("read-only v2 status", status_of(ro_report, ro_id) ?? "", "refused")?
  expect(kind_of(ro_v2 / ro_id) == "missing", "read-only target left a canonical session")?
  xsh_test.same("read-only v2 children", children_names(ro_v2)?.join(separator: ","), "")?
  let ro_retry = run_adopt(home, ro_state.display(), legacy.display(), ["--json"])?
  xsh_test.same_int(f"read-only retry exit: {ro_retry.err}", ro_retry.code, 0)?
  xsh_test.same("read-only retry status", status_of(parse_report(ro_retry)?, ro_id) ?? "", "copied")?
  Ok(())
}

proc corrupt_sources_and_dangerous_paths_are_refused() -> Result[Unit, Error] {
  let home = fresh("f-home")?
  let legacy = fresh("f-legacy")?
  let state = fresh("f-state")?
  let v2 = legacy / "sessions/v2"
  let trunc = v2 / "fxtrunc"
  trunc.mkdir(parents: true)?
  (trunc / "log.jsonl").write("{\"v\":1,\"seq\":1,\"kind\":\"session_created\",\"id\":\"fxtrunc\"")
  let bad = v2 / "fxbadjson"
  bad.mkdir(parents: true)?
  (bad / "log.jsonl").write("{\"v\":1,\"kind\":\"session_created\",\"id\":\"fxbadjson\"}\n{not json\n")?
  let wrong = v2 / "fxwrong"
  wrong.mkdir(parents: true)?
  (wrong / "log.jsonl").write("{\"v\":1,\"kind\":\"session_created\",\"id\":\"other\"}\n")?
  let outside = fresh("f-outside")?
  let outside_session = write_legacy_session(outside, "fxlink", "/repo")?
  let _ = fs.symlink(outside_session.parent(), v2 / "fxlink")?
  let active_id = "fxactive"
  let active_dir = write_legacy_session(legacy, active_id, "/repo")?
  let held = fs.lock(active_dir / "lock", nonblocking: true, mode: 0o600)?
  let trunc_before = hash.sha256(trunc / "log.jsonl")?.hex()
  let ran = run_adopt(home, state.display(), legacy.display(), ["--json"])?
  fs.unlock(held)?
  xsh_test.same_int("corrupt sessions exit", ran.code, 1)?
  let report = parse_report(ran)?
  xsh_test.same("truncated status", status_of(report, "fxtrunc") ?? "", "refused")?
  expect("truncated" in (reason_of(report, "fxtrunc") ?? ""), "truncated reason")?
  xsh_test.same("malformed status", status_of(report, "fxbadjson") ?? "", "refused")?
  expect("malformed JSON" in (reason_of(report, "fxbadjson") ?? ""), "malformed reason")?
  xsh_test.same("wrong id status", status_of(report, "fxwrong") ?? "", "refused")?
  expect("records session other" in (reason_of(report, "fxwrong") ?? ""), "wrong id reason")?
  xsh_test.same("symlink session status", status_of(report, "fxlink") ?? "", "refused")?
  expect("symlink" in (reason_of(report, "fxlink") ?? ""), "symlink session reason")?
  xsh_test.same("active lock status", status_of(report, active_id) ?? "", "refused")?
  expect("active writer lock" in (reason_of(report, active_id) ?? ""), "active lock reason")?
  xsh_test.same("canonical children", children_names(state / "sessions/v2")?.join(separator: ","), "")?
  expect(hash.sha256(trunc / "log.jsonl")?.hex() == trunc_before, "truncated source changed")?

  let relative = run_adopt(home, "", legacy.display(), ["--json"], {XFX_STATE_HOME: "relative/state"})?
  expect(relative.code != 0 and "absolute path" in relative.err, "relative override refused")?
  let relative_legacy = run_adopt(home, state.display(), "", ["--json"], {FX_HOME: "relative/fx"})?
  expect(relative_legacy.code != 0 and "absolute path" in relative_legacy.err, "relative legacy override refused")?
  let overlap = run_adopt(home, legacy.display(), legacy.display(), ["--json"])?
  expect(overlap.code != 0 and "overlaps" in overlap.err, "overlapping homes refused")?

  let link_state_target = fresh("f-link-target")?
  let link_state = temp / "f-link-state"
  let _ = fs.symlink(link_state_target, link_state)?
  let target_before = fingerprint(link_state_target)?
  let linked_state = run_adopt(home, link_state.display(), legacy.display(), ["--json"])?
  expect(linked_state.code != 0 and "symlinked XFX state home" in (linked_state.out + linked_state.err),
         "symlinked state home refused")?
  expect(fingerprint(link_state_target)? == target_before, "symlinked state target changed")?

  let missing_legacy_home = fresh("f-empty-home")?
  let absent = run_adopt(missing_legacy_home, (temp / "f-absent-state").display(), (temp / "f-absent-legacy").display(), ["--json"])?
  xsh_test.same_int(f"absent legacy no-op: {absent.err}", absent.code, 0)?
  expect(kind_of(temp / "f-absent-state") == "missing", "absent legacy created state root")?
  Ok(())
}

proc legacy_history_and_historical_readers_survive_adoption() -> Result[Unit, Error] {
  let home = fresh("g-home")?
  let repo = fresh("g-repo")?
  let dir = repo.display()
  let id = "fxlegacy"
  let legacy_dir = write_legacy_session(home / ".fx", id, dir)?
  let pi_id = "pi-history"
  let pi_file = home / f".pi/agent/sessions/p/2026-12-20_{pi_id}.jsonl"
  let pi_text = golden_pi.read_text()?.replace("01a2148f-e088-72f4-9741-9a034070601c", with: pi_id).replace("/repo", with: dir)
  pi_file.parent().mkdir(parents: true)?
  pi_file.write(pi_text)?
  let codex_file = home / ".codex/sessions/2026/12/20/rollout-2026-12-20T17-00-00-codex-audit.jsonl"
  write_log(codex_file, [
    f"""{{"timestamp":"2026-12-20T17:00:00Z","ordinal":0,"type":"session_meta","payload":{{"id":"codex-audit","session_id":"codex-audit","cwd":"{dir}","parent_thread_id":null}}}}""",
    r"""{"timestamp":"2026-12-20T17:00:01Z","ordinal":1,"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"Fix it"}]}}"""
  ], mode: 0o600)?
  let xd_file = sentinel(home / ".local/state/xd/interactive.sqlite", "xd fixture")?
  let old_ns = 1000000000
  fs.set_times(xd_file, atime_ns: old_ns, mtime_ns: old_ns)?
  let fx_before = fingerprint(home / ".fx")?
  let pi_before = file_state(pi_file)?
  let codex_before = file_state(codex_file)?
  let xd_before = file_state(xd_file)?
  let adopted = run_adopt(home, "", "", ["--json"])?
  xsh_test.same_int(f"default-path adopt exit: {adopted.err}", adopted.code, 0)?
  let report = parse_report(adopted)?
  xsh_test.same("default-path status", status_of(report, id) ?? "", "copied")?
  let canonical = home / f".local/state/xfx/sessions/v2/{id}"
  xsh_test.same("default canonical digest", hash.sha256(canonical / "log.jsonl")?.hex(),
                hash.sha256(legacy_dir / "log.jsonl")?.hex())?
  expect(fingerprint(home / ".fx")? == fx_before, "legacy FX changed during adoption")?
  expect(file_state(pi_file)? == pi_before, "Pi history changed during adoption")?
  expect(file_state(codex_file)? == codex_before, "Codex history changed during adoption")?
  expect(file_state(xd_file)? == xd_before, "XD store changed during adoption")?

  let stub_bin = fresh("g-stub-bin")?
  let marker = home / "fx-invoked"
  write_script(stub_bin / "fx", f"#!/bin/sh\nprintf invoked >> '{marker}'\nexit 99\n")?
  let inspected = run_session(home, ["inspect", "fx", id, "--json"], stub_bin.display())?
  xsh_test.same_int(f"inspect fx after adoption: {inspected.err}", inspected.code, 0)?
  let document = json.decode(inspected.out)?
  let events = view.elements(view.member(document, "events"))
  let texts = [view.text_member(item, "text") ?? "" for item in events]
  expect("Before adoption" in texts and "full pre-adoption result" in texts, "FX events or blob missing after adoption")?
  let latest = run_session(home, ["inspect", "fx", "latest", "--dir", dir, "--json"], stub_bin.display())?
  xsh_test.same_int(f"inspect fx latest after adoption: {latest.err}", latest.code, 0)?
  xsh_test.same("latest id", view.text_member(view.member(json.decode(latest.out)?, "session"), "id") ?? "", id)?
  let draft = run_session(home, ["handoff", "fx", id], stub_bin.display())?
  xsh_test.same_int(f"handoff fx after adoption: {draft.err}", draft.code, 0)?
  xsh_test.expect("# Session handoff: fx " + id in draft.out and "full pre-adoption result" in draft.out, "FX handoff content")?
  xsh_test.expect(!(marker.exists() ?? false), "the fx binary was invoked")?

  let inspected_pi = run_session(home, ["inspect", "pi", pi_id, "--json"], stub_bin.display())?
  xsh_test.same_int(f"inspect pi: {inspected_pi.err}", inspected_pi.code, 0)?
  let scanned_pi = run_session(home, ["scan", "pi", "--since", "2026-12-20T16:54:58Z", "--until", "2026-12-20T18:00:00Z", ".type"],
                              stub_bin.display())?
  xsh_test.same_int(f"scan pi: {scanned_pi.err}", scanned_pi.code, 0)?
  xsh_test.expect("message" in scanned_pi.out, "Pi scan output")?
  let scanned_codex = run_session(home, ["scan", "codex", "--since", "2026-12-20T16:54:58Z", "--until", "2026-12-20T18:00:00Z", ".type"],
                                 stub_bin.display())?
  xsh_test.same_int(f"scan codex: {scanned_codex.err}", scanned_codex.code, 0)?
  xsh_test.expect("session_meta" in scanned_codex.out and "response_item" in scanned_codex.out,
                  "Codex scan output: " + scanned_codex.out + scanned_codex.err)?
  fs.set_times(codex_file, atime_ns: old_ns, mtime_ns: old_ns)?
  let codex_before_cleanup = file_state(codex_file)?

  let cleaned = run_cleanup(home)?
  xsh_test.same_int(f"cleanup-sessions: {cleaned.err}", cleaned.code, 0)?
  expect(fingerprint(home / ".fx")? == fx_before, "cleanup changed legacy FX")?
  expect(file_state(pi_file)? == pi_before, "cleanup changed Pi history")?
  expect(file_state(codex_file)? == codex_before_cleanup, "cleanup changed Codex history")?
  expect(file_state(xd_file)? == xd_before, "cleanup changed XD store")?
  expect((canonical / "log.jsonl").exists() ?? false, "cleanup removed the fresh migrated session")?
  Ok(())
}

proc real_archive_case(archive_path: Str) -> Result[Unit, Error] {
  let pin_path = source / "tools/sync/xfx.pin.json"
  let pin = view.fields(json.decode(pin_path.read_text()?)?) ?? {}
  let target = match (run.capture --text uname -sm).stdout.trim() {
    "Darwin arm64" => "darwin-arm64"
    "Linux x86_64" => "linux-x64"
    "Linux aarch64" | "Linux arm64" => "linux-arm64"
    else => { return Err(TestError.Failed("unsupported host for the XFX archive")) }
  }
  let assets = view.fields(view.member(pin, "assets")) ?? {}
  let asset = view.fields(view.member(assets, target)) ?? {}
  let expected_sha = view.text_member(asset, "sha256") ?? ""
  let expected_size = view.integer(view.member(asset, "size")) ?? 0
  let archive = fp"{archive_path}".resolve()?
  expect(archive.exists() ?? false, "XFX_REAL_ARTIFACT does not exist: " + archive.display())?
  xsh_test.same_int("archive size", fs.stat(archive)?.size, expected_size)?
  xsh_test.same("archive digest", hash.sha256(archive)?.hex(), expected_sha)?
  let artifact = fresh("h-artifact")?
  let extracted = xsh_test.exec(["tar", "-xJf", archive.display(), "-C", artifact.display()], source, limit: 120s)?
  xsh_test.same_int(f"tar extract: {extracted.err}", extracted.code, 0)?
  let binary = artifact / "xfx"
  expect((binary.exists() ?? false), "extracted xfx launcher missing")?

  let home = fresh("h-home")?
  let legacy = fresh("h-legacy")?
  let state = fresh("h-state")?
  let empty_legacy = fresh("h-empty-legacy")?
  let id = "11111111111111111111111111111111"
  let directory = legacy / f"sessions/v2/{id}"
  write_log(directory / "log.jsonl", [
    f"""{{"v":1,"seq":1,"ts":1797536115571,"kind":"session_created","id":"{id}","workspace":"/repo","role":"root"}}""",
    r"""{"v":1,"seq":2,"ts":1797536115572,"kind":"turn_pending","turn":1,"messages":[{"role":"user","content":"Hello from legacy"}]}""",
    r"""{"v":1,"seq":3,"ts":1797536115573,"kind":"turn_committed","turn":1,"messages":[{"role":"user","content":"Hello from legacy"},{"role":"assistant","content":"Migrated answer"}]}"""
  ])?
  let legacy_before = fingerprint(legacy)?
  let adopted = run_adopt(home, state.display(), legacy.display(), ["--json"])?
  xsh_test.same_int(f"real case adopt: {adopted.err}", adopted.code, 0)?
  xsh_test.same("real case status", status_of(parse_report(adopted)?, id) ?? "", "copied")?
  expect(fingerprint(legacy)? == legacy_before, "legacy changed in real case")?
  let observe_words = ["/usr/bin/env", "-i", f"HOME={home}", f"PATH={caller_path()}", f"TMPDIR={temp}",
    f"XFX_STATE_HOME={state.display()}", f"FX_HOME={empty_legacy.display()}", binary.display(), "observe", "--json", "--session", id]
  let observed = xsh_test.exec(observe_words, source, limit: 120s)?
  xsh_test.same_int(f"xfx observe: {observed.err}", observed.code, 0)?
  let document = json.decode(observed.out)?
  let session = view.member(document, "session")
  xsh_test.same("observation schema", view.text_member(document, "schema") ?? "", "session.observe/v1")?
  xsh_test.same("observation id", view.text_member(session, "id") ?? "", id)?
  xsh_test.same("observation provenance", view.text_member(session, "provenance") ?? "", "legacy")?
  xsh_test.same("observation store root", view.text_member(session, "store_root") ?? "", state.display())?
  xsh_test.same("observation workspace", view.text_member(view.member(session, "workspace"), "cwd") ?? "", "/repo")?
  let entries = view.elements(view.member(document, "entries"))
  xsh_test.same_int("observation entries", entries.len(), 2)?
  xsh_test.same("observation user text", view.text_member(entries[0], "text") ?? "", "Hello from legacy")?
  xsh_test.same("observation assistant text", view.text_member(entries[1], "text") ?? "", "Migrated answer")?
  expect(fingerprint(legacy)? == legacy_before, "legacy changed while observing")?
  Ok(())
}

var failed = 0
if !xsh_test.report("fresh adoption is verified and legacy stays intact", fresh_adoption_is_verified_and_legacy_stays_intact()) { failed += 1 }
if !xsh_test.report("rerun is already and leaves canonical untouched", rerun_is_already_and_leaves_canonical_untouched()) { failed += 1 }
if !xsh_test.report("canonical compact store wins", canonical_compact_store_wins()) { failed += 1 }
if !xsh_test.report("existing canonical log matches or refuses", existing_canonical_log_matches_or_refuses()) { failed += 1 }
if !xsh_test.report("interrupted activation and failures leave no canonical", interrupted_activation_and_failures_leave_no_canonical()) { failed += 1 }
if !xsh_test.report("corrupt sources and dangerous paths are refused", corrupt_sources_and_dangerous_paths_are_refused()) { failed += 1 }
if !xsh_test.report("legacy history and historical readers survive adoption", legacy_history_and_historical_readers_survive_adoption()) { failed += 1 }
let artifact = env.get("XFX_REAL_ARTIFACT") ?? ""
if artifact != "" {
  if !xsh_test.report("real XFX observe reads the migrated session", real_archive_case(artifact)) { failed += 1 }
} else {
  print "SKIP real-xfx-observe-reads-migrated-session: XFX_REAL_ARTIFACT is not set"
}
exit 1 when failed > 0
