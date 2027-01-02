##! Select sync's tool inventory and prerequisite closure exactly as Python sync does.

use sync_net
use sync_links
use sync_ownership
use sync_report

const NODE_RUNTIME_TOOLS = ["cf", "pi", "dsh"]
const ALWAYS_DECLARED = ["uv", "nodejs", "claude", "opencode", "pi"]
const CLI_HARNESSES = [
  ["claude", "claude"], ["pi", "pi"], ["opencode", "opencode"],
  ["devin", "devin"], ["agy", "antigravity"], ["antigravity", "antigravity"], ["copilot", "copilot"],
  ["fx", "fx"], ["grok", "grok"], ["muse", "muse"], ["dsh", "deepseek"], ["xfx", "xfx"],
]
const TOOL_EXECUTABLES = [
  ["nodejs", "node", "npm"], ["ffmpeg", "ffmpeg", "ffprobe"], ["shuck", "shellcheck"], ["opencode", "opencode"],
  ["lz", "less"], ["ghostty", "ghostty-custom"], ["ghostty-custom", "ghostty-custom"], ["player", "player"],
  ["antigravity", "agy"], ["bctl", "bctl"], ["ssh", "ssh"], ["gluon", "meson", "ninja", "gluon-build"],
]
## What a CPU older than x86-64-v3 runs instead of an owned build: Alpine's package, for plain x86-64, and the program it installs.
export const ALPINE_TOOLS = [["fd", "fd", "fd"], ["rg", "ripgrep", "rg"], ["git", "git", "git"], ["python3", "python3", "python3"], ["uv", "uv", "uv"],
                      ["gh", "github-cli", "gh"], ["shuck", "shellcheck", "shellcheck"], ["lz", "less", "less"]]
## Platform and architecture pairs eligible for the default desktop selection.
export const DESKTOP_HOSTS = [["darwin", "aarch64"], ["linux", "x86_64"], ["linux", "aarch64"]]

## The host facts that select the default tool profile.
export type Host = {platform: Str, arch: Str, profile: Str, rustup: Bool, musl: Bool}

error InventoryError = Invalid

## The first bare word can also name a builtin. It does not establish executable use.
export type IshAlias = {name: Str, line: Int, bare_word: Str?}

## Account for both shells without evaluating substitutions or exposing alias arguments.
export proc ish_aliases(root: Path) -> Result[List[IshAlias], Error] {
  let repo = fs.open_root(root)?
  defer { repo.close()? }
  let link = repo.readlink(p"dotfiles/base/.config/xshi/config.ish")?
  fail "expected shared ish configuration" unless link.display() == "../ish/config.ish"
  let lines = repo.read_text(p"dotfiles/base/.config/ish/config.ish")?.lines()
  let bare = regex.compile("^[A-Za-z0-9_][A-Za-z0-9_.+-]*$")?
  var aliases: List[IshAlias] = []
  for index in range(lines.len()) {
    let words = lines[index].words()
    continue when words.is_empty() or words[0] != "alias"
    fail f"unsupported ish alias at line {index + 1}" when words.len() < 3 or !bare.matches(words[1])
    let bare_word: Str? = if bare.matches(words[2]) { words[2] } else { null }
    aliases = aliases.push(IshAlias(name: words[1], line: index + 1, bare_word:))
  }
  Ok(aliases)
}

## Package declarations by provisioning input. A manifest alone cannot identify an installed executable.
export proc package_manifests(root: Path) -> Result[Map[List[Str]], Error] {
  var manifests: Map[List[Str]] = {}
  for entry in fs.children(fp"{root}/host/alpine", ordered: true)? {
    let file = entry.name
    continue unless file == "packages.txt" or (file.starts_with("packages-") and file.ends_with(".txt"))
    fail "expected regular Alpine package manifest" unless entry.kind == "file"
    let relative = f"host/alpine/{file}"
    let lines = entry.path.read_text()?.lines()
    let specs = [line.split("#")[0].trim() for line in lines]
    manifests = manifests.set(relative, [spec for spec in specs if spec != ""])
  }
  fail "missing Alpine base packages" unless "host/alpine/packages.txt" in manifests
  let brewfile = "host/macos/Brewfile"
  fail "expected regular Brewfile" unless fs.stat(fp"{root}/{brewfile}", follow_symlinks: false)?.kind == "file"
  let formula = regex.compile("^brew \"[A-Za-z0-9+@._/-]+\"$")?
  var names: List[Str] = []
  for raw in fp"{root}/{brewfile}".read_text()?.lines() {
    let line = raw.split("#")[0].trim()
    continue when line == ""
    fail "unsupported Homebrew declaration in inventory" unless formula.matches(line)
    names += [line.split("\"")[1]]
  }
  Ok(manifests.set(brewfile, names))
}

## Whether the switchboard enables the harness a tool belongs to; tools outside the switchboard are always enabled.
export proc tool_enabled(tool: Str, switches: Map[Bool]) -> Result[Bool, Error] {
  for pair in CLI_HARNESSES {
    if pair[0] == tool {
      # The direct OpenAI API-credit launchers keep the Pi runtime though the Pi harness switch is off.
      if tool == "pi" { return Ok(switches.get("pi")? or switches.get("pi-codex-api")?) }
      return Ok(switches.get(pair[1])?)
    }
  }
  Ok(true)
}

## Whether the harness switchboard lets sync install a tool.
export proc install_enabled(tool: Str, switches: Map[Bool]) -> Result[Bool, Error] {
  for pair in CLI_HARNESSES {
    if pair[0] == tool {
      if tool == "pi" { return Ok(switches.get("pi")? or switches.get("pi-codex-api")?) }
      return Ok(switches.get(pair[1])? or (tool == "opencode" and !sync_net.portable()? and switches.get("pi")? and switches.get("opencode-go")?))
    }
  }
  Ok(true)
}

## The launchers a tool provides under `~/.local/bin`.
export pure executables(tool: Str) -> List[Str] {
  for entry in TOOL_EXECUTABLES {
    if entry[0] == tool { return entry[1..] }
  }
  [tool]
}

## The tools a tool's installer needs before it runs.
export pure prerequisites(tool: Str) -> List[Str] {
  var needs: List[Str] = []
  if tool in NODE_RUNTIME_TOOLS { needs = needs.push("nodejs") }
  if tool == "dsh" { needs = needs.push("pnpm") }
  if tool == "player" { needs = needs.push("ffmpeg") }
  needs
}

## Every tool the graph declares for the chosen names, sorted.
export pure declared(names: List[Str]) -> List[Str] {
  var found: Set[Str] = (names + ALWAYS_DECLARED).to_set()
  var pending = found.to_list()
  while pending.len() > 0 {
    let tool = pending[pending.len() - 1]
    pending = pending[0..pending.len() - 1]
    for need in prerequisites(tool) {
      if need not in found {
        found = found.add(need)
        pending = pending.push(need)
      }
    }
  }
  found.to_list() |> sort
}

pure desktop(host: Host) -> Bool {
  [pair for pair in DESKTOP_HOSTS if pair[0] == host.platform and pair[1] == host.arch].len() > 0
}

## The platform's default tools, filtered by the server profile and the switchboard. A control-plane host has none, and neither has Laputa, whose tools come from its generation.
export proc default_tools(host: Host, server_tools: Path, switches: Map[Bool]) -> Result[List[Str], Error] {
  return Ok([]) when host.profile in ["control-plane", "laputa"]
  var tools = ["fd", "rg"]
  if desktop(host) { tools += ["jaq", "usr-hook", "ast-grep", "bun"] }
  tools += "claude devin opencode pi fx agy muse fastermod tm ish stuff e fz srv git python3 uv cf agent-browser rage vault".split(" ")
  # Google publishes no musl build of Antigravity.
  if host.musl { tools = [tool for tool in tools if tool != "agy"] }
  if desktop(host) { tools += ["ffmpeg", "nodejs", "pnpm", "syncthing", "shuck", "gdrive", "img", "gluon", "lz", "ctrs", "zig"] }
  if host.platform == "linux" and host.arch in ["x86_64", "aarch64"] { tools = tools.push("zzz") }
  if host.platform == "darwin" {
    tools += ["view", "xtty"]
    if host.arch == "aarch64" { tools += ["agent-desktop", "mold", "stats", "stats-menu-bar"] }
  }
  if host.platform == "darwin" or host.rustup { tools += ["cargo-mutants", "cargo-llvm-cov"] }
  tools = tools.push("gh")
  if host.platform == "linux" and host.arch == "x86_64" {
    tools = tools.push("mold")
    if host.musl { tools = tools.push("player") }
  } else if host.platform == "linux" and host.arch == "aarch64" {
    tools = tools.push("mold")
  }
  if host.profile == "server" {
    if !(server_tools.is_file() ?? false) {
      return Err(InventoryError.Invalid(f"server tool profile is missing: {server_tools}"))
    }
    let allowed = server_tools.read_text()?.words()
    tools = [tool for tool in tools if tool in allowed]
  }
  var enabled: List[Str] = []
  for tool in tools {
    if install_enabled(tool, switches)? { enabled = enabled.push(tool) }
  }
  Ok(enabled)
}

## The programs Alpine's packages provide in place of `tools` on a CPU older than x86-64-v3, each with its package.
export pure alpine_programs(tools: List[Str]) -> List[List[Str]] {
  [[row[2], row[1]] for row in ALPINE_TOOLS if row[0] in tools]
}

## Tools whose x86-64 build runs on a CPU older than x86-64-v3.
export const PORTABLE_TOOLS = ["ish", "opencode", "zzz"]

## Those of `tools` that sync installs on a CPU older than x86-64-v3.
export pure portable(tools: List[Str]) -> List[Str] {
  [tool for tool in tools if tool in PORTABLE_TOOLS]
}

## What sync leaves out on a CPU older than x86-64-v3 of the `tools` it would install elsewhere, and why.
export pure left_out(tools: List[Str]) -> List[sync_report.TaskLine] {
  let packaged = [row for row in ALPINE_TOOLS if row[0] in tools]
  let named = [row[0] for row in packaged]
  let rest = [tool for tool in tools if tool not in named and tool not in PORTABLE_TOOLS]
  let because = "this CPU is older than x86-64-v3"
  var lines: List[sync_report.TaskLine] = []
  if named.len() > 0 {
    let sources = [f"{row[0]} ({row[1]})" for row in packaged].join(separator: ", ")
    lines = lines.push(sync_report.TaskLine(name: "tools:alpine", state: "skipped", detail: f"{because}: Alpine packages provide {sources}"))
  }
  if rest.len() > 0 {
    lines = lines.push(sync_report.TaskLine(name: "tools:v3", state: "skipped", detail: f"{because}, which these are built for or run on: {rest.join(separator: ", ")}"))
  }
  lines
}

## Whether a path is an executable file after following links.
export proc runnable(location: Path) -> Bool {
  match fs.stat(location, follow_symlinks: true) {
    Ok(stat) => stat.kind == "file" and fs.executable(stat.mode)
    Err(_) => false
  }
}

## The absolute host `path`, such as `/etc/os-release`, prefixed with `SYNC_HOST_ROOT` when it is set; a relative root is an error.
export proc host_path(absolute: Str) -> Result[Path, Error] {
  let root = env.get_or("SYNC_HOST_ROOT", "")?
  return Err(InventoryError.Invalid("SYNC_HOST_ROOT must be an absolute path")) when root != "" and !root.starts_with("/")
  Ok(fp"{root}{absolute}")
}

## The `ID` in the host's os-release file, or an empty string.
export proc os_id() -> Result[Str, Error] {
  for line in (host_path("/etc/os-release")?.read_text() ?? "").lines() {
    return Ok(line.trim()[3..]) when line.trim().starts_with("ID=")
  }
  Ok("")
}

proc musl_userland() -> Result[Bool, Error] {
  return Ok(true) when os_id()? == "laputa" or (host_path("/etc/alpine-release")?.exists() ?? false)
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/ldd"
  match process.run(process.command_argv("ldd", ["ldd", "--version"], stdin: p"/dev/null", stdout: out, stderr: out, timeout: 10s)) {
    Ok(_) => Ok("musl" in (out.read_text() ?? "").lower())
    Err(_) => Ok(false)
  }
}

## Observe the host the way Python sync's context does.
export proc host(platform: Str, arch: Str, home: Path) -> Result[Host, Error] {
  var profile = env.get_or("DL_PROFILE", "")?
  let mode = host_path("/etc/home/install-mode")?
  if profile == "" and (mode.is_file() ?? false) {
    profile = mode.read_text()?.trim()
  }
  if profile == "" and platform == "linux" and os_id()? == "laputa" { profile = "laputa" }
  let musl = if platform == "linux" and arch in ["x86_64", "aarch64"] { musl_userland()? } else { false }
  Ok(Host(platform: platform, arch: arch, profile: profile, rustup: runnable(fp"{home}/.cargo/bin/rustup"), musl: musl))
}

## Location of the first observed name for the file.
export enum ProviderSource { LocalBin, Alternate, Bundled }
type Candidate = {source: ProviderSource, path: Path}
## Logical file length and content digest, independent of launcher spelling.
export type Provider = {source: ProviderSource, bytes: Int, sha256: Str, launcher_proof: LauncherProof, elf_linkage: ElfLinkage?}
## Direct load requirements. Withhold path-valued dependency names from the report.
export type ElfLinkage = {machine: Str, interpreter: Bool, needed: List[Str], path_dependencies: Int}
## Evidence at a launcher path. A matching link proves only the link text and mode.
export enum LauncherProof { Unproven, Drift, FileMatch, LinkMatch }
## Observations do not establish absence outside the locations examined.
export type ExecutableObservation = {name: Str, local_bin: Bool, alternate: Bool, bundled: Bool, providers: List[Provider]}
## Declared tools, launchers and prerequisites for a specific host selection.
export type ProfileInventory = {host: Host, tools: List[Str], declared: List[Str], executables: List[ProfileExecutable]}
## Launcher names and installation prerequisites for one declared tool.
export type ProfileExecutable = {tool: Str, names: List[Str], prerequisites: List[Str]}

## Operating systems with desktop dotfile layers.
export enum DesktopPlatform: Str { Darwin = "darwin", Linux = "linux" }
## Executable source selected by the dotfile link planner for one platform.
export type DotfileLauncher = {platform: DesktopPlatform, name: Str, enabled: Bool, sha256: Str}

## Restrict the inventory to direct executable files declared under .local/bin.
export proc dotfile_launchers(root: Path, target: Path, system_name: Str) -> Result[List[DotfileLauncher], Error] {
  let platform = system_name.require(DesktopPlatform)?
  let links = sync_links.discover(root, target, system_name)?
  var rows: List[DotfileLauncher] = []
  for enabled in [true, false] {
    for spec in (if enabled { links.desired } else { links.disabled }) {
      if spec.directory or !spec.relative.starts_with(".local/bin/") { continue }
      let parts = spec.relative.split("/")
      if parts.len() != 3 { continue }
      let source = fs.stat(spec.source, follow_symlinks: false)?
      if source.kind != "file" or !fs.executable(source.mode) { continue }
      rows += [DotfileLauncher(platform:, name: parts[2], enabled:, sha256: hash.sha256(spec.source)?.hex())]
    }
  }
  Ok(rows |> sort-by .name)
}

## Compare direct file claims with both the ownership record and its verified manifest.
export proc launcher_proof(record: Path, claims: Map[sync_ownership.Claim], file: Path) -> Result[LauncherProof, Error] {
  let claim = match claims.get(file.display()) {
    Ok(value) => value
    Err(_) => { return Ok(.Unproven) }
  }
  return Ok(.Unproven) when claim.kind != "F"
  return Ok(.Drift) unless sync_ownership.recorded(record, claim.kind, file)?
  let actual = sync_ownership.fingerprint(file, claim.kind)?
  return Ok(.Drift) when actual == null or actual != claim.fingerprint
  Ok(if file.is_symlink()? { .LinkMatch } else { .FileMatch })
}

## Interpret the complete elf.inspect kind vocabulary at the API boundary.
export pure is_elf(kind: Str) -> Result[Bool, Error] {
  return Ok(false) when kind == "not-elf"
  return Ok(true) when kind in ["none", "relocatable", "executable", "shared", "core", "unknown"]
  Err(InventoryError.Invalid("unrecognized elf.inspect kind"))
}

## Observe local launchers, alternate PATH providers, and the installed Codex rg bundle.
export proc observations(names: List[Str], home: Path, search: Str, record: Path) -> Result[List[ExecutableObservation], Error] {
  let claims = sync_ownership.load(record)?
  let bindir = fp"{home}/.local/bin"
  let codex = fp"{bindir}/codex".resolve()
  var rows: List[ExecutableObservation] = []
  for name in names {
    var candidates = [Candidate(.LocalBin, fp"{bindir}/{name}")]
    if let Ok(binary) = codex {
      if name == "rg" { candidates += [Candidate(.Bundled, fp"{binary.parent().parent()}/codex-path/rg")] }
    }
    for directory in search.split(":") {
      if directory != "" {
        candidates += [Candidate(.Alternate, fp"{directory}/{name}")]
      }
    }
    var seen: Set[Str] = set.empty()
    var bundled = false
    var local_bin = false
    var alternate = false
    let providers: List[Provider] = collect {
      for candidate in candidates {
        let file = candidate.path
        let stat = match fs.stat(file, follow_symlinks: true) {
          Ok(value) => value
          Err(_) => { continue }
        }
        continue unless stat.kind == "file" and fs.executable(stat.mode)
        if candidate.source == .Bundled { bundled = true }
        let identity = f"{stat.dev}:{stat.ino}"
        continue when identity in seen
        seen = seen.add(identity)
        let digest = hash.sha256(file)?.hex()
        let info = elf.inspect(file)?
        let linkage = if !is_elf(info.type)? { null } else {
          let libraries = [name for name in info.needed if "/" not in name]
          ElfLinkage(machine: info.machine, interpreter: info.interpreter != "", needed: libraries,
                     path_dependencies: info.needed.len() - libraries.len())
        }
        let proof: LauncherProof = if candidate.source == .LocalBin { launcher_proof(record, claims, file)? } else { .Unproven }
        let after = fs.stat(file, follow_symlinks: true)?
        if stat.dev != after.dev or stat.ino != after.ino or stat.size != after.size or stat.mtime_ns != after.mtime_ns {
          return Err(InventoryError.Invalid(f"{name} changed during inventory"))
        }
        if candidate.source == .LocalBin { local_bin = true }
        if candidate.source == .Alternate { alternate = true }
        yield Provider(source: candidate.source, bytes: stat.size, sha256: digest, launcher_proof: proof, elf_linkage: linkage)
      }
    }
    rows += [ExecutableObservation(name:, local_bin:, alternate:, bundled:, providers:)]
  }
  Ok(rows)
}

## Select a profile with the same tool and prerequisite rules as sync.
export proc profile_inventory(host: Host, server_tools: Path, switches: Map[Bool]) -> Result[ProfileInventory, Error] {
  let tools = default_tools(host, server_tools, switches)? |> sort
  let all = declared(tools)
  let entries = [ProfileExecutable(tool: tool, names: executables(tool), prerequisites: prerequisites(tool)) for tool in all]
  Ok(ProfileInventory(host: host, tools: tools, declared: all, executables: entries))
}
