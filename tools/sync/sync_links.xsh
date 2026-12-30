##! Discover, plan, and apply declared dotfile links with Python sync's ownership and journal formats.

use sync_ownership
use sync_json_text

## Unsafe declarations, refused mutations, and invalid harness policy.
export error LinkError = Invalid | Apply | Policy | Journal

## One declared link or generated file, relative to both its layer and the target home.
export type Spec = {relative: Str, source: Path, layer: Path, directory: Bool, home_text: Str?, content: Str?}

## The ordered declarations found in every active layer.
export type Discovery = {target: Path, sources: List[Path], desired: List[Spec], disabled: List[Spec]}

## A no-follow observation; `kind` is absent, symlink, file, directory or special.
export type Snapshot = {kind: Str, dev: Int, ino: Int, mode: Int, mtime_ns: Int, text: Str?}

## One planned mutation: link, write, prove, replace, prune or forget.
export type Action = {kind: Str, path: Path, before: Snapshot, text: Str?, content: Str?}

## A complete plan; `pending` names journaled links awaiting recovery.
export type Plan = {target: Path, actions: List[Action], conflicts: List[Str], current: Int, pending: List[Path]}

type Pending = {path: Path, target: Path, stage: Str, text: Str, device: Int, inode: Int, journal: Path}
type Journal = {path: Str, target: Str, stage: Str, text: Str, device: Int, inode: Int}
type Ledger = {path: Path, entries: Set[Str], proofs: Map[sync_ownership.Claim]}

## The harness and bridge switches `harnesses.json` must name exactly.
export const SWITCH_IDS = ["antigravity", "claude", "codex", "codex-bridge-worker", "copilot", "deepseek", "devin", "devin-free",
                    "fx", "fx-worker", "grok", "muse", "opencode", "opencode-go", "openrouter", "pi", "pi-codex-api", "subagent-bridge", "vercel-token-pass", "xfx", "xfx-subscription", "xfx-worker"]
## The member of harnesses.json that ranks the bridge routes; the model policy reads and validates it.
export const ROUTE_ORDER = "bridge-route-order"
## Each home context prefix beside the harness switch that owns it.
export const CONTEXT_HARNESSES = [
  [".claude", "claude"], [".codex", "codex"], [".pi", "pi"],
  [".config/opencode", "opencode"], [".config/devin", "devin"], [".gemini", "antigravity"],
  [".copilot", "copilot"], [".fx", "fx"], [".grok", "grok"], [".config/muse", "muse"], [".config/dsh", "deepseek"], [".dsh", "deepseek"],
]
const CODE_DECLARED_LINKS = [[".claude/skills", ".agents/skills"]]
const GENERATED_CONFIGS = [".codex/config.toml", ".claude/settings.json", ".config/muse/settings.json", ".config/opencode/opencode.json"]
const WORK_MCPS = ["devinfra-mcp", "gocd", "hex", "linear", "notion", "sentry", "slack"]
const WORK_PLUGIN = "slack@claude-plugins-official"
const GENERATED_MODE = 420
const LEGACY_UNRECORDED_LINKS = [
  [".claude/AGENTS.md", "../.codex/AGENTS.md"],
  [".claude/CLAUDE.md", "../.codex/AGENTS.md"],
  [".copilot/copilot-instructions.md", "../.codex/AGENTS.md"],
  [".config/devin/AGENTS.md", "../../.codex/AGENTS.md"],
  [".config/muse/AGENTS.md", "../../.codex/AGENTS.md"],
  [".config/opencode/AGENTS.md", "../../.codex/AGENTS.md"],
  [".dsh/AGENTS.md", "../.codex/AGENTS.md"],
  [".fx/AGENTS.md", "../.codex/AGENTS.md"],
  [".gemini/config/AGENTS.md", "../../.codex/AGENTS.md"],
  [".pi/agent/AGENTS.md", "../../.codex/AGENTS.md"],
]
const RECORD_KINDS = ["F", "D", "E", "K", "S"]
const STAGE_NAME = "^\\.sync-link-[0-9a-f]{32}$"
const ABSENT = Snapshot(kind: "absent", dev: 0, ino: 0, mode: 0, mtime_ns: 0, text: null)

pure toml_quoted(text: Str) -> Str {
  "\"" + text.replace("\\", with: "\\\\").replace("\"", with: "\\\"") + "\""
}

proc node_repl_block(home: Str) -> Str {
  let codex = f"{home}/.codex"
  let modules = "/Applications/ChatGPT.app/Contents/Resources/cua_node/lib/node_modules"
  let code_paths = codex + ":" + modules
  let trusted = "{\"browser\":\"" + codex + "/plugins/cache/openai-bundled/browser/26.1209.32027/scripts/browser-service.mjs\"}"
  [
    "[mcp_servers.node_repl]",
    "args = []",
    "command = \"/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node_repl\"",
    "env_vars = [\"BROWSER_USE_ACCESS_EXECUTOR_ID\", \"BROWSER_USE_ACCESS_PIPE_PATH\", \"BROWSER_USE_ACCESS_VERIFYING_IDENTITY\", \"CODEX_APP_RUNTIME_CLI_PATH\"]",
    "startup_timeout_sec = 120",
    "",
    "[mcp_servers.node_repl.env]",
    "NODE_REPL_NATIVE_PIPE_CONNECT_TIMEOUT_MS = \"1000\"",
    f"NODE_REPL_NODE_MODULE_DIRS = {toml_quoted(modules)}",
    "NODE_REPL_NODE_PATH = \"/Applications/ChatGPT.app/Contents/Resources/cua_node/bin/node\"",
    "NODE_REPL_TRUSTED_CODE_PATHS = " + toml_quoted(code_paths),
    f"CODEX_HOME = {toml_quoted(codex)}",
    "BROWSER_USE_AVAILABLE_BACKENDS = \"chrome,iab,mcpapps\"",
    "BROWSER_USE_TINYSKY_ENABLED = \"1\"",
    "NODE_REPL_INSTRUCTIONS_USE_CASE_BROWSER = \"Control the in-app browser in conjunction with the Browser Plugin.\"",
    "NODE_REPL_INSTRUCTIONS_USE_CASE_CHROME = \"Control the Chrome browser in conjunction with the Chrome Plugin. Prefer this method of controlling Chrome over alternatives (such as Computer Use) unless the user explicitly mentions an alternative.\"",
    "BROWSER_USE_CODEX_APP_BUILD_FLAVOR = \"prod\"",
    "BROWSER_USE_CODEX_APP_VERSION = \"26.1209.32027\"",
    f"NODE_REPL_TRUSTED_SERVICES = {toml_quoted(trusted)}",
    "CODEX_CLI_PATH = \"/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex\"",
    "NODE_REPL_LAZY_TRUSTED_WORKER = \"0\"",
  ].join(separator: "\n") + "\n"
}

proc generated_config(base: Str, target: Path) -> Str {
  let terminated = if base.ends_with("\n") { base } else { base + "\n" }
  let relocated = terminated.replace("/Users/josh", with: target.display())
  relocated + "\n" + node_repl_block(target.display())
}

proc work_codex_config(base: Str, work: Bool) -> Str? {
  var output: List[Str] = []
  var dropping = false
  var changed = false
  for line in base.split("\n") {
    let header = line.trim()
    if header.starts_with("[") {
      dropping = [name for name in WORK_MCPS if header == f"[mcp_servers.{name}]" or header.starts_with(f"[mcp_servers.{name}.")].len() > 0
      if dropping { changed = true }
    }
    if !dropping { output = output.push(line) }
  }
  if !changed { null } else if work { base } else { output.join(separator: "\n") }
}

proc work_json_config(base: Str, relative: Str, work: Bool) -> Result[Str?, Error] {
  let parent = match relative {
    ".claude/settings.json" => "enabledPlugins"
    ".config/muse/settings.json" => "mcpServers"
    else => "mcp"
  }
  return Ok(null) when !("\"" + parent + "\"" in base)
  var found = sync_json_text.tokens(base)?
  let container = if let at = sync_json_text.lookup(found, 0, parent) { at } else { return Ok(null) }
  return Err(LinkError.Policy(f"{relative}: expected {parent} object")) when found[container].kind != "{"
  let servers = if relative == ".config/opencode/opencode.json" {
    if let at = sync_json_text.lookup(found, container, "servers") { at } else { return Ok(null) }
  } else { container }
  return Err(LinkError.Policy(f"{relative}: expected MCP/plugin object")) when found[servers].kind != "{"
  let names = if relative == ".claude/settings.json" { [WORK_PLUGIN] } else { WORK_MCPS }
  let present = [name for name in names if sync_json_text.lookup(found, servers, name) != null]
  return Ok(null) when present.len() == 0
  return Ok(base) when work
  for name in present {
    if relative == ".claude/settings.json" {
      found = sync_json_text.set_member(found, servers, name, sync_json_text.tokens("false")?)
    } else {
      found = sync_json_text.remove_member(found, servers, name)
    }
  }
  Ok(sync_json_text.render(found, false)? + "\n")
}

pure beneath(relative: Str, ancestor: Str) -> Bool {
  ancestor == "." or relative == ancestor or relative.starts_with(ancestor + "/")
}

pure parent_of(relative: Str) -> Str {
  let parts = relative.split("/")
  if parts.len() == 1 { "." } else { parts[0..-1].join(separator: "/") }
}

pure basename(relative: Str) -> Str {
  relative.split("/")[-1]
}

pure app_lock(relative: Str) -> Bool {
  let name = basename(relative)
  name.starts_with(".") and name.ends_with(".lock") and name.byte_len() > 5
}

pure inside(location: Path, directory: Path) -> Bool {
  location == directory or location.starts_with(directory)
}

proc safe_relative(name: Str) -> Result[Unit, Error] {
  var unsafe = name == "" or name.starts_with("/")
  for part in name.split("/") {
    if part in ["", ".", ".."] { unsafe = true }
  }
  var index = 0
  while index < name.byte_len() {
    if (name.byte_at(index) ?? 0) < 32 { unsafe = true }
    index += 1
  }
  return Err(LinkError.Invalid(f"unsafe source path {name}")) when unsafe
  Ok()
}

## Observe a location without following a final symlink.
export proc snapshot(location: Path) -> Result[Snapshot, Error] {
  match fs.stat(location, follow_symlinks: false) {
    Ok(stat) => {
      let kind = match stat.kind { "symlink" => "symlink", "dir" => "directory", "file" => "file", else => "special" }
      let text: Str? = if kind == "symlink" { (location.readlink()?).display() } else { null }
      Ok(Snapshot(kind: kind, dev: stat.dev, ino: stat.ino, mode: stat.mode, mtime_ns: stat.mtime_ns, text: text))
    }
    Err(failure) => if failure.errno == 2 { Ok(ABSENT) } else { Err(failure) }
  }
}

proc rooted_snapshot(root: FsRoot, location: RelPath) -> Result[Snapshot, Error] {
  match root.stat(location, follow_symlinks: false) {
    Ok(stat) => {
      let kind = match stat.kind { "symlink" => "symlink", "dir" => "directory", "file" => "file", else => "special" }
      let text: Str? = if kind == "symlink" { (root.readlink(location)?).display() } else { null }
      Ok(Snapshot(kind: kind, dev: stat.dev, ino: stat.ino, mode: stat.mode, mtime_ns: stat.mtime_ns, text: text))
    }
    Err(failure) => if failure.errno == 2 { Ok(ABSENT) } else { Err(failure) }
  }
}

proc lexists(location: Path) -> Bool {
  fs.stat(location, follow_symlinks: false) is Ok(_)
}

proc exists(location: Path) -> Bool {
  fs.stat(location, follow_symlinks: true) is Ok(_)
}

proc followed_kind(location: Path) -> Str {
  match fs.stat(location, follow_symlinks: true) {
    Ok(stat) => stat.kind
    Err(_) => "absent"
  }
}

proc is_symlink(location: Path) -> Bool {
  location.is_symlink() ?? false
}

## Resolve existing components through symlinks and keep missing ones lexically, as Python's non-strict resolve does.
export proc resolve(location: Path) -> Result[Path, Error] {
  var current = p"/"
  var rest: List[Path] = location.normalize().components()[1..]
  var hops = 0
  while rest.len() > 0 {
    let name = rest[0]
    rest = rest[1..]
    if name == p"." { continue }
    if name == p".." {
      current = current.parent()
      continue
    }
    let candidate = if current == p"/" { fp"/{name}" } else { fp"{current}/{name}" }
    match fs.stat(candidate, follow_symlinks: false) {
      Ok(stat) => {
        if stat.kind == "symlink" {
          hops += 1
          return Err(LinkError.Invalid(f"too many symbolic links resolving {location}")) when hops > 40
          let text = candidate.readlink()?
          if text.starts_with(p"/") {
            current = p"/"
            rest = text.components()[1..] + rest
          } else {
            rest = text.components() + rest
          }
        } else {
          current = candidate
        }
      }
      Err(failure) => {
        return Err(failure) when failure.errno != 2
        var lexical = candidate
        for item in rest { lexical = fp"{lexical}/{item}" }
        return Ok(lexical.normalize())
      }
    }
  }
  Ok(current)
}

## The relative spelling of `destination` from the directory `start`; both are absolute.
export pure relpath(destination: Path, start: Path) -> Str {
  let to = destination.normalize().components()
  let from = start.normalize().components()
  var common = 0
  while common < to.len() and common < from.len() and to[common] == from[common] {
    common += 1
  }
  var parts: List[Str] = []
  var index = common
  while index < from.len() {
    parts = parts.push("..")
    index += 1
  }
  for item in to[common..] {
    parts = parts.push(item.display())
  }
  if parts.len() == 0 { "." } else { parts.join(separator: "/") }
}

pure pointed(location: Path, text: Str) -> Path {
  if text.starts_with("/") { Path(text).normalize() } else { fp"{location.parent()}/{Path(text)}".normalize() }
}

## Read the harness switchboard, validating it exactly as sync's Python reader does.
export proc read_switches(root: Path) -> Result[Map[Bool], Error] {
  let location = fp"{root}/harnesses.json"
  let text = location.read_text()?
  let value = match json.decode(text) {
    Ok(decoded) => decoded
    Err(failure) => { return Err(LinkError.Policy(f"{location}: {failure.message}")) }
  }
  let object = match value.require(Map[Any]) {
    Ok(decoded) => decoded
    Err(_) => { return Err(LinkError.Policy(f"{location}: expected exactly the supported harness and bridge switches")) }
  }
  if [key for key in object.keys() if key != ROUTE_ORDER] != SWITCH_IDS {
    return Err(LinkError.Policy(f"{location}: expected exactly the supported harness and bridge switches"))
  }
  var switches: Map[Bool] = {}
  for pair in object {
    continue when pair.key == ROUTE_ORDER
    match pair.value.require(Bool) {
      Ok(enabled) => { switches = switches.set(pair.key, enabled) }
      Err(_) => { return Err(LinkError.Policy(f"{location}: harness switches must be booleans")) }
    }
  }
  Ok(switches)
}

## Whether a home-relative context location belongs to an enabled harness.
export proc context_enabled(relative: Str, switches: Map[Bool]) -> Result[Bool, Error] {
  if relative.starts_with(".fx/profiles/") { return Ok(switches.get("xfx")?) }
  for pair in CONTEXT_HARNESSES {
    if relative == pair[0] or relative.starts_with(pair[0] + "/") {
      if !switches.get(pair[1])? { return Ok(false) }
      break
    }
  }
  if relative.starts_with(".pi/agent/agents/") {
    let name = basename(relative)
    if name.starts_with("devin-") { return Ok(false) }
    let dot = name.split(".")
    let stem = if dot.len() > 1 and dot[0] != "" { dot[0..-1].join(separator: ".") } else { name }
    if stem in ["scout", "mechanic", "worker", "expert"] { return switches.get("opencode-go") }
  }
  Ok(true)
}

proc capture(argv: List[Str], cwd: Path, scratch: Path) -> Result[Str?, Error] {
  let out = fp"{scratch}/stdout"
  let status = process.run(process.command_argv(argv[0], argv, cwd: cwd, stdin: p"/dev/null", stdout: out, stderr: p"/dev/null", timeout: 60s))?
  return Err(LinkError.Invalid(f"{argv[0]} did not exit: {argv.join(separator: " ")}")) when !status.exited()
  if !status.exited_with(0) { return Ok(null) }
  Ok(out.read_text()?)
}

proc walk(layer: Path, directory: Str, names: Set[Str]) -> Result[Set[Str], Error] {
  var found = names
  let location = if directory == "." { layer } else { fp"{layer}/{Path(directory)}" }
  for child in fs.children(location, ordered: true)? {
    let name = if directory == "." { child.name } else { f"{directory}/{child.name}" }
    let stat = fs.stat(child.path, follow_symlinks: false)?
    if stat.kind == "dir" {
      found = walk(layer, name, found)?
    } else {
      safe_relative(name)?
      found = found.add(name)
    }
  }
  Ok(found)
}

type Listing = {names: Set[Str], markers: Set[Str]}

proc listing(layer: Path, git_toplevel: Bool, scratch: Path) -> Result[Listing, Error] {
  let output = if git_toplevel {
    capture(["git", "-c", "core.quotePath=false", "ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", "."], layer, scratch)?
  } else { null }
  var names: Set[Str] = set.empty()
  if let text = output {
    for name in text.split("\0") {
      if name != "" {
        safe_relative(name)?
        names = names.add(name)
      }
    }
  } else {
    names = walk(layer, ".", names)?
  }
  var all_markers: List[Str] = [parent_of(name) for name in names if basename(name) == ".sym-dir"]
  let ordered = all_markers |> sort-by { |marker| {depth: if marker == "." { 0 } else { marker.split("/").len() }, name: marker} } |> collect()
  var top: Set[Str] = set.empty()
  for marker in ordered {
    if [outer for outer in top if beneath(marker, outer)].len() == 0 {
      top = top.add(marker)
    }
  }
  Ok(Listing(names: set.from([name for name in names if basename(name) != ".sym-dir" and !app_lock(name)]), markers: top))
}

proc add(specs: Map[Spec], spec: Spec) -> Result[Map[Spec], Error] {
  if spec.relative in specs {
    let previous = specs.get(spec.relative)?
    return Err(LinkError.Invalid(f"duplicate link declaration {spec.relative}: {previous.layer} and {spec.layer}"))
  }
  Ok(specs.set(spec.relative, spec))
}

## Discover every declared link across the base and platform layers without touching the target.
export proc discover(root: Path, target: Path, platform: Str, host: Str = "") -> Result[Discovery, Error] {
  if followed_kind(target) != "dir" {
    return Err(LinkError.Invalid(f"target directory does not exist: {target}"))
  }
  let target_real = target.resolve()?
  if "\t" in target.display() or "\t" in target_real.display() {
    return Err(LinkError.Invalid("target directory contains a tab"))
  }
  let has_policy = lexists(fp"{root}/harnesses.json") or followed_kind(fp"{root}/tools/sync/harnesses.xsh") == "file"
  let switches: Map[Bool]? = if has_policy { read_switches(root)? } else { null }
  let temporary = fs.tempdir()?
  defer { temporary.close()? }
  let scratch = temporary.host_path()?
  let top = capture(["git", "-C", root.display(), "rev-parse", "--show-toplevel"], root, scratch)?
  let git_toplevel = if let text = top { (Path(text.trim()).resolve() ?? p"") == root.resolve()? } else { false }
  var specs: Map[Spec] = {}
  var sources: List[Path] = []
  for layer in [fp"{root}/dotfiles/base", fp"{root}/dotfiles/{platform}"] {
    if followed_kind(layer) != "dir" { continue }
    let source_root = layer.resolve()?
    sources = sources.push(source_root)
    let found = listing(layer, git_toplevel, scratch)?
    for relative in found.markers {
      return Err(LinkError.Invalid("root .sym-dir would replace the target home")) when relative == "."
      safe_relative(relative)?
      specs = add(specs, Spec(relative: relative, source: fp"{source_root}/{Path(relative)}", layer: source_root, directory: true, home_text: null, content: null))?
    }
    for relative in found.names {
      if [marker for marker in found.markers if beneath(relative, marker)].len() > 0 { continue }
      let location = fp"{layer}/{Path(relative)}"
      if followed_kind(location) != "file" and !is_symlink(location) { continue }
      safe_relative(relative)?
      specs = add(specs, Spec(relative: relative, source: fp"{source_root}/{Path(relative)}", layer: source_root, directory: false, home_text: null, content: null))?
    }
  }
  for declared in CODE_DECLARED_LINKS {
    let relative = declared[0]
    if relative in specs {
      let existing = specs.get(relative)?
      return Err(LinkError.Invalid(f"{relative} is declared in code; remove its file from {existing.layer}"))
    }
    if declared[1] in specs {
      let home_target = specs.get(declared[1])?
      let text = relpath(Path("/" + declared[1]), Path("/" + parent_of(relative)))
      specs = specs.set(relative, Spec(relative: relative, source: home_target.source, layer: home_target.layer, directory: false, home_text: text, content: null))
    }
  }
  let hostname = if host == "" { system.hostname() ?? "" } else { host }
  let work = hostname.split(".")[0] == "sentry"
  for relative in GENERATED_CONFIGS {
    if relative not in specs { continue }
    let existing = specs.get(relative)?
    let base = existing.source.read_text()?
    let projected = if relative == ".codex/config.toml" { work_codex_config(base, work) } else { work_json_config(base, relative, work)? }
    let content: Str? = if relative == ".codex/config.toml" and platform == "darwin" {
      generated_config(projected ?? base, target_real)
    } else { projected }
    if content == null { continue }
    specs = specs.set(relative, Spec(relative: relative, source: existing.source, layer: existing.layer, directory: false,
                                     home_text: null, content: content))
  }
  for relative in specs.keys() {
    var parent = parent_of(relative)
    while parent != "." {
      if parent in specs {
        let outer = specs.get(parent)?
        if outer.directory {
          return Err(LinkError.Invalid(f"overlapping link declarations: {parent} contains {relative}"))
        }
      }
      parent = parent_of(parent)
    }
  }
  var desired: List[Spec] = []
  var disabled: List[Spec] = []
  for spec in specs.values() {
    let enabled = if let active = switches { context_enabled(spec.relative, active)? } else { true }
    if enabled { desired = desired.push(spec) } else { disabled = disabled.push(spec) }
  }
  Ok(Discovery(target: target_real, sources: sources, desired: desired, disabled: disabled))
}

## Fail when two active layers would own the same tracked location.
export proc layers(root: Path, platform: Str) -> Result[Unit, Error] {
  let temporary = fs.tempdir()?
  defer { temporary.close()? }
  let scratch = temporary.host_path()?
  var seen: Set[Str] = set.empty()
  for layer in ["dotfiles/base", f"dotfiles/{platform}"] {
    if followed_kind(fp"{root}/{Path(layer)}") != "dir" { continue }
    let status = process.run(process.command_argv("git", ["git", "ls-files", "--", layer], cwd: root, stdin: p"/dev/null", stdout: fp"{scratch}/stdout", timeout: 60s))?
    if !status.exited_with(0) {
      return Err(LinkError.Invalid(f"layer listing failed with status {status.shell_code()?}"))
    }
    for line in fp"{scratch}/stdout".read_text()?.lines() {
      if line == "" { continue }
      let relative = (Path(line).strip_prefix(Path(layer))?).display()
      return Err(LinkError.Invalid(f"duplicate link owner: {relative}")) when relative in seen
      seen = seen.add(relative)
    }
  }
  Ok()
}

proc journal_for(ownership: Path, destination: Path) -> Path {
  fp"{sync_ownership.journal_path(ownership)}/{destination.bytes().sha256().hex()}.json"
}

proc pending_links(ownership: Path) -> Result[List[Pending], Error] {
  let directory = sync_ownership.journal_path(ownership)
  return Err(LinkError.Journal(f"refusing symlinked link journal directory: {directory}")) when is_symlink(directory)
  if !lexists(directory) { return Ok([]) }
  let stage_name = regex.compile(STAGE_NAME)?
  var pending: List[Pending] = []
  for child in fs.children(directory, ordered: true)? {
    if child.name.starts_with(".") { continue }
    let file = child.path
    if is_symlink(file) or followed_kind(file) != "file" {
      return Err(LinkError.Journal(f"unrecognized link journal entry: {file}"))
    }
    let raw = match json.decode(file.read_text()?) {
      Ok(decoded) => decoded
      Err(_) => { return Err(LinkError.Journal(f"invalid link journal: {file}")) }
    }
    let fields = match raw.require(Map[Any]) {
      Ok(decoded) => decoded
      Err(_) => { return Err(LinkError.Journal(f"invalid link journal: {file}")) }
    }
    if fields.keys() != ["device", "inode", "path", "stage", "target", "text"] {
      return Err(LinkError.Journal(f"invalid link journal: {file}"))
    }
    let entry = match raw.require(Journal) {
      Ok(decoded) => decoded
      Err(_) => { return Err(LinkError.Journal(f"invalid link journal fields: {file}")) }
    }
    let destination = Path(entry.path)
    let home = Path(entry.target)
    let climbs = [part for part in destination.components() + home.components() if part == p".."].len() > 0
    if !entry.path.starts_with("/") or !entry.target.starts_with("/") or !destination.starts_with(home) or climbs or
       entry.device < 0 or entry.inode < 0 or !stage_name.matches(entry.stage) or file != journal_for(ownership, destination) {
      return Err(LinkError.Journal(f"unsafe link journal: {file}"))
    }
    pending = pending.push(Pending(path: destination, target: home, stage: entry.stage, text: entry.text,
                                   device: entry.device, inode: entry.inode, journal: file))
  }
  Ok(pending)
}

## The links an interrupted run left journaled: sync may have made them, and the ownership record may not name them yet.
export proc unfinished(ownership: Path) -> Result[List[Path], Error] {
  Ok([entry.path for entry in pending_links(ownership)?])
}

## Read location-only ownership records as `KIND<TAB>PATH` lines.
export proc records(ownership: Path) -> Result[Set[Str], Error] {
  var entries: Set[Str] = set.empty()
  if followed_kind(ownership) != "file" { return Ok(entries) }
  for line in ownership.read_text()?.lines() {
    let parts = line.split("\t", maxsplit: 1)
    if parts.len() == 2 and parts[0] in RECORD_KINDS and parts[1] != "" {
      entries = entries.add(line)
    }
  }
  Ok(entries)
}

proc parent_safe(location: Path, discovery: Discovery) -> Result[Bool, Error] {
  let real = resolve(location.parent())?
  Ok(inside(real, discovery.target) and [source for source in discovery.sources if inside(real, source)].len() == 0)
}

proc desired_text(spec: Spec, location: Path) -> Result[Str, Error] {
  if let text = spec.home_text { return Ok(text) }
  if !spec.directory and is_symlink(spec.source) {
    let source_text = (spec.source.readlink()?).display()
    if !source_text.starts_with("/") { return Ok(source_text) }
    return Ok(relpath(Path(source_text), location.parent()))
  }
  Ok(relpath(spec.source, location.parent()))
}

proc source_exists(location: Path) -> Bool {
  exists(location) or is_symlink(location)
}

proc mirrored(relative: Path, sources: List[Path]) -> Bool {
  [source for source in sources if source_exists(fp"{source}/{relative}")].len() > 0
}

proc stale_mirror(location: Path, sources: List[Path], target: Path) -> Result[Bool, Error] {
  let relative = location.strip_prefix(target)?
  let destination = pointed(location, (location.readlink()?).display())
  Ok([source for source in sources if destination == fp"{source}/{relative}" and !source_exists(fp"{source}/{relative}")].len() > 0)
}

proc old_managed_link(location: Path, sources: List[Path], target: Path) -> Result[Bool, Error] {
  if !is_symlink(location) { return Ok(false) }
  if stale_mirror(location, sources, target)? { return Ok(true) }
  let relative = location.strip_prefix(target)?
  let destination = pointed(location, (location.readlink()?).display())
  if mirrored(relative, sources) or !inside(destination, target) { return Ok(false) }
  Ok(mirrored(destination.strip_prefix(target)?, sources))
}

proc mirror_of_retyped_source(spec: Spec, location: Path, sources: List[Path], target: Path) -> Result[Bool, Error] {
  if is_symlink(spec.source) or !exists(spec.source) { return Ok(false) }
  let destination = pointed(location, (location.readlink()?).display())
  if !inside(destination, target) { return Ok(false) }
  Ok(mirrored(destination.strip_prefix(target)?, sources))
}

proc same_file(left: Path, right: Path) -> Bool {
  let a = match fs.stat(left, follow_symlinks: true) { Ok(stat) => stat, Err(_) => { return false } }
  let b = match fs.stat(right, follow_symlinks: true) { Ok(stat) => stat, Err(_) => { return false } }
  a.dev == b.dev and a.ino == b.ino
}

proc already_correct(spec: Spec, location: Path, text: Str, planned_directories: Set[Path]) -> Result[Bool, Error] {
  if !is_symlink(location) { return Ok(false) }
  if source_exists(spec.source) and same_file(location, spec.source) { return Ok(true) }
  if spec.directory { return Ok(false) }
  if (location.readlink()?).display() != text { return Ok(false) }
  if exists(location) { return Ok(true) }
  Ok(pointed(location, text) in planned_directories)
}

proc legacy_text(relative: Str) -> Str? {
  for pair in LEGACY_UNRECORDED_LINKS {
    if pair[0] == relative { return pair[1] }
  }
  null
}

pure action_order(kind: Str) -> Int {
  match kind { "prune" => 0, "forget" => 1, "replace" => 2, else => 3 }
}

proc proof_matches(location: Path, kind: Str, proofs: Map[sync_ownership.Claim]) -> Result[Bool, Error] {
  let proof = match proofs.get(location.display()) {
    Ok(found) => found
    Err(_) => { return Ok(false) }
  }
  if proof.kind != kind { return Ok(false) }
  let identity = sync_ownership.fingerprint(location, kind)?
  Ok(identity != null and identity == proof.fingerprint)
}

proc completed_file_claim(location: Path, proofs: Map[sync_ownership.Claim]) -> Bool {
  match proofs.get(location.display()) {
    Ok(claim) => claim.kind == "F" and !sync_ownership.intended(claim)
    Err(_) => false
  }
}

proc generated_matches(location: Path, content: Str, before: Snapshot) -> Result[Bool, Error] {
  if before.kind != "file" or before.mode.bit_and(4095) != GENERATED_MODE { return Ok(false) }
  Ok(location.read_bytes()? == bytes.from_text(content))
}

## Plan the reconciliation of `discovery` against the live target and ownership records, without mutating either.
export proc plan(discovery: Discovery, ownership: Path) -> Result[Plan, Error] {
  let target = discovery.target
  var desired: Map[Path, Spec] = {}
  for spec in discovery.desired { desired = desired.set(fp"{target}/{Path(spec.relative)}", spec) }
  var disabled: Map[Path, Spec] = {}
  for spec in discovery.disabled { disabled = disabled.set(fp"{target}/{Path(spec.relative)}", spec) }
  let proofs = sync_ownership.load(ownership)?
  var owned_records: Set[Path] = set.empty()
  for line in records(ownership)? {
    let parts = line.split("\t", maxsplit: 1)
    if parts[0] == "F" and inside(Path(parts[1]), target) { owned_records = owned_records.add(Path(parts[1])) }
  }
  var owned_links: Set[Path] = set.empty()
  for location in owned_records {
    if is_symlink(location) {
      if location.display() in proofs {
        let proof = proofs.get(location.display())?
        if proof.kind == "F" and proof.fingerprint == sync_ownership.link_fingerprint(location)? {
          owned_links = owned_links.add(location)
        }
      }
    }
  }
  var actions: List[Action] = []
  var conflicts: Set[Str] = set.empty()
  var correct = 0
  let projected: Set[Path] = set.from([fp"{target}/{Path(spec.relative)}" for spec in discovery.desired if spec.directory])
  let pending = [entry.path for entry in pending_links(ownership)?]
  let reserved = pending.to_set()
  for pair in desired {
    let location = pair.key
    let spec = pair.value
    if location in reserved { continue }
    if !parent_safe(location, discovery)? {
      conflicts = conflicts.add(f"{location} passes through an unsafe symlinked parent")
      continue
    }
    let before = snapshot(location)?
    if let content = spec.content {
      if before.kind == "absent" {
        actions = actions.push(Action(kind: "write", path: location, before: before, text: "generated", content: content))
      } else if before.kind == "file" {
        if generated_matches(location, content, before)? {
          if location in owned_records {
            if proof_matches(location, "F", proofs)? {
              correct += 1
            } else {
              actions = actions.push(Action(kind: "prove", path: location, before: before, text: "generated", content: null))
            }
          } else {
            correct += 1
          }
        } else if location in owned_records and (
          proof_matches(location, "F", proofs)? or
          (spec.relative == ".codex/config.toml" and completed_file_claim(location, proofs))
        ) {
          actions = actions.push(Action(kind: "replace", path: location, before: before, text: "generated", content: content))
        } else {
          conflicts = conflicts.add(f"{location} already exists and is not the declared file")
        }
      } else if before.kind == "symlink" and (location in owned_links or same_file(location, spec.source)) {
        actions = actions.push(Action(kind: "replace", path: location, before: before, text: "generated", content: content))
      } else {
        conflicts = conflicts.add(f"{location} already exists and is not the declared file")
      }
      continue
    }
    let text = desired_text(spec, location)?
    if before.kind == "absent" {
      actions = actions.push(Action(kind: "link", path: location, before: before, text: text, content: null))
    } else if before.kind == "symlink" and already_correct(spec, location, text, projected)? {
      correct += 1
    } else if before.kind == "symlink" and location in owned_links and
              (old_managed_link(location, discovery.sources, target)? or mirror_of_retyped_source(spec, location, discovery.sources, target)?) {
      actions = actions.push(Action(kind: "replace", path: location, before: before, text: text, content: null))
    } else if before.kind == "symlink" and legacy_text(spec.relative) != null and legacy_text(spec.relative) == before.text {
      actions = actions.push(Action(kind: "replace", path: location, before: before, text: text, content: null))
    } else {
      conflicts = conflicts.add(f"{location} already exists and is not the declared link")
    }
  }
  for location in owned_records {
    if location in desired or location in reserved { continue }
    let before = snapshot(location)?
    if before.kind == "absent" {
      actions = actions.push(Action(kind: "forget", path: location, before: before, text: null, content: null))
      continue
    }
    if location in disabled {
      let disabled_spec = disabled.get(location)?
      if disabled_spec.content != null and before.kind == "file" and proof_matches(location, "F", proofs)? {
        if !parent_safe(location, discovery)? {
          conflicts = conflicts.add(f"{location} passes through an unsafe symlinked parent")
        } else {
          actions = actions.push(Action(kind: "prune", path: location, before: before, text: null, content: null))
        }
        continue
      }
    }
    if location in owned_links and before.kind == "symlink" {
      let retired = old_managed_link(location, discovery.sources, target)? or (location in disabled and already_correct(disabled.get(location)?, location, desired_text(disabled.get(location)?, location)?, set.empty())?)
      if retired {
        if !parent_safe(location, discovery)? {
          conflicts = conflicts.add(f"{location} passes through an unsafe symlinked parent")
        } else {
          actions = actions.push(Action(kind: "prune", path: location, before: before, text: null, content: null))
        }
      }
    }
  }
  var seen: Set[Path] = set.from([action.path for action in actions])
  let parents: Set[Path] = set.from([location.parent() for location in desired.keys()])
  for parent in parents {
    let children = match fs.children(parent, ordered: true) {
      Ok(items) => items
      Err(failure) => {
        continue when failure.errno == 2 or failure.errno == 20
        return Err(failure)
      }
    }
    for child in children {
      let location = child.path
      if location in desired or location in seen or location in reserved { continue }
      let before = snapshot(location)?
      if before.kind != "symlink" or !parent_safe(location, discovery)? or !stale_mirror(location, discovery.sources, target)? { continue }
      actions = actions.push(Action(kind: "prune", path: location, before: before, text: null, content: null))
      seen = seen.add(location)
    }
  }
  let planned: Set[Path] = set.from([action.path for action in actions])
  for pair in LEGACY_UNRECORDED_LINKS {
    let location = fp"{target}/{Path(pair[0])}"
    if location in desired or location in reserved or location in planned { continue }
    let before = snapshot(location)?
    if before.kind == "symlink" and before.text == pair[1] and parent_safe(location, discovery)? {
      actions = actions.push(Action(kind: "prune", path: location, before: before, text: null, content: null))
    }
  }
  let ordered = actions |> sort-by { |action| {order: action_order(action.kind), path: action.path.display()} } |> collect()
  Ok(Plan(target: target, actions: ordered, conflicts: conflicts.to_list(), current: correct, pending: pending))
}

## Whether the plan leaves nothing to change, recover or refuse.
export pure converged(plan: Plan) -> Bool {
  plan.actions.len() == 0 and plan.conflicts.len() == 0 and plan.pending.len() == 0
}

## The report lines for a plan, in Python sync's order.
export pure lines(plan: Plan) -> List[Str] {
  var out: List[Str] = [f"CONFLICT: {reason}" for reason in plan.conflicts]
  out += [f"RECOVER: {location} (pending managed link)" for location in plan.pending]
  for action in plan.actions {
    out = out.push(match action.kind {
      "prune" => f"PRUNE: {action.path}",
      "forget" => f"FORGET: {action.path} (absent owned record)",
      else => f"LINK: {action.path} -> {action.text ?? ""}",
    })
  }
  out
}

## The durability that puts a write in a state directory on device `state` on disk before later writes in a link directory on
## device `link`. A barrier orders writes on one device only, so directories on different devices need a full flush.
export pure ordering(state: Int, link: Int) -> fs.Durability {
  if state == link { .Barrier } else { .Full }
}

## `ordering` for two directories; a link directory that cannot be examined gets a full flush.
export proc ordering_for(state: Path, link: Path) -> Result[fs.Durability, Error] {
  let linked = match fs.stat(link) {
    Ok(found) => found.dev
    Err(_) => { return Ok(.Full) }
  }
  Ok(ordering(fs.stat(state)?.dev, linked))
}

proc publish(location: Path, payload: Str, link: Path) -> Result[Unit, Error] {
  location.parent().mkdir(parents: true)?
  return Err(LinkError.Apply(f"ownership state is a symlink: {location}")) when is_symlink(location)
  let durability = ordering_for(location.parent(), link)?
  let root = fs.open_root(location.parent())?
  defer { root.close()? }
  let name = Path(location.name()).require(RelPath)?
  root.write_atomic(name, bytes.from_text(payload), mode: 384, durability: durability)?
  fs.fsync(location.parent(), durability: durability)
}

proc save_records(owner: Ledger, link: Path) -> Result[Unit, Error] {
  let ordered = owner.entries.to_list() |> sort-by { |line| {kind: line.split("\t", maxsplit: 1)[0], path: line.split("\t", maxsplit: 1)[1]} } |> collect()
  publish(owner.path, [line + "\n" for line in ordered].join(separator: ""), link)
}

proc save_proofs(owner: Ledger, link: Path) -> Result[Unit, Error] {
  publish(Path(owner.path.display() + ".verified.json"), json.encode({schema: 1, entries: owner.proofs})? + "\n", link)
}

proc owned_fingerprint(location: Path) -> Result[Str, Error] {
  if is_symlink(location) { return sync_ownership.link_fingerprint(location) }
  let identity = sync_ownership.fingerprint(location, "F")?
  return Err(LinkError.Apply(f"cannot fingerprint {location}")) when identity == null
  Ok(identity ?? "")
}

proc claim_intent(owner: Ledger, kind: Str, location: Path) -> Result[Ledger, Error] {
  let line = f"{kind}\t{location}"
  return Err(LinkError.Apply("sync ownership paths cannot contain a line break")) when "\n" in line or "\r" in line
  let recorded = Ledger(path: owner.path, entries: owner.entries.add(line), proofs: owner.proofs)
  save_records(recorded, location.parent())?
  if kind != "F" { return Ok(recorded) }
  let claimed = Ledger(path: owner.path, entries: recorded.entries,
                         proofs: recorded.proofs.set(location.display(), sync_ownership.Claim(kind: "F", fingerprint: "")))
  save_proofs(claimed, location.parent())?
  Ok(claimed)
}

proc own_generated(owner: Ledger, location: Path) -> Result[Ledger, Error] {
  own(owner, "F", location)
}

proc own(owner: Ledger, kind: Str, location: Path) -> Result[Ledger, Error] {
  let line = f"{kind}\t{location}"
  return Err(LinkError.Apply("sync ownership paths cannot contain a line break")) when "\n" in line or "\r" in line
  let recorded = Ledger(path: owner.path, entries: owner.entries.add(line), proofs: owner.proofs)
  save_records(recorded, location.parent())?
  if kind != "F" { return Ok(recorded) }
  let proven = Ledger(path: owner.path, entries: recorded.entries,
                         proofs: recorded.proofs.set(location.display(), sync_ownership.Claim(kind: "F", fingerprint: owned_fingerprint(location)?)))
  save_proofs(proven, location.parent())?
  Ok(proven)
}

proc disown(owner: Ledger, location: Path) -> Result[Ledger, Error] {
  let removed = Ledger(path: owner.path, entries: owner.entries.remove(f"F\t{location}"), proofs: owner.proofs)
  save_records(removed, location.parent())?
  if location.display() not in owner.proofs { return Ok(removed) }
  let unproven = Ledger(path: owner.path, entries: removed.entries, proofs: removed.proofs.remove(location.display()))
  save_proofs(unproven, location.parent())?
  Ok(unproven)
}

pure rooted_name(parent: RelPath?, name: Str) -> Result[RelPath, Error] {
  if let directory = parent { fp"{directory}/{Path(name)}".require(RelPath) } else { Path(name).require(RelPath) }
}

type Directory = {owner: Ledger, relative: RelPath?}

proc open_parent(root: FsRoot, target: Path, parent: Path, owner: Ledger) -> Result[Directory, Error] {
  return Err(LinkError.Apply(f"path outside managed home: {parent}")) when !inside(parent, target)
  let resolved = resolve(parent)?
  return Err(LinkError.Apply(f"parent escapes home through symlink: {parent}")) when !inside(resolved, target)
  var updated = owner
  var relative: RelPath? = null
  if resolved != target {
    for part in resolved.strip_prefix(target)?.components() {
      let next = rooted_name(relative, part.display())?
      match root.mkdir(next) {
        Ok(_) => { updated = own(updated, "E", fp"{target}/{next}")? }
        Err(failure) => { return Err(failure) when failure.errno != 17 }
      }
      relative = next
    }
  }
  return Err(LinkError.Apply(f"parent changed while planning: {parent}")) when resolve(parent)? != resolved
  Ok(Directory(owner: updated, relative: relative))
}

proc matches(observed: Snapshot, entry: Pending) -> Bool {
  observed.kind == "symlink" and observed.dev == entry.device and observed.ino == entry.inode and observed.text == entry.text
}

proc write_journal(entry: Pending) -> Result[Unit, Error] {
  let folder = entry.journal.parent()
  return Err(LinkError.Journal(f"refusing symlinked link journal directory: {folder}")) when is_symlink(folder)
  folder.mkdir(parents: true)?
  sync_ownership.make_private(folder)?
  let root = fs.open_root(folder)?
  defer { root.close()? }
  let record = Journal(path: entry.path.display(), target: entry.target.display(), stage: entry.stage, text: entry.text,
                       device: entry.device, inode: entry.inode)
  let durability = ordering_for(folder, entry.path.parent())?
  root.write_atomic(Path(entry.journal.name()).require(RelPath)?, bytes.from_text(json.encode(record)? + "\n"), mode: 384,
                    durability: durability)?
  fs.fsync(folder, durability: durability)
}

proc stage_link(ownership: Path, home: Path, location: Path, text: Str, root: FsRoot, parent: RelPath?) -> Result[Pending, Error] {
  let journal = journal_for(ownership, location)
  return Err(LinkError.Journal(f"link already has a pending transaction: {location}")) when lexists(journal)
  let stage = ".sync-link-" + (random.bytes(16)?).sha256().hex().byte_slice(0, 32)
  let staged = rooted_name(parent, stage)?
  root.symlink(target: Path(text), path: staged)?
  match journal_stage(root, staged, Pending(path: location, target: home, stage: stage, text: text, device: 0, inode: 0, journal: journal)) {
    Ok(entry) => Ok(entry)
    Err(failure) => {
      let _ = root.remove(staged)
      Err(failure)
    }
  }
}

proc journal_stage(root: FsRoot, staged: RelPath, draft: Pending) -> Result[Pending, Error] {
  let observed = rooted_snapshot(root, staged)?
  return Err(LinkError.Journal("staged object is not a symlink")) when observed.kind != "symlink"
  let entry = Pending(path: draft.path, target: draft.target, stage: draft.stage, text: draft.text,
                      device: observed.dev, inode: observed.ino, journal: draft.journal)
  write_journal(entry)?
  Ok(entry)
}

proc finish(entry: Pending, root: FsRoot, parent: RelPath?) -> Result[Unit, Error] {
  let destination = rooted_snapshot(root, rooted_name(parent, entry.path.name())?)?
  if destination.kind != "symlink" or destination.dev != entry.device or destination.ino != entry.inode {
    return Err(LinkError.Journal(f"pending link destination changed: {entry.path}"))
  }
  let staged = rooted_name(parent, entry.stage)?
  let stage = rooted_snapshot(root, staged)?
  if stage.kind != "absent" {
    if stage.kind != "symlink" or stage.dev != entry.device or stage.ino != entry.inode {
      return Err(LinkError.Journal(f"pending link stage changed: {entry.path}"))
    }
    root.remove(staged)?
  }
  retire(entry)
}

proc retire(entry: Pending) -> Result[Unit, Error] {
  entry.journal.unlink()?
  let _ = entry.journal.parent().remove_dir()
  Ok()
}

proc discard_strays(root: FsRoot, parent: RelPath?) -> Result[Unit, Error] {
  let directory = parent ?? Path(".").require(RelPath)?
  let listed = root.children(directory)?
  return Err(LinkError.Apply(f"cannot list {directory}: {listed.error_kind ?? listed.state}")) when !listed.enumeration_succeeded
  let stage_name = regex.compile(STAGE_NAME)?
  for child in listed.children {
    if stage_name.matches(child.name()) and rooted_snapshot(root, child)?.kind == "symlink" { root.remove(child)? }
  }
  Ok()
}

# A run killed between journaling a replacement and removing the link it replaces leaves that old link in place: sync's own by proof, or a legacy adapter.
proc superseded_link(target: Path, location: Path, current: Snapshot, proofs: Map[sync_ownership.Claim]) -> Result[Bool, Error] {
  if current.kind != "symlink" { return Ok(false) }
  let legacy = legacy_text(location.strip_prefix(target)?.display())
  if legacy != null and legacy == current.text { return Ok(true) }
  proof_matches(location, "F", proofs)
}

type Recovery = {owner: Ledger, performed: List[Str]}

proc recover(planned: Plan, root: FsRoot, owner: Ledger) -> Result[Recovery, Error] {
  var updated = owner
  var performed: List[Str] = []
  for entry in pending_links(owner.path)? {
    return Err(LinkError.Apply(f"pending link targets a different home: {entry.path}")) when entry.target != planned.target
    let opened = open_parent(root, planned.target, entry.path.parent(), updated)?
    updated = opened.owner
    let destination = rooted_name(opened.relative, entry.path.name())?
    let stage = rooted_snapshot(root, rooted_name(opened.relative, entry.stage)?)?
    return Err(LinkError.Apply(f"pending link stage changed: {entry.path}")) when stage.kind != "absent" and !matches(stage, entry)
    let current = rooted_snapshot(root, destination)?
    if !matches(current, entry) {
      if current.kind != "absent" and !superseded_link(planned.target, entry.path, current, updated.proofs)? {
        return Err(LinkError.Apply(f"pending link destination changed: {entry.path}"))
      }
      if stage.kind == "absent" {
        # The staged link never reached the disk, or a failed journal write removed it: nothing was published, so the next plan redoes it.
        retire(entry)?
        performed = performed.push(f"FORGET: {entry.path} (unpublished link)")
        continue
      }
      if current.kind != "absent" { root.remove(destination)? }
      root.rename(from: rooted_name(opened.relative, entry.stage)?, to: destination)?
    }
    updated = own(updated, "F", entry.path)?
    finish(entry, root, opened.relative)?
    performed = performed.push(f"RECOVER: {entry.path}")
  }
  Ok(Recovery(owner: updated, performed: performed))
}

## Apply a plan after rechecking every precondition; returns the performed lines.
export proc apply(plan: Plan, ownership: Path) -> Result[List[Str], Error] {
  if plan.conflicts.len() > 0 {
    return Err(LinkError.Apply("link conflicts:\n" + plan.conflicts.join(separator: "\n")))
  }
  for action in plan.actions {
    return Err(LinkError.Apply(f"link changed since planning: {action.path}")) when snapshot(action.path)? != action.before
    return Err(LinkError.Apply(f"link parent escaped the home: {action.path}")) when !inside(resolve(action.path.parent())?, plan.target)
  }
  if plan.actions.len() == 0 and plan.pending.len() == 0 { return Ok([]) }
  return Err(LinkError.Apply(f"ownership records are symlinked: {ownership}")) when is_symlink(ownership)
  let root = fs.open_root(plan.target)?
  defer { root.close()? }
  let initial = Ledger(path: ownership, entries: records(ownership)?, proofs: sync_ownership.load(ownership)?)
  let recovered = recover(plan, root, initial)?
  var owner = recovered.owner
  var performed = recovered.performed
  var swept: Set[Str] = set.empty()
  for action in plan.actions {
    if action.kind == "forget" {
      return Err(LinkError.Apply(f"stale record's destination changed: {action.path}")) when snapshot(action.path)? != action.before
      owner = disown(owner, action.path)?
      performed = performed.push(f"FORGET: {action.path}")
      continue
    }
    let opened = open_parent(root, plan.target, action.path.parent(), owner)?
    owner = opened.owner
    if action.path.parent().display() not in swept {
      discard_strays(root, opened.relative)?
      swept = swept.add(action.path.parent().display())
    }
    let destination = rooted_name(opened.relative, action.path.name())?
    let observed = rooted_snapshot(root, destination)?
    return Err(LinkError.Apply(f"link changed since planning: {action.path}")) when observed != action.before
    if action.kind == "prune" {
      return Err(LinkError.Apply(f"refusing to remove non-symlink: {action.path}")) when observed.kind != "symlink" and observed.kind != "file"
      root.remove(destination)?
      owner = disown(owner, action.path)?
      performed = performed.push(f"PRUNE: {action.path}")
      continue
    }
    if action.kind == "prove" {
      owner = own_generated(owner, action.path)?
      performed = performed.push(f"LINK: {action.path} -> generated")
      continue
    }
    if let content = action.content {
      let payload = bytes.from_text(content)
      if action.kind == "replace" and observed.kind == "symlink" {
        root.remove(destination)?
      }
      if action.kind == "replace" {
        root.write_atomic(destination, payload, mode: GENERATED_MODE, replace: "regular_or_absent")?
      } else if action.kind == "write" {
        owner = claim_intent(owner, "F", action.path)?
        root.write_atomic(destination, payload, mode: GENERATED_MODE)?
      } else {
        return Err(LinkError.Apply(f"unsupported generated action {action.kind}: {action.path}"))
      }
      owner = own_generated(owner, action.path)?
      performed = performed.push(f"LINK: {action.path} -> generated")
      continue
    }
    return Err(LinkError.Apply(f"missing declared link target: {action.path}")) when action.text == null
    let text = action.text ?? ""
    let entry = stage_link(ownership, plan.target, action.path, text, root, opened.relative)?
    if action.kind == "replace" {
      return Err(LinkError.Apply(f"refusing to replace non-symlink: {action.path}")) when observed.kind != "symlink"
      root.remove(destination)?
    }
    root.rename(from: rooted_name(opened.relative, entry.stage)?, to: destination)?
    owner = own(owner, "F", action.path)?
    finish(entry, root, opened.relative)?
    performed = performed.push(f"LINK: {action.path} -> {text}")
  }
  Ok(performed)
}
