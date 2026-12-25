##! Checks a lane the bridge did not admit, such as a harness-native subagent, against its scope.

use bridge_access
use lane_git

error ScopeError = Usage | Invalid

type Scope = {base: Str, writable: List[Str]}
type Report = {head: Str, branch: Str?, commits_since_base: Int, head_on_lane: Bool, drift: Str?, changed_paths: List[Str], out_of_scope_paths: List[Str], in_scope: Bool}

const USAGE = "usage: subagent-bridge scope-check CWD SCOPE_JSON_FILE [BRANCH]"
const NATIVE_ID = rx"^usrn_[a-f0-9-]{36}$"
const REVISION = rx"^[0-9a-f]{40}$"
const ASTRAL = rx"[\x{10000}-\x{10FFFF}]"
const TITLE_LIMIT = 100
const REPORT_ORDER = ["head", "branch", "commits_since_base", "head_on_lane", "drift", "changed_paths", "out_of_scope_paths", "in_scope"]
const LANE_ORDER = ["id", "kind", "cwd", "branch", "scope", "title", "registered_at", "last_scope_check"]

proc absolute(text: Str) -> Result[Path, Error] {
  Ok(path.absolute(fp"{text}")?.normalize())
}

proc read_file(location: Path) -> Result[Str, Error] {
  match location.read_bytes() {
    Ok(content) => Ok(content.decode_lossy())
    Err(failure) => Err(ScopeError.Invalid(match failure.errno ?? 0 {
      2 => f"ENOENT: no such file or directory, open '{location}'"
      13 => f"EACCES: permission denied, open '{location}'"
      20 => f"ENOTDIR: not a directory, open '{location}'"
      21 => "EISDIR: illegal operation on a directory, read"
      else => failure.message
    }))
  }
}

proc read_json(location: Path) -> Result[Any, Error] {
  let text = read_file(location)?
  Ok(json.decode(text) ?? { |failure| return Err(ScopeError.Invalid(f"{location}: {failure.message}")) })
}

pure scope_fields(value: Any) -> Result[Scope, Error] {
  let scope = value.require(Map[Any]) ?? { |_| return Err(ScopeError.Invalid("scope must be a JSON object")) }
  let base = (scope.get("base_revision") ?? null).require(Str) ?? ""
  return Err(ScopeError.Invalid("scope base_revision must be a full commit hash")) when !REVISION.matches(base)
  let writable = (scope.get("writable_paths") ?? null).require(List[Str]) ?? [""]
  return Err(ScopeError.Invalid("scope writable_paths must be an array of non-empty paths")) when "" in writable
  Ok(Scope(base:, writable:))
}

proc admitted_branch(cwd: Path, given: Str?) -> Result[Str?, Error] {
  if given == null { lane_git.current_branch(cwd) } else { Ok(given) }
}

proc check(cwd: Path, scope: Scope, branch: Str?) -> Result[Report, Error] {
  let lane = lane_git.lane_head(cwd, scope.base, admitted_branch(cwd, branch)?)?
  let changed_paths = lane_git.changes(cwd, scope.base)?
  let out_of_scope_paths = lane_git.outside(changed_paths, scope.writable)
  let head_on_lane = lane.drift == null
  Ok(Report(head: lane.head, branch: lane_git.current_branch(cwd)?, commits_since_base: lane.commits_since_base,
            head_on_lane:, drift: lane.drift, changed_paths:, out_of_scope_paths:,
            in_scope: head_on_lane and out_of_scope_paths == []))
}

proc print_report(report: Report) -> Result[Int, Error] {
  io.write_stdout(json.encode(report, field_order: REPORT_ORDER)? + "\n")?
  Ok(if report.in_scope { 0 } else { 1 })
}

# The bridge's running servers and campaign list read these records, so a reader must never see a partial one.
proc save_lane(directory: Path, id: Str, lane: Map[Any]) -> Result[Unit, Error] {
  with state = fs.open_root(directory)? {
    state.write_atomic(fp"{id}.json".require()?, json.encode(lane, field_order: LANE_ORDER)?,
                       mode: 0o600, replace: "regular_or_absent")
  }
}

proc writable_state_directory(cwd: Path) -> Result[Path, Error] {
  let directory = lane_git.state_directory(cwd)?
  let checkout = directory.parent().parent()
  let _ = lane_git.read(checkout, ["check-ignore", "-q", ".work/worker-bridge/state"])?
  with root = fs.open_root(checkout)? {
    root.mkdir(p".work/worker-bridge".require()?, mode: 0o700, parents: true)
  }?
  Ok(directory)
}

proc new_id() -> Result[Str, Error] {
  let raw = random.secure_bytes(16)?
  let octets = [raw.byte_at(index) ?? 0 for index in range(16)]
  let versioned = [if index == 6 { octets[index].bit_and(15).bit_or(64) } else if index == 8 { octets[index].bit_and(63).bit_or(128) } else { octets[index] }
                   for index in range(16)]
  let hex = bytes.from_ints(versioned)?.hex()
  Ok(f"usrn_{hex[0..8]}-{hex[8..12]}-{hex[12..16]}-{hex[16..20]}-{hex[20..32]}")
}

pure utf16_length(text: Str) -> Int {
  ASTRAL.replace(text, with: "xx").count_chars()
}

proc register(cwd: Path, scope: Any, title: Str, branch: Str?) -> Result[Int, Error] {
  let _ = scope_fields(scope)?
  return Err(ScopeError.Invalid("Invalid native lane title")) when title.trim() == "" or utf16_length(title) > TITLE_LIMIT
  let id = new_id()?
  let lane: Map[Any] = {
    id, kind: "native", cwd: cwd.display(), branch: admitted_branch(cwd, branch)?, scope, title,
    registered_at: time.format_ms(time.now(), "%Y-%m-%dT%H:%M:%S.%3NZ", utc: true)?, last_scope_check: null,
  }
  save_lane(writable_state_directory(cwd)?, id, lane)?
  print $id
  Ok(0)
}

proc check_registered(id: Str) -> Result[Int, Error] {
  return Err(ScopeError.Invalid("Invalid native lane ID")) when !NATIVE_ID.matches(id)
  let directory = lane_git.state_directory(fs.cwd()?)?
  let invalid = ScopeError.Invalid("Invalid native lane record")
  var lane = read_json(directory / f"{id}.json")?.require(Map[Any]) ?? { |_| return Err(invalid) }
  return Err(invalid) when (lane.get("id") ?? null) != id or (lane.get("kind") ?? null) != "native"
  let cwd = (lane.get("cwd") ?? null).require(Str) ?? { |_| return Err(invalid) }
  let branch = (lane.get("branch") ?? null).require(Str?) ?? { |_| return Err(invalid) }
  let report = check(fp"{cwd}", scope_fields(lane.get("scope") ?? null)?, branch)?
  lane["last_scope_check"] = report
  save_lane(directory, id, lane)?
  print_report(report)
}

proc run_command(argv: List[Str]) -> Result[Int, Error] {
  guard let source = module.path() else { return Err(ScopeError.Invalid("scope-check has no source checkout")) }
  bridge_access.require_configured(source.parent().parent().parent().parent())?
  return check_registered(argv[1]) when argv.len() == 2 and argv[0] == "--lane"
  let register_at = (range(argv.len()) |> where { |index| argv[index] == "--register" } |> first()) ?? argv.len()
  let registering = register_at < argv.len()
  let usage = ScopeError.Usage(if registering { f"{USAGE} --register TITLE" } else { USAGE })
  let words = argv[0..register_at]
  return Err(usage) when registering and (register_at + 2 != argv.len() or argv[register_at + 1] == "")
  return Err(usage) when words.len() not in [2, 3] or words[0] == "" or words[1] == ""
  let scope = read_json(absolute(words[1])?)?
  let cwd = absolute(words[0])?
  let branch = if words.len() == 3 { words[2] } else { null }
  return register(cwd, scope, argv[register_at + 1], branch) when registering
  print_report(check(cwd, scope_fields(scope)?, branch)?)
}

match run_command(args) {
  Ok(code) => exit code
  Err(failure) => {
    io.write_stderr(f"subagent-bridge: Error: {failure.message}\n")?
    exit 1
  }
}
