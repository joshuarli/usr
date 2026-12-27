use xsh_test

type HarnessRow = {harness: Str, removed: Int, retained: Int}
type Report = {harnesses: List[HarnessRow], not_covered: Map[Str]}
type SqlCell = Union[Int, Float, Str, Bytes]?

let source = p".".resolve()?
let script = fp"{source}/dotfiles/base/.local/bin/cleanup-sessions"
let cache = xsh_cache()
let now = time.now()
let old = now - 864000000
let recent = now - 3600000

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

proc invoke(home: Path, argv: List[Str], bin: Str? = null) -> Result[xsh_test.Run, Error] {
  let path = if let extra = bin { f"{extra}:{env.get_or("PATH", "")?}" } else { env.get_or("PATH", "")? }
  let words = ["/usr/bin/env", "-i", f"HOME={home}", f"PATH={path}", f"SYNC_XSH_CACHE={cache}", script.display()]
  xsh_test.exec(words + argv, source)
}

proc script_file(location: Path, text: Str) -> Result[Path, Error] {
  location.parent().mkdir(parents: true)?
  location.write(text, mode: 0o755)?
  Ok(location)
}

proc xfx_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let home = scratch.host_path()?
  let session_id = "11111111111111111111111111111111"
  let state = fp"{home}/.local/state/xfx"
  let session = fp"{state}/sessions/v2/{session_id}"
  match name {
    "xfx-removes-only-expired-canonical-sessions" => {
      let old_dir = touch(fp"{session}/checkpoint.json", old, contents: "abcd")?
      let _ = age_tree(session, old)?
      let recent_id = "22222222222222222222222222222222"
      let recent = touch(fp"{state}/sessions/v2/{recent_id}/checkpoint.json", recent, contents: "xy")?
      let result = invoke(home, ["--json"])?
      xsh_test.same_int(result.err, result.code, 0)?
      let report = json.decode(result.out)?.require(Report)?
      var counts: Map[Int] = {}
      for row in report.harnesses { counts[row.harness] = row.removed }
      xsh_test.same_int("XFX removed", counts.get("xfx")?, 1)?
      check_presence(old_dir, false)?
      check_presence(session, false)?
      check_presence(recent, true)?
      Ok()
    }
    "xfx-retains-active-lock-and-inflight-effects" => {
      let locked_id = "33333333333333333333333333333333"
      let locked = fp"{state}/sessions/v2/{locked_id}"
      let _ = touch(fp"{locked}/checkpoint.json", old)?
      let _ = age_tree(locked, old)?
      let inflight_id = "44444444444444444444444444444444"
      let inflight = fp"{state}/sessions/v2/{inflight_id}"
      let _ = touch(fp"{inflight}/checkpoint.json", old)?
      let _ = touch(fp"{inflight}/effect-1-abc.json", old)?
      let _ = age_tree(inflight, old)?
      let expired_id = "55555555555555555555555555555555"
      let expired = fp"{state}/sessions/v2/{expired_id}"
      let _ = touch(fp"{expired}/checkpoint.json", old)?
      let _ = age_tree(expired, old)?
      let lock_path = fp"{state}/writer-{locked_id}.lock"
      lock_path.parent().mkdir(parents: true)?
      let held = fs.lock(lock_path, nonblocking: true, mode: 0o600)?
      let result = invoke(home, ["--json"])?
      fs.unlock(held)?
      xsh_test.same_int(result.err, result.code, 0)?
      let report = json.decode(result.out)?.require(Report)?
      var retained = 0
      for row in report.harnesses { if row.harness == "xfx" { retained = row.retained } }
      xsh_test.same_int("retained", retained, 2)?
      check_presence(locked, true)?
      check_presence(inflight, true)?
      check_presence(expired, false)?
      let shown = invoke(home, [])?
      xsh_test.same_int(shown.err, shown.code, 0)?
      xsh_test.has("retained text", shown.out, "xfx: retained ")?
      Ok()
    }
    "xfx-retains-sessions-referenced-by-xd" => {
      let referenced_id = "66666666666666666666666666666666"
      let referenced = fp"{state}/sessions/v2/{referenced_id}"
      let _ = touch(fp"{referenced}/checkpoint.json", old)?
      let _ = age_tree(referenced, old)?
      let free_id = "77777777777777777777777777777777"
      let free = fp"{state}/sessions/v2/{free_id}"
      let _ = touch(fp"{free}/checkpoint.json", old)?
      let _ = age_tree(free, old)?
      let store = fp"{home}/.local/state/xd/interactive.sqlite"
      let _ = touch(store, old, contents: "fixture")?
      let bin = fp"{home}/xd-bin"
      let xd_script = r"""#!/bin/sh
if [ "$1" = "unresolved" ]; then
  printf '%s\n' '{"task":"t1","number":1,"operation":"provider.submit","payload":"{\"v\":1,\"session\":\"@ID@\"}","state":"unknown"}'
fi
exit 0
""".replace("@ID@", with: referenced_id)
      let _ = script_file(fp"{bin}/xd.xsh", xd_script)?
      let result = invoke(home, ["--json"], bin.display())?
      xsh_test.same_int(result.err, result.code, 0)?
      let report = json.decode(result.out)?.require(Report)?
      var removed = -1
      var retained = -1
      for row in report.harnesses {
        if row.harness == "xfx" { removed = row.removed; retained = row.retained }
      }
      xsh_test.same_int("referenced removed", removed, 1)?
      xsh_test.same_int("referenced retained", retained, 1)?
      check_presence(referenced, true)?
      check_presence(free, false)?
      Ok()
    }
    "xfx-retains-when-xd-cannot-be-verified" => {
      let kept_id = "88888888888888888888888888888888"
      let kept = fp"{state}/sessions/v2/{kept_id}"
      let _ = touch(fp"{kept}/checkpoint.json", old)?
      let _ = age_tree(kept, old)?
      let store = fp"{home}/.local/state/xd/interactive.sqlite"
      let _ = touch(store, old, contents: "fixture")?
      let result = invoke(home, ["--json"])?
      xsh_test.same_int(result.err, result.code, 0)?
      let report = json.decode(result.out)?.require(Report)?
      var retained = 0
      for row in report.harnesses { if row.harness == "xfx" { retained = row.retained } }
      xsh_test.same_int("unverifiable xd retained", retained, 1)?
      check_presence(kept, true)?
      Ok()
    }
    "xfx-never-follows-symlinks" => {
      let outside = fp"{home}/outside-xfx"
      let outside_session = touch(fp"{outside}/checkpoint.json", old)?
      let outside_root = age_tree(outside, old)?
      let state_parent = fp"{home}/.local/state"
      state_parent.mkdir(parents: true)?
      fp"{state}".symlink(to: outside)?
      let result = invoke(home, ["--json"])?
      xsh_test.same_int(result.err, result.code, 0)?
      check_presence(outside_session, true)?
      check_presence(outside_root, true)?
      state.remove()?
      let real_session = fp"{state}/sessions/v2/99999999999999999999999999999999"
      let _ = touch(fp"{real_session}/checkpoint.json", old)?
      let _ = age_tree(real_session, old)?
      let linked = fp"{state}/sessions/v2/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
      linked.symlink(to: outside)?
      let second = invoke(home, ["--json"])?
      xsh_test.same_int(second.err, second.code, 0)?
      check_presence(outside_session, true)?
      check_presence(linked, true)?
      check_presence(real_session, false)?
      Ok()
    }
    "xfx-retains-when-xd-store-is-not-regular" => {
      let kept_id = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa01"
      let kept = fp"{state}/sessions/v2/{kept_id}"
      let _ = touch(fp"{kept}/checkpoint.json", old)?
      let _ = age_tree(kept, old)?
      let target = fp"{home}/elsewhere.sqlite"
      let _ = touch(target, old, contents: "fixture")?
      let store = fp"{home}/.local/state/xd/interactive.sqlite"
      store.parent().mkdir(parents: true)?
      let _ = store.symlink(to: target)?
      let linked = invoke(home, ["--json"])?
      xsh_test.same_int(linked.err, linked.code, 0)?
      let linked_report = json.decode(linked.out)?.require(Report)?
      var linked_retained = 0
      for row in linked_report.harnesses { if row.harness == "xfx" { linked_retained = row.retained } }
      xsh_test.same_int("symlinked xd store retained", linked_retained, 1)?
      check_presence(kept, true)?
      store.remove()?
      store.mkdir()?
      let directory = invoke(home, ["--json"])?
      xsh_test.same_int(directory.err, directory.code, 0)?
      let directory_report = json.decode(directory.out)?.require(Report)?
      var directory_retained = 0
      for row in directory_report.harnesses { if row.harness == "xfx" { directory_retained = row.retained } }
      xsh_test.same_int("directory xd store retained", directory_retained, 1)?
      check_presence(kept, true)?
      Ok()
    }
    "xfx-retains-when-xd-store-is-unreadable" => {
      let kept_id = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa03"
      let kept = fp"{state}/sessions/v2/{kept_id}"
      let _ = touch(fp"{kept}/checkpoint.json", old)?
      let _ = age_tree(kept, old)?
      let xd_root = fp"{home}/.local/state/xd"
      let _ = touch(fp"{xd_root}/interactive.sqlite", old, contents: "fixture")?
      xd_root.chmod(0)?
      let result = invoke(home, ["--json"])?
      xd_root.chmod(0o700)?
      xsh_test.same_int(result.err, result.code, 0)?
      let report = json.decode(result.out)?.require(Report)?
      var retained = 0
      for row in report.harnesses { if row.harness == "xfx" { retained = row.retained } }
      xsh_test.same_int("unreadable xd state retained", retained, 1)?
      check_presence(kept, true)?
      Ok()
    }
    "xfx-skips-non-session-directories" => {
      let canonical_id = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaa02"
      let canonical = fp"{state}/sessions/v2/{canonical_id}"
      let _ = touch(fp"{canonical}/checkpoint.json", old)?
      let _ = age_tree(canonical, old)?
      let staging = fp"{state}/sessions/v2/.tmp/{canonical_id}"
      let _ = touch(fp"{staging}/checkpoint.json", old)?
      let _ = age_tree(fp"{state}/sessions/v2/.tmp", old)?
      let note = fp"{state}/sessions/v2/notes"
      let _ = touch(fp"{note}/checkpoint.json", old)?
      let _ = age_tree(note, old)?
      let result = invoke(home, ["--json"])?
      xsh_test.same_int(result.err, result.code, 0)?
      let report = json.decode(result.out)?.require(Report)?
      var removed = 0
      for row in report.harnesses { if row.harness == "xfx" { removed = row.removed } }
      xsh_test.same_int("canonical removed only", removed, 1)?
      check_presence(canonical, false)?
      check_presence(staging, true)?
      check_presence(note, true)?
      Ok()
    }
    "xfx-preserves-legacy-stores" => {
      let old_session = fp"{state}/sessions/v2/{session_id}"
      let _ = touch(fp"{old_session}/checkpoint.json", old)?
      let _ = age_tree(old_session, old)?
      let legacy_fx = touch(fp"{home}/.fx/sessions/v2/legacy/log.jsonl", recent, contents: "fx")?
      let legacy_pi = touch(fp"{home}/.pi/agent/sessions/p/a.jsonl", recent, contents: "pi")?
      let legacy_codex = touch(fp"{home}/.codex/sessions/2026/01/01/rollout-a.jsonl", recent, contents: "codex")?
      let result = invoke(home, ["--json"])?
      xsh_test.same_int(result.err, result.code, 0)?
      check_presence(old_session, false)?
      for kept in [legacy_fx, legacy_pi, legacy_codex] {
        check_presence(kept, true)?
      }
      xsh_test.same("legacy FX content", legacy_fx.read_text()?, "fx")?
      xsh_test.same("legacy Pi content", legacy_pi.read_text()?, "pi")?
      xsh_test.same("legacy Codex content", legacy_codex.read_text()?, "codex")?
      Ok()
    }
    else => Err(xsh_test.TestError.Failed(f"unknown xfx case: {name}"))
  }
}


proc touch(location: Path, age: Int, contents: Str = "x") -> Result[Path, Error] {
  location.parent().mkdir(parents: true)?
  location.write(contents)?
  fs.set_times(location, atime_ns: age * 1000000, mtime_ns: age * 1000000)?
  Ok(location)
}

proc age_tree(location: Path, age: Int) -> Result[Path, Error] {
  for entry in fs.walk(location, gitignore: false, hidden: true)? {
    fs.set_times(entry.path, atime_ns: age * 1000000, mtime_ns: age * 1000000)?
  }
  fs.set_times(location, atime_ns: age * 1000000, mtime_ns: age * 1000000)?
  Ok(location)
}

proc opencode(home: Path) -> Result[Path, Error] {
  let file = fp"{home}/.local/share/opencode/opencode.db"
  file.parent().mkdir(parents: true)?
  with db = sqlite.open(file)? {
    let _ = db.execute("CREATE TABLE session_v2 (id TEXT PRIMARY KEY, time_updated INTEGER NOT NULL)")?
    let _ = db.execute("CREATE TABLE session_message (id TEXT PRIMARY KEY, session_id TEXT NOT NULL REFERENCES session_v2(id) ON DELETE CASCADE)")?
    let _ = db.execute("INSERT INTO session_v2 VALUES (?, ?), (?, ?)", ["old", old, "new", recent])?
    let _ = db.execute("INSERT INTO session_message VALUES ('m1', 'old'), ('m2', 'new')")?
  }
  Ok(file)
}

proc check_presence(location: Path, present: Bool) -> Result[Unit, Error] {
  xsh_test.expect(location.exists()? == present, f"expected {location} existence to be {present}")
}

proc clean_old(home: Path) -> Result[Unit, Error] {
  let uuid = "0880a3d6-8239-4673-871b-11ec8a5e787c"
  let expired = [
    touch(fp"{home}/.claude/projects/-repo/{uuid}.jsonl", old)?,
    touch(fp"{home}/.pi/agent/sessions/--repo--/a.jsonl", old)?,
    touch(fp"{home}/.gemini/antigravity-cli/conversations/a.db", old)?,
  ]
  let _ = touch(fp"{home}/.claude/projects/-repo/{uuid}/subagents/a.jsonl", old)?
  let old_dir = age_tree(fp"{home}/.claude/projects/-repo/{uuid}", old)?
  let _ = touch(fp"{home}/.local/share/muse/sessions/2026/11/01/s1/session.jsonl", old)?
  let old_muse = age_tree(fp"{home}/.local/share/muse/sessions/2026/11/01/s1", old)?
  let kept = [
    touch(fp"{home}/.claude/projects/-repo/new.jsonl", recent)?,
    touch(fp"{home}/.codex/sessions/2026/11/01/rollout-a.jsonl", old)?,
    touch(fp"{home}/.codex/sessions/2026/11/19/rollout-b.jsonl", recent)?,
    touch(fp"{home}/.pi/agent/sessions/--repo--/b.jsonl", recent)?,
    touch(fp"{home}/.claude/projects/-repo/memory/MEMORY.md", old)?,
    touch(fp"{home}/.codex/config.toml", old)?,
  ]
  let db = opencode(home)?
  let result = invoke(home, ["--json"])?
  xsh_test.same_int(result.err, result.code, 0)?
  let report = json.decode(result.out)?.require(Report)?
  var counts: Map[Int] = {}
  for row in report.harnesses { counts[row.harness] = row.removed }
  xsh_test.same_int("Claude removed", counts.get("claude")?, 2)?
  xsh_test.same_int("Pi removed", counts.get("pi")?, 1)?
  xsh_test.same_int("OpenCode removed", counts.get("opencode")?, 1)?
  xsh_test.expect(!("codex" in counts), "Codex must not have a removal count")?
  for location in expired + [old_dir, old_muse] {
    check_presence(location, false)?
  }
  for location in kept {
    check_presence(location, true)?
  }
  check_presence(fp"{home}/.codex/sessions/2026/11/01", true)?
  xsh_test.expect(fp"{home}/.codex/sessions".is_dir()?, "Codex sessions directory was removed")?
  with state = sqlite.open(db, mode: .ReadOnly)? {
    let sessions = state.query("SELECT id FROM session_v2")?.rows
    let messages = state.query("SELECT id FROM session_message")?.rows
    let expected_sessions: List[List[SqlCell]] = [["new"]]
    let expected_messages: List[List[SqlCell]] = [["m2"]]
    xsh_test.expect(sessions == expected_sessions, "expected only the new OpenCode session")?
    xsh_test.expect(messages == expected_messages, "expected only the new OpenCode message")?
  }
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let home = scratch.host_path()?
  match name {
    "removes-only-sessions-older-than-the-default-week-in-every-harness" => clean_old(home)
    "codex-history-and-credentials-are-preserved" => {
      let kept = [
        touch(fp"{home}/.codex/sessions/2026/11/01/rollout-a.jsonl", old, contents: "rollout")?,
        touch(fp"{home}/.codex/archived_sessions/2025/12/31/rollout-z.jsonl", old, contents: "archived")?,
        touch(fp"{home}/.codex/auth.json", old, contents: "{\"key\":\"fixture\"}")?,
        touch(fp"{home}/.codex/config.toml", old, contents: "config")?,
        touch(fp"{home}/.codex/history.jsonl", old, contents: "history")?,
      ]
      let pi_session = touch(fp"{home}/.pi/agent/sessions/--repo--/a.jsonl", old, contents: "pi")?
      let result = invoke(home, ["--json"])?
      xsh_test.same_int(result.err, result.code, 0)?
      let report = json.decode(result.out)?.require(Report)?
      for row in report.harnesses {
        xsh_test.expect(row.harness != "codex", "Codex must not be a cleanup harness")?
      }
      xsh_test.expect("codex" in report.not_covered, "Codex is missing from not_covered")?
      for location in kept {
        check_presence(location, true)?
        xsh_test.same(location.display(), location.read_text()?, if location.basename() == "auth.json" { "{\"key\":\"fixture\"}" } else if location.basename() == "config.toml" { "config" } else if location.basename() == "history.jsonl" { "history" } else if location.basename() == "rollout-z.jsonl" { "archived" } else { "rollout" })?
      }
      check_presence(pi_session, false)?
      let shown = invoke(home, [])?
      xsh_test.same_int(shown.err, shown.code, 0)?
      xsh_test.has("preserved codex note", shown.out, "codex (history and credentials under ~/.codex are preserved read-only)")?
      xsh_test.lacks("codex removed line", shown.out, "codex: removed")?
      Ok()
    }
    "muse-projections-age-out-with-their-sessions" => {
      let views = fp"{home}/.local/share/muse/sessions/.msp-view-g12"
      let _ = touch(fp"{views}/s1/journal-00000000.bin", old)?
      let expired = age_tree(fp"{views}/s1", old)?
      let kept = touch(fp"{views}/s2/journal-00000000.bin", recent)?
      let result = invoke(home, ["--json"])?
      xsh_test.same_int(result.err, result.code, 0)?
      check_presence(expired, false)?
      check_presence(kept, true)
    }
    "xfx-removes-only-expired-canonical-sessions" => xfx_case(name)
    "xfx-retains-active-lock-and-inflight-effects" => xfx_case(name)
    "xfx-retains-sessions-referenced-by-xd" => xfx_case(name)
    "xfx-retains-when-xd-cannot-be-verified" => xfx_case(name)
    "xfx-never-follows-symlinks" => xfx_case(name)
    "xfx-retains-when-xd-store-is-not-regular" => xfx_case(name)
    "xfx-retains-when-xd-store-is-unreadable" => xfx_case(name)
    "xfx-skips-non-session-directories" => xfx_case(name)
    "xfx-preserves-legacy-stores" => xfx_case(name)
    "a-session-directory-with-a-recent-file-is-kept" => {
      let session = fp"{home}/.local/share/muse/sessions/2026/11/01/s1"
      let old_file = touch(fp"{session}/old.jsonl", old)?
      let _ = touch(fp"{session}/session.jsonl", recent)?
      fs.set_times(session, atime_ns: old * 1000000, mtime_ns: old * 1000000)?
      let result = invoke(home, [])?
      xsh_test.same_int(result.err, result.code, 0)?
      check_presence(old_file, true)
    }
    "dry-run-reports-without-removing" => {
      let old_file = touch(fp"{home}/.pi/agent/sessions/--repo--/a.jsonl", old, contents: "abcd")?
      let db = opencode(home)?
      let result = invoke(home, ["--dry-run"])?
      xsh_test.same_int(result.err, result.code, 0)?
      xsh_test.has("Pi dry run", result.out, "pi: would remove 1 entries, 4 B")?
      xsh_test.has("OpenCode dry run", result.out, "opencode: would remove 1 sessions")?
      check_presence(old_file, true)?
      with state = sqlite.open(db, mode: .ReadOnly)? {
        let count = state.query("SELECT count(*) FROM session_v2")?.rows
        let expected: List[List[SqlCell]] = [[2]]
        xsh_test.expect(count == expected, "dry run changed the OpenCode session count")?
      }
      Ok()
    }
    "unqualified-copilot-state-is-preserved-and-reported" => {
      let kept = [
        touch(fp"{home}/.copilot/session-state/old/session.jsonl", old)?,
        touch(fp"{home}/.copilot/session-store.db", old)?,
        touch(fp"{home}/.copilot/settings.json", old)?,
      ]
      let result = invoke(home, ["--json"])?
      xsh_test.same_int(result.err, result.code, 0)?
      let report = json.decode(result.out)?.require(Report)?
      xsh_test.expect("copilot" in report.not_covered, "Copilot is missing from not_covered")?
      for location in kept {
        xsh_test.same(location.display(), location.read_text()?, "x")?
      }
      xsh_test.has("dry run", invoke(home, ["--dry-run"])?.out, "copilot")?
      let help = invoke(home, ["--help"])?.out
      xsh_test.has("help", help, "Copilot")?
      xsh_test.has("help", help, "Maintained by Joshua Li: https://github.com/joshuarli/usr\n")
    }
    "age-argument-moves-the-cutoff" => {
      let session = touch(fp"{home}/.pi/agent/sessions/--repo--/a.jsonl", recent)?
      let _ = invoke(home, ["14d"])?
      check_presence(session, true)?
      let _ = invoke(home, ["30m"])?
      check_presence(session, false)
    }
    "symlinked-entries-and-roots-are-never-followed" => {
      let outside = fp"{home}/outside"
      let target = touch(fp"{outside}/keep.jsonl", old)?
      let sessions = fp"{home}/.pi/agent/sessions/--repo--"
      sessions.mkdir(parents: true)?
      let entry = fp"{sessions}/link.jsonl"
      entry.symlink(to: target)?
      fp"{home}/.codex".mkdir()?
      fp"{home}/.codex/sessions".symlink(to: outside)?
      let result = invoke(home, [])?
      xsh_test.same_int(result.err, result.code, 0)?
      check_presence(target, true)?
      xsh_test.expect(entry.is_symlink()?, "session symlink was removed")
    }
    "hidden-entries-match-and-directory-sizes-add-up" => {
      let hidden = touch(fp"{home}/.claude/shell-snapshots/.hidden-snap", old, contents: "zzzz")?
      let nested = touch(fp"{home}/.claude/projects/-repo/0880a3d6-8239-4673-871b-11ec8a5e787c/a/b.jsonl", old, contents: "12345")?
      let _ = touch(fp"{home}/.claude/projects/-repo/0880a3d6-8239-4673-871b-11ec8a5e787c/c.txt", old, contents: "xx")?
      let tree = age_tree(fp"{home}/.claude/projects/-repo/0880a3d6-8239-4673-871b-11ec8a5e787c", old)?
      let dry = invoke(home, ["--dry-run"])?
      xsh_test.same_int(dry.err, dry.code, 0)?
      xsh_test.has("hidden file and tree", dry.out, "claude: would remove 2 entries, 11 B")?
      check_presence(hidden, true)?
      let real = invoke(home, [])?
      xsh_test.same_int(real.err, real.code, 0)?
      check_presence(hidden, false)?
      check_presence(nested, false)?
      check_presence(tree, false)
    }
    "before-and-the-last-audit-move-the-cutoff" => {
      let older = touch(fp"{home}/.pi/agent/sessions/--repo--/a.jsonl", old)?
      let newer = touch(fp"{home}/.pi/agent/sessions/--repo--/b.jsonl", recent)?
      let between = time.format((now - 86400000) * 1000000, "%Y-%m-%dT%H:%M:%SZ", true)?
      let after = time.format((now - 60000) * 1000000, "%Y-%m-%dT%H:%M:%SZ", true)?
      let before = invoke(home, ["--dry-run", "--json", "--before", between])?
      xsh_test.same_int(before.err, before.code, 0)?
      xsh_test.has("--before sets the cutoff", before.out, f"\"cutoff\": \"{between}\"")?
      let marker = fp"{home}/.local/state/audit-jstack/last-audit"
      marker.parent().mkdir(parents: true)?
      marker.write(f"{after}\n")?
      let dry = invoke(home, ["--dry-run", "--json"])?
      xsh_test.same_int(dry.err, dry.code, 0)?
      xsh_test.has("the last audit is the default cutoff", dry.out, f"\"cutoff\": \"{after}\"")?
      check_presence(older, true)?
      let aged = invoke(home, ["14d"])?
      xsh_test.same_int(aged.err, aged.code, 0)?
      check_presence(older, true)?
      let real = invoke(home, [f"--before={between}"])?
      xsh_test.same_int(real.err, real.code, 0)?
      check_presence(older, false)?
      check_presence(newer, true)?
      let _ = invoke(home, [])?
      check_presence(newer, false)?
      marker.write("yesterday\n")?
      let broken = invoke(home, ["--dry-run"])?
      xsh_test.same_int("a malformed last-audit file", broken.code, 2)?
      xsh_test.has("a malformed last-audit file", broken.err, "invalid time 'yesterday'")?
      for argv in [["--before", "2026-12-17"], ["--before", "2026-02-30T00:00:00Z"], ["--before", between, "7d"], ["--before"]] {
        let result = invoke(home, argv)?
        xsh_test.same_int(argv.join(" "), result.code, 2)?
      }
      Ok()
    }
    "invalid-age-is-a-usage-error" => {
      for value in ["0d", "7", "7y", "-1d"] {
        let result = invoke(home, [value])?
        xsh_test.same_int(value, result.code, 2)?
        xsh_test.has(value, result.err, "invalid age")?
      }
      Ok()
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "removes-only-sessions-older-than-the-default-week-in-every-harness", "codex-history-and-credentials-are-preserved", "muse-projections-age-out-with-their-sessions",
  "xfx-removes-only-expired-canonical-sessions", "xfx-retains-active-lock-and-inflight-effects",
  "xfx-retains-sessions-referenced-by-xd", "xfx-retains-when-xd-cannot-be-verified", "xfx-never-follows-symlinks",
  "xfx-retains-when-xd-store-is-not-regular", "xfx-retains-when-xd-store-is-unreadable", "xfx-skips-non-session-directories",
  "xfx-preserves-legacy-stores",
  "a-session-directory-with-a-recent-file-is-kept", "dry-run-reports-without-removing",
  "unqualified-copilot-state-is-preserved-and-reported", "age-argument-moves-the-cutoff",
  "symlinked-entries-and-roots-are-never-followed", "hidden-entries-match-and-directory-sizes-add-up", "before-and-the-last-audit-move-the-cutoff", "invalid-age-is-a-usage-error",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
