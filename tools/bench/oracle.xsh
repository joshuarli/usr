##! Expectations the bench workloads are validated against: home trees, ownership proofs, link manifests, plan inventories and the backlog fixture.

use sync_links
use sync_ownership

## A run whose output or resulting state does not match what the fixture declares.
export error BenchError = Invalid(message: Str)

## The tickets a generated backlog holds.
export const TICKETS = 200
## The link target the edited document points at and no file provides.
export const BROKEN_LINK = "missing-bench-target.md"
## The document the docs fixture adds a broken link to.
export const EDITED_DOC = "bench-notes.md"
## A user file in a links home that sync must leave alone.
export const HOME_SENTINEL = ".bench-sentinel"
## A user file in a tools home that sync must leave alone.
export const BIN_SENTINEL = ".local/bin/bench-sentinel"
## The text of the sentinel files.
export const SENTINEL_TEXT = "unrelated user data\n"
## The text of every fake tool payload.
export const PAYLOAD_TEXT = "#!/bin/sh\nexit 0\n"
## Where a home caches locked tool payloads.
export const CACHE = ".local/share/buildlib/cache"
## The ownership record sync keeps in a home.
export const OWNED = ".local/state/sync/dl-owned"
## The tools the tools rows install.
export const TOOLS = ["fd", "git", "gluon", "python3"]
const STATE_FILES = [OWNED, OWNED + ".lock", OWNED + ".verified.json"]
const RETIRED_SERVER_ENTRIES = ["fs"]
const BRIDGE_CLEANUP_TASKS = ["claude-mcp", "pi-mcp", "opencode-mcp"]
const TICKET_ID = rx"^[A-Z]+-[0-9]+$"
const TICKET_PRIORITY = rx"^P[0-9]$"
const TRAILING_SPACE = rx"\s+$"

type Ticket = {rank: Int, text: Str}

## One locked tool: where it is published and the files its payload holds.
export type Locked = {tool: Str, repository: Str, version: Str, members: List[Str]}

## The tools the offline lock declares, each installed from its cached payload.
export const LOCKED = [
  Locked(tool: "fd", repository: "laputa-systems/fd", version: "", members: ["fd"]),
  Locked(tool: "gluon", repository: "laputa-systems/gluon", version: "", members: ["gluon-build", "meson", "ninja"]),
  Locked(tool: "git", repository: "laputa-systems/git-build", version: "2.50.0",
         members: ["bin/git", "bin/git-shell", "bin/git-upload-archive", "bin/git-upload-pack", "bin/git-receive-pack"]),
  Locked(tool: "cpython", repository: "laputa-systems/python-build", version: "3.15.1", members: ["bin/python3.15"]),
]

type Launcher = {name: Str, member: Str}

type Layout = {key: Str, shared: Str, launchers: List[Launcher]}

## What a path in a scratch home is.
export enum Kind: Str { Regular = "file", Directory = "dir", Link = "symlink", Special = "special" }

## One observed or expected path; absent data means the bytes are not checked.
export type Entry = {kind: Kind, text: Str, data: Bytes?, executable: Bool}

## An observed path with the identity the filesystem gives it.
export type Identity = {entry: Entry, ino: Int, mtime_ns: Int}

## A home tree and the ownership records its state files must hold.
export type Expected = {files: Map[Entry], records: Map[Str]}

## One declared link: the file or directory it names, whether a marker made it a directory link, and a fixed link text.
export type LinkDecl = {source: Str, directory: Bool, text: Str?}

## An expected or observed directory.
export pure dir_entry() -> Entry { Entry(kind: Directory, text: "", data: null, executable: false) }

## An expected or observed symlink with its text.
export pure link_entry(text: Str) -> Entry { Entry(kind: Link, text: text, data: null, executable: false) }

## An expected or observed file; absent data is not compared.
export pure file_entry(data: Bytes?, executable: Bool) -> Entry { Entry(kind: Regular, text: "", data: data, executable: executable) }

## The bytes of the sentinel files.
export pure sentinel_data() -> Bytes { bytes.from_text(SENTINEL_TEXT) }

## The bytes of every fake tool payload.
export pure payload_data() -> Bytes { bytes.from_text(PAYLOAD_TEXT) }

pure kind_name(kind: Kind) -> Str {
  match kind {
    Regular => "file"
    Directory => "dir"
    Link => "symlink"
    Special => "special"
  }
}

## Fail the run with the message unless the condition holds.
export proc expect(condition: Bool, message: Str) -> Result[Unit, Error] {
  return Err(BenchError.Invalid(message)) when !condition
  Ok()
}

## The key a locked tool payload is cached under.
export pure digest(key: Str) -> Str { bytes.from_text(key).sha256().hex() }

pure layout_of(tool: Str) -> Layout {
  match tool {
    "fd" => Layout(key: "fd", shared: "", launchers: [Launcher(name: "fd", member: "fd")])
    "git" => Layout(key: "git", shared: "git", launchers: [Launcher(name: "git", member: "bin/git"), Launcher(name: "git-shell", member: "bin/git-shell"),
      Launcher(name: "git-upload-archive", member: "bin/git-upload-archive"), Launcher(name: "git-upload-pack", member: "bin/git-upload-pack"),
      Launcher(name: "git-receive-pack", member: "bin/git-receive-pack")])
    "gluon" => Layout(key: "gluon", shared: "gluon", launchers: [Launcher(name: "gluon-build", member: "gluon-build"),
      Launcher(name: "meson", member: "meson"), Launcher(name: "ninja", member: "ninja")])
    else => Layout(key: "cpython", shared: "", launchers: [Launcher(name: "python3", member: "bin/python3.15"), Launcher(name: "python3.15", member: "bin/python3.15")])
  }
}

pure head(items: List[Str], limit: Int) -> List[Str] {
  var kept: List[Str] = []
  for item in items {
    break when kept.len() >= limit
    kept = kept.push(item)
  }
  kept
}

## Fail the run unless there are no problems.
export proc reject(problems: List[Str], what: Str) -> Result[Unit, Error] {
  expect(problems.is_empty(), f"{what}: {problems.len()} problems, first: " + head(problems, 5).join(separator: "; "))
}

## The directory part of a slash-separated path, empty when there is none.
export pure dirname(text: Str) -> Str {
  let parts = text.split("/")
  if parts.len() <= 1 { "" } else { parts[0..-1].join(separator: "/") }
}

## The last component of a slash-separated path.
export pure basename(text: Str) -> Str {
  let parts = text.split("/")
  parts[parts.len() - 1]
}

pure components(text: Str) -> List[Str] {
  var found: List[Str] = []
  for part in text.split("/") {
    continue when part == "" or part == "."
    if part == ".." {
      if !found.is_empty() { found = found[0..-1] }
      continue
    }
    found = found.push(part)
  }
  found
}

## The relative path from start to target, as posixpath.relpath spells it.
export pure relpath(target: Str, start: Str) -> Str {
  let to = components(target)
  let from_start = components(start)
  var common = 0
  while common < to.len() and common < from_start.len() and to[common] == from_start[common] { common += 1 }
  var parts: List[Str] = []
  for step in range(common, from_start.len()) { parts = parts.push("..") }
  for index in range(common, to.len()) { parts = parts.push(to[index]) }
  if parts.is_empty() { "." } else { parts.join(separator: "/") }
}

## The proper ancestors of every path.
export pure parents(members: List[Str]) -> Set[Str] {
  var found: Set[Str] = set.empty()
  for member in members {
    let parts = member.split("/")
    for count in range(1, parts.len()) { found = found.add(parts[0..count].join(separator: "/")) }
  }
  found
}

## What is in the first set and not the second, sorted.
export pure only_in(first: Set[Str], second: Set[Str]) -> List[Str] {
  [item for item in first.to_list() if item not in second] |> sort()
}

## Fingerprint paths the way sync's ownership manifest does, or null for one that is missing or not of its claimed kind.
export proc fingerprints(claims: Map[Str]) -> Result[Map[Str?], Error] {
  var values: Map[Str?] = {}
  for claim in claims {
    values = values.set(claim.key, sync_ownership.fingerprint(Path(claim.key), claim.value)?)
  }
  Ok(values)
}

proc observe_into(directory: Path, prefix: Str, found: Map[Entry]) -> Result[Map[Entry], Error] {
  var seen = found
  for child in fs.children(directory, ordered: true)? {
    let rel = if prefix == "" { child.name } else { f"{prefix}/{child.name}" }
    let stat = fs.stat(child.path, follow_symlinks: false)?
    match stat.kind {
      "symlink" => { seen = seen.set(rel, link_entry(f"{child.path.readlink()?}")) }
      "dir" => {
        seen = seen.set(rel, dir_entry())
        seen = observe_into(child.path, rel, seen)?
      }
      "file" => { seen = seen.set(rel, file_entry(child.path.read_bytes()?, stat.mode.bit_and(73) != 0)) }
      else => { seen = seen.set(rel, Entry(kind: Special, text: "", data: null, executable: false)) }
    }
  }
  Ok(seen)
}

## Every path under a root, links not followed.
export proc observe(root: Path) -> Result[Map[Entry], Error] {
  observe_into(root, "", {})
}

## Every observed path with its inode and modification time.
export proc identities(root: Path) -> Result[Map[Identity], Error] {
  var found: Map[Identity] = {}
  for seen in observe(root)? {
    let stat = fs.stat(fp"{root}/{seen.key}", follow_symlinks: false)?
    found = found.set(seen.key, Identity(entry: seen.value, ino: stat.ino, mtime_ns: stat.mtime_ns))
  }
  Ok(found)
}

pure with_parents(files: Map[Entry]) -> Map[Entry] {
  var all = files
  for rel in parents(files.keys()).to_list() { all = all.set(rel, dir_entry()) }
  all
}

## What differs between an expected and an observed tree.
export proc tree_problems(expected: Map[Entry], observed: Map[Entry]) -> Result[List[Str], Error] {
  var problems: List[Str] = []
  for want in expected {
    if want.key not in observed { problems = problems.push(f"missing {want.key}") }
  }
  for got in observed {
    if got.key not in expected { problems = problems.push(f"unexpected {got.key} ({kind_name(got.value.kind)})") }
  }
  for want in expected {
    continue when want.key not in observed
    let got = observed.get(want.key)?
    if want.value.kind != got.kind {
      problems = problems.push(f"{want.key} is a {kind_name(got.kind)}, expected a {kind_name(want.value.kind)}")
    } else if want.value.kind == Link and want.value.text != got.text {
      problems = problems.push(f"{want.key} points to {got.text}, expected {want.value.text}")
    } else if want.value.kind == Regular and want.value.data != null and (want.value.data != got.data or want.value.executable != got.executable) {
      problems = problems.push(f"{want.key} has unexpected bytes or mode")
    }
  }
  Ok(problems)
}

type Proof = {kind: Str, fingerprint: Str?}

type Manifest = {schema: Int, entries: Map[Any]}

## What is wrong with the ownership records and proofs a home holds for the paths it should own.
export proc ownership_problems(home: Path, records: Map[Str]) -> Result[List[Str], Error] {
  let owned = fp"{home}/{OWNED}"
  let manifest = fp"{home}/{OWNED}.verified.json"
  var problems: List[Str] = []
  if !regular(owned) or !regular(manifest) { return Ok([f"ownership state missing under {owned}"]) }
  let lines = [line for line in owned.read_text()?.lines() if line != ""]
  var wanted: List[Str] = []
  for record in records { wanted = wanted.push(f"{record.value}\t{home}/{record.key}") }
  let ordered = wanted |> sort()
  if (lines |> sort()) != ordered {
    let have = set.from(lines)
    let need = set.from(wanted)
    problems = problems + [f"ownership record missing: {item.replace("\t", with: " ")}" for item in only_in(need, have)]
    problems = problems + [f"ownership record unexpected: {item.replace("\t", with: " ")}" for item in only_in(have, need)]
    if lines.len() != have.len() { problems = problems.push("ownership records repeat") }
  }
  let value = match json.decode(manifest.read_text()?) {
    Ok(decoded) => decoded
    Err(_) => { return Ok(problems.push("ownership manifest is not a schema 1 object")) }
  }
  let parsed = match value.require(Manifest) {
    Ok(decoded) => decoded
    Err(_) => { return Ok(problems.push("ownership manifest is not a schema 1 object")) }
  }
  return Ok(problems.push("ownership manifest is not a schema 1 object")) when parsed.schema != 1
  var proven: Map[Str] = {}
  for record in records {
    if record.value == "F" or record.value == "D" { proven = proven.set(f"{home}/{record.key}", record.value) }
  }
  var present: Map[Str] = {}
  for claim in proven {
    if claim.key not in parsed.entries { problems = problems.push(f"verified manifest missing {claim.key}") } else { present = present.set(claim.key, claim.value) }
  }
  for entry in parsed.entries {
    if entry.key not in proven { problems = problems.push(f"verified manifest unexpected {entry.key}") }
  }
  for found in fingerprints(present)? {
    let expected = json.encode({fingerprint: found.value, kind: present.get(found.key)?})?
    if json.encode(parsed.entries.get(found.key)?)? != expected {
      problems = problems.push(f"verified manifest entry for {found.key} does not match the live object")
    }
  }
  Ok(problems)
}

## Fail the run unless a home tree and its ownership records are exactly as expected; a directory named in empty_ok may be left empty.
export proc check_home(home: Path, files: Map[Entry], records: Map[Str], what: Str, empty_ok: List[Str]) -> Result[Unit, Error] {
  var seen = observe(home)?
  for rel in empty_ok {
    if rel in seen and seen.get(rel)? == dir_entry() {
      var occupied = false
      for other in seen {
        if other.key.starts_with(rel + "/") { occupied = true }
      }
      if !occupied { seen = seen.remove(rel) }
    }
  }
  reject(tree_problems(with_parents(files), seen)? + ownership_problems(home, records)?, what)
}

pure state_entries() -> Map[Entry] {
  var found: Map[Entry] = {}
  for rel in STATE_FILES { found = found.set(rel, file_entry(null, false)) }
  found
}

## The tree and ownership records a home holds once the links are applied beside the sentinels.
export proc links_layout(texts: Map[Str], sentinels: Map[Bytes]) -> Expected {
  var files: Map[Entry] = {}
  for text in texts { files = files.set(text.key, link_entry(text.value)) }
  for sentinel in sentinels { files = files.set(sentinel.key, file_entry(sentinel.value, false)) }
  for state in state_entries() { files = files.set(state.key, state.value) }
  let created = only_in(parents(texts.keys()), parents(STATE_FILES + sentinels.keys()))
  var records: Map[Str] = {}
  for text in texts { records = records.set(text.key, "F") }
  for rel in created { records = records.set(rel, "E") }
  Expected(files: files, records: records)
}

## Fail the run unless a linked home holds exactly the links and sentinels.
export proc check_links_home(home: Path, texts: Map[Str], sentinels: Map[Bytes], empty_ok: List[Str]) -> Result[Unit, Error] {
  let layout = links_layout(texts, sentinels)
  check_home(home.resolve()?, layout.files, layout.records, "linked home", empty_ok)
}

## The tree and ownership records a home holds once the locked tools are installed beside the sentinels.
export proc tools_layout(home: Path, sentinels: Map[Bytes]) -> Expected {
  var files: Map[Entry] = {}
  for sentinel in sentinels { files = files.set(sentinel.key, file_entry(sentinel.value, false)) }
  for state in state_entries() { files = files.set(state.key, state.value) }
  var records: Map[Str] = {}
  records = records.set(".local/state/dl", "E")
  for locked in LOCKED {
    for member in locked.members {
      files = files.set(f"{CACHE}/{locked.tool}/{digest(locked.tool)}/{member}", file_entry(payload_data(), true))
    }
  }
  files = files.set(f"{CACHE}/cpython/{digest("cpython")}/bin/python3", link_entry("python3.15"))
  for tool in TOOLS {
    let layout = layout_of(tool)
    let payload = f"{CACHE}/{layout.key}/{digest(layout.key)}"
    var base = payload
    records = records.set(payload, "D")
    records = records.set(f".local/state/dl/{tool}", "F")
    files = files.set(f".local/state/dl/{tool}", file_entry(bytes.from_text(digest(layout.key) + "\n"), false))
    if layout.shared != "" {
      let current = f".local/share/{layout.shared}/current"
      base = current
      files = files.set(current, link_entry(f"{home}/{payload}"))
      records = records.set(current, "F")
      records = records.set(f".local/share/{layout.shared}", "E")
    }
    for launcher in layout.launchers {
      files = files.set(f".local/bin/{launcher.name}", link_entry(f"{home}/{base}/{launcher.member}"))
      records = records.set(f".local/bin/{launcher.name}", "F")
    }
  }
  Expected(files: files, records: records)
}

## Fail the run unless a tools home holds exactly the installed tools and sentinels.
export proc check_tools_home(home: Path, sentinels: Map[Bytes]) -> Result[Unit, Error] {
  let real = home.resolve()?
  let layout = tools_layout(real, sentinels)
  check_home(real, layout.files, layout.records, "tools home", [])
}

## Fail the run if a home that should be converged differs from how it was.
export proc check_unchanged(before: Map[Identity], after: Map[Identity]) -> Result[Unit, Error] {
  var changed: List[Str] = []
  for old in before { if old.key not in after { changed = changed.push(f"missing {old.key}") } }
  for now in after { if now.key not in before { changed = changed.push(f"unexpected {now.key}") } }
  for old in before {
    continue when old.key not in after
    if old.value != after.get(old.key)? { changed = changed.push(f"changed {old.key}") }
  }
  reject(changed, "converged home was modified")
}

proc declare(specs: Map[LinkDecl], rel: Str, decl: LinkDecl) -> Result[Map[LinkDecl], Error] {
  expect(rel not in specs, f"link {rel} is declared twice")?
  Ok(specs.set(rel, decl))
}

## Whether a path is a regular file, false when it does not exist.
export proc regular(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: true) {
    Ok(stat) => stat.kind == "file"
    Err(_) => false
  }
}

pure app_lock(name: Str) -> Bool {
  let leaf = basename(name)
  leaf.starts_with(".") and leaf.ends_with(".lock") and leaf.byte_len() > 5
}

proc kept_file(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: false) {
    Ok(stat) => stat.kind == "file" or stat.kind == "symlink"
    Err(_) => false
  }
}

## The links the layered dotfiles declare for a platform, less those of a disabled harness.
export proc link_manifest(root: Path, platform: Str, switches: Map[Bool]) -> Result[Map[LinkDecl], Error] {
  var specs: Map[LinkDecl] = {}
  for layer in [fp"{root}/dotfiles/base", fp"{root}/dotfiles/{platform}"] {
    continue when !layer.is_dir()?
    let base = f"{layer.resolve()?}"
    let listing = run.capture --text git -C $layer -c core.quotePath=false ls-files -z --cached --others --exclude-standard -- .
    expect(listing.status.exit_code()? == 0, f"git ls-files failed in {layer}: {listing.stderr.trim()}")?
    let names = [name for name in listing.stdout.split("\u{0}") if name != ""] |> sort()
    let markers = set.from([dirname(name) for name in names if basename(name) == ".sym-dir"]).to_list()
    let ordered = markers |> sort-by { |marker| {depth: marker.split("/").len() - 1, name: marker} } |> collect()
    var tops: List[Str] = []
    for marker in ordered {
      var inside = false
      for top in tops {
        if marker == top or marker.starts_with(top + "/") { inside = true }
      }
      if !inside { tops = tops.push(marker) }
    }
    for top in tops { specs = declare(specs, top, LinkDecl(source: f"{base}/{top}", directory: true, text: null))? }
    for name in names {
      var inside = false
      for top in tops {
        if name == top or name.starts_with(top + "/") { inside = true }
      }
      if basename(name) != ".sym-dir" and !inside and !app_lock(name) and kept_file(fp"{layer}/{name}") {
        specs = declare(specs, name, LinkDecl(source: f"{base}/{name}", directory: false, text: null))?
      }
    }
  }
  for declared in [[".claude/skills", ".agents/skills"]] {
    if declared[1] in specs {
      let target = specs.get(declared[1])?
      specs = declare(specs, declared[0], LinkDecl(source: target.source, directory: false, text: relpath(declared[1], dirname(declared[0]))))?
    }
  }
  var enabled: Map[LinkDecl] = {}
  for spec in specs {
    if sync_links.context_enabled(spec.key, switches)? { enabled = enabled.set(spec.key, spec.value) }
  }
  Ok(enabled)
}

## What each declared link reads as under a home.
export proc link_texts(specs: Map[LinkDecl], home: Path) -> Result[Map[Str], Error] {
  let real = f"{home.resolve()?}"
  var texts: Map[Str] = {}
  for spec in specs {
    let parent = f"{real}/{dirname(spec.key)}"
    let decl = spec.value
    if decl.text != null {
      texts = texts.set(spec.key, decl.text ?? "")
    } else if !decl.directory and fs.stat(Path(decl.source), follow_symlinks: false)?.kind == "symlink" {
      let raw = f"{Path(decl.source).readlink()?}"
      texts = texts.set(spec.key, if raw.starts_with("/") { relpath(raw, parent) } else { raw })
    } else {
      texts = texts.set(spec.key, relpath(decl.source, parent))
    }
  }
  Ok(texts)
}

## The states each task of the server profile's plan may report on a host.
export pure plan_expectation(declared: List[Str], platform: Str, alpine: Bool, bridge: Bool, disabled: List[Str]) -> Map[List[Str]] {
  var wanted: Map[List[Str]] = {links: ["current"]}
  if platform == "linux" and alpine { wanted = wanted.set("host:alpine", ["apply", "check"]) }
  if platform == "darwin" {
    wanted = wanted.set("host:mac-packages", ["apply", "check"])
    wanted = wanted.set("kache", ["apply", "check", "current"])
  }
  for tool in set.from(declared).to_list() |> sort() {
    continue when tool in RETIRED_SERVER_ENTRIES or (tool in ["prek", "zzz"] and platform != "linux") or tool in disabled
    wanted = wanted.set(f"tool:{tool}", ["apply"])
  }
  if !bridge {
    for name in BRIDGE_CLEANUP_TASKS { wanted = wanted.set(name, ["current"]) }
  }
  wanted
}

pure field_text(task: Map[Any], key: Str) -> Str? {
  match task.get(key) {
    Ok(value) => {
      match value.require(Str) {
        Ok(text) => text
        Err(_) => null
      }
    }
    Err(_) => null
  }
}

pure tally(names: List[Str]) -> Map[Int] {
  var counts: Map[Int] = {}
  for name in names {
    counts = counts.set(name, (counts.get(name) ?? 0) + 1)
  }
  counts
}

## Fail the run unless a plan report holds exactly the expected tasks in allowed states and no conflict.
export proc check_plan(report: Any, wanted: Map[List[Str]]) -> Result[Unit, Error] {
  let fields = match report.require(Map[Any]) {
    Ok(decoded) => decoded
    Err(_) => { return Err(BenchError.Invalid("plan report has no task list")) }
  }
  let tasks = match (fields.get("tasks") ?? null).require(List[Map[Any]]) {
    Ok(decoded) => decoded
    Err(_) => { return Err(BenchError.Invalid("plan report has no task list")) }
  }
  let names = [field_text(task, "name") ?? "None" for task in tasks]
  let seen = tally(names)
  var problems: List[Str] = []
  for name in seen {
    if name.value != 1 { problems = problems.push(f"task {name.key} appears {name.value} times") }
  }
  for name in wanted {
    if name.key not in seen { problems = problems.push(f"task {name.key} is missing") }
  }
  for name in seen {
    if name.key not in wanted { problems = problems.push(f"task {name.key} is unexpected") }
  }
  for task in tasks {
    let name = field_text(task, "name") ?? "None"
    let state = field_text(task, "state") ?? "None"
    if name in wanted {
      let allowed = wanted.get(name)?
      if state not in allowed { problems = problems.push(f"task {name} is {state}, expected {allowed.join(separator: "/")}") }
    }
    if name == "links" and (field_text(task, "detail") ?? "None") != "links match" {
      problems = problems.push(f"links detail is {field_text(task, "detail") ?? "None"}")
    }
  }
  let counts = match (fields.get("counts") ?? {}).require(Map[Int]) {
    Ok(decoded) => decoded
    Err(_) => { return Err(BenchError.Invalid("sync plan: plan counts are not integers")) }
  }
  var nonzero: Map[Int] = {}
  for count in counts {
    if count.value != 0 { nonzero = nonzero.set(count.key, count.value) }
  }
  let states = tally([field_text(task, "state") ?? "None" for task in tasks])
  if nonzero != states or (counts.get("conflict") ?? -1) != 0 {
    problems = problems.push(f"plan counts {json.encode(counts)?} do not match its tasks {json.encode(states)?}")
  }
  reject(problems, "sync plan")
}

## A dependency-free generated backlog built from real ticket bodies and titles.
export proc backlog(source: Str, count: Int, prefix: Str) -> Result[Str, Error] {
  let blocks = source.split("\n### ")
  var bodies: List[Str] = []
  var titles: List[Str] = []
  for block in blocks[1..] {
    continue when "\n" not in block
    let lines = block.split("\n")
    let parts = lines[0].split(" · ", maxsplit: 2)
    if parts.len() == 3 and TICKET_ID.matches(parts[0]) and TICKET_PRIORITY.matches(parts[1]) and parts[2] != "" {
      titles = titles.push(parts[2])
    }
    # The cloned tickets get new IDs; source blockers describe the original backlog, not these copies.
    let body = block.split("\n", maxsplit: 1)[1]
    bodies = bodies.push([line for line in body.split("\n") if !line.starts_with("- **Blocked by:**")].join(separator: "\n"))
  }
  expect(!bodies.is_empty() and bodies.len() == titles.len(), "TODO.md has no parseable tickets to seed the backlog fixture")?
  var tickets: List[Ticket] = []
  for number in range(1, count + 1) {
    let index = (number - 1) % bodies.len()
    let priority = f"P{number % 4 + 1}"
    tickets = tickets.push(Ticket(rank: (number % 4 + 1) * 1000000 + number,
      text: f"### {prefix}-{number} · {priority} · {titles[index]}\n" + TRAILING_SPACE.replace(bodies[index], with: "") + "\n"))
  }
  let ordered = tickets |> sort-by { |ticket| ticket.rank } |> collect()
  Ok(f"Prefix: {prefix}\nNext: {count + 1}\n\n" + [ticket.text for ticket in ordered].join(separator: "\n"))
}
