use xsh_test

type HarnessRow = {harness: Str, removed: Int}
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

proc invoke(home: Path, argv: List[Str]) -> Result[xsh_test.Run, Error] {
  let words = ["/usr/bin/env", "-i", f"HOME={home}", f"PATH={env.get_or("PATH", "")?}", f"SYNC_XSH_CACHE={cache}", script.display()]
  xsh_test.exec(words + argv, source)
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
    touch(fp"{home}/.codex/sessions/2026/11/01/rollout-a.jsonl", old)?,
    touch(fp"{home}/.pi/agent/sessions/--repo--/a.jsonl", old)?,
    touch(fp"{home}/.gemini/antigravity-cli/conversations/a.db", old)?,
  ]
  let _ = touch(fp"{home}/.claude/projects/-repo/{uuid}/subagents/a.jsonl", old)?
  let old_dir = age_tree(fp"{home}/.claude/projects/-repo/{uuid}", old)?
  let _ = touch(fp"{home}/.local/share/muse/sessions/2026/11/01/s1/session.jsonl", old)?
  let old_muse = age_tree(fp"{home}/.local/share/muse/sessions/2026/11/01/s1", old)?
  let kept = [
    touch(fp"{home}/.claude/projects/-repo/new.jsonl", recent)?,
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
  xsh_test.same_int("OpenCode removed", counts.get("opencode")?, 1)?
  for location in expired + [old_dir, old_muse] {
    check_presence(location, false)?
  }
  for location in kept {
    check_presence(location, true)?
  }
  check_presence(fp"{home}/.codex/sessions/2026/11/01", false)?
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
  "removes-only-sessions-older-than-the-default-week-in-every-harness", "muse-projections-age-out-with-their-sessions",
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
