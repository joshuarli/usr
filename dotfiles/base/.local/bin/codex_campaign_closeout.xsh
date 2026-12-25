use sync_json_text

error CloseoutError = Failed | Usage

type GitResult = {code: Int, out: Str, err: Str}
type Worktree = {location: Str, head: Str, branch: Str?}
type Receipt = {head: Str, branch: Str}
type Allowance = {head: Str, branch: Str?, reason: Str}
type State = {source: Any, lanes: List[Str], allowed: Map[Allowance], published: Map[Receipt]}
type Options = {verb: Str, paths: List[Str], reason: Str, as_json: Bool, help: Bool}

const NAME = "codex-campaign-closeout"
const MARKER = "codex-campaign-closeout.json"
const LOCK = ".codex-campaign-closeout.lock"
const DIRTY_ARGS = ["status", "--porcelain", "--untracked-files=all"]

proc git_run(root: Path, argv: List[Str], input: Str?, origin: Str?) -> Result[GitResult, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let temporary = scratch.host_path()?
  let output = fp"{temporary}/stdout"
  let errors = fp"{temporary}/stderr"
  var stdin = p"/dev/null"
  if input != null {
    stdin = fp"{temporary}/stdin"
    stdin.write(input)?
  }
  let words = ["git", "-C", root.display()] + argv
  let plan = if origin != null {
    process.command_argv("git", words, env: {GIT_TERMINAL_PROMPT: "0"}, stdin: stdin,
                         stdout: output, stderr: errors, timeout: 40s)
  } else {
    process.command_argv("git", words, stdin: stdin, stdout: output, stderr: errors)
  }
  let status = match process.run(plan) {
    Ok(value) => value
    Err(failure) => {
      if origin != null and failure is ProcessError.Timeout {
        return Err(CloseoutError.Failed(f"origin {origin} timed out; keep the lane"))
      }
      return Err(failure)
    }
  }
  let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
  Ok(GitResult(code: code, out: output.read_text()?, err: errors.read_text()?))
}

proc git_output(root: Path, argv: List[Str]) -> Result[Str, Error] {
  let result = git_run(root, argv, null, null)?
  let detail = result.err.trim()
  return Err(CloseoutError.Failed(if detail == "" { "git command failed" } else { detail })) when result.code != 0
  Ok(result.out)
}

proc origin_output(root: Path, operation: Str, argv: List[Str]) -> Result[Str, Error] {
  let result = git_run(root, argv, null, operation)?
  return Err(CloseoutError.Failed(f"origin {operation} failed (exit {result.code}); keep the lane")) when result.code != 0
  Ok(result.out)
}

pure strip_lf(text: Str) -> Str {
  var end = text.count_chars()
  while end > 0 and text[end - 1..end] == "\n" { end -= 1 }
  text[0..end]
}

proc repository_root(cwd: Path) -> Result[Path, Error] {
  Path(strip_lf(git_output(cwd, ["rev-parse", "--show-toplevel"])?)).resolve()
}

proc filesystem_root(cwd: Path) -> Result[Path?, Error] {
  let resolved = match cwd.resolve() {
    Ok(location) => location
    Err(_) => { return Ok(null) }
  }
  var candidate = if resolved.is_file()? { resolved.parent() } else { resolved }
  while true {
    return Ok(candidate) when fp"{candidate}/.git".exists()?
    return Ok(null) when candidate == candidate.parent()
    candidate = candidate.parent()
  }
  Ok(null)
}

proc resolve_path(location: Path, depth: Int = 0) -> Result[Path, Error] {
  return Ok(location.normalize()) when depth > 40 or location == location.parent()
  match location.resolve() {
    Ok(found) => { return Ok(found) }
    Err(_) => {}
  }
  if location.is_symlink() ?? false {
    let target = location.readlink()?
    return resolve_path(if target.starts_with(p"/") { target } else { fp"{location.parent()}/{target}" }, depth + 1)
  }
  let parent = resolve_path(location.parent(), depth + 1)?
  Ok(fp"{parent}/{location.basename()}".normalize())
}

proc canonical(location: Str) -> Result[Str, Error] {
  let value = Path(location)
  let absolute = if value.starts_with(p"/") { value } else { fp"{p".".resolve()?}/{value}" }
  let resolved = resolve_path(absolute)?
  Ok(resolved.display())
}

proc listed_worktrees(root: Path) -> Result[List[Worktree], Error] {
  let raw = git_output(root, ["worktree", "list", "--porcelain", "-z"])?
  var trees: List[Worktree] = []
  var current: Worktree? = null
  for field in raw.split("\u{0}") {
    if field.starts_with("worktree ") or field == "" {
      if let tree = current { trees = trees.push(tree) }
      current = if field == "" { null } else { Worktree(location: canonical(field[9..])?, head: "", branch: null) }
    } else if let tree = current {
      if field.starts_with("HEAD ") { current = {...tree, head: field[5..]} }
      if field.starts_with("branch ") { current = {...tree, branch: field[7..]} }
    }
  }
  if let tree = current { trees = trees.push(tree) }
  return Err(CloseoutError.Failed("git returned no registered worktrees")) when trees.len() == 0 or [tree for tree in trees if tree.head == ""].len() > 0
  Ok(trees)
}

pure marker(root: Path) -> Path { fp"{root}/.work/{MARKER}" }

proc work_directory(root: Path) -> Result[Path, Error] {
  let directory = fp"{root}/.work"
  return Err(CloseoutError.Failed(f"{directory} must not be a symlink")) when directory.is_symlink() ?? false
  Ok(directory)
}

proc lexists(location: Path) -> Result[Bool, Error] {
  match fs.stat(location, follow_symlinks: false) {
    Ok(_) => Ok(true)
    Err(failure) => {
      if failure.errno == 2 or failure.errno == 20 { Ok(false) } else { Err(failure) }
    }
  }
}

proc state_exists(root: Path) -> Result[Bool, Error] {
  let directory = work_directory(root)?
  let location = fp"{directory}/{MARKER}"
  return Ok(false) when !lexists(location)?
  return Err(CloseoutError.Failed(f"{location} must be a regular file")) when !location.is_file()?
  Ok(true)
}

proc read_marker(location: Path) -> Result[Any, Error] {
  let text = location.read_text().context(f"cannot read {location}")?
  match json.decode(text) {
    Ok(value) => Ok(value)
    Err(failure) => Err(CloseoutError.Failed(f"cannot read {location}: {sync_json_text.python_error(text) ?? failure.message}"))
  }
}

proc valid_head(head: Str) -> Result[Bool, Error] {
  Ok(regex.compile("^([0-9a-f]{40}|[0-9a-f]{64})$")?.matches(head))
}

proc load_state(root: Path) -> Result[State, Error] {
  return Err(CloseoutError.Failed("campaign closeout has not been started")) when !state_exists(root)?
  let location = marker(root)
  var raw = read_marker(location)?
  let schema = json.get(raw, ["schema"], null)
  if schema == 1 {
    return Err(CloseoutError.Failed("The campaign closeout marker predates explicit lane ownership. Review its retained lanes, " +
      f"run {NAME} cancel, then begin again with --path for each owned lane."))
  }
  return Err(CloseoutError.Failed(f"{location} has an unsupported format")) when schema != 2
  let integration = json.get(raw, ["integration_root"], null).require(Str).context(f"{location} has an invalid integration root")?
  return Err(CloseoutError.Failed(f"{location} has an invalid integration root")) when "\u{0}" in integration
  return Err(CloseoutError.Failed(f"{location} belongs to a different integration worktree")) when canonical(integration)? != root.display()
  let lanes = json.get(raw, ["lanes"], null).require(List[Str]).context(f"{location} has invalid campaign lanes")?
  for lane in lanes {
    if "\u{0}" in lane or !lane.starts_with("/") or Path(lane).normalize().display() != lane or lane == root.display() {
      return Err(CloseoutError.Failed(f"{location} has invalid campaign lanes"))
    }
  }
  return Err(CloseoutError.Failed(f"{location} has duplicate campaign lanes")) when lanes.len() != lanes.to_set().len()

  let allowed = json.get(raw, ["allowed"], null).require(Map[Any]).context(f"{location} has invalid allowed worktrees")?
  var allowances: Map[Allowance] = {}
  for lane in allowed.keys() {
    let value = allowed.get(lane)?.require(Allowance).context(f"{location} has an invalid allowed worktree entry")?
    if lane not in lanes or value.head == "" or value.reason.trim() == "" {
      return Err(CloseoutError.Failed(f"{location} has an invalid allowed worktree entry"))
    }
    allowances = allowances.set(lane, value)
  }
  if json.get(raw, ["published"]) is Err(_) { raw = json.set(raw, ["published"], {})? }
  let published = json.get(raw, ["published"])?.require(Map[Any]).context(f"{location} has invalid publication receipts")?
  var receipts: Map[Receipt] = {}
  for lane in published.keys() {
    let value = published.get(lane)?.require(Receipt).context(f"{location} has an invalid publication receipt")?
    if lane not in lanes or !valid_head(value.head)? or !value.branch.starts_with("refs/heads/") {
      return Err(CloseoutError.Failed(f"{location} has an invalid publication receipt"))
    }
    receipts = receipts.set(lane, value)
  }
  Ok(State(source: raw, lanes: lanes, allowed: allowances, published: receipts))
}

proc create_private_file(location: Path, contents: Str) -> Result[Unit, Error] {
  let stage = fs.temp_sibling(location)?
  defer { stage.remove()? }
  stage.write(contents, mode: 0o600)?
  stage.rename(to: location, overwrite: false)
}

proc save_state(root: Path, state: Any, create: Bool = false) -> Result[Unit, Error] {
  let directory = work_directory(root)?
  return Err(CloseoutError.Failed(f"{directory} must be a real directory")) when !(directory.is_dir() ?? false)
  let location = marker(root)
  let exists = state_exists(root)?
  return Err(CloseoutError.Failed(f"{location} already exists")) when create and exists
  return Err(CloseoutError.Failed("campaign closeout has not been started")) when !create and !exists
  let encoded = sync_json_text.render_flat(sync_json_text.tokens(json.encode(state)?)?, true)? + "\n"
  if create { return create_private_file(location, encoded) }
  with opened = fs.open_root(directory)? {
    opened.write_atomic(p"codex-campaign-closeout.json".require(RelPath)?, bytes.from_text(encoded), mode: 0o600,
                        replace: "regular_or_absent")?
  }
  Ok()
}

proc ensure_work_directory(root: Path) -> Result[Unit, Error] {
  let directory = work_directory(root)?
  let ignored = git_run(root, ["check-ignore", "--verbose", "-z", "--stdin"], ".work/\u{0}", null)?
  return Err(CloseoutError.Failed(".work must be ignored before campaign closeout starts")) when ignored.code != 0
  let fields = ignored.out.split("\u{0}")
  return Err(CloseoutError.Failed("git returned an invalid .work ignore rule")) when fields.len() < 5 or fields[3] != ".work/"
  let found = if fields[0].starts_with("/") { Path(fields[0]) } else { fp"{root}/{fields[0]}" }
  let expected = Path(strip_lf(git_output(root, ["rev-parse", "--path-format=absolute", "--git-path", "info/exclude"])?))
  let created = if !directory.exists()? {
    let opened = fs.open_root(root)?
    match opened.mkdir(p".work".require(RelPath)?, mode: 0o700) {
      Ok(_) => true
      Err(failure) => {
        return Err(failure) when failure.errno != 17
        false
      }
    }
  } else { false }
  return Err(CloseoutError.Failed(f"{directory} must be a directory")) when !directory.is_dir()?
  errdefer { if created { directory.remove_dir()? } }
  if resolve_path(found)? != resolve_path(expected)? {
    let local = git_run(root, ["ls-files", "--others", "--ignored", "--directory", "-z",
      "--exclude-from", expected.display(), "--", ".work/"], null, null)?
    if local.code != 0 or local.out != ".work/\u{0}" {
      return Err(CloseoutError.Failed(".work must be ignored through .git/info/exclude"))
    }
  }
  Ok()
}

proc state_lock(root: Path) -> Result[FsLock, Error] {
  let location = fp"{work_directory(root)?}/{LOCK}"
  if !lexists(location)? {
    match create_private_file(location, "") {
      Ok(_) => {}
      Err(failure) => { return Err(failure) when failure.errno != 17 }
    }
  }
  return Err(CloseoutError.Failed("campaign closeout lock must be a regular file")) when !location.is_file()?
  fs.lock(location)
}

pure scope(lanes: List[Str]) -> Str {
  if lanes.len() == 0 { "no lanes tracked" } else { f"tracking {lanes.len()} lane(s)" }
}

proc begin(root: Path, paths: List[Str]) -> Result[Int, Error] {
  ensure_work_directory(root)?
  with held = state_lock(root)? {
    let lanes = [canonical(location)? for location in paths].to_set().to_list()
    if state_exists(root)? {
      let current = load_state(root)?
      return Err(CloseoutError.Failed("Campaign closeout already has a different lane list. Cancel it before changing its scope.")) when paths.len() > 0 and current.lanes != lanes
      print f"Campaign closeout is already active in {root} ({scope(current.lanes)})"
      return Ok(0)
    }
    if lanes.len() > 0 {
      let worktrees = listed_worktrees(root)?
      let registered = [tree.location for tree in worktrees].to_set()
      for lane in lanes {
        return Err(CloseoutError.Failed(f"{lane} is not a registered worktree of this repository")) when lane not in registered
        if lane == root.display() or lane == worktrees[0].location {
          return Err(CloseoutError.Failed(f"{lane} is a primary or integration checkout, not a campaign lane"))
        }
      }
    }
    save_state(root, {schema: 2, integration_root: root.display(), lanes: lanes, allowed: {}, published: {}}, create: true)?
    print f"Campaign closeout is active in {root} ({scope(lanes)})"
  }
  Ok(0)
}

pure find_tree(trees: List[Worktree], lane: Str) -> Worktree? {
  for tree in trees {
    return tree when tree.location == lane
  }
  null
}

pure beneath_work(main: Str, lane: Str) -> Bool {
  lane.starts_with(main + "/.work/")
}

proc dirty(tree: Worktree) -> Result[Bool, Error] {
  Ok(git_output(Path(tree.location), DIRTY_ARGS)? != "")
}

proc publish(root: Path, location: Str) -> Result[Int, Error] {
  with held = state_lock(root)? {
    let state = load_state(root)?
    let lane = canonical(location)?
    return Err(CloseoutError.Failed(f"{location} was not named when campaign closeout began")) when lane not in state.lanes
    let trees = listed_worktrees(root)?
    let tree = find_tree(trees, lane)
    if tree == null or !beneath_work(trees[0].location, lane) {
      return Err(CloseoutError.Failed(f"{location} must be an owned, registered worktree under .work"))
    }
    let branch = tree.branch ?? ""
    let head = tree.head
    if !branch.starts_with("refs/heads/") or !valid_head(head)? {
      return Err(CloseoutError.Failed(f"{location} has no publishable named branch and commit"))
    }
    if dirty(tree)? {
      return Err(CloseoutError.Failed(f"{location} has uncommitted or untracked files; review and commit scoped work first"))
    }
    let fetch = origin_output(root, "fetch URL lookup", ["remote", "get-url", "--all", "origin"])?.lines()
    let push = origin_output(root, "push URL lookup", ["remote", "get-url", "--push", "--all", "origin"])?.lines()
    return Err(CloseoutError.Failed("origin must have one identical fetch and push destination")) when push.len() != 1 or fetch != push
    let remote = origin_output(root, "HEAD lookup", ["ls-remote", "--symref", "origin", "HEAD"])?
    let defaults = [line.split("\t")[0][5..] for line in remote.lines() if line.starts_with("ref: ") and line.ends_with("\tHEAD")]
    return Err(CloseoutError.Failed("refusing to publish to an unknown or default origin branch")) when defaults.len() != 1 or branch in defaults
    let _ = origin_output(root, "push", ["-c", "remote.origin.mirror=false", "push", "--no-follow-tags",
      "--recurse-submodules=no", "origin", f"{head}:{branch}"])?
    let observed = origin_output(root, "verification", ["ls-remote", "--refs", "origin", branch])?
    if observed.lines() != [f"{head}\t{branch}"] {
      return Err(CloseoutError.Failed("origin did not report the exact published commit; keep the lane"))
    }
    let current = find_tree(listed_worktrees(root)?, lane)
    if current == null or current.branch != branch or current.head != head or dirty(tree)? {
      return Err(CloseoutError.Failed("lane changed during publication; stop it and publish its final clean commit"))
    }
    save_state(root, json.set(state.source, ["published", lane], Receipt(branch: branch, head: head))?)?
    print f"Published origin {branch} {head}"
  }
  Ok(0)
}

proc receipt_at(state: State, lane: Str) -> Receipt? {
  match state.published.get(lane) {
    Ok(receipt) => receipt
    Err(_) => null
  }
}

pure matches_receipt(receipt: Receipt?, tree: Worktree) -> Bool {
  receipt != null and receipt.head == tree.head and receipt.branch == tree.branch
}

proc allow(root: Path, location: Str, raw_reason: Str) -> Result[Int, Error] {
  with held = state_lock(root)? {
    let reason = raw_reason.trim()
    return Err(CloseoutError.Failed("an allow reason is required")) when reason == ""
    let state = load_state(root)?
    let lane = canonical(location)?
    return Err(CloseoutError.Failed(f"{location} was not named when campaign closeout began")) when lane not in state.lanes
    let trees = listed_worktrees(root)?
    let tree = find_tree(trees, lane)
    return Err(CloseoutError.Failed(f"{location} is not a registered worktree")) when tree == null
    let main = trees[0].location
    return Err(CloseoutError.Failed(f"{location} must be under {main}/.work")) when !beneath_work(main, lane)
    return Err(CloseoutError.Failed(f"{location} has uncommitted or untracked files")) when dirty(tree)?
    if !matches_receipt(receipt_at(state, lane), tree) {
      return Err(CloseoutError.Failed(f"{location} is not published at its current HEAD; run publish first"))
    }
    save_state(root, json.set(state.source, ["allowed", lane], Allowance(branch: tree.branch, head: tree.head, reason: reason))?)?
    print f"Recorded retained worktree {location}"
  }
  Ok(0)
}

proc cancel(root: Path) -> Result[Int, Error] {
  let directory = work_directory(root)?
  if directory.is_dir() ?? false {
    with held = state_lock(root)? {
      if state_exists(root)? {
        marker(root).unlink()?
        print "Campaign closeout is cancelled"
        return Ok(0)
      }
    }
  }
  print "Campaign closeout is not active"
  Ok(0)
}

pure repr(location: Str) -> Str {
  let quote = if "'" in location and "\"" not in location { "\"" } else { "'" }
  let escaped = location.replace("\\", with: "\\\\").replace("\n", with: "\\n").replace("\r", with: "\\r").replace("\t", with: "\\t")
  quote + escaped.replace(quote, with: "\\" + quote) + quote
}

proc retired_problem(root: Path, lane: Str, published: Receipt?) -> Result[Str, Error] {
  return Ok("path still exists without a Git registration") when lexists(Path(lane))?
  return Ok("retired without verified publication") when published == null
  let branch = published.branch
  let expected = f"{branch} {published.head}"
  let found = git_output(root, ["for-each-ref", "--format=%(refname) %(objectname)", branch])?
  for line in found.lines() {
    return Ok("branch changed after publication") when line.starts_with(branch + " ") and line != expected
  }
  Ok("")
}

proc lane_problem(root: Path, state: State, tree: Worktree?, lane: Str) -> Result[Str, Error] {
  let publication = receipt_at(state, lane)
  return retired_problem(root, lane, publication) when tree == null
  let retained = if lane in state.allowed { state.allowed.get(lane)? } else { null }
  return Ok("still registered") when retained == null
  return Ok("retained HEAD or branch changed") when retained.head != tree.head or retained.branch != tree.branch
  return Ok("retained checkout has uncommitted or untracked files") when dirty(tree)?
  return Ok("retained commit is not published") when !matches_receipt(publication, tree)
  Ok("")
}

proc remaining_lanes(root: Path, state: State) -> Result[List[Str], Error] {
  return Ok([]) when state.lanes.len() == 0
  let trees = listed_worktrees(root)?
  var remaining: List[Str] = []
  for lane in state.lanes {
    let problem = lane_problem(root, state, find_tree(trees, lane), lane)?
    if problem != "" { remaining = remaining.push(f"{repr(lane)} ({problem})") }
  }
  Ok(remaining)
}

proc json_text(value: Any) -> Result[Str, Error] {
  sync_json_text.render_flat(sync_json_text.tokens(json.encode(value)?)?, true)
}

proc check(root: Path, as_json: Bool) -> Result[Int, Error] {
  if !state_exists(root)? {
    print (if as_json { "{\"schema\": 1, \"active\": false, \"clean\": true, \"remaining\": []}" } else { "Campaign closeout is not active" })
    return Ok(0)
  }
  with held = state_lock(root)? {
    let state = load_state(root)?
    let remaining = remaining_lanes(root, state)?
    let count = state.lanes.len()
    if as_json {
      let clean = if remaining.len() == 0 { "true" } else { "false" }
      let entries = json_text(remaining)?
      print ("{\"schema\": 1, \"active\": true, \"clean\": " + clean + f", \"lanes\": {count}, \"remaining\": {entries}" + "}")
    } else if remaining.len() > 0 {
      print "Campaign closeout is unresolved:"
      for item in remaining { print f"- {item}" }
    } else {
      print f"Campaign closeout is clean ({count} lane(s) accounted for)"
    }
    return Ok(if remaining.len() == 0 { 0 } else { 1 })
  }
}

type HookInput = {cwd: Str, active: Bool, problem: Str}

proc hook_input() -> HookInput {
  let text = match io.stdin_text() {
    Ok(value) => value
    Err(failure) => { return HookInput(cwd: ".", active: false, problem: f"cannot read the Stop hook event: {failure.message}") }
  }
  let event = match json.decode(text) {
    Ok(value) => value
    Err(failure) => {
      let problem = sync_json_text.python_error(text) ?? failure.message
      return HookInput(cwd: ".", active: false, problem: f"cannot read the Stop hook event: {problem}")
    }
  }
  if event.require(Map[Any]) is Err(_) { return HookInput(cwd: ".", active: false, problem: "the Stop hook event is not an object") }
  let active = json.get(event, ["stop_hook_active"], null) == true
  let cwd = json.get(event, ["cwd"], "").require(Str) ?? ""
  if cwd == "" { return HookInput(cwd: ".", active: active, problem: "the Stop hook event has no working directory") }
  HookInput(cwd: cwd, active: active, problem: "")
}

proc report_stop(reason: Str, active: Bool) -> Result[Unit, Error] {
  if active {
    print (json_text({systemMessage: "Campaign closeout remains active. " + reason})?)
  } else {
    print (json_text({decision: "block", reason: reason})?)
  }
  Ok()
}

proc inspect_hook(root: Path, input: HookInput, lookup_error: Str) -> Result[Str, Error] {
  let directory = fp"{root}/.work"
  if directory.is_symlink() ?? false {
    return Ok(if lexists(marker(root))? {
      "Campaign closeout marker is under a symlinked .work directory. Restore .work as a real directory."
    } else { "" })
  }
  return Ok("") when !(directory.is_dir() ?? false) or !state_exists(root)?
  if lookup_error != "" {
    return Err(CloseoutError.Failed(f"cannot resolve the repository root: {lookup_error}"))
  }
  with held = state_lock(root)? {
    return Ok("") when !state_exists(root)?
    return Err(CloseoutError.Failed(input.problem)) when input.problem != ""
    let remaining = remaining_lanes(root, load_state(root)?)?
    if remaining.len() > 0 {
      let display = [f"- {item}" for item in remaining].join(separator: "\n")
      return Ok("Review the recorded campaign lanes below. Confirm ownership and that a lane has stopped " +
        f"before running {NAME} publish --path <path> and retiring it. If a clean lane must stay, name it in " +
        f"the campaign handoff and run {NAME} allow --path <path> --reason <reason>. " +
        f"Unaccounted campaign lanes:\n{display}")
    }
    marker(root).unlink()?
  }
  Ok("")
}

proc fallback_hook(input: HookInput, detail: Str) -> Result[Str, Error] {
  if "\u{0}" not in input.cwd {
    let event_root = filesystem_root(Path(input.cwd))?
    if event_root != null { return inspect_hook(event_root, input, detail) }
  }
  let local_root = filesystem_root(p".")?
  return Ok("") when local_root == null
  inspect_hook(local_root, input, detail)
}

proc inspect_event(input: HookInput) -> Result[Str, Error] {
  if "\u{0}" in input.cwd { return fallback_hook(input, "embedded null byte") }
  match repository_root(Path(input.cwd)) {
    Ok(root) => inspect_hook(root, input, "")
    Err(failure) => fallback_hook(input, failure.message)
  }
}

proc hook() -> Result[Int, Error] {
  let input = hook_input()
  let reason = match inspect_event(input) {
    Ok(detail) => detail
    Err(failure) => f"Campaign closeout check failed: {failure.message}"
  }
  if reason != "" { report_stop(reason, input.active)? }
  Ok(0)
}

type OptionSpec = {flag: Str, value_name: Str, description: Str, required: Bool, repeated: Bool}
type CommandSpec = {verb: Str, summary: Str, description: Str, options: List[OptionSpec], example_args: Str}

const COMMANDS = [
  CommandSpec(verb: "begin", summary: "start closeout tracking",
    description: "Start closeout tracking for the named campaign lanes in the current\nrepository.",
    options: [OptionSpec(flag: "--path", value_name: "PATH", description: "registered campaign lane to track, repeat for each lane",
                         required: false, repeated: true)],
    example_args: " --path .work/wt/first --path .work/wt/second"),
  CommandSpec(verb: "publish", summary: "push and verify an owned lane",
    description: "Push only the clean named lane branch to origin without force and verify the\nremote commit.",
    options: [OptionSpec(flag: "--path", value_name: "PATH", description: "registered campaign lane to publish",
                         required: true, repeated: false)],
    example_args: " --path .work/wt/first"),
  CommandSpec(verb: "allow", summary: "record a retained worktree",
    description: "Allow a registered campaign lane under the primary checkout's .work to remain\nafter closeout.",
    options: [OptionSpec(flag: "--path", value_name: "PATH", description: "path to the retained worktree (required)",
                         required: true, repeated: false),
              OptionSpec(flag: "--reason", value_name: "REASON", description: "reason for retaining the worktree (required)",
                         required: true, repeated: false)],
    example_args: " --path .work/wt/first --reason 'retained for review'"),
  CommandSpec(verb: "cancel", summary: "cancel closeout tracking",
    description: "Cancel closeout tracking for the current repository.", options: [], example_args: ""),
  CommandSpec(verb: "check", summary: "check closeout state",
    description: "Report whether every tracked lane is retired or explicitly retained. Exits 0\nwhen clean or inactive, 1 when lanes remain, 2 on a check error.",
    options: [OptionSpec(flag: "--json", value_name: "", description: "print one JSON result",
                         required: false, repeated: false)],
    example_args: " --json"),
  CommandSpec(verb: "hook", summary: "check closeout at agent stop",
    description: "Check closeout state as a stop hook, reading hook input from stdin.", options: [], example_args: ""),
]

const FOOTER = """Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"""

pure command_spec(verb: Str) -> CommandSpec? {
  for spec in COMMANDS {
    return spec when spec.verb == verb
  }
  null
}

pure padded(text: Str, width: Int) -> Str {
  let spaces = "                    "
  text + spaces[0..width - text.count_chars()]
}

pure option_label(spec: OptionSpec) -> Str {
  if spec.value_name == "" { spec.flag } else { spec.flag + " " + spec.value_name }
}

pure usage(spec: CommandSpec?) -> Str {
  return f"usage: {NAME} [-h] COMMAND ..." when spec == null
  var heading = f"usage: {NAME} {spec.verb} [-h]"
  for option in spec.options {
    let label = option_label(option)
    heading += if option.required { " " + label } else { f" [{label}]" }
  }
  heading
}

pure command_help(spec: CommandSpec, standalone: Bool) -> Str {
  var body = usage(spec) + "\n\n" + spec.description
  var width = if standalone { 10 } else { 0 }
  for option in spec.options {
    let length = option_label(option).count_chars()
    if length > width { width = length }
  }
  if standalone {
    body += "\n\noptions:\n  " + padded("-h, --help", width) + "  show this help message and exit"
  } else if spec.options.len() > 0 {
    body += "\n"
  }
  for option in spec.options {
    let indent = if standalone { "  " } else { "" }
    body += "\n" + indent + padded(option_label(option), width) + "  " + option.description
  }
  if standalone and spec.verb != "publish" { body += f"\n\nSee {NAME} -h for all commands." }
  body
}

pure help_text(verb: Str) -> Str {
  let spec = command_spec(verb)
  return command_help(spec, true) when spec != null
  var body = usage(null) + "\n\nManage campaign closeout state and its stop hook.\n\npositional arguments:\n  COMMAND"
  for entry in COMMANDS { body += "\n    " + padded(entry.verb, 10) + entry.summary }
  body += "\n\noptions:\n  -h, --help  show this help message and exit\n  --version   print the name and version"
  for entry in COMMANDS { body += "\n\n" + command_help(entry, false) }
  body += "\n\nExamples:"
  let examples = [entry for entry in COMMANDS if entry.example_args != ""] +
                 [entry for entry in COMMANDS if entry.example_args == ""]
  for entry in examples { body += f"\n  {NAME} {entry.verb}{entry.example_args}" }
  body + "\n\n" + FOOTER
}

proc parse(argv: List[Str]) -> Result[Options, Error] {
  let verb = if argv.len() > 0 { argv[0] } else { "" }
  var options = Options(verb: verb, paths: [], reason: "", as_json: false, help: false)
  if verb in ["", "-h", "--help"] { return Ok({...options, verb: "", help: true}) }
  let spec = command_spec(verb)
  if spec == null {
    let names = [repr(entry.verb) for entry in COMMANDS].join(separator: ", ")
    return Err(CloseoutError.Usage(f"argument COMMAND: invalid choice: {repr(verb)} (choose from {names})"))
  }
  var seen: Set[Str] = set.empty()
  var index = 1
  let flags = ["--help"] + [option.flag for option in spec.options]
  while index < argv.len() {
    let argument = argv[index]
    index += 1
    let flag = argument.split("=")[0]
    let assigned = argument.count_chars() > flag.count_chars()
    let matches = [candidate for candidate in flags if flag.starts_with("--") and flag != "--" and candidate.starts_with(flag)]
    let option = if matches.len() == 1 { matches[0] } else { flag }
    if option in ["-h", "--help"] or (option == "--json" and option in flags) {
      return Err(CloseoutError.Usage(f"argument {option}: ignored explicit argument {repr(argument[flag.count_chars() + 1..])}")) when assigned
      if option != "--json" { return Ok({...options, help: true}) }
      options = {...options, as_json: true}
    } else if option in flags and option in ["--path", "--reason"] {
      var value = ""
      if assigned {
        value = argument[flag.count_chars() + 1..]
      } else {
        let missing = index == argv.len() or (argv[index].starts_with("-") and argv[index] != "-" and
                        !regex.compile("^-[0-9]+(\\.[0-9]+)?$")?.matches(argv[index]))
        return Err(CloseoutError.Usage(f"argument {option}: expected one argument")) when missing
        value = argv[index]
        index += 1
      }
      seen = seen.add(option)
      if option == "--reason" {
        options = {...options, reason: value}
      } else if [field.repeated for field in spec.options if field.flag == option][0] {
        options = {...options, paths: options.paths.push(value)}
      } else {
        options = {...options, paths: [value]}
      }
    } else {
      return Err(CloseoutError.Usage(f"unrecognized arguments: {argv[index - 1..].join(separator: " ")}"))
    }
  }
  let required = [option.flag for option in spec.options if option.required and option.flag not in seen]
  return Err(CloseoutError.Usage(f"the following arguments are required: {required.join(separator: ", ")}")) when required.len() > 0
  Ok(options)
}

proc dispatch(options: Options) -> Result[Int, Error] {
  if options.help {
    print (help_text(options.verb))
    return Ok(0)
  }
  return hook() when options.verb == "hook"
  let root = repository_root(p".")?
  match options.verb {
    "begin" => begin(root, options.paths)
    "publish" => publish(root, options.paths[0])
    "allow" => allow(root, options.paths[0], options.reason)
    "check" => check(root, options.as_json)
    else => cancel(root)
  }
}

let options = match parse(args) {
  Ok(found) => found
  Err(failure) => {
    let spec = if args.len() > 0 { command_spec(args[0]) } else { null }
    eprint (usage(spec))
    let prefix = if spec == null { NAME } else { f"{NAME} {spec.verb}" }
    eprint f"{prefix}: error: {failure.message}"
    exit 2
  }
}
match dispatch(options) {
  Ok(status) => { exit status }
  Err(failure) => {
    eprint f"{NAME}: {failure.message}"
    exit if options.verb == "check" { 2 } else { 1 }
  }
}
