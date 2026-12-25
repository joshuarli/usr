##! Stage the Claude Code and Codex conversations of a repo for the box.

error FileError = Failed(message: Str)

const USAGE = "usage: xsh history.xsh (--plan plan.json | --map LOCAL=BOX ...) --out DIR [--no-claude] [--no-codex]\n"

const APPLY = r"""#!/usr/bin/env bash
# Written by instabox-move-repo (history.xsh). Safe to run again.
set -eu
A="$HOME/.cache/instabox-move-repo"
for t in claude codex; do
  src="$A/$t-history.jsonl"
  [ -f "$src" ] || continue
  dst="$HOME/.$t/history.jsonl"
  mkdir -p "$HOME/.$t"
  touch "$dst"
  cat "$dst" "$src" | awk '!seen[$0]++' > "$dst.tmp"
  chmod 600 "$dst.tmp"
  mv "$dst.tmp" "$dst"
  rm -f "$src"
done
echo "instabox-move-repo: history in place"
"""

const CWD_PATTERN = "\"cwd\"\\s*:\\s*\"((?:[^\"\\\\]|\\\\.)*)\""
let CWD_RE = regex.compile(CWD_PATTERN)
const ROLLOUT_RE = rx"^rollout-.*\.jsonl$"
const UUID_RE = rx"([0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12})\.jsonl$"

type Mapping = {from: Str, to: Str}
type MapPair = {key: Str, to: Str}
enum RewriterPattern { Identity, Compiled(Regex) }
type Rewriter = {pattern: RewriterPattern, table: Map[Str]}
type CopyResult = {bytes: Int, mtime_ns: Int}
type Session = {id: Str, mtime_ns: Int, dir: Str}
type ProjectRes = {from: Str, to: Str, dir: Str, files: Int, bytes: Int}
type Recent = {id: Str, dir: Str}
type ClaudeRes = {projects: List[ProjectRes], sessions: Int, bytes: Int, recent: List[Recent], historyLines: Int}
type Found = {id: Str, name: Str, archived: Bool, dir: Str}
type CodexRes = {sessions: Int, bytes: Int, recent: List[Recent], historyLines: Int}
type StageRes = {maps: List[Mapping], claude: ClaudeRes?, codex: CodexRes?, entries: List[Str]}
type StatInfo = {kind: Str, size: Int}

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

proc cwd_str() -> Result[Str, Error] {
  let c = fs.cwd()?
  Ok(c.display())
}

proc abs_path(p: Str) -> Result[Str, Error] {
  let base = cwd_str()?
  let joined = if p.starts_with("/") { p } else { base + "/" + p }
  Ok(normalize_path(joined))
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

proc join_path(a: Str, b: Str) -> Str {
  normalize_path(a + "/" + b)
}

proc relative_path(from: Str, to: Str) -> Result[Str, Error] {
  let cwd = cwd_str()?
  let a = normalize_path(if from.starts_with("/") { from } else { cwd + "/" + from })
  let b = normalize_path(if to.starts_with("/") { to } else { cwd + "/" + to })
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

proc lstat(p: Str) -> StatInfo? {
  match fs.stat(Path(p), follow_symlinks: false) {
    Ok(st) => StatInfo(kind: st.kind, size: st.size)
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

proc opt_str(m: Map[Str], k: Str) -> Str? {
  match m.get(k) {
    Ok(v) => v
    Err(_) => null
  }
}

proc utf16_len(s: Str) -> Int {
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

pure is_ascii_alnum(cp: Int) -> Bool {
  (cp >= 48 and cp <= 57) or (cp >= 65 and cp <= 90) or (cp >= 97 and cp <= 122)
}

proc claude_project_name(path: Str) -> Str {
  var out = ""
  for ch in path {
    let cp = ch.ord() ?? 0
    if is_ascii_alnum(cp) {
      out += ch
    } else if cp > 65535 {
      out += "--"
    } else {
      out += "-"
    }
  }
  out
}

proc map_path(maps: List[Mapping], p: Str) -> Str? {
  var best: Mapping? = null
  for m in maps {
    if p == m.from or p.starts_with(m.from + "/") {
      if best == null or utf16_len(m.from) > utf16_len((best ?? Mapping(from: "", to: "")).from) {
        best = m
      }
    }
  }
  if best == null { return null }
  let b = best ?? Mapping(from: "", to: "")
  b.to + p.byte_slice(b.from.byte_len())
}

proc re_escape_key(s: Str) -> Str {
  let special = r"""\.*+?^${}()|[]"""
  var out = ""
  for ch in s {
    if ch in special {
      out += "\\" + ch
    } else {
      out += ch
    }
  }
  out
}

proc make_rewriter(maps: List[Mapping]) -> Result[Rewriter, Error] {
  var pairs: List[MapPair] = []
  for m in maps {
    if m.from == m.to { continue }
    pairs += [MapPair(key: m.from, to: m.to)]
    let jf = json_escape(m.from)
    if jf != m.from {
      pairs += [MapPair(key: jf, to: json_escape(m.to))]
    }
  }
  var sorted: List[MapPair] = []
  for p in pairs {
    var pos = sorted.len()
    var j = 0
    while j < sorted.len() {
      if utf16_len(p.key) > utf16_len(sorted[j].key) {
        pos = j
        break
      }
      j += 1
    }
    sorted = sorted[0..pos] + [p] + sorted[pos..]
  }
  var table: Map[Str] = {}
  for p in sorted {
    table[p.key] = p.to
  }
  if sorted.is_empty() {
    return Ok(Rewriter(pattern: Identity, table: table))
  }
  let keys = [re_escape_key(p.key) for p in sorted]
  let pattern = "(" + keys.join(separator: "|") + ")(?![A-Za-z0-9._-])"
  match regex.compile(pattern) {
    Ok(compiled) => Ok(Rewriter(pattern: Compiled(compiled), table: table))
    Err(failure) => Err(failure)
  }
}

proc rewrite_text(rw: Rewriter, text: Str) -> Str {
  match rw.pattern {
    Identity => text
    Compiled(re) => {
      let matches = re.find(text)
      if matches.is_empty() { return text }
      var out = ""
      var cur = 0
      for m in matches {
        if m.start > cur {
          out += text.byte_slice(cur, m.start - cur)
        }
        let replacement = match rw.table.get(m.text) {
          Ok(v) => v
          Err(_) => m.text
        }
        out += replacement
        cur = m.end
      }
      if cur < text.byte_len() {
        out += text.byte_slice(cur, text.byte_len() - cur)
      }
      out
    }
  }
}

proc text_path(src: Str) -> Bool {
  let lower = src.lower()
  lower.ends_with(".jsonl") or lower.ends_with(".json") or lower.ends_with(".txt") or lower.ends_with(".md") or lower.ends_with(".log")
}

proc first_cwd(path: Str) -> Str? {
  let re = match CWD_RE {
    Ok(compiled) => compiled
    Err(_) => { return null }
  }
  let prefix = match Path(path).read_prefix(4 * 1024 * 1024) {
    Ok(bytes) => bytes
    Err(_) => { return null }
  }
  let text = prefix.decode_lossy()
  let caps = re.captures(text)
  if caps.len() < 2 { return null }
  let quoted = "\"" + caps[1] + "\""
  match json.decode(quoted) {
    Ok(v) => match v.require(Str) {
      Ok(s) => s
      Err(_) => null
    }
    Err(_) => null
  }
}

proc round_ms_ns(ns: Int) -> Result[Int, Error] {
  let ms = (ns.float() / 1000000.0).round()?
  Ok(ms * 1000000)
}

proc mkdir_private(dir: Str) -> Result[Unit, Error] {
  let target = abs_path(dir)?
  let target_kind = Path(target).kind(follow_symlinks: true)? ?? "missing"
  if target_kind == "dir" { return Ok(()) }
  var existing = target
  var kind = target_kind
  while kind == "missing" {
    let parent = dirname_posix(existing)
    if parent == existing { break }
    existing = parent
    kind = Path(existing).kind(follow_symlinks: true)? ?? "missing"
  }
  if kind != "dir" {
    return Err(FileError.Failed(f"{dir}: exists and is not a directory"))
  }
  let root = fs.open_root(Path(existing))?
  let rel = relative_path(existing, target)?
  let rel_path: RelPath = fp"{rel}".require()?
  root.mkdir(rel_path, mode: 0o700, parents: true)?
  root.close()?
  Ok(())
}

proc write_file_mode(dst: Str, data: Bytes, mode: Int) -> Result[Unit, Error] {
  let exists = match Path(dst).exists() {
    Ok(present) => present
    Err(_) => false
  }
  if exists {
    Path(dst).write(data)?
  } else {
    Path(dst).write(data, mode: mode)?
  }
  Ok(())
}

proc files_under(dir: Str, rel: Str = "") -> List[Str] {
  var out: List[Str] = []
  let target = if rel == "" { dir } else { join_path(dir, rel) }
  var names = readdir_names(target)
  names = names |> sort()
  for n in names {
    let r = if rel == "" { n } else { rel + "/" + n }
    let st = lstat(join_path(dir, r))
    if st == null { continue }
    let info = st ?? StatInfo(kind: "other", size: 0)
    if info.kind == "dir" {
      out += files_under(dir, r)
    } else if info.kind == "file" {
      out += [r]
    }
  }
  out
}

proc copy_rewritten(src: Str, dst: Str, rw: Rewriter) -> Result[CopyResult, Error] {
  let st = fs.stat(Path(src), follow_symlinks: true)?
  let buf = Path(src).read_bytes()?
  let zero = bytes.from_ints([0])?
  let is_text = text_path(src) and buf.find(zero) == null
  let out = if is_text {
    bytes.from_text(rewrite_text(rw, buf.decode_lossy()))
  } else {
    buf
  }
  mkdir_private(dirname_posix(dst))?
  Path(dst).write(out, mode: 0o600)?
  let atime = round_ms_ns(st.atime_ns)?
  let mtime = round_ms_ns(st.mtime_ns)?
  fs.set_times(Path(dst), atime_ns: atime, mtime_ns: mtime)?
  Ok(CopyResult(bytes: out.len(), mtime_ns: st.mtime_ns))
}

proc recent_sessions(sessions: List[Session]) -> List[Recent] {
  var top: List[Session] = []
  for s in sessions {
    var pos = top.len()
    var j = 0
    while j < top.len() {
      if s.mtime_ns > top[j].mtime_ns {
        pos = j
        break
      }
      j += 1
    }
    if pos < 5 {
      top = top[0..pos] + [s] + top[pos..]
      if top.len() > 5 { top = top[0..5] }
    }
  }
  [Recent(id: s.id, dir: s.dir) for s in top]
}

proc codex_recent(found: List[Found]) -> List[Recent] {
  var top: List[Found] = []
  for f in found {
    if f.archived { continue }
    var pos = top.len()
    var j = 0
    while j < top.len() {
      if locale_compare(f.name, top[j].name) > 0 {
        pos = j
        break
      }
      j += 1
    }
    if pos < 5 {
      top = top[0..pos] + [f] + top[pos..]
      if top.len() > 5 { top = top[0..5] }
    }
  }
  [Recent(id: f.id, dir: f.dir) for f in top]
}

proc claude(maps: List[Mapping], rw: Rewriter, out: Str, home: Str) -> Result[ClaudeRes, Error] {
  let config = env.get("CLAUDE_CONFIG_DIR") ?? ""
  let root = if config != "" { config } else { join_path(home, ".claude") }
  let projects_dir = join_path(root, "projects")
  var projects: List[ProjectRes] = []
  var sessions: List[Session] = []
  var total_bytes = 0
  var prefixes = [claude_project_name(m.from) for m in maps]
  let names = sorted_names(projects_dir)
  for name in names {
    var matches_prefix = false
    for prefix in prefixes {
      if name == prefix or name.starts_with(prefix + "-") {
        matches_prefix = true
        break
      }
    }
    if !matches_prefix { continue }
    let dir = join_path(projects_dir, name)
    let st = lstat(dir)
    if st == null or (st ?? StatInfo(kind: "other", size: 0)).kind != "dir" { continue }
    let files = files_under(dir)
    var cwd: Str? = null
    for f in files {
      if f.ends_with(".jsonl") {
        cwd = first_cwd(join_path(dir, f))
        if cwd != null and cwd != "" { break }
      }
    }
    let has_cwd = cwd != null and cwd != ""
    var to: Str? = null
    if has_cwd {
      to = map_path(maps, cwd ?? "")
    } else {
      var exact: Mapping? = null
      for m in maps {
        if claude_project_name(m.from) == name {
          exact = m
          break
        }
      }
      if exact != null { to = (exact ?? Mapping(from: "", to: "")).to }
    }
    if to == null { continue }
    let to_dir = to ?? ""
    let new_name = claude_project_name(to_dir)
    var bytes_total = 0
    for f in files {
      let result = copy_rewritten(join_path(dir, f), join_path(join_path(join_path(out, ".claude"), "projects"), join_path(new_name, f)), rw)?
      bytes_total += result.bytes
      if f.find("/") == null and f.ends_with(".jsonl") {
        sessions += [Session(id: f.byte_slice(0, f.byte_len() - 6), mtime_ns: result.mtime_ns, dir: to_dir)]
      }
    }
    projects += [ProjectRes(from: if has_cwd { cwd ?? "" } else { name }, to: to_dir, dir: new_name, files: files.len(), bytes: bytes_total)]
    total_bytes += bytes_total
  }
  let recent = recent_sessions(sessions)

  var history_lines = 0
  let hist = join_path(root, "history.jsonl")
  let hist_exists = match Path(hist).exists() {
    Ok(present) => present
    Err(_) => false
  }
  if hist_exists {
    let raw = Path(hist).read_bytes()?.decode_lossy()
    var lines: List[Str] = []
    for line in raw.split(separator: "\n") {
      if line.trim() == "" { continue }
      match json.decode(line) {
        Ok(o) => {
          if (json.encode(o) ?? "") == "null" {
            return Err(FileError.Failed("Cannot read properties of null (reading 'project')"))
          }
          let to_text: Str? = match o.require(Map[Any]) {
            Ok(obj) => match obj.get("project") {
              Ok(v) => match v.require(Str) {
                Ok(project) => map_path(maps, project)
                Err(_) => null
              }
              Err(_) => null
            }
            Err(_) => null
          }
          if to_text == null { continue }
          lines += [rewrite_text(rw, line)]
        }
        Err(_) => {}
      }
    }
    if !lines.is_empty() {
      let dst = join_path(join_path(join_path(out, ".cache"), "instabox-move-repo"), "claude-history.jsonl")
      mkdir_private(dirname_posix(dst))?
      write_file_mode(dst, bytes.from_text(lines.join(separator: "\n") + "\n"), 0o600)?
      history_lines = lines.len()
    }
  }
  Ok(ClaudeRes(projects: projects, sessions: sessions.len(), bytes: total_bytes, recent: recent, historyLines: history_lines))
}

proc codex(maps: List[Mapping], rw: Rewriter, out: Str, home: Str) -> Result[CodexRes, Error] {
  let config = env.get("CODEX_HOME") ?? ""
  let root = if config != "" { config } else { join_path(home, ".codex") }
  var total_bytes = 0
  var ids: Map[Bool] = {}
  var id_count = 0
  var found: List[Found] = []
  for sub in ["sessions", "archived_sessions"] {
    let dir = join_path(root, sub)
    for f in files_under(dir) {
      let parts = f.split(separator: "/")
      let base = parts[parts.len() - 1]
      if !ROLLOUT_RE.matches(base) { continue }
      let cwd = first_cwd(join_path(dir, f))
      let has_cwd = cwd != null and cwd != ""
      var mapped: Str? = null
      if has_cwd { mapped = map_path(maps, cwd ?? "") }
      if !has_cwd or mapped == null { continue }
      let mapped_dir = mapped ?? ""
      let result = copy_rewritten(join_path(dir, f), join_path(join_path(join_path(out, ".codex"), sub), f), rw)?
      total_bytes += result.bytes
      let caps = UUID_RE.captures(base)
      let id: Str? = if caps.len() >= 2 { caps[1] } else { null }
      if id != null {
        let key = id ?? ""
        if !(ids.get(key) ?? false) {
          ids[key] = true
          id_count += 1
        }
      }
      found += [Found(id: id ?? base, name: base, archived: sub != "sessions", dir: mapped_dir)]
    }
  }
  let recent = codex_recent(found)

  var history_lines = 0
  let hist = join_path(root, "history.jsonl")
  let hist_exists = match Path(hist).exists() {
    Ok(present) => present
    Err(_) => false
  }
  if id_count > 0 and hist_exists {
    let raw = Path(hist).read_bytes()?.decode_lossy()
    var lines: List[Str] = []
    for line in raw.split(separator: "\n") {
      if line.trim() == "" { continue }
      match json.decode(line) {
        Ok(o) => {
          let sid: Str? = match o.require(Map[Any]) {
            Ok(obj) => match obj.get("session_id") {
              Ok(v) => match v.require(Str) {
                Ok(s) => s
                Err(_) => null
              }
              Err(_) => null
            }
            Err(_) => null
          }
          if sid != null and (ids.get(sid ?? "") ?? false) {
            lines += [rewrite_text(rw, line)]
          }
        }
        Err(_) => {}
      }
    }
    if !lines.is_empty() {
      let dst = join_path(join_path(join_path(out, ".cache"), "instabox-move-repo"), "codex-history.jsonl")
      mkdir_private(dirname_posix(dst))?
      write_file_mode(dst, bytes.from_text(lines.join(separator: "\n") + "\n"), 0o600)?
      history_lines = lines.len()
    }
  }
  Ok(CodexRes(sessions: found.len(), bytes: total_bytes, recent: recent, historyLines: history_lines))
}

proc stage_history(maps: List[Mapping], out: Str, home: Str, do_claude: Bool, do_codex: Bool) -> Result[StageRes, Error] {
  let rw = make_rewriter(maps)?
  mkdir_private(out)?
  var claude_res: ClaudeRes? = null
  if do_claude {
    let result = claude(maps, rw, out, home)?
    claude_res = result
  }
  var codex_res: CodexRes? = null
  if do_codex {
    let result = codex(maps, rw, out, home)?
    codex_res = result
  }
  let apply = join_path(join_path(join_path(out, ".cache"), "instabox-move-repo"), "apply-history.sh")
  mkdir_private(dirname_posix(apply))?
  write_file_mode(apply, bytes.from_text(APPLY), 0o700)?
  let entries = sorted_names(out)
  Ok(StageRes(maps: maps, claude: claude_res, codex: codex_res, entries: entries))
}

proc field_str(m: Map[Any], key: Str) -> Result[Str, Error] {
  let value = m.get(key)?
  match value.require(Str) {
    Ok(s) => Ok(s)
    Err(failure) => Err(failure)
  }
}

proc maps_from_plan(plan: Any) -> Result[List[Mapping], Error] {
  let root = match plan.require(Map[Any]) {
    Ok(m) => m
    Err(failure) => { return Err(failure) }
  }
  let main_value = match root.get("main") {
    Ok(v) => v
    Err(failure) => { return Err(failure) }
  }
  let main_map = match main_value.require(Map[Any]) {
    Ok(m) => m
    Err(failure) => { return Err(failure) }
  }
  var maps: List[Mapping] = [
    Mapping(from: field_str(main_map, "src")?, to: field_str(main_map, "box")?),
  ]
  match root.get("worktrees") {
    Ok(wv) => {
      if (json.encode(wv) ?? "") != "null" {
        let list = match wv.require(List[Any]) {
          Ok(l) => l
          Err(failure) => { return Err(failure) }
        }
        for item in list {
          let wm = match item.require(Map[Any]) {
            Ok(m) => m
            Err(failure) => { return Err(failure) }
          }
          let move = match wm.get("move") {
            Ok(mv) => match mv.require(Bool) {
              Ok(b) => b
              Err(_) => false
            }
            Err(_) => false
          }
          if move {
            maps += [Mapping(from: field_str(wm, "src")?, to: field_str(wm, "box")?)]
          }
        }
      }
    }
    Err(_) => {}
  }
  Ok(maps)
}

proc read_plan(path: Str) -> Result[List[Mapping], Error] {
  let bytes = match Path(path).read_bytes() {
    Ok(b) => b
    Err(failure) => {
      let kind = match Path(path).kind(follow_symlinks: true) {
        Ok(k) => k ?? "missing"
        Err(_) => "missing"
      }
      if kind == "missing" {
        return Err(FileError.Failed(f"ENOENT: no such file or directory, open '{path}'"))
      }
      if kind == "dir" {
        return Err(FileError.Failed("EISDIR: illegal operation on a directory, read"))
      }
      return Err(failure)
    }
  }
  let text = bytes.decode_lossy()
  match json.decode(text) {
    Ok(value) => maps_from_plan(value)
    Err(failure) => {
      if failure.message == "unexpected end of file" {
        Err(FileError.Failed("Unexpected end of JSON input"))
      } else {
        Err(FileError.Failed(failure.message))
      }
    }
  }
}

proc mapping_jval(m: Mapping) -> JVal {
  JObj([
    JField(key: "from", value: JStr(m.from)),
    JField(key: "to", value: JStr(m.to)),
  ])
}

proc project_jval(p: ProjectRes) -> JVal {
  JObj([
    JField(key: "from", value: JStr(p.from)),
    JField(key: "to", value: JStr(p.to)),
    JField(key: "dir", value: JStr(p.dir)),
    JField(key: "files", value: JInt(p.files)),
    JField(key: "bytes", value: JInt(p.bytes)),
  ])
}

proc recent_jval(r: Recent) -> JVal {
  JObj([
    JField(key: "id", value: JStr(r.id)),
    JField(key: "dir", value: JStr(r.dir)),
  ])
}

proc claude_jval(c: ClaudeRes) -> JVal {
  JObj([
    JField(key: "projects", value: JArr([project_jval(p) for p in c.projects])),
    JField(key: "sessions", value: JInt(c.sessions)),
    JField(key: "bytes", value: JInt(c.bytes)),
    JField(key: "recent", value: JArr([recent_jval(r) for r in c.recent])),
    JField(key: "historyLines", value: JInt(c.historyLines)),
  ])
}

proc codex_jval(c: CodexRes) -> JVal {
  JObj([
    JField(key: "sessions", value: JInt(c.sessions)),
    JField(key: "bytes", value: JInt(c.bytes)),
    JField(key: "recent", value: JArr([recent_jval(r) for r in c.recent])),
    JField(key: "historyLines", value: JInt(c.historyLines)),
  ])
}

proc stage_jval(s: StageRes, out_rel: Str) -> JVal {
  JObj([
    JField(key: "maps", value: JArr([mapping_jval(m) for m in s.maps])),
    JField(key: "claude", value: if s.claude != null { claude_jval(s.claude ?? ClaudeRes(projects: [], sessions: 0, bytes: 0, recent: [], historyLines: 0)) } else { JNull }),
    JField(key: "codex", value: if s.codex != null { codex_jval(s.codex ?? CodexRes(sessions: 0, bytes: 0, recent: [], historyLines: 0)) } else { JNull }),
    JField(key: "entries", value: JArr([JStr(e) for e in s.entries])),
    JField(key: "out", value: JStr(out_rel)),
  ])
}

proc write_cli(msg: Str) -> Result[Unit, Error] {
  io.write_stderr(f"history: {msg}\n")
}

proc main() -> Result[Int, Error] {
  var maps: List[Mapping] = []
  var out: Str? = null
  var do_claude = true
  var do_codex = true
  var i = 0
  while i < args.len() {
    let a = args[i]
    if a == "--no-claude" {
      do_claude = false
      i += 1
    } else if a == "--no-codex" {
      do_codex = false
      i += 1
    } else if a == "-h" or a == "--help" {
      io.write_stdout(USAGE)?
      return Ok(0)
    } else if a == "--plan" or a == "--map" or a == "--out" {
      if i + 1 >= args.len() {
        write_cli(f"{a} needs a value")?
        return Ok(2)
      }
      let v = args[i + 1]
      if a == "--plan" {
        match read_plan(v) {
          Ok(ms) => { maps += ms }
          Err(failure) => {
            write_cli(failure.message)?
            return Ok(2)
          }
        }
      } else if a == "--map" {
        let eq = v.find("=")
        if eq == null or (eq ?? 0) <= 0 {
          write_cli(f"--map wants LOCAL=BOX, got {v}")?
          return Ok(2)
        }
        let idx = eq ?? 0
        maps += [Mapping(from: v.byte_slice(0, idx), to: v.byte_slice(idx + 1))]
      } else {
        out = v
      }
      i += 2
    } else {
      write_cli(f"unknown argument {a}")?
      return Ok(2)
    }
  }
  if out == null or out == "" or maps.is_empty() {
    write_cli("--out and --plan (or --map) are required")?
    return Ok(2)
  }
  let out_dir = out ?? ""
  var all: List[Mapping] = []
  for m in maps {
    all += [m]
    match Path(m.from).resolve() {
      Ok(resolved) => {
        let r = resolved.display()
        if r != m.from {
          all += [Mapping(from: r, to: m.to)]
        }
      }
      Err(_) => {}
    }
  }
  let home = env.get("HOME") ?? ""
  match stage_history(all, out_dir, home, do_claude, do_codex) {
    Ok(res) => {
      let rel = relative_path(cwd_str()?, out_dir)?
      let out_rel = if rel == "" { "." } else { rel }
      let text = pretty_json(stage_jval(res, out_rel), 0) + "\n"
      io.write_stdout(text)?
      Ok(0)
    }
    Err(failure) => {
      io.write_stderr(f"{failure.message}\n")?
      Ok(1)
    }
  }
}

let code = main()?
exit code
