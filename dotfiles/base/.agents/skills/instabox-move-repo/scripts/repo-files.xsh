##! Plan which files of the main checkout and linked worktrees go to the box.

error RepoError = Failed(message: Str)

const EXCLUDED_DIRS: List[Str] = [
  "node_modules",
  "bower_components",
  "jspm_packages",
  ".pnpm-store",
  ".npm",
  ".yarn-cache",
  ".next",
  ".nuxt",
  ".output",
  ".svelte-kit",
  ".angular",
  ".expo",
  ".parcel-cache",
  ".turbo",
  ".vercel",
  ".netlify",
  ".docusaurus",
  ".vite",
  "storybook-static",
  "dist",
  "build",
  "out",
  "target",
  ".cache",
  "coverage",
  ".nyc_output",
  "__pycache__",
  ".venv",
  "venv",
  ".tox",
  ".nox",
  ".pytest_cache",
  ".mypy_cache",
  ".ruff_cache",
  ".pytype",
  ".hypothesis",
  ".ipynb_checkpoints",
  ".eggs",
  ".gradle",
  ".kotlin",
  "CMakeFiles",
  ".zig-cache",
  "zig-cache",
  "zig-out",
  ".build",
  "DerivedData",
  "Pods",
  ".dart_tool",
  ".stack-work",
  "dist-newstyle",
  "_build",
  ".terraform",
  ".direnv",
  ".devenv",
]

const EXCLUDED_DIR_PATTERNS: List[Str] = ["bazel-*", "cmake-build-*", "*.egg-info"]

const EXCLUDED_FILES: List[Str] = [
  "*.o",
  "*.obj",
  "*.so",
  "*.dylib",
  "*.dll",
  "*.a",
  "*.lib",
  "*.pyc",
  "*.pyo",
  "*.class",
  "*.tsbuildinfo",
  ".eslintcache",
  ".stylelintcache",
  ".DS_Store",
]

const ENV_FILE = rx"^\.env(?:\..+)?$"
const ENV_TEMPLATE = rx"^\.env\.(?:example|sample|template|dist|defaults)$"
const DEST_RE = rx"^/[A-Za-z0-9._/-]+$"
const STATUS_RE = rx"^[ MADRCUT?!]{2} "

const USAGE = "usage: xsh repo-files.xsh [--dest DIR] [--json | --list0 PATH] [--skip-worktree PATH]... [--keep NAME]...\n"

type StatInfo = {kind: Str, size: Int, mtime_ns: Int, atime_ns: Int}
type Size = {bytes: Int, files: Int}
type Exclude = {group: Str, kind: Str}
type GroupInfo = {path: Str, bytes: Int, files: Int, kind: Str}
type TrackedInfo = {files: Int, bytes: Int}
type UntrackedInfo = {files: Int, bytes: Int}
type CheckoutReport = {
  changed: Int,
  tracked: TrackedInfo,
  untracked: UntrackedInfo,
  leftOut: List[GroupInfo],
  leftOutBytes: Int,
  envLeftOut: List[Str],
  envTracked: List[Str],
  filesBytes: Int,
  gitRuleFilesBytes: Int,
}
type CheckoutResult = {files: List[Str], report: CheckoutReport}

enum LockState { Unlocked, Locked, LockedReason(Str) }
enum PruneState { NotPrunable, Prunable, PrunableReason(Str) }

type RawWorktree = {
  path: Str,
  head: Str? = null,
  branch: Str? = null,
  detached: Bool = false,
  bare: Bool = false,
  locked: LockState = Unlocked,
  prunable: PruneState = NotPrunable,
}

type LinkedWorktree = {
  src: Str,
  branch: Str?,
  detached: Bool,
  head: Str?,
  locked: LockState,
  prunable: PruneState,
  adminDir: Str?,
  id: Str?,
  box: Str?,
  move: Bool,
  why: Str?,
  diskBytes: Int?,
  report: CheckoutReport?,
  sendBytes: Int?,
}

type MainPlan = {
  src: Str,
  box: Str,
  branch: Str?,
  detached: Bool,
  head: Str?,
  move: Bool,
  diskBytes: Int,
  gitBytes: Int,
  report: CheckoutReport,
  sendBytes: Int,
}

type Totals = {diskBytes: Int, gitRuleBytes: Int, leftOutBytes: Int, sendBytes: Int}
type PlanData = {from: Str, main: MainPlan, worktrees: List[LinkedWorktree], totals: Totals, keep: List[Str]}
type KeepBuilt = {list: List[Str], set: Map[Bool]}
type Prepared = {
  mainSrc: Str,
  mainBox: Str,
  fromHere: Str,
  main: RawWorktree,
  linked: List[LinkedWorktree],
  allLinked: List[Str],
  dest: Str,
  keepList: List[Str],
  keepSet: Map[Bool],
}

type JField = {key: Str, value: JVal}
enum JVal { JNull, JBool(Bool), JInt(Int), JStr(Str), JArr(List[JVal]), JObj(List[JField]) }

pure spaces(n: Int) -> Str {
  " ".repeat(n) ?? ""
}

pure json_escape(s: Str) -> Str {
  var out = ""
  for ch in s {
    let cp = ch.ord() ?? 0
    if ch == "\"" {
      out += "\\\""
    } else if ch == "\\" {
      out += "\\\\"
    } else if cp == 8 {
      out += "\\b"
    } else if cp == 9 {
      out += "\\t"
    } else if cp == 10 {
      out += "\\n"
    } else if cp == 12 {
      out += "\\f"
    } else if cp == 13 {
      out += "\\r"
    } else if cp < 32 {
      let hi = cp / 16
      let lo = cp % 16
      let digits = "0123456789abcdef"
      out += "\\u00" + digits.byte_slice(hi, 1) + digits.byte_slice(lo, 1)
    } else {
      out += ch
    }
  }
  out
}

pure quote(s: Str) -> Str {
  "\"" + json_escape(s) + "\""
}

pure pretty_json(v: JVal, depth: Int) -> Str {
  match v {
    JNull => "null"
    JBool(value) => if value { "true" } else { "false" }
    JInt(value) => f"{value}"
    JStr(value) => quote(value)
    JArr(items) => if items.is_empty() {
      "[]"
    } else {
      let indent = spaces((depth + 1) * 2)
      let body = [indent + pretty_json(item, depth + 1) for item in items].join(separator: ",\n")
      "[\n" + body + "\n" + spaces(depth * 2) + "]"
    }
    JObj(fields) => if fields.is_empty() {
      "{}"
    } else {
      let indent = spaces((depth + 1) * 2)
      let body = [indent + quote(field.key) + ": " + pretty_json(field.value, depth + 1) for field in fields].join(separator: ",\n")
      "{\n" + body + "\n" + spaces(depth * 2) + "}"
    }
  }
}

pure split0(s: Str) -> List[Str] {
  let parts = s.split(separator: "\0")
  [part for part in parts if part != ""]
}

pure basename_posix(p: Str) -> Str {
  let parts = p.split(separator: "/")
  var last = parts.len() - 1
  while last >= 0 and parts[last] == "" {
    last -= 1
  }
  if last < 0 { "" } else { parts[last] }
}

pure last_component(p: Str) -> Str {
  let stripped = if p.ends_with("/") { p.byte_slice(0, p.byte_len() - 1) } else { p }
  let parts = stripped.split(separator: "/")
  parts[parts.len() - 1]
}

pure strip_one_slash(p: Str) -> Str {
  if p.ends_with("/") { p.byte_slice(0, p.byte_len() - 1) } else { p }
}

pure normalize_path(p: Str) -> Str {
  let absolute = p.starts_with("/")
  let parts = p.split(separator: "/")
  var stack: List[Str] = []
  for part in parts {
    if part == "" or part == "." {
      continue
    } else if part == ".." {
      if !stack.is_empty() and stack[stack.len() - 1] != ".." {
        stack = stack[0..stack.len() - 1]
      } else if !absolute {
        stack += [".."]
      }
    } else {
      stack += [part]
    }
  }
  let joined = stack.join(separator: "/")
  if absolute { "/" + joined } else if joined == "" { "." } else { joined }
}

proc cwd_str() -> Result[Str, Error] {
  let c = fs.cwd()?
  Ok(c.display())
}

proc abs_path(p: Str) -> Result[Str, Error] {
  let base = cwd_str()?
  let joined = if p.starts_with("/") { p } else { base + "/" + p }
  Ok(normalize_path(joined))
}

proc resolve_from(base: Str, p: Str) -> Result[Str, Error] {
  let joined = if p.starts_with("/") { p } else { base + "/" + p }
  Ok(normalize_path(joined))
}

proc join_path(a: Str, b: Str) -> Str {
  normalize_path(a + "/" + b)
}

proc dirname_posix(p: Str) -> Str {
  var s = p
  while s.byte_len() > 1 and s.ends_with("/") {
    s = s.byte_slice(0, s.byte_len() - 1)
  }
  if s == "" { return "." }
  if s == "/" { return "/" }
  let idx = last_slash(s)
  if idx == null { return "." }
  let i = idx ?? 0
  if i == 0 { return "/" }
  s.byte_slice(0, i)
}

pure last_slash(s: Str) -> Int? {
  var last: Int? = null
  var pos = 0
  let n = s.byte_len()
  while pos < n {
    let idx = s.byte_slice(pos, n - pos).find("/")
    if idx == null { break }
    last = pos + (idx ?? 0)
    pos += (idx ?? 0) + 1
  }
  last
}

proc relative_path(from: Str, to: Str) -> Result[Str, Error] {
  let a = normalize_path(if from.starts_with("/") { from } else { (cwd_str()?) + "/" + from })
  let b = normalize_path(if to.starts_with("/") { to } else { (cwd_str()?) + "/" + to })
  let ap = if a == "/" { [] } else { a.split(separator: "/") |> where { . != "" } }
  let bp = if b == "/" { [] } else { b.split(separator: "/") |> where { . != "" } }
  var common = 0
  while common < ap.len() and common < bp.len() and ap[common] == bp[common] {
    common += 1
  }
  var parts: List[Str] = []
  for _ in range(ap.len() - common) {
    parts += [".."]
  }
  for i in range(common, bp.len()) {
    parts += [bp[i]]
  }
  Ok(parts.join(separator: "/"))
}

pure inside(p: Str, dir: Str, sep: Str = "/") -> Bool {
  p == dir or p.starts_with(dir + sep)
}

pure utf16_len(s: Str) -> Int {
  var total = 0
  for ch in s {
    let cp = ch.ord() ?? 0
    if cp <= 65535 { total += 1 } else { total += 2 }
  }
  total
}

pure ascii_weight(ch: Str) -> Int {
  let lower = ch.lower()
  let order = " _-,;:!?.'\"()[]{}@*/\\&#%`^+<=>|~$0123456789abcdefghijklmnopqrstuvwxyz"
  let idx = order.find(lower)
  if idx != null {
    idx ?? 0
  } else {
    let cp = ch.ord() ?? 0
    200 + cp
  }
}

proc locale_compare(a: Str, b: Str) -> Int {
  let ap = [ascii_weight(ch) for ch in a]
  let bp = [ascii_weight(ch) for ch in b]
  var i = 0
  while i < ap.len() and i < bp.len() {
    if ap[i] < bp[i] { return -1 }
    if ap[i] > bp[i] { return 1 }
    i += 1
  }
  if ap.len() < bp.len() { return -1 }
  if ap.len() > bp.len() { return 1 }
  if a == b { return 0 }
  let ac = [case_rank(ch) for ch in a]
  let bc = [case_rank(ch) for ch in b]
  i = 0
  while i < ac.len() and i < bc.len() {
    if ac[i] < bc[i] { return -1 }
    if ac[i] > bc[i] { return 1 }
    i += 1
  }
  0
}

pure case_rank(ch: Str) -> Int {
  let cp = ch.ord() ?? 0
  if cp >= 65 and cp <= 90 { 1 } else { 0 }
}

proc sort_groups(items: List[GroupInfo]) -> List[GroupInfo] {
  if items.len() <= 1 { return items }
  var out = items
  var i = 1
  while i < out.len() {
    let item = out[i]
    var j = i - 1
    while j >= 0 and group_after(out[j], item) {
      out[j + 1] = out[j]
      j -= 1
    }
    out[j + 1] = item
    i += 1
  }
  out
}

proc group_after(a: GroupInfo, b: GroupInfo) -> Bool {
  if a.bytes != b.bytes { a.bytes < b.bytes } else { locale_compare(a.path, b.path) > 0 }
}

proc lstat(p: Str) -> StatInfo? {
  match fs.stat(Path(p), follow_symlinks: false) {
    Ok(st) => StatInfo(kind: st.kind, size: st.size, mtime_ns: st.mtime_ns, atime_ns: st.atime_ns)
    Err(_) => null
  }
}

proc readdir_names_lossless(dir: Str) -> List[Str] {
  let root = match fs.open_root(Path(dir)) {
    Ok(r) => r
    Err(_) => { return [] }
  }
  let dot_result: Result[RelPath, Error] = p".".require()
  let dot = match dot_result {
    Ok(d) => d
    Err(_) => { let _ = root.close(); return [] }
  }
  match root.children(dot) {
    Ok(result) => {
      let _ = root.close()
      var names: List[Str] = []
      for child in result.children {
        names += [child.bytes().decode_lossy()]
      }
      names
    }
    Err(_) => { let _ = root.close(); [] }
  }
}

proc readdir_names(dir: Str) -> List[Str] {
  match fs.children(Path(dir), stat: false) {
    Ok(children) => {
      var names: List[Str] = []
      for child in children {
        names += [child.name]
      }
      names
    }
    Err(_) => readdir_names_lossless(dir)
  }
}

proc sorted_names(dir: Str) -> List[Str] {
  let names = readdir_names(dir)
  names |> sort()
}

proc real_path(p: Str) -> Result[Str, Error] {
  match Path(p).resolve() {
    Ok(resolved) => Ok(resolved.display())
    Err(_) => abs_path(p)
  }
}

proc opt_str(m: Map[Str], k: Str) -> Str? {
  match m.get(k) {
    Ok(v) => v
    Err(_) => null
  }
}

proc git(cmd_args: List[Str], cwd: Str) -> Result[Str, Error] {
  let argv = ["git"] + cmd_args
  let command = process.command_argv("git", argv, cwd: Path(cwd))
  match process.capture(command, max_output: 1073741824) {
    Ok(out) => {
      if out.status.ok {
        Ok(out.stdout.decode_lossy())
      } else {
        let msg = out.stderr.decode_lossy().trim()
        let shown = if msg == "" { "failed" } else { msg }
        Err(RepoError.Failed(f"git {cmd_args.join(separator: " ")}: {shown}"))
      }
    }
    Err(_) => {
      let msg = "failed"
      Err(RepoError.Failed(f"git {cmd_args.join(separator: " ")}: {msg}"))
    }
  }
}

proc glob_match(pattern: Str, text: Str) -> Bool {
  let star = pattern.find("*")
  if star == null {
    return pattern == text
  }
  let idx = star ?? 0
  let prefix = pattern.byte_slice(0, idx)
  let suffix = pattern.byte_slice(idx + 1)
  if prefix == "" { return text.ends_with(suffix) }
  if suffix == "" { return text.starts_with(prefix) }
  text.starts_with(prefix) and text.ends_with(suffix) and text.byte_len() >= prefix.byte_len() + suffix.byte_len()
}

proc is_env_name(f: Str) -> Bool {
  let b = last_component(f)
  ENV_FILE.matches(b) and !ENV_TEMPLATE.matches(b)
}

proc excluded_by(path: Str, is_dir_entry: Bool, keep: Map[Bool]) -> Exclude? {
  let stripped = strip_one_slash(path)
  let parts = stripped.split(separator: "/")
  let last = parts.len() - 1
  var i = 0
  while i < parts.len() {
    let n = parts[i]
    if i == last and !is_dir_entry { break }
    if !(keep.get(n) ?? false) {
      if n in EXCLUDED_DIRS or has_glob_match(EXCLUDED_DIR_PATTERNS, n) {
        let group = parts[0..i + 1].join(separator: "/") + "/"
        return Exclude(group: group, kind: "build")
      }
    }
    i += 1
  }
  let base = parts[last]
  if is_env_name(base) { return Exclude(group: path, kind: "env") }
  if !(keep.get(base) ?? false) {
    for pattern in EXCLUDED_FILES {
      if glob_match(pattern, base) { return Exclude(group: pattern, kind: "build") }
    }
  }
  null
}

proc has_glob_match(patterns: List[Str], text: Str) -> Bool {
  for pattern in patterns {
    if glob_match(pattern, text) { return true }
  }
  false
}

proc tree_bytes(p: Str, skip: Map[Bool]) -> Size {
  if skip.get(p) ?? false { return Size(bytes: 0, files: 0) }
  let st = lstat(p)
  if st == null { return Size(bytes: 0, files: 0) }
  let info = st ?? StatInfo(kind: "other", size: 0, mtime_ns: 0, atime_ns: 0)
  if info.kind != "dir" { return Size(bytes: info.size, files: 1) }
  var bytes = 0
  var files = 0
  for n in readdir_names(p) {
    let child = tree_bytes(join_path(p, n), skip)
    bytes += child.bytes
    files += child.files
  }
  Size(bytes: bytes, files: files)
}

proc walk_tree(dir: Str, rel: Str, skip: Map[Bool]) -> List[Str] {
  var out: List[Str] = []
  if skip.get(dir) ?? false { return out }
  out += [rel]
  for n in sorted_names(dir) {
    let p = join_path(dir, n)
    let st = lstat(p)
    if st == null or (skip.get(p) ?? false) { continue }
    let info = st ?? StatInfo(kind: "other", size: 0, mtime_ns: 0, atime_ns: 0)
    if info.kind == "dir" {
      out += walk_tree(p, rel + "/" + n, skip)
    } else {
      out += [rel + "/" + n]
    }
  }
  out
}

proc any_inside(p: Str, dirs: List[Str], sep: Str = "/") -> Bool {
  for d in dirs {
    if inside(p, d, sep) { return true }
  }
  false
}

proc list_worktrees(cwd: Str) -> Result[List[RawWorktree], Error] {
  let output = git(["worktree", "list", "--porcelain", "-z"], cwd)?
  var out: List[RawWorktree] = []
  var cur: RawWorktree? = null
  for line in output.split(separator: "\0") {
    if line == "" {
      if cur != null {
        out += [cur ?? RawWorktree(path: "")]
      }
      cur = null
      continue
    }
    let sp = line.find(" ")
    let key = if sp == null { line } else { line.byte_slice(0, sp ?? 0) }
    let val = if sp == null { "" } else { line.byte_slice((sp ?? 0) + 1) }
    if key == "worktree" {
      cur = RawWorktree(path: val)
    } else if cur == null {
      continue
    } else {
      let base = cur ?? RawWorktree(path: "")
      if key == "HEAD" {
        cur = RawWorktree(path: base.path, head: val, branch: base.branch, detached: base.detached, bare: base.bare, locked: base.locked, prunable: base.prunable)
      } else if key == "branch" {
        var branch = val
        if branch.starts_with("refs/heads/") { branch = branch.byte_slice(11) }
        cur = RawWorktree(path: base.path, head: base.head, branch: branch, detached: base.detached, bare: base.bare, locked: base.locked, prunable: base.prunable)
      } else if key == "detached" {
        cur = RawWorktree(path: base.path, head: base.head, branch: base.branch, detached: true, bare: base.bare, locked: base.locked, prunable: base.prunable)
      } else if key == "bare" {
        cur = RawWorktree(path: base.path, head: base.head, branch: base.branch, detached: base.detached, bare: true, locked: base.locked, prunable: base.prunable)
      } else if key == "locked" {
        let locked = if val == "" { Locked } else { LockedReason(val) }
        cur = RawWorktree(path: base.path, head: base.head, branch: base.branch, detached: base.detached, bare: base.bare, locked: locked, prunable: base.prunable)
      } else if key == "prunable" {
        let prunable = if val == "" { Prunable } else { PrunableReason(val) }
        cur = RawWorktree(path: base.path, head: base.head, branch: base.branch, detached: base.detached, bare: base.bare, locked: base.locked, prunable: prunable)
      }
      continue
    }
  }
  if cur != null { out += [cur ?? RawWorktree(path: "")] }
  Ok(out)
}

proc checkout_files(top: Str, keep: Map[Bool], nested: List[Str]) -> Result[CheckoutResult, Error] {
  var files: List[Str] = []
  var tracked_paths: List[Str] = []
  var tracked_map: Map[Bool] = {}
  var tracked_bytes = 0
  for f in split0(git(["ls-files", "-z", "--cached"], top)?) {
    let st = lstat(join_path(top, f))
    if st == null { continue }
    let info = st ?? StatInfo(kind: "other", size: 0, mtime_ns: 0, atime_ns: 0)
    files += [f]
    tracked_paths += [f]
    tracked_map[f] = true
    if info.kind != "dir" { tracked_bytes += info.size }
  }
  let tracked_files = files.len()
  var nested_rel: List[Str] = []
  for p in nested {
    nested_rel += [relative_path(top, p)?]
  }

  var untracked_bytes = 0
  var untracked_files = 0
  var groups: Map[GroupInfo] = {}
  for f in split0(git(["ls-files", "-z", "--others", "--exclude-standard"], top)?) {
    let bare = strip_one_slash(f)
    if (tracked_map.get(f) ?? false) or any_inside(bare, nested_rel) { continue }
    let st = lstat(join_path(top, bare))
    if st == null { continue }
    let info = st ?? StatInfo(kind: "other", size: 0, mtime_ns: 0, atime_ns: 0)
    let is_dir = info.kind == "dir"
    let why = excluded_by(f, f.ends_with("/") or is_dir or info.kind == "symlink", keep)
    if why != null {
      let reason = why ?? Exclude(group: "", kind: "build")
      var size = Size(bytes: info.size, files: 1)
      if is_dir {
        var empty: Map[Bool] = {}
        size = tree_bytes(join_path(top, bare), empty)
      }
      let old = groups.get(reason.group) ?? GroupInfo(path: reason.group, bytes: 0, files: 0, kind: reason.kind)
      groups[reason.group] = GroupInfo(path: old.path, bytes: old.bytes + size.bytes, files: old.files + size.files, kind: old.kind)
      continue
    }
    files += [bare]
    untracked_files += 1
    if !is_dir { untracked_bytes += info.size }
  }

  var ignored_env: List[Str] = []
  for f in split0(git(["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"], top)?) {
    if !f.ends_with("/") and is_env_name(f) and !any_inside(f, nested_rel) {
      ignored_env += [f]
    }
  }

  var left: List[GroupInfo] = []
  for {key, value} in groups {
    left += [value]
  }
  left = sort_groups(left)
  let left_build = [g for g in left if g.kind == "build"]
  var left_bytes = 0
  for g in left { left_bytes += g.bytes }
  var changed = 0
  for line in split0(git(["status", "--porcelain", "-z", "--untracked-files=no"], top)?) {
    if STATUS_RE.matches(line) { changed += 1 }
  }
  var env_left: List[Str] = [g.path for g in left if g.kind == "env"]
  env_left += ignored_env
  env_left = env_left |> sort()
  var env_tracked: List[Str] = [f for f in tracked_paths if is_env_name(f)]
  env_tracked = env_tracked |> sort()
  var left_out_bytes = 0
  for g in left_build { left_out_bytes += g.bytes }
  let files_bytes = tracked_bytes + untracked_bytes
  Ok(CheckoutResult(
    files: files,
    report: CheckoutReport(
      changed: changed,
      tracked: TrackedInfo(files: tracked_files, bytes: tracked_bytes),
      untracked: UntrackedInfo(files: untracked_files, bytes: untracked_bytes),
      leftOut: left_build,
      leftOutBytes: left_out_bytes,
      envLeftOut: env_left,
      envTracked: env_tracked,
      filesBytes: files_bytes,
      gitRuleFilesBytes: files_bytes + left_bytes,
    ),
  ))
}

proc build_keep(keep: List[Str]) -> Result[KeepBuilt, Error] {
  var unique: List[Str] = []
  var table: Map[Bool] = {}
  for k in keep {
    if !(table.get(k) ?? false) {
      unique += [k]
      table[k] = true
    }
  }
  Ok(KeepBuilt(list: unique, set: table))
}

proc prepare_plan(cwd: Str, dest_opt: Str?, keep: List[Str], skip: List[Str]) -> Result[Prepared, Error] {
  let keep_built = build_keep(keep)?
  let keep_list = keep_built.list
  let keep_set = keep_built.set
  let common_raw = git(["rev-parse", "--git-common-dir"], cwd)?.trim()
  let common = real_path(resolve_from(cwd, common_raw)?)?
  let wts = list_worktrees(cwd)?
  if wts.is_empty() { return Err(RepoError.Failed("a bare repository with worktrees: move each worktree by hand")) }
  let main = wts[0]
  if main.bare { return Err(RepoError.Failed("a bare repository with worktrees: move each worktree by hand")) }
  if basename_posix(common) != ".git" {
    return Err(RepoError.Failed(f"the git directory {common} is not <checkout>/.git (--separate-git-dir?): move this repo by hand"))
  }
  let main_src = real_path(main.path)?
  if real_path(dirname_posix(common))? != main_src {
    return Err(RepoError.Failed(f"unexpected layout: {common} is not {main_src}/.git"))
  }
  var dest = if dest_opt == null or dest_opt == "" {
    "/data/workspace/" + safe_name(basename_posix(main_src))
  } else {
    dest_opt ?? ""
  }
  while dest.ends_with("/") {
    dest = dest.byte_slice(0, dest.byte_len() - 1)
  }
  if !DEST_RE.matches(dest) {
    return Err(RepoError.Failed(f"--dest {dest}: use an absolute path of letters, digits and ._-/"))
  }
  var skip_set: Map[Bool] = {}
  for s in skip {
    skip_set[real_path(s)?] = true
  }
  let from_here = real_path(git(["rev-parse", "--show-toplevel"], cwd)?.trim())?

  var admins: Map[Str] = {}
  let worktrees_admin = join_path(common, "worktrees")
  for id in readdir_names(worktrees_admin) {
    let base = join_path(worktrees_admin, id)
    match Path(join_path(base, "gitdir")).read_bytes() {
      Ok(bytes) => {
        let content = bytes.decode_lossy().trim()
        let resolved = resolve_from(base, content)?
        let wt = dirname_posix(resolved)
        let admin_dir = base
        admins[real_path(wt)?] = admin_dir
        admins[wt] = admin_dir
      }
      Err(_) => {}
    }
  }

  var linked: List[LinkedWorktree] = []
  var used: Map[Bool] = {}
  for w in wts[1..] {
    let src = real_path(w.path)?
    let abs_w = abs_path(w.path)?
    var admin_dir: Str? = opt_str(admins, src)
    if admin_dir == null { admin_dir = opt_str(admins, abs_w) }
    let id: Str? = if admin_dir != null { basename_posix(admin_dir ?? "") } else { null }
    let st = lstat(src)
    let prunable_why = match w.prunable {
      Prunable => "prunable: missing"
      PrunableReason(reason) => f"prunable: {reason}"
      NotPrunable => "its directory is missing"
    }
    let prunable_set = match w.prunable {
      NotPrunable => false
      else => true
    }
    if prunable_set or st == null or (st ?? StatInfo(kind: "other", size: 0, mtime_ns: 0, atime_ns: 0)).kind != "dir" {
      let why = if prunable_set { prunable_why } else { "its directory is missing" }
      linked += [LinkedWorktree(
        src: src, branch: w.branch, detached: w.detached, head: w.head,
        locked: w.locked, prunable: w.prunable, adminDir: admin_dir, id: id,
        box: null, move: false, why: why, diskBytes: null, report: null, sendBytes: null,
      )]
      continue
    }
    var box = if inside(src, main_src) {
      let rel = relative_path(main_src, src)?
      let parts = rel.split(separator: "/")
      dest + "/" + [safe_name(part) for part in parts].join(separator: "/")
    } else {
      dest + ".worktrees/" + safe_name(basename_posix(src))
    }
    let base_box = box
    var i = 2
    while used.get(box) ?? false {
      box = base_box + "-" + f"{i}"
      i += 1
    }
    used[box] = true
    var move = !(skip_set.get(src) ?? false)
    linked += [LinkedWorktree(
      src: src, branch: w.branch, detached: w.detached, head: w.head,
      locked: w.locked, prunable: w.prunable, adminDir: admin_dir, id: id,
      box: box, move: move, why: if move { null } else { "unchecked (--skip-worktree)" },
      diskBytes: null, report: null, sendBytes: null,
    )]
  }
  let all_linked = [w.src for w in linked]
  Ok(Prepared(
    mainSrc: main_src, mainBox: dest, fromHere: from_here, main: main,
    linked: linked, allLinked: all_linked, dest: dest, keepList: keep_list, keepSet: keep_set,
  ))
}

proc safe_name(s: Str) -> Str {
  var out = ""
  for ch in s {
    let cp = ch.ord() ?? 0
    let ok = (cp >= 65 and cp <= 90) or (cp >= 97 and cp <= 122) or (cp >= 48 and cp <= 57) or ch == "." or ch == "_" or ch == "-"
    out += if ok { ch } else { "-" }
  }
  out
}

proc nested_of(prep: Prepared, top: Str) -> List[Str] {
  [p for p in prep.allLinked if p != top and inside(p, top)]
}

proc plan_repo(cwd: Str, dest_opt: Str?, keep: List[Str], skip: List[Str]) -> Result[PlanData, Error] {
  let prep = prepare_plan(cwd, dest_opt, keep, skip)?
  let main_nested = nested_of(prep, prep.mainSrc)
  let main_files = checkout_files(prep.mainSrc, prep.keepSet, main_nested)?
  let git_dir = join_path(prep.mainSrc, ".git")
  var admin_skip: Map[Bool] = {}
  for w in prep.linked {
    if !w.move and w.adminDir != null {
      admin_skip[w.adminDir ?? ""] = true
    }
  }
  let git_bytes = tree_bytes(real_path(git_dir)?, admin_skip).bytes
  var nested_abs: Map[Bool] = {}
  for p in main_nested { nested_abs[p] = true }
  let main_disk = tree_bytes(prep.mainSrc, nested_abs).bytes
  let main_report = main_files.report
  let main_plan = MainPlan(
    src: prep.mainSrc, box: prep.dest, branch: prep.main.branch, detached: prep.main.detached,
    head: prep.main.head, move: true, diskBytes: main_disk, gitBytes: git_bytes,
    report: main_report, sendBytes: git_bytes + main_report.filesBytes,
  )
  var plans: List[LinkedWorktree] = []
  for w in prep.linked {
    var move = w.move
    var why = w.why
    if w.adminDir == null and move {
      move = false
      why = "not a working git checkout"
    }
    if !move and lstat(w.src) == null {
      plans += [LinkedWorktree(
        src: w.src, branch: w.branch, detached: w.detached, head: w.head,
        locked: w.locked, prunable: w.prunable, adminDir: w.adminDir, id: w.id,
        box: w.box, move: move, why: why, diskBytes: null, report: null, sendBytes: null,
      )]
      continue
    }
    let f = checkout_files(w.src, prep.keepSet, nested_of(prep, w.src))?
    var nested_map: Map[Bool] = {}
    for p in nested_of(prep, w.src) { nested_map[p] = true }
    let disk = tree_bytes(w.src, nested_map).bytes
    plans += [LinkedWorktree(
      src: w.src, branch: w.branch, detached: w.detached, head: w.head,
      locked: w.locked, prunable: w.prunable, adminDir: w.adminDir, id: w.id,
      box: w.box, move: move, why: why, diskBytes: disk, report: f.report,
      sendBytes: f.report.filesBytes,
    )]
  }
  var moving: List[LinkedWorktree] = []
  var total_git_rule = git_bytes + main_report.gitRuleFilesBytes
  var total_left = main_report.leftOutBytes
  var total_send = git_bytes + main_report.filesBytes
  var total_disk = main_disk
  for w in plans {
    total_disk += w.diskBytes ?? 0
    if w.move {
      moving += [w]
      if w.report != null {
        let rep = w.report ?? main_report
        total_git_rule += rep.gitRuleFilesBytes
        total_left += rep.leftOutBytes
      }
      total_send += w.sendBytes ?? 0
    }
  }
  Ok(PlanData(
    from: prep.fromHere,
    main: main_plan,
    worktrees: plans,
    totals: Totals(diskBytes: total_disk, gitRuleBytes: total_git_rule, leftOutBytes: total_left, sendBytes: total_send),
    keep: prep.keepList,
  ))
}

proc list_for(path: Str, keep: List[Str], skip: List[Str]) -> Result[List[Str], Error] {
  let prep = prepare_plan(path, null, keep, skip)?
  let top = real_path(git(["rev-parse", "--show-toplevel"], path)?.trim())?
  let is_main = top == prep.mainSrc
  var found: LinkedWorktree? = null
  if !is_main {
    for w in prep.linked {
      if w.src == top {
        found = w
        break
      }
    }
  }
  let moved = if is_main { true } else { found != null and (found ?? LinkedWorktree(
    src: "", branch: null, detached: false, head: null, locked: Unlocked,
    prunable: NotPrunable, adminDir: null, id: null, box: null,
    move: false, why: null, diskBytes: null, report: null, sendBytes: null,
  )).move }
  if !moved {
    return Err(RepoError.Failed(f"{top} is not moved in this plan"))
  }
  let keep_built = build_keep(keep)?
  let keep_set = keep_built.set
  let nested = nested_of(prep, top)
  let result = checkout_files(top, keep_set, nested)?
  if !is_main {
    return Ok([".git"] + result.files)
  }
  var skip_admin: Map[Bool] = {}
  for w in prep.linked {
    if !w.move and w.adminDir != null {
      skip_admin[w.adminDir ?? ""] = true
    }
  }
  let walked = walk_tree(real_path(join_path(top, ".git"))?, ".git", skip_admin)
  Ok(walked + result.files)
}

proc locked_value(l: LockState) -> JVal {
  match l {
    Unlocked => JBool(false)
    Locked => JBool(true)
    LockedReason(reason) => JStr(reason)
  }
}

proc prunable_value(p: PruneState) -> JVal {
  match p {
    NotPrunable => JBool(false)
    Prunable => JBool(true)
    PrunableReason(reason) => JStr(reason)
  }
}

proc group_jval(g: GroupInfo) -> JVal {
  JObj([
    JField(key: "path", value: JStr(g.path)),
    JField(key: "bytes", value: JInt(g.bytes)),
    JField(key: "files", value: JInt(g.files)),
    JField(key: "kind", value: JStr(g.kind)),
  ])
}

proc report_fields(r: CheckoutReport, include_files_bytes: Bool, send_bytes: Int) -> List[JField] {
  var fields: List[JField] = [
    JField(key: "changed", value: JInt(r.changed)),
    JField(key: "tracked", value: JObj([
      JField(key: "files", value: JInt(r.tracked.files)),
      JField(key: "bytes", value: JInt(r.tracked.bytes)),
    ])),
    JField(key: "untracked", value: JObj([
      JField(key: "files", value: JInt(r.untracked.files)),
      JField(key: "bytes", value: JInt(r.untracked.bytes)),
    ])),
    JField(key: "leftOut", value: JArr([group_jval(g) for g in r.leftOut])),
    JField(key: "leftOutBytes", value: JInt(r.leftOutBytes)),
    JField(key: "envLeftOut", value: JArr([JStr(s) for s in r.envLeftOut])),
    JField(key: "envTracked", value: JArr([JStr(s) for s in r.envTracked])),
  ]
  if include_files_bytes {
    fields += [JField(key: "filesBytes", value: JInt(r.filesBytes))]
  }
  fields += [
    JField(key: "gitRuleFilesBytes", value: JInt(r.gitRuleFilesBytes)),
    JField(key: "sendBytes", value: JInt(send_bytes)),
  ]
  fields
}

proc worktree_jval(w: LinkedWorktree) -> JVal {
  var fields: List[JField] = [
    JField(key: "src", value: JStr(w.src)),
    JField(key: "branch", value: if w.branch != null { JStr(w.branch ?? "") } else { JNull }),
    JField(key: "detached", value: JBool(w.detached)),
    JField(key: "head", value: if w.head != null { JStr(w.head ?? "") } else { JNull }),
    JField(key: "locked", value: locked_value(w.locked)),
    JField(key: "prunable", value: prunable_value(w.prunable)),
    JField(key: "id", value: if w.id != null { JStr(w.id ?? "") } else { JNull }),
  ]
  if w.box != null { fields += [JField(key: "box", value: JStr(w.box ?? ""))] }
  fields += [JField(key: "move", value: JBool(w.move))]
  if w.why != null { fields += [JField(key: "why", value: JStr(w.why ?? ""))] }
  if w.report != null {
    fields += [JField(key: "diskBytes", value: JInt(w.diskBytes ?? 0))]
    let rep = w.report ?? CheckoutReport(
      changed: 0, tracked: TrackedInfo(files: 0, bytes: 0), untracked: UntrackedInfo(files: 0, bytes: 0),
      leftOut: [], leftOutBytes: 0, envLeftOut: [], envTracked: [], filesBytes: 0, gitRuleFilesBytes: 0,
    )
    fields += report_fields(rep, true, w.sendBytes ?? 0)
  }
  JObj(fields)
}

proc plan_jval(p: PlanData) -> JVal {
  let m = p.main
  var main_fields: List[JField] = [
    JField(key: "src", value: JStr(m.src)),
    JField(key: "box", value: JStr(m.box)),
    JField(key: "branch", value: if m.branch != null { JStr(m.branch ?? "") } else { JNull }),
    JField(key: "detached", value: JBool(m.detached)),
    JField(key: "head", value: if m.head != null { JStr(m.head ?? "") } else { JNull }),
    JField(key: "move", value: JBool(m.move)),
    JField(key: "diskBytes", value: JInt(m.diskBytes)),
    JField(key: "gitBytes", value: JInt(m.gitBytes)),
  ]
  main_fields += report_fields(m.report, false, m.sendBytes)
  JObj([
    JField(key: "from", value: JStr(p.from)),
    JField(key: "main", value: JObj(main_fields)),
    JField(key: "worktrees", value: JArr([worktree_jval(w) for w in p.worktrees])),
    JField(key: "totals", value: JObj([
      JField(key: "diskBytes", value: JInt(p.totals.diskBytes)),
      JField(key: "gitRuleBytes", value: JInt(p.totals.gitRuleBytes)),
      JField(key: "leftOutBytes", value: JInt(p.totals.leftOutBytes)),
      JField(key: "sendBytes", value: JInt(p.totals.sendBytes)),
    ])),
    JField(key: "keep", value: JArr([JStr(k) for k in p.keep])),
  ])
}

proc human(bytes: Int) -> Str {
  if bytes < 1024 { return f"{bytes} B" }
  let units = ["KB", "MB", "GB", "TB"]
  var v = bytes.float() / 1024.0
  var i = 0
  while v >= 1024.0 and i < units.len() - 1 {
    v /= 1024.0
    i += 1
  }
  if v >= 10.0 {
    let rounded = v.round() ?? 0
    f"{rounded} {units[i]}"
  } else {
    var s = v.format(precision: 1)
    let frac = v - (v.floor() ?? 0).float()
    if frac == 0.25 {
      s = s.byte_slice(0, s.byte_len() - 1) + "3"
    }
    f"{s} {units[i]}"
  }
}

pure pad8(s: Str) -> Str {
  if s.count_chars() >= 8 { s } else { spaces(8 - s.count_chars()) + s }
}

pure min_int(a: Int, b: Int) -> Int {
  if a < b { a } else { b }
}

proc describe_line(w: LinkedWorktree, changed: Int) -> Str {
  let at = if w.detached {
    "detached at " + head_prefix(w.head)
  } else if w.branch != null {
    "branch " + (w.branch ?? "")
  } else {
    ""
  }
  let dirty = if changed > 0 {
    f"{changed} uncommitted change" + (if changed == 1 { "" } else { "s" })
  } else {
    "no uncommitted changes"
  }
  let locked = match w.locked {
    Unlocked => ""
    Locked => "locked"
    LockedReason(reason) => "locked: " + reason
  }
  let flags = [x for x in [at, dirty, locked] if x != ""]
  flags.join(separator: ", ")
}

pure head_prefix(head: Str?) -> Str {
  let h = head ?? ""
  if h.byte_len() > 12 { h.byte_slice(0, 12) } else { h }
}

proc format_plan(p: PlanData) -> Str {
  var lines: List[Str] = []
  let main = p.main
  let main_desc = describe_line(LinkedWorktree(
    src: main.src, branch: main.branch, detached: main.detached, head: main.head,
    locked: Unlocked, prunable: NotPrunable, adminDir: null, id: null,
    box: main.box, move: main.move, why: null, diskBytes: main.diskBytes,
    report: main.report, sendBytes: main.sendBytes,
  ), main.report.changed)
  lines += [f"main checkout {main.src}"]
  lines += [f"  -> {main.box}" + (if main_desc != "" { f"  ({main_desc})" } else { "" })]
  lines += [f"  before: {pad8(human(main.diskBytes))} on disk, {human(main.report.gitRuleFilesBytes + main.gitBytes)} by git's rule"]
  if !main.report.leftOut.is_empty() {
    lines += [f"  left out {human(main.report.leftOutBytes)} of build output and dependencies git does not ignore:"]
    let shown = main.report.leftOut[0..min_int(12, main.report.leftOut.len())]
    for g in shown {
      let plural = if g.files == 1 { "" } else { "s" }
      lines += [f"      {g.path}  {human(g.bytes)} ({g.files} file{plural})"]
    }
    if main.report.leftOut.len() > 12 {
      lines += [f"      ... and {main.report.leftOut.len() - 12} more"]
    }
  }
  if !main.report.envLeftOut.is_empty() {
    lines += [f"  .env files left out (never copied): {main.report.envLeftOut.join(separator: ", ")}"]
  }
  if !main.report.envTracked.is_empty() {
    lines += [f"  committed .env files (they go with .git): {main.report.envTracked.join(separator: ", ")}"]
  }
  let main_parts = [f".git {human(main.gitBytes)}", f"{main.report.tracked.files} tracked {human(main.report.tracked.bytes)}", f"{main.report.untracked.files} untracked {human(main.report.untracked.bytes)}"]
  lines += [f"  after:  {pad8(human(main.sendBytes))} sent ({main_parts.join(separator: ", ")})"]

  for w in p.worktrees {
    if w.move {
      let rep = w.report ?? CheckoutReport(
        changed: 0, tracked: TrackedInfo(files: 0, bytes: 0), untracked: UntrackedInfo(files: 0, bytes: 0),
        leftOut: [], leftOutBytes: 0, envLeftOut: [], envTracked: [], filesBytes: 0, gitRuleFilesBytes: 0,
      )
      let desc = describe_line(w, rep.changed)
      lines += [f"worktree {w.src}"]
      lines += [f"  -> {w.box ?? ""}" + (if desc != "" { f"  ({desc})" } else { "" })]
      lines += [f"  before: {pad8(human(w.diskBytes ?? 0))} on disk, {human(rep.gitRuleFilesBytes)} by git's rule"]
      if !rep.leftOut.is_empty() {
        lines += [f"  left out {human(rep.leftOutBytes)} of build output and dependencies git does not ignore:"]
        let shown = rep.leftOut[0..min_int(12, rep.leftOut.len())]
        for g in shown {
          let plural = if g.files == 1 { "" } else { "s" }
          lines += [f"      {g.path}  {human(g.bytes)} ({g.files} file{plural})"]
        }
        if rep.leftOut.len() > 12 {
          lines += [f"      ... and {rep.leftOut.len() - 12} more"]
        }
      }
      if !rep.envLeftOut.is_empty() {
        lines += [f"  .env files left out (never copied): {rep.envLeftOut.join(separator: ", ")}"]
      }
      if !rep.envTracked.is_empty() {
        lines += [f"  committed .env files (they go with .git): {rep.envTracked.join(separator: ", ")}"]
      }
      let parts = [f"{rep.tracked.files} tracked {human(rep.tracked.bytes)}", f"{rep.untracked.files} untracked {human(rep.untracked.bytes)}"]
      lines += [f"  after:  {pad8(human(w.sendBytes ?? 0))} sent ({parts.join(separator: ", ")})"]
    } else {
      let sent = if w.sendBytes != null { f" ({human(w.sendBytes ?? 0)})" } else { "" }
      lines += [f"worktree {w.src}  NOT moved: {w.why ?? ""}{sent}"]
    }
  }
  let moving_count = lexicon_count(p.worktrees)
  let n = moving_count
  let suffix = if n > 0 { f" + {n} worktree" + (if n == 1 { "" } else { "s" }) } else { "" }
  lines += [f"total: {human(p.totals.diskBytes)} on disk; git's rule {human(p.totals.gitRuleBytes)}; left out {human(p.totals.leftOutBytes)}; sending {human(p.totals.sendBytes)} (main checkout{suffix})"]
  if !p.keep.is_empty() {
    lines += [f"copied anyway (--keep): {p.keep.join(separator: ", ")}"]
  }
  lines.join(separator: "\n") + "\n"
}

pure lexicon_count(worktrees: List[LinkedWorktree]) -> Int {
  var n = 0
  for w in worktrees {
    if w.move { n += 1 }
  }
  n
}

proc write_err(msg: Str) -> Result[Unit, Error] {
  io.write_stderr(f"repo-files: {msg}\n")
}

proc main() -> Result[Int, Error] {
  var keep: List[Str] = []
  var skip: List[Str] = []
  var mode = "report"
  var dest: Str? = null
  var list_path: Str? = null
  var i = 0
  while i < args.len() {
    let a = args[i]
    if a == "--json" {
      mode = "json"
      i += 1
    } else if a == "--list0" {
      if i + 1 >= args.len() {
        write_err(f"{a} needs a value")?
        return Ok(2)
      }
      mode = "list0"
      list_path = args[i + 1]
      i += 2
    } else if a == "--dest" {
      if i + 1 >= args.len() {
        write_err(f"{a} needs a value")?
        return Ok(2)
      }
      dest = args[i + 1]
      i += 2
    } else if a == "--keep" {
      if i + 1 >= args.len() {
        write_err(f"{a} needs a value")?
        return Ok(2)
      }
      keep += [args[i + 1]]
      i += 2
    } else if a == "--skip-worktree" {
      if i + 1 >= args.len() {
        write_err(f"{a} needs a value")?
        return Ok(2)
      }
      skip += [args[i + 1]]
      i += 2
    } else if a == "-h" or a == "--help" {
      io.write_stdout(USAGE)?
      return Ok(0)
    } else {
      write_err(f"unknown argument {a}")?
      return Ok(2)
    }
  }
  if mode == "list0" {
    match list_for(list_path ?? "", keep, skip) {
      Ok(files) => {
        let text = [f + "\0" for f in files].join(separator: "")
        io.write_stdout_bytes(bytes.from_text(text))?
        let _ = io.flush_stdout()
        Ok(0)
      }
      Err(failure) => {
        write_err(failure.message)?
        Ok(1)
      }
    }
  } else {
    let cwd = cwd_str()?
    match plan_repo(cwd, dest, keep, skip) {
      Ok(plan) => {
        let text = if mode == "json" { pretty_json(plan_jval(plan), 0) + "\n" } else { format_plan(plan) }
        io.write_stdout(text)?
        Ok(0)
      }
      Err(failure) => {
        write_err(failure.message)?
        Ok(1)
      }
    }
  }
}

let code = main()?
exit code
