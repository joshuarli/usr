##! Plan and launch one command inside a Seatbelt (macOS) or bubblewrap (Linux, out of scope) sandbox.

const MAC_READ_DIRS = ["/System", "/usr", "/bin", "/sbin", "/Library/Frameworks", "/opt/homebrew", "/private/etc/ssl"]
const MAC_READ_FILES = [
  "/private/etc/hosts", "/private/etc/resolv.conf", "/private/etc/nsswitch.conf", "/private/etc/passwd", "/private/etc/group",
  "/var/select/developer_dir", "/private/var/select/developer_dir", "/dev/null", "/dev/zero", "/dev/random", "/dev/urandom",
  "/dev/tty", "/dev/stdin", "/dev/stdout", "/dev/stderr"
]
const LINUX_READ_DIRS = ["/usr", "/bin", "/lib", "/lib64", "/sbin", "/etc/ssl", "/etc/pki", "/etc/ca-certificates"]
const LINUX_READ_FILES = [
  "/etc/resolv.conf", "/etc/hosts", "/etc/nsswitch.conf", "/etc/gai.conf", "/etc/passwd", "/etc/group", "/etc/localtime",
  "/etc/ld.so.cache", "/etc/ld.so.conf"
]
const OPTIONS = ["--help", "--ro", "--rw", "--offline", "--no-skills", "--explain"]
const CONTROL = rx"[\x00-\x1f\x7f]"
const LOW_CONTROL = rx"[\x00-\x1f]"
const NEGATIVE_NUMBER = rx"^-(\d+|\d*\.\d+)$"
const SANDBOX_EXEC = "/usr/bin/sandbox-exec"

## A failure to plan or launch the sandbox; the command never runs outside a sandbox.
export error SandboxError = Failed

## A command-line error reported with the usage text and status 2.
export error CliError = Usage(message: Str)

## One host directory exposed to the child, at its canonical path.
export type Grant = {path: Str, writable: Bool}

## The tracked usr skill and instruction sources, all canonical host paths.
export type Sources = {skills: Str, agent_instructions: Str, instructions: Str, pr_template: Str, claude_agents: Str?}

## The validated sandbox plan: backend, canonical cwd and home, grants, optional sources, network mode and the command.
export type Plan = {backend: Str, cwd: Str, home: Str, grants: List[Grant], sources: Sources?, offline: Bool, command: List[Str], explain: Bool}

## The parsed command line.
export type Options = {help: Bool, ro: List[Str], rw: List[Str], offline: Bool, no_skills: Bool, explain: Bool, command: List[Str]}

## A name and its value, in the order the sandbox applies them.
export type Pair = {name: Str, value: Str}

## A host source and the private-home path it appears at.
export type Binding = {source: Str, destination: Str}

pure failed(message: Str) -> Error {
  SandboxError.Failed(message)
}

pure usage(message: Str) -> CliError {
  CliError.Usage(message)
}

pure contained(child: Str, parent: Str) -> Bool {
  parent == "/" or child == parent or child.starts_with(parent + "/")
}

pure os_error(location: Str, failure: Error) -> Str {
  let code = failure.errno ?? 0
  let reason = if code == 2 { "No such file or directory" } else if code == 13 { "Permission denied" } else if code == 20 { "Not a directory" } else { failure.message }
  if code == 0 { failure.message } else { f"[Errno {code}] {reason}: {py_repr(location)}" }
}

pure py_repr(text: Str) -> Str {
  let escaped = text.replace("\\", with: "\\\\").replace("'", with: "\\'").replace("\n", with: "\\n").replace("\r", with: "\\r").replace("\t", with: "\\t")
  "'" + escaped + "'"
}

pure has_control(text: Str) -> Bool {
  CONTROL.find(text).len() > 0
}

proc kind_of(location: Str, follow: Bool) -> Str {
  match fs.stat(Path(location), follow_symlinks: follow) {
    Ok(found) => found.kind
    Err(_) => ""
  }
}

proc is_dir(location: Str) -> Bool {
  kind_of(location, true) == "dir"
}

proc is_file(location: Str) -> Bool {
  kind_of(location, true) == "file"
}

proc expand_user(raw: Str) -> Result[Str, Error] {
  if !raw.starts_with("~") { return Ok(raw) }
  let slash = raw.find("/") ?? raw.byte_len()
  let name = raw[1..slash]
  let rest = raw[slash..raw.byte_len()]
  var base = ""
  if name == "" {
    let configured = env.get("HOME") ?? ""
    base = if configured != "" { configured } else { user.current()?.home.display() }
  } else {
    match user.lookup(name) {
      Ok(account) => { base = account.home.display() }
      Err(_) => { return Ok(raw) }
    }
  }
  var trimmed = base
  while trimmed.ends_with("/") { trimmed = trimmed[0..trimmed.byte_len() - 1] }
  let joined = trimmed + rest
  Ok(if joined == "" { "/" } else { joined })
}

proc canonical_dir(raw: Str) -> Result[Str, Error] {
  let expanded = expand_user(raw)?
  match Path(expanded).resolve() {
    Err(failure) => Err(failed(f"cannot resolve directory {py_repr(raw)}: {os_error(expanded, failure)}"))
    Ok(location) => {
      let text = location.display()
      if !is_dir(text) { return Err(failed(f"directory expected: {raw}")) }
      if has_control(text) { return Err(failed(f"control character in directory path: {py_repr(raw)}")) }
      Ok(text)
    }
  }
}

proc add_grants(found: List[Grant], home: Str, paths: List[Str], writable: Bool) -> Result[List[Grant], Error] {
  var grants = found
  for raw in paths {
    let location = canonical_dir(raw)?
    if contained(home, location) { return Err(failed(f"refusing to grant the host home or an ancestor: {location}")) }
    for grant in grants {
      if contained(location, grant.path) or contained(grant.path, location) {
        return Err(failed(f"overlapping or duplicate grants: {location}"))
      }
    }
    grants += [Grant(path: location, writable: writable)]
  }
  Ok(grants)
}

proc explicit_grants(cwd: Str, home: Str, readonly: List[Str], writable: List[Str]) -> Result[List[Grant], Error] {
  if contained(home, cwd) { return Err(failed("refusing to grant the host home or one of its ancestors as CWD")) }
  let first = add_grants([Grant(path: cwd, writable: true)], home, readonly, false)?
  add_grants(first, home, writable, true)
}

proc agent_definitions(base: Str, real_base: Str) -> Result[Str?, Error] {
  let location = f"{base}/.claude/agents"
  if !is_dir(location) { return Ok(null) }
  let found = canonical_dir(location)?
  if !contained(found, real_base) { return Err(failed(f"agent definition source resolves outside usr: {found}")) }
  Ok(found)
}

proc tracked_file(location: Str) -> Result[Str, Error] {
  let resolved = match Path(location).resolve() {
    Ok(found) => found.display()
    Err(failure) => { return Err(failed(os_error(location, failure))) }
  }
  if !is_file(resolved) { return Err(failed(f"not a file: {resolved}")) }
  Ok(resolved)
}

proc get_sources(home: Str, enabled: Bool) -> Result[Sources?, Error] {
  if !enabled { return Ok(null) }
  let base = f"{home}/usr/dotfiles/base"
  if !is_dir(base) { return Ok(null) }
  let skills = canonical_dir(f"{base}/.agents/skills")?
  let agent_instructions = canonical_dir(f"{base}/.agents/instructions")?
  let resolved = tracked_file(f"{base}/.agents/instructions/AGENTS.md")?
  let pr_template = tracked_file(f"{base}/.agents/pr.md")?
  let real_base = Path(base).resolve()?.display()
  for source in [skills, agent_instructions, resolved, pr_template] {
    if !contained(source, real_base) { return Err(failed("tracked skill or instruction source resolves outside usr")) }
  }
  Ok(Sources(skills: skills, agent_instructions: agent_instructions, instructions: resolved, pr_template: pr_template,
             claude_agents: agent_definitions(base, real_base)?))
}

pure is_flag(word: Str) -> Bool {
  word.starts_with("-") and word.byte_len() > 1 and NEGATIVE_NUMBER.find(word).len() == 0
}

pure option_named(name: Str) -> Result[Str?, CliError] {
  if name in OPTIONS { return Ok(name) }
  if !name.starts_with("--") { return Ok(null) }
  let matches = [option for option in OPTIONS if option.starts_with(name)]
  if matches.len() == 1 { return Ok(matches[0]) }
  if matches.len() > 1 { return Err(usage(f"ambiguous option: {name} could match {matches.join(", ")}")) }
  Ok(null)
}

## Parses the command line like argparse: options up to the first word that is not one, the rest is the command.
export pure parse_options(argv: List[Str]) -> Result[Options, CliError] {
  var parsed = Options(help: false, ro: [], rw: [], offline: false, no_skills: false, explain: false, command: [])
  var strays: List[Str] = []
  var index = 0
  while index < argv.len() {
    let word = argv[index]
    index += 1
    if word == "--" or !is_flag(word) or (" " in word and !word.starts_with("--")) {
      parsed.command = argv[index - 1..argv.len()]
      break
    }
    if word == "-h" {
      parsed.help = true
      return Ok(parsed)
    }
    let equals = if word.starts_with("--") { word.find("=") ?? -1 } else { -1 }
    let given = if equals < 0 { word } else { word[0..equals] }
    let inline = if equals < 0 { null } else { word[equals + 1..word.byte_len()] }
    let option = option_named(given)?
    if option == null {
      if " " in word {
        parsed.command = argv[index - 1..argv.len()]
        break
      }
      strays += [word]
      continue
    }
    let name = option ?? ""
    if name == "--help" {
      parsed.help = true
      return Ok(parsed)
    }
    if name in ["--offline", "--no-skills", "--explain"] {
      if inline != null { return Err(usage(f"argument {name}: ignored explicit argument '{inline ?? ""}'")) }
      if name == "--offline" { parsed.offline = true }
      if name == "--no-skills" { parsed.no_skills = true }
      if name == "--explain" { parsed.explain = true }
      continue
    }
    var text = inline
    if text == null {
      if index >= argv.len() or is_flag(argv[index]) or argv[index] == "--" {
        return Err(usage(f"argument {name}: expected one argument"))
      }
      text = argv[index]
      index += 1
    }
    if name == "--ro" { parsed.ro += [text ?? ""] }
    if name == "--rw" { parsed.rw += [text ?? ""] }
  }
  if strays.len() > 0 { return Err(usage(f"unrecognized arguments: {strays.join(" ")}")) }
  Ok(parsed)
}

## Builds and validates the plan; backend, home and cwd default to the host's and exist only for tests.
export proc plan(options: Options, backend_name: Str?, home_path: Str?, cwd_path: Str?) -> Result[Plan, Error] {
  let backend = backend_name ?? system.uname()?.sysname
  if backend not in ["Darwin", "Linux"] { return Err(failed(f"unsupported platform: {backend}")) }
  let account = home_path ?? user.current()?.home.display()
  let home = match Path(account).resolve() {
    Ok(location) => location.display()
    Err(failure) => { return Err(failed(os_error(account, failure))) }
  }
  let cwd = canonical_dir(cwd_path ?? fs.cwd()?.display())?
  var command = options.command
  if command.len() > 0 and command[0] == "--" { command = command[1..command.len()] }
  if command.len() == 0 { command = [if backend == "Darwin" { "/bin/zsh" } else { "/bin/sh" }] }
  let grants = explicit_grants(cwd, home, options.ro, options.rw)?
  let sources = get_sources(home, !options.no_skills)?
  Ok(Plan(backend: backend, cwd: cwd, home: home, grants: grants, sources: sources, offline: options.offline, command: command, explain: options.explain))
}

## The child's whole environment: fixed values, then validated terminal and locale variables from the host.
export proc environment(home: Str, backend: Str) -> Result[List[Pair], Error] {
  let name = user.current()?.name
  let search = if backend == "Darwin" { "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin" } else { "/usr/local/bin:/usr/bin:/bin:/usr/local/sbin:/usr/sbin:/sbin" }
  let temporary = if backend == "Linux" { "/tmp" } else { Path(home).parent().display() + "/tmp" }
  var pairs = [
    Pair(name: "HOME", value: home), Pair(name: "USER", value: name), Pair(name: "LOGNAME", value: name),
    Pair(name: "PATH", value: search), Pair(name: "TMPDIR", value: temporary), Pair(name: "PYTHONNOUSERSITE", value: "1")
  ]
  for variable in ["TERM", "COLORTERM", "LANG", "LC_ALL", "LC_CTYPE"] {
    let value = env.get(variable) ?? ""
    if value != "" and LOW_CONTROL.find(value).len() == 0 {
      pairs += [Pair(name: variable, value: value)]
    }
  }
  Ok(pairs)
}

## The relative symlinks created in the private home, in application order.
export pure alias_map() -> List[Pair] {
  [
    Pair(name: ".claude/skills", value: "../.agents/skills"),
    Pair(name: ".codex/AGENTS.md", value: "../.agents/instructions/AGENTS.md"),
    Pair(name: ".claude/CLAUDE.md", value: "../.agents/instructions/normal.claude.md"),
    Pair(name: ".config/opencode/AGENTS.md", value: "../../.agents/instructions/AGENTS.md"),
    Pair(name: ".config/muse/AGENTS.md", value: "../../.agents/instructions/AGENTS.md"),
    Pair(name: ".gemini/config/AGENTS.md", value: "../../.agents/instructions/AGENTS.md"),
    Pair(name: ".commandcode/AGENTS.md", value: "../.agents/instructions/AGENTS.md"),
    Pair(name: ".dsh/AGENTS.md", value: "../.agents/instructions/AGENTS.md")
  ]
}

## Where each tracked source appears under the given home.
export pure skill_bindings(sources: Sources, home: Str) -> List[Binding] {
  var bindings = [
    Binding(source: sources.skills, destination: f"{home}/.agents/skills"),
    Binding(source: sources.agent_instructions, destination: f"{home}/.agents/instructions"),
    Binding(source: sources.pr_template, destination: f"{home}/.agents/pr.md")
  ]
  let agents = sources.claude_agents
  if agents != null { bindings += [Binding(source: agents ?? "", destination: f"{home}/.claude/agents")] }
  bindings
}

## The bubblewrap argv; bwrap is its resolved path, null when it is not installed.
export proc linux_command(plan: Plan, bwrap: Str?) -> Result[List[Str], Error] {
  if bwrap == null { return Err(failed("bubblewrap (bwrap) is required on Linux; no fallback")) }
  var args = [bwrap ?? "", "--unshare-all", "--die-with-parent", "--new-session", "--clearenv"]
  if !plan.offline { args += ["--share-net"] }
  args += ["--proc", "/proc", "--dev", "/dev", "--tmpfs", "/tmp", "--tmpfs", "/run", "--dir", "/etc", "--dir", "/var/tmp"]
  for location in LINUX_READ_DIRS {
    if is_dir(location) { args += ["--ro-bind", location, location] }
  }
  for location in LINUX_READ_FILES {
    if is_file(location) { args += ["--ro-bind", location, location] }
  }
  args += ["--dir", plan.home]
  let sources = plan.sources
  if sources != null {
    let present = sources ?? Sources(skills: "", agent_instructions: "", instructions: "", pr_template: "", claude_agents: null)
    var reserved = [binding.destination for binding in skill_bindings(present, plan.home)]
    reserved += [f"{plan.home}/{alias.name}" for alias in alias_map()]
    for grant in plan.grants {
      for destination in reserved {
        if contained(destination, grant.path) or contained(grant.path, destination) {
          return Err(failed(f"grant conflicts with private home adapter: {grant.path}"))
        }
      }
    }
  }
  for grant in plan.grants {
    args += [if grant.writable { "--bind" } else { "--ro-bind" }, grant.path, grant.path]
  }
  let protected_git = f"{plan.cwd}/.git"
  if kind_of(protected_git, false) == "symlink" { return Err(failed("refusing symlinked .git metadata")) }
  if kind_of(protected_git, true) != "" { args += ["--ro-bind", protected_git, protected_git] }
  if sources != null {
    let present = sources ?? Sources(skills: "", agent_instructions: "", instructions: "", pr_template: "", claude_agents: null)
    for binding in skill_bindings(present, plan.home) {
      args += ["--ro-bind", binding.source, binding.destination]
    }
    for alias in alias_map() {
      args += ["--symlink", alias.value, f"{plan.home}/{alias.name}"]
    }
  }
  for pair in environment(plan.home, "Linux")? {
    args += ["--setenv", pair.name, pair.value]
  }
  Ok(args + ["--chdir", plan.cwd, "--"] + plan.command)
}

pure sbpl_path(location: Str, mode: Str) -> Result[Str, Error] {
  Ok(f"({mode} {json.encode(location)?})")
}

## The Seatbelt profile text for the plan, with scratch as the private temporary directory.
export proc macos_profile(plan: Plan, scratch: Str) -> Result[Str, Error] {
  var reads = [sbpl_path("/", "literal")?, sbpl_path("/var", "literal")?]
  for location in MAC_READ_DIRS {
    if is_dir(location) { reads += [sbpl_path(location, "subpath")?] }
  }
  for location in MAC_READ_FILES {
    if kind_of(location, true) != "" { reads += [sbpl_path(location, "literal")?] }
  }
  for grant in plan.grants { reads += [sbpl_path(grant.path, "subpath")?] }
  reads += [sbpl_path(scratch, "subpath")?]
  let sources = plan.sources
  if sources != null {
    let present = sources ?? Sources(skills: "", agent_instructions: "", instructions: "", pr_template: "", claude_agents: null)
    for binding in skill_bindings(present, f"{scratch}/home") {
      reads += [sbpl_path(binding.source, if is_dir(binding.source) { "subpath" } else { "literal" })?]
    }
  }
  var writes: List[Str] = []
  for grant in plan.grants {
    if grant.writable { writes += [sbpl_path(grant.path, "subpath")?] }
  }
  writes += [sbpl_path(scratch, "subpath")?]
  let git = f"{plan.cwd}/.git"
  if kind_of(git, false) == "symlink" { return Err(failed("refusing symlinked .git metadata")) }
  var lookups = ["com.apple.system.logger", "com.apple.logd", "com.apple.system.opendirectoryd.libinfo", "com.apple.system.opendirectoryd.membership"]
  if !plan.offline {
    lookups += ["com.apple.SystemConfiguration.configd", "com.apple.SystemConfiguration.DNSConfiguration"]
  }
  let names = [f"(global-name \"{name}\")" for name in lookups]
  var lines = [
    "(version 1)", "(deny default)",
    "(allow process-exec)", "(allow process-fork)",
    "(allow process-info* (target same-sandbox))", "(allow signal (target same-sandbox))",
    "(allow sysctl-read)", "(allow ipc-posix-shm)", "(allow ipc-posix-sem)",
    "(allow file-read-metadata (vnode-type DIRECTORY))",
    "(allow mach-lookup " + names.join(" ") + ")",
    "(allow file-read* " + reads.join(" ") + ")",
    "(allow file-write* " + writes.join(" ") + ")",
    "(allow file-ioctl (literal \"/dev/tty\") (literal \"/dev/null\") (literal \"/dev/ptmx\") (regex #\"^/dev/ttys[0-9]+$\"))",
    "(allow pseudo-tty)",
    "(allow file-read* file-write* (literal \"/dev/ptmx\") (regex #\"^/dev/ttys[0-9]+$\"))",
    "(allow file-write* (literal \"/dev/null\") (literal \"/dev/tty\") (literal \"/dev/stdout\") (literal \"/dev/stderr\"))"
  ]
  if kind_of(git, true) != "" {
    let quoted = sbpl_path(git, "subpath")?
    lines += [f"(deny file-write-data {quoted})", f"(deny file-write-create {quoted})", f"(deny file-write-unlink {quoted})"]
  }
  if !plan.offline { lines += ["(allow network*)"] }
  Ok(lines.join("\n") + "\n")
}

## The host system files the profile reads.
export pure mac_read_files() -> List[Str] {
  MAC_READ_FILES
}

## Creates the private home and temporary directory in scratch, with the skill sources and the alias symlinks.
export proc prepare_private_home(plan: Plan, scratch: Str) -> Result[Unit, Error] {
  let home = f"{scratch}/home"
  Path(home).mkdir()?
  Path(home).chmod(0o700)?
  Path(f"{scratch}/tmp").mkdir()?
  Path(f"{scratch}/tmp").chmod(0o700)?
  let sources = plan.sources
  if sources != null {
    let present = sources ?? Sources(skills: "", agent_instructions: "", instructions: "", pr_template: "", claude_agents: null)
    for binding in skill_bindings(present, home) {
      let destination = Path(binding.destination)
      destination.parent().mkdir(true)?
      destination.symlink(to: Path(binding.source))?
    }
    for alias in alias_map() {
      let destination = Path(f"{home}/{alias.name}")
      destination.parent().mkdir(true)?
      destination.symlink(to: Path(alias.value))?
    }
  }
  Ok()
}

proc macos_command(plan: Plan, scratch: Str) -> Result[List[Str], Error] {
  if !is_file(SANDBOX_EXEC) { return Err(failed("/usr/bin/sandbox-exec missing; no fallback")) }
  let profile = f"{scratch}/profile.sb"
  Path(profile).write(macos_profile(plan, scratch)?, mode: 0o600)?
  Ok([SANDBOX_EXEC, "-f", profile] + plan.command)
}

proc json_list(items: List[Str]) -> Result[Str, Error] {
  var encoded: List[Str] = []
  for item in items { encoded += [json.encode(item)?] }
  Ok("[" + encoded.join(", ") + "]")
}

proc describe(plan: Plan, argv: List[Str], profile: Str?) -> Result[Unit, Error] {
  print f"backend: {if plan.backend == "Darwin" { "Seatbelt" } else { "bubblewrap" }}"
  print f"project (rw): {plan.cwd}"
  var index = 1
  while index < plan.grants.len() {
    let grant = plan.grants[index]
    print f"{if grant.writable { "rw" } else { "ro" }}: {grant.path}"
    index += 1
  }
  print f"home: {if plan.backend == "Darwin" { "private temporary directory" } else { "private namespace at " + plan.home }}"
  print f"tracked usr skills: {if plan.sources != null { "read-only" } else { "not mounted" }}"
  print f"network: {if plan.offline { "offline" } else { "unrestricted" }}"
  print f"command: {json_list(plan.command)?}"
  print f"backend argv: {json_list(argv)?}"
  if profile != null {
    print "Seatbelt profile:"
    io.write_stdout(profile ?? "")?
  }
  Ok()
}

proc wait_for(argv: List[Str]) -> Result[Int, Error] {
  let signalled = unix.signal_setup(["INT"])
  if signalled is Err(_) { return Err(failed("cannot capture SIGINT")) }
  let child = spawn run @argv ?
  var interrupted = false
  while true {
    let done = process.wait_timeout([child], 100ms)?
    if unix.take_signals()?.len() > 0 { interrupted = true }
    if done != null {
      if interrupted { return Ok(130) }
      if done.status.signaled() { return Ok(256 - done.status.signal_number()?) }
      return Ok(done.status.exit_code()?)
    }
  }
  Ok(1)
}

proc launch(argv: List[Str], directory: Str?, pairs: List[Pair]?) -> Result[Int, Error] {
  if directory == null { return wait_for(argv) }
  var words = ["/usr/bin/env", "-i"]
  for pair in pairs ?? [] { words += [f"{pair.name}={pair.value}"] }
  let command = words + argv
  cd (Path(directory ?? "/")) { wait_for(command)? }?
}

## Runs or explains the plan and returns the exit status; bwrap is the resolved bubblewrap path, null when absent.
export proc run_plan(plan: Plan, bwrap: Str?) -> Result[Int, Error] {
  if plan.backend == "Linux" {
    let command = linux_command(plan, bwrap)?
    if plan.explain {
      describe(plan, command, null)?
      return Ok(0)
    }
    return launch(command, null, null)
  }
  let scratch = fs.tempdir()?
  let root = scratch.host_path()?.resolve()?.display()
  Path(root).chmod(0o700)?
  prepare_private_home(plan, root)?
  let command = macos_command(plan, root)?
  if plan.explain {
    describe(plan, command, fp"{root}/profile.sb".read_text()?)?
    return Ok(0)
  }
  launch(command, plan.cwd, environment(f"{root}/home", "Darwin")?)
}

## Plans and runs the options, reporting a failure as "sbx: MESSAGE" with status 1.
export proc main_flow(options: Options, backend_name: Str?, home_path: Str?, cwd_path: Str?, bwrap: Str?) -> Int {
  match plan(options, backend_name, home_path, cwd_path) {
    Err(problem) => {
      eprint f"sbx: {problem.message}"
      1
    }
    Ok(planned) => match run_plan(planned, bwrap) {
      Ok(code) => code
      Err(problem) => {
        eprint f"sbx: {problem.message}"
        1
      }
    }
  }
}
