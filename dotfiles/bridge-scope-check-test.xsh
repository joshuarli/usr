use xsh_test

type Lane = {root: Path, base: Str, scope: Path}
type Report = {head: Str, branch: Str?, commits_since_base: Int, head_on_lane: Bool, drift: Str?, changed_paths: List[Str], out_of_scope_paths: List[Str], in_scope: Bool}
type Refusal = {marker: Map[Str], reason: Str}
type LaneRecord = {id: Str, kind: Str, cwd: Str, branch: Str?, title: Str, registered_at: Str, last_scope_check: Report?}

const CASES = [
  "reports-changed-and-out-of-scope-paths", "reports-lane-drift", "keeps-hostile-file-names-apart", "refuses-damaged-scopes",
  "refuses-wrong-arguments", "registers-a-private-lane-record", "campaign-list-shows-registered-lanes", "rechecks-a-record-written-by-the-typescript-command",
  "refuses-damaged-lane-records-and-leaves-them-alone", "refuses-a-state-directory-git-does-not-ignore",
  "concurrent-checks-never-expose-a-partial-record", "honours-native-parents-and-the-bridge-switch",
]
const RUNTIME = ["dotfiles/base/.local/bin", "bootstrap", "tools/policy", "tools/subagent-bridge/src"]
const RUNTIME_FILES = [
  "dotfiles/base/.local/bin/subagent-bridge", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "tools/policy/policy_data.xsh",
  "tools/policy/capabilities.xsh", "tools/policy/policy.generated.json", "harnesses.json",
]
const MARKERS = ["USR_NATIVE_PARENT", "USR_DEVIN_NATIVE", "DEVIN_SESSION_ID", "AI_AGENT", "USR_DELEGATION", "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"]
const ID = "usrn_01234567-89ab-4def-8123-456789012345"

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let checkout = fp"{temp}/checkout"
let bridge = f"{checkout}/dotfiles/base/.local/bin/subagent-bridge"

proc install_checkout() {
  for directory in RUNTIME { fp"{checkout}/{directory}".mkdir() }
  let modules = [f"tools/subagent-bridge/src/{entry.name}" for entry in fs.children(fp"{source}/tools/subagent-bridge/src")? if entry.kind == "file"]
  for name in RUNTIME_FILES + modules { fp"{source}/{name}".copy(to: fp"{checkout}/{name}") }
  set_bridge(true)
}

proc set_bridge(enabled: Bool) {
  let location = fp"{checkout}/harnesses.json"
  location.write(json.encode(json.set(json.read(location)?, ["subagent-bridge"], enabled)?)?)
}

proc bridge_run(argv: List[Str], dir: Path, overlay: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([bridge, @argv], dir, overlay:, drop: [name for name in MARKERS if name not in overlay])
}

proc scope_check(argv: List[Str], dir: Path, overlay: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  bridge_run(["scope-check", @argv], dir, overlay)
}

proc git(root: Path, argv: List[Str]) -> Result[Str, Error] {
  let ran = xsh_test.exec(["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", @argv], root, drop: MARKERS)?
  xsh_test.same_int(f"git {argv.join(" ")}: {ran.err}", ran.code, 0)?
  Ok(ran.out.trim())
}

proc write_scope(lane: Path, base: Str, writable: List[Str]) -> Result[Path, Error] {
  let location = fp"{lane}.scope.json"
  location.write(json.encode({base_revision: base, writable_paths: writable})?)
  Ok(location)
}

proc new_lane(name: Str) -> Result[Lane, Error] {
  let root = fp"{temp}/{name}"
  fp"{root}/src".mkdir()
  let _ = git(root, ["init", "-q", "-b", "lane"])?
  fp"{root}/.gitignore".write(".work/\n")
  fp"{root}/src/a".write("a\n")
  let _ = commit(root, "base")?
  let base = git(root, ["rev-parse", "HEAD"])?
  Ok(Lane(root:, base:, scope: write_scope(root, base, ["src"])?))
}

proc commit(root: Path, message: Str) -> Result[Str, Error] {
  let _ = git(root, ["add", "."])?
  git(root, ["commit", "-q", "-m", message])
}

proc report_of(ran: xsh_test.Run) -> Result[Report, Error] {
  xsh_test.same("stderr", ran.err, "")?
  let report = json.decode(ran.out)?.require(Report)?
  xsh_test.same_int("exit status", ran.code, if report.in_scope { 0 } else { 1 })?
  Ok(report)
}

proc check(lane: Lane, extra: List[Str] = []) -> Result[Report, Error] {
  report_of(scope_check([lane.root.display(), lane.scope.display(), @extra], temp)?)
}

proc same_paths(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  xsh_test.same(label, json.encode(got)?, json.encode(want)?)
}

proc refused(label: Str, ran: xsh_test.Run, reason: Str) -> Result[Unit, Error] {
  xsh_test.same_int(label, ran.code, 1)?
  xsh_test.same(f"{label} stdout", ran.out, "")?
  xsh_test.has(label, ran.err, f"subagent-bridge: Error: {reason}")
}

proc state_of(lane: Lane) -> Path {
  fp"{lane.root}/.work/worker-bridge"
}

proc register(lane: Lane, title: Str) -> Result[Str, Error] {
  let ran = scope_check([".", lane.scope.display(), "--register", title], lane.root)?
  xsh_test.same("stderr", ran.err, "")?
  xsh_test.expect(rx"^usrn_[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\n$".matches(ran.out), f"lane ID: {ran.out}")?
  Ok(ran.out.trim())
}

proc reports_changed_and_out_of_scope_paths() -> Result[Unit, Error] {
  let lane = new_lane("changed")?
  fp"{lane.root}/src/a".write("b\n")
  let _ = commit(lane.root, "in scope")?
  fp"{lane.root}/src/new".write("n\n")
  let inside = check(lane, ["lane"])?
  same_paths("changed", inside.changed_paths, ["src/a", "src/new"])?
  xsh_test.expect(inside.in_scope and inside.out_of_scope_paths == [], "in-scope edits were refused")?
  xsh_test.same_int("commits", inside.commits_since_base, 1)?
  xsh_test.same("branch", inside.branch ?? "", "lane")?
  fp"{lane.root}/README".write("outside\n")
  fp"{lane.root}/srcx".write("outside\n")
  let outside = check(lane, ["lane"])?
  same_paths("out of scope", outside.out_of_scope_paths, ["README", "srcx"])?
  xsh_test.expect(!outside.in_scope and outside.head_on_lane, "a path outside the scope passed")?
  fp"{lane.root}/README".remove()
  fp"{lane.root}/srcx".remove()
  fp"{lane.root}/src/a".remove()
  same_paths("deleted", check(lane)?.changed_paths, ["src/a", "src/new"])?
  let _ = write_scope(lane.root, lane.base, ["src/a", "src/new/"])?
  same_paths("directory entry does not own a file", check(lane)?.out_of_scope_paths, ["src/new"])
}

proc drifted(lane: Lane, extra: List[Str], reason: Str) -> Result[Unit, Error] {
  let report = check(lane, extra)?
  xsh_test.expect(!report.head_on_lane and !report.in_scope, f"no drift: {reason}")?
  xsh_test.same("drift", report.drift ?? "", reason)
}

proc reports_lane_drift() -> Result[Unit, Error] {
  let lane = new_lane("drift")?
  xsh_test.expect(check(lane, ["elsewhere"])?.head_on_lane, "HEAD at the base revision is never drift")?
  fp"{lane.root}/src/a".write("2\n")
  let _ = commit(lane.root, "work")?
  drifted(lane, [""], "no admitted branch; HEAD must equal base")?
  let _ = git(lane.root, ["switch", "-q", "-c", "elsewhere"])?
  drifted(lane, ["lane"], "current branch differs from admitted branch lane")?
  fp"{lane.root}/src/b".write("b\n")
  let _ = commit(lane.root, "side")?
  let _ = git(lane.root, ["switch", "-q", "lane"])?
  fp"{lane.root}/src/c".write("c\n")
  let _ = commit(lane.root, "main side")?
  let _ = git(lane.root, ["merge", "-q", "--no-edit", "elsewhere"])?
  drifted(lane, [], "merge commit since base")?
  let _ = git(lane.root, ["switch", "-q", "--detach"])?
  drifted(lane, [], "no admitted branch; HEAD must equal base")?
  xsh_test.expect(check(lane)?.branch == null, "a detached HEAD has no branch")?
  let _ = git(lane.root, ["switch", "-q", "--orphan", "unrelated"])?
  fp"{lane.root}/src".mkdir()
  fp"{lane.root}/src/z".write("z\n")
  let _ = commit(lane.root, "root")?
  drifted(lane, [], "base revision is not an ancestor of HEAD")
}

proc keeps_hostile_file_names_apart() -> Result[Unit, Error] {
  let lane = new_lane("hostile names")?
  let names = ["src/new\nline", "src/quote\"", "src/sp ace", "src/é", "tab\t", "Z"]
  for name in names { fp"{lane.root}/{name}".write("x") }
  let report = check(lane)?
  same_paths("changed", report.changed_paths, ["Z", "src/new\nline", "src/quote\"", "src/sp ace", "src/é", "tab\t"])?
  same_paths("out of scope", report.out_of_scope_paths, ["Z", "tab\t"])
}

proc refuses_damaged_scopes() -> Result[Unit, Error] {
  let lane = new_lane("scopes")?
  let revision = "scope base_revision must be a full commit hash"
  let writable = "scope writable_paths must be an array of non-empty paths"
  for item in [
    ["[]", "scope must be a JSON object"], ["null", "scope must be a JSON object"], ["{}", revision],
    ["{\"base_revision\":\"abc\",\"writable_paths\":[]}", revision], ["{\"base_revision\":5}", revision],
    [f"{{\"base_revision\":\"{lane.base}\\n\",\"writable_paths\":[]}}", revision],
    [f"{{\"base_revision\":\"{lane.base}\"}}", writable], [f"{{\"base_revision\":\"{lane.base}\",\"writable_paths\":\"src\"}}", writable],
    [f"{{\"base_revision\":\"{lane.base}\",\"writable_paths\":[\"src\",\"\"]}}", writable],
    [f"{{\"base_revision\":\"{lane.base}\",\"writable_paths\":[1]}}", writable],
    ["{", lane.scope.display()], ["", lane.scope.display()],
    [f"{{\"base_revision\":\"{lane.base}\",\"base_revision\":\"{lane.base}\",\"writable_paths\":[]}}", lane.scope.display()],
    [f"{{\"base_revision\":\"{"0".repeat(40)?}\",\"writable_paths\":[]}}", "Command failed: git -C "],
  ] {
    lane.scope.write(item[0])
    refused(item[0], scope_check([lane.root.display(), lane.scope.display()], temp)?, item[1])?
  }
  lane.scope.remove()
  refused("missing", scope_check([lane.root.display(), lane.scope.display()], temp)?, f"ENOENT: no such file or directory, open '{lane.scope}'")?
  refused("directory", scope_check([lane.root.display(), temp.display()], temp)?, "EISDIR: illegal operation on a directory, read")
}

proc refuses_wrong_arguments() -> Result[Unit, Error] {
  let lane = new_lane("arguments")?
  let root = lane.root.display()
  let scope = lane.scope.display()
  let usage = "usage: subagent-bridge scope-check CWD SCOPE_JSON_FILE [BRANCH]"
  for argv in [[], [root], ["", scope], [root, ""], [root, scope, "lane", "extra"], ["--lane"]] {
    let ran = scope_check(argv, temp)?
    refused(json.encode(argv)?, ran, usage + "\n")?
  }
  for argv in [[root, scope, "--register"], [root, scope, "--register", ""], [root, scope, "--register", "a", "b"], [root, "--register", "a"], [root, scope, "b", "c", "--register", "a"]] {
    refused(json.encode(argv)?, scope_check(argv, temp)?, usage + " --register TITLE\n")?
  }
  for title in ["   ", "x".repeat(101)?, "\u{1f600}".repeat(51)?] {
    refused("title", scope_check([root, scope, "--register", title], temp)?, "Invalid native lane title\n")?
  }
  for id in ["x", "usrn_../../../../etc/passwd", ID + "0"] {
    refused(id, scope_check(["--lane", id], lane.root)?, "Invalid native lane ID\n")?
  }
  refused("not a repository", scope_check([temp.display(), scope], temp, {GIT_CEILING_DIRECTORIES: temp.parent().display()})?, f"Command failed: git -C {temp} symbolic-ref --quiet --short HEAD\nfatal: not a git repository")?
  let help = bridge_run(["scope-check", "--help"], temp)?
  xsh_test.same_int(f"help: {help.err}", help.code, 0)?
  xsh_test.has("help", help.out, usage)
}

proc registers_a_private_lane_record() -> Result[Unit, Error] {
  let lane = new_lane("register")?
  let id = register(lane, "Native \u{1f600} task")?
  let location = fp"{state_of(lane)}/{id}.json"
  for {name, want} in [{name: location, want: 0o600}, {name: state_of(lane), want: 0o700}, {name: fp"{lane.root}/.work", want: 0o700}] {
    xsh_test.same_int(f"mode of {name}", fs.stat(name)?.mode.bit_and(0o777), want)?
  }
  let fresh = json.read(location)?.require(LaneRecord)?
  xsh_test.same("record", json.encode([fresh.id, fresh.kind, fresh.cwd, fresh.branch ?? "", fresh.title])?,
                json.encode([id, "native", lane.root.display(), "lane", "Native \u{1f600} task"])?)?
  xsh_test.expect(rx"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\.\d{3}Z$".matches(fresh.registered_at), fresh.registered_at)?
  xsh_test.expect(fresh.last_scope_check == null, "a new lane has no check")?
  fp"{lane.root}/out".write("x")
  let report = report_of(scope_check(["--lane", id], fp"{lane.root}/src")?)?
  same_paths("out of scope", report.out_of_scope_paths, ["out"])?
  let checked = json.read(location)?.require(LaneRecord)?
  xsh_test.expect(checked.last_scope_check == report, "the record does not hold the reported check")?
  xsh_test.same_int("mode after a check", fs.stat(location)?.mode.bit_and(0o777), 0o600)?
  same_paths("state directory", [entry.name for entry in fs.children(state_of(lane))?], [f"{id}.json"])
}

proc campaign_list_shows_registered_lanes() -> Result[Unit, Error] {
  let lane = new_lane("campaign")?
  let native: Map[Str] = {USR_DELEGATION: "native", XDG_STATE_HOME: f"{temp}/state"}
  let id = register(lane, "Listed task")?
  xsh_test.same("unchecked", bridge_run(["campaign", "list", "."], lane.root, native)?.out, f"{id} native {lane.root} Listed task scope=unchecked\n")?
  fp"{lane.root}/src/a".write("b")
  let _ = report_of(scope_check(["--lane", id], lane.root, native)?)?
  xsh_test.same("in scope", bridge_run(["campaign", "list", "."], lane.root, native)?.out, f"{id} native {lane.root} Listed task scope=in\n")?
  let listed = bridge_run(["campaign", "list", "--json", "."], lane.root, native)?
  let records = json.decode(listed.out)?.require(List[LaneRecord])?
  xsh_test.same_int("lanes", records.len(), 1)?
  xsh_test.expect(records[0] == json.read(fp"{state_of(lane)}/{id}.json")?.require(LaneRecord)?, "the listing differs from the record")
}

proc plant(lane: Lane, text: Str) -> Result[Path, Error] {
  let location = fp"{state_of(lane)}/{ID}.json"
  location.parent().mkdir()
  location.write(text, mode: 0o600)
  Ok(location)
}

pure old_record(lane: Lane, cwd: Str) -> Str {
  f"""{{"id":"{ID}","kind":"native","cwd":{cwd},"branch":"lane","scope":{{"writable_paths":["src"],"base_revision":"{lane.base}","note":{{"z":1,"a":[2.5]}}}},"title":"Old lane","registered_at":"2026-12-24T10:00:00.000Z","last_scope_check":null,"later_field":7}}"""
}

proc rechecks_a_record_written_by_the_typescript_command() -> Result[Unit, Error] {
  let lane = new_lane("old-record")?
  let before = old_record(lane, json.encode(lane.root.display())?)
  let location = plant(lane, before)?
  fp"{lane.root}/src/a".write("b")
  let report = report_of(scope_check(["--lane", ID], lane.root)?)?
  let after = json.read(location)?
  xsh_test.expect(json.get(after, ["last_scope_check"])?.require(Report)? == report, "the check was not recorded")?
  xsh_test.same("other fields", json.encode(json.set(after, ["last_scope_check"], null)?)?, json.encode(json.decode(before)?)?)?
  xsh_test.expect(location.read_text()?.starts_with(f"{{\"id\":\"{ID}\",\"kind\":\"native\""), "the leading fields moved")
}

proc refuses_damaged_lane_records_and_leaves_them_alone() -> Result[Unit, Error] {
  let lane = new_lane("damaged")?
  let whole = old_record(lane, json.encode(lane.root.display())?)
  let invalid = "Invalid native lane record"
  let absent = f"ENOENT: no such file or directory, open '{state_of(lane)}/{ID}.json'"
  refused("absent", scope_check(["--lane", ID], lane.root)?, absent)?
  for item in [
    [whole[0..60], f"{state_of(lane)}/{ID}.json: "], ["", f"{state_of(lane)}/{ID}.json: "], ["null", invalid], ["[]", invalid],
    [whole.replace(ID, with: "usrn_other"), invalid], [whole.replace("\"native\"", with: "\"worker\""), invalid],
    [old_record(lane, "5"), invalid], [whole.replace("\"branch\":\"lane\"", with: "\"branch\":5"), invalid],
    [whole.replace(lane.base, with: "abc"), "scope base_revision must be a full commit hash"], [old_record(lane, "\"/nonexistent\""), "Command failed: git -C /nonexistent"],
  ] {
    let location = plant(lane, item[0])?
    refused(item[0], scope_check(["--lane", ID], lane.root)?, item[1])?
    xsh_test.same("record", location.read_text()?, item[0])?
  }
  let target = fp"{temp}/elsewhere.json"
  target.write(whole)
  let link = fp"{state_of(lane)}/{ID}.json"
  link.remove()
  link.symlink(to: target)
  refused("symlink", scope_check(["--lane", ID], lane.root)?, "destination is a symlink")?
  xsh_test.same("symlink target", target.read_text()?, whole)
}

proc refuses_a_state_directory_git_does_not_ignore() -> Result[Unit, Error] {
  let lane = new_lane("unignored")?
  fp"{lane.root}/.gitignore".write("")
  refused("register", scope_check([".", lane.scope.display(), "--register", "t"], lane.root)?, f"Command failed: git -C {lane.root} check-ignore -q .work/worker-bridge/state")?
  xsh_test.expect(!fp"{lane.root}/.work".exists()?, "a refused registration created state")
}

proc concurrent_checks_never_expose_a_partial_record() -> Result[Unit, Error] {
  let lane = new_lane("concurrent")?
  let id = register(lane, "Contended")?
  let location = fp"{state_of(lane)}/{id}.json"
  for round in range(6) {
    fp"{lane.root}/src/a".write("x".repeat(round)?)
    let writers = [spawn process.command_argv(bridge, [bridge, "scope-check", "--lane", id], cwd: lane.root, stdout: p"/dev/null")? for _ in range(4)]
    var pending = writers
    while pending != [] {
      let _ = json.read(location)?.require(LaneRecord)?
      if let done = process.wait_timeout(pending, 1ms)? {
        xsh_test.same_int("writer", done.status.exit_code()?, 0)?
        pending = [child for child in pending if child.pid != done.pid]
      }
    }
  }
  same_paths("state directory", [entry.name for entry in fs.children(state_of(lane))?], [f"{id}.json"])
}

proc honours_native_parents_and_the_bridge_switch() -> Result[Unit, Error] {
  let lane = new_lane("access")?
  let argv = [lane.root.display(), lane.scope.display()]
  let devin = "Devin sessions cannot use subagent-bridge; use Devin native subagents in both free and Fusion modes\n"
  let cases: List[Refusal] = [
    {marker: {USR_NATIVE_PARENT: "opencode"}, reason: "OpenCode sessions cannot use subagent-bridge; use native subagents\n"},
    {marker: {USR_NATIVE_PARENT: "unknown-parent"}, reason: "Native-only sessions cannot use subagent-bridge; use native subagents\n"},
    {marker: {USR_NATIVE_PARENT: "devin"}, reason: devin}, {marker: {USR_DEVIN_NATIVE: "1"}, reason: devin},
    {marker: {DEVIN_SESSION_ID: "s"}, reason: devin}, {marker: {AI_AGENT: "devin_1_agent"}, reason: devin},
  ]
  for enabled in [true, false] {
    set_bridge(enabled)
    for item in cases { refused(item.reason, scope_check(argv, temp, item.marker)?, item.reason)? }
  }
  refused("disabled", scope_check([], temp)?, "subagent-bridge is disabled in harnesses.json; use the current harness's native subagents\n")?
  set_bridge(true)
  let unreadable = xsh_test.exec(["sh", "-c", "USR_NATIVE_PARENT=$(printf '\\377') exec \"$0\" scope-check \"$@\"", bridge, @argv], temp, drop: MARKERS)?
  refused("unreadable marker", unreadable, "Native-only sessions cannot use subagent-bridge")?
  let allowed: List[Map[Str]] = [{USR_DELEGATION: "native"}, {USR_DEVIN_NATIVE: "0"}, {USR_NATIVE_PARENT: ""}, {AI_AGENT: "codex_1_agent"}]
  for marker in allowed { let _ = report_of(scope_check(argv, temp, marker)?)? }
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "reports-changed-and-out-of-scope-paths" => reports_changed_and_out_of_scope_paths()
    "reports-lane-drift" => reports_lane_drift()
    "keeps-hostile-file-names-apart" => keeps_hostile_file_names_apart()
    "refuses-damaged-scopes" => refuses_damaged_scopes()
    "refuses-wrong-arguments" => refuses_wrong_arguments()
    "registers-a-private-lane-record" => registers_a_private_lane_record()
    "campaign-list-shows-registered-lanes" => campaign_list_shows_registered_lanes()
    "rechecks-a-record-written-by-the-typescript-command" => rechecks_a_record_written_by_the_typescript_command()
    "refuses-damaged-lane-records-and-leaves-them-alone" => refuses_damaged_lane_records_and_leaves_them_alone()
    "refuses-a-state-directory-git-does-not-ignore" => refuses_a_state_directory_git_does_not_ignore()
    "concurrent-checks-never-expose-a-partial-record" => concurrent_checks_never_expose_a_partial_record()
    "honours-native-parents-and-the-bridge-switch" => honours_native_parents_and_the_bridge_switch()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

install_checkout()?
let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
