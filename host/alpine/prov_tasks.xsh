##! The Alpine provisioner's task kinds: each probe, apply and verify, the server and desktop graphs, the verify-only checks and the graph executor.

use dag
use launcher_pins
use prov_ctrs
use prov_sys
use prov_tinyland
use sync_net
use sync_report
use tuning

## A task state observed without changing anything.
export type Inspected = {task: dag.Task, probe: prov_sys.Probe}

## A runtime property the task postconditions do not already establish.
## `capability` names the hardware or environment the check needs; "none"
## means it always runs. A check whose capability is absent is reported
## as skipped, never waived silently.
export type Check = {label: Str, kind: Str, arg: Str, capability: Str}

type Loader = {defaults: Str, key: Str, generated: Str, regenerate: List[Str], microcode: Bool}
type SyncTask = {name: Str, state: Str, detail: Str}
type SyncPlan = {tasks: List[SyncTask]}
type HostLimits = {name: Str, memory_reserved: Str?}
type HostRegistry = {hosts: List[HostLimits]}
type Update = {missing: List[Str], content: Str}

## The optional steps an operator may decline, in the order they are offered. The graph is the only place that maps them to tasks.
export const STEPS = ["tailscale", "github", "containers", "tools"]
const STEP_DESCRIPTIONS: Map[Str] = {
  tailscale: "register this host with Tailscale and enable Tailscale SSH",
  github: "create ~/.ssh/github and log in to GitHub to upload its public key",
  containers: "install and enable the ctrs container engine",
  tools: "install the sync tool set",
}
const STEP_TASKS: Map[List[Str]] = {
  tailscale: ["tailscale"],
  github: ["github-key"],
  containers: ["ctrs"],
  tools: ["tools", "bridge"],
}
const MODULES = ["tun", "tcp_bbr"]
const CTRS_DATA_DIR = "/var/lib/ctrs"
const LAUNCHER = "/usr/local/bin/smolrunners-launcher"
# What a control-plane host does without: anything to build with, run containers with, or reach GitHub with. It has a
# budget tree only when the host registry reserves memory on it.
const DEVELOPMENT = ["rustup", "github-key", "ctrs", "experimental-cgroup", "clang-config", "mold-link", "tools"]
const FOOT = ["foot", "foot-extra-terminfo"]
# What a host with a CPU older than x86-64-v3 does without, and why.
const NEEDS_V3 = [
  ["ctrs", "ctrs and its microVM guests are x86-64-v3 builds"],
  ["mold-link", "sync's mold is an x86-64-v3 build; clang links with lld"],
  ["ghostty", "ghostty-custom is an x86-64-v3 build and needs a newer OpenGL; foot takes its place"],
  ["helium", "helium is an x86-64-v3 build"],
  ["bridge", "the bridge serves coding agents, which run on Bun or Node"],
]

proc fail(message: Str) -> Result[Unit, Error] {
  Err(prov_sys.ProvisionError.Runtime(message))
}

## Whether a mode offers an optional step.
export pure mode_has_step(mode: Str, step: Str) -> Bool {
  step in STEPS and (step == "tailscale" or mode != "control-plane")
}

## The optional steps a mode offers, in the order they are asked.
export pure steps_for_mode(mode: Str) -> List[Str] {
  [step for step in STEPS if mode_has_step(mode, step)]
}

## What an optional step does, for its prompt and report.
export pure step_description(step: Str) -> Str {
  STEP_DESCRIPTIONS.get(step) ?? ""
}

pure skip_tokens(text: Str) -> List[Str] {
  text.replace(",", with: " ").fields()
}

## The first name in SETUP_SKIP that is not an optional step, or an empty string.
export pure unknown_step(text: Str) -> Str {
  for step in skip_tokens(text) {
    if step not in STEPS { return step }
  }
  ""
}

## The skipped steps in offer order, without duplicates.
export pure normalize_skips(names: List[Str]) -> List[Str] {
  [step for step in STEPS if step in names]
}

## The content of /etc/home/skip, deterministic for a set of skipped steps.
export pure skip_text(names: List[Str]) -> Str {
  let chosen = normalize_skips(names)
  if chosen.is_empty() { "" } else { chosen.join("\n") + "\n" }
}

## The skipped steps a recorded /etc/home/skip names.
export pure recorded_skips(text: Str) -> List[Str] {
  normalize_skips([line.trim() for line in text.lines() if line.trim() != ""])
}

## The tasks a set of skipped steps removes from a graph.
export pure skipped_tasks(skipped: List[Str]) -> List[Str] {
  var names: List[Str] = []
  for step in normalize_skips(skipped) {
    for name in STEP_TASKS.get(step) ?? [] { names += [name] }
  }
  names
}

pure last_chars(text: Str, count: Int) -> Str {
  let size = text.count_chars()
  if size > count { text[size - count..] } else { text }
}

pure spaced(items: List[Str]) -> Str {
  items.join(" ")
}

## The sync command line a script runs as the configured user.
export pure sync_cmd(c: prov_sys.Context, args: Str, profile: Bool) -> Str {
  let overlay = if profile { f"DL_PROFILE='{c.mode}' " } else { "" }
  f"{overlay}sh '{c.usr}/sync' {args}"
}

pure file_item(location: Str, mode: Int, source: Str) -> List[Str] {
  [location, f"{mode}", source]
}

proc managed_from(c: prov_sys.Context, items: List[Str]) -> Result[prov_sys.Managed, Error] {
  Ok(prov_sys.Managed(path: prov_sys.at(c, items[0]), mode: items[1] as Int, source: if items[2] == "" { "" } else { f"{c.here}/{items[2]}" }, rendered: ""))
}

pure rendered(c: prov_sys.Context, location: Str, mode: Int, text: Str) -> prov_sys.Managed {
  prov_sys.Managed(path: prov_sys.at(c, location), mode: mode, source: "", rendered: text)
}

pure sourced(c: prov_sys.Context, location: Str, mode: Int, source: Str) -> prov_sys.Managed {
  prov_sys.Managed(path: prov_sys.at(c, location), mode: mode, source: source, rendered: "")
}

pure here_source(c: prov_sys.Context, relative: Str) -> Str {
  f"{c.here}/{relative}"
}

proc world(c: prov_sys.Context) -> Result[List[Str], Error] {
  Ok(prov_sys.text_or_empty(prov_sys.at(c, "/etc/apk/world"))?.fields())
}

proc apk_probe(c: prov_sys.Context, specs: List[Str]) -> Result[prov_sys.Probe, Error] {
  let installed = world(c)?
  let missing = [spec for spec in specs if spec not in installed]
  Ok(prov_sys.verdict(missing.is_empty(), if missing.is_empty() { f"{specs.len()} packages" } else { "missing: " + spaced(missing) }))
}

proc apk_apply(c: prov_sys.Context, specs: List[Str]) -> Result[Unit, Error] {
  let _ = prov_sys.checked(c, ["apk", "add", "--quiet"] + specs)?
  Ok()
}

proc rustup_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let rustup = fp"{c.user.home}/.cargo/bin/rustup"
  let usable = prov_sys.is_file(rustup)? and (fs.access(rustup, execute: true) ?? false)
  Ok(prov_sys.verdict(usable, rustup.display()))
}

pure doas_policy(c: prov_sys.Context) -> prov_sys.Managed {
  rendered(c, "/etc/doas.d/30-home-nopass.conf", 0o644, f"permit nopass {c.user.name} as root\n")
}

proc doas_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let policy = doas_policy(c)
  let parent = policy.path.parent()
  if prov_sys.kind_at(parent, false)? != "dir" {
    return Ok(prov_sys.clash(f"{parent} is missing or is not a regular directory; run setup-user -a"))
  }
  let result = prov_sys.managed_probe(c, policy)?
  if result.conflict and prov_sys.is_plain_file(policy.path)? {
    return Ok(prov_sys.clash(f"{policy.path} contains a different rule; move it aside or update it for {c.user.name}"))
  }
  Ok(result)
}

proc doas_verify(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let result = doas_probe(c)?
  if result.current and !prov_sys.user_ok(c, "doas -n true")? {
    return Ok(prov_sys.verdict(false, f"passwordless doas does not work for {c.user.name}"))
  }
  Ok(result)
}

pure sudo_shim(c: prov_sys.Context) -> prov_sys.Managed {
  sourced(c, "/usr/local/bin/sudo", 0o755, here_source(c, "config/sudo"))
}

proc sudo_verify(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let shim = sudo_shim(c)
  let result = prov_sys.managed_probe(c, shim)?
  if result.current and !prov_sys.user_ok(c, f"'{shim.path}' -n /bin/true")? {
    return Ok(prov_sys.verdict(false, f"{shim.path} cannot run a command through doas"))
  }
  Ok(result)
}

## Whether the private key derives a public key whose type and material match the public file.
export proc public_key_matches(c: prov_sys.Context, private: Path, public: Path) -> Result[Bool, Error] {
  let derived = prov_sys.capture(c, ["ssh-keygen", "-y", "-P", "", "-f", private.display()])?
  if derived.code != 0 { return Ok(false) }
  let want = derived.stdout.fields()
  let have = (prov_sys.read_text(public)? ?? "").fields()
  Ok(want.len() >= 2 and have.len() >= 2 and want[0] == have[0] and want[1] == have[1])
}

proc key_modes_need(c: prov_sys.Context, ssh_dir: Path, key: Path, pub: Path) -> Result[Str, Error] {
  for entry in [{location: ssh_dir, mode: 0o700}, {location: key, mode: 0o600}, {location: pub, mode: 0o644}] {
    let found = fs.stat(entry.location, follow_symlinks: true)?
    if found.uid != c.user.uid or found.gid != c.user.gid or found.mode % 4096 != entry.mode {
      return Ok(f"{entry.location} needs owner {c.user.name} and mode {prov_sys.octal(entry.mode)}")
    }
  }
  Ok("")
}

proc github_key_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let ssh_dir = fp"{c.user.home}/.ssh"
  let key = fp"{c.user.home}/.ssh/github"
  let pub = fp"{key}.pub"
  if prov_sys.present(ssh_dir)? {
    if prov_sys.kind_at(ssh_dir, false)? != "dir" { return Ok(prov_sys.clash(f"{ssh_dir} exists and is not a regular directory")) }
    if fs.stat(ssh_dir, follow_symlinks: true)?.uid != c.user.uid { return Ok(prov_sys.clash(f"{ssh_dir} is not owned by {c.user.name}")) }
  }
  if !prov_sys.present(key)? and !prov_sys.present(pub)? { return Ok(prov_sys.verdict(false, f"{key} will be generated")) }
  if !prov_sys.is_plain_file(key)? or !prov_sys.is_plain_file(pub)? {
    return Ok(prov_sys.clash(f"{key} and {pub} must be regular files; move both aside to generate a new key"))
  }
  if fs.stat(key, follow_symlinks: true)?.uid != c.user.uid or fs.stat(pub, follow_symlinks: true)?.uid != c.user.uid {
    return Ok(prov_sys.clash(f"{key} and {pub} must be owned by {c.user.name}"))
  }
  if !public_key_matches(c, key, pub)? {
    return Ok(prov_sys.clash(f"{key} must be an unencrypted key matching {pub}; move both aside to generate a new key"))
  }
  if !prov_sys.capture(c, ["ssh-keygen", "-lf", pub.display()])?.stdout.trim().ends_with("(ED25519)") {
    return Ok(prov_sys.clash(f"{pub} is not an Ed25519 key; move both aside to generate a new key"))
  }
  let needs = key_modes_need(c, ssh_dir, key, pub)?
  if needs != "" { return Ok(prov_sys.verdict(false, needs)) }
  Ok(prov_sys.verdict(true, key.display()))
}

proc github_key_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  let ssh_dir = fp"{c.user.home}/.ssh"
  let key = fp"{c.user.home}/.ssh/github"
  let pub = fp"{key}.pub"
  if !prov_sys.present(ssh_dir)? { ssh_dir.mkdir()? }
  fs.set_owner(ssh_dir, c.user.uid, c.user.gid)?
  ssh_dir.chmod(0o700)?
  if !(key.exists()?) {
    let _ = prov_sys.as_user(c, "umask 077 && ssh-keygen -q -t ed25519 -N '' -f .ssh/github </dev/null")?
    print f"home: generated {key}; add this public key to your GitHub account:\n{pub.read_text()?.trim()}"
  }
  for entry in [{location: key, mode: 0o600}, {location: pub, mode: 0o644}] {
    fs.set_owner(entry.location, c.user.uid, c.user.gid)?
    entry.location.chmod(entry.mode)?
  }
  Ok()
}

pure ctrs_service(c: prov_sys.Context) -> prov_sys.Managed {
  sourced(c, "/etc/init.d/ctrs", 0o755, here_source(c, "services/ctrs"))
}

pure experimental_service(c: prov_sys.Context) -> prov_sys.Managed {
  sourced(c, "/etc/init.d/experimental-cgroup", 0o755, here_source(c, "services/experimental-cgroup"))
}

# The niceforge class size is a per-host operator choice (the CI budget a host gives Niceforge), so the
# provisioner keeps one well-formed line naming it and owns everything else in the file.
const NICEFORGE_BUDGET = rx"^experimental_niceforge_memory_max=\x22[1-9][0-9]*[KMGT]?\x22$"
const RESERVE = rx"^experimental_memory_reserved=\x22[1-9][0-9]*[KMGT]\x22$"

# The memory that the host registry keeps from work on this host, or an empty string. The host is named as agent-admit names it.
proc memory_reserved(c: prov_sys.Context) -> Result[Str, Error] {
  let node = prov_sys.checked(c, ["uname", "-n"])?.stdout.trim().split(".")[0]
  let registry = fp"{c.usr}/tools/sync/hosts.json"
  for host in json.read(registry)?.require(HostRegistry)?.hosts {
    if host.name == node {
      let size = host.memory_reserved ?? ""
      if size != "" and !RESERVE.matches(f"experimental_memory_reserved=\"{size}\"") {
        return Err(prov_sys.ProvisionError.Runtime(f"{registry} reserves {size} of memory on {node}, which is not a count of K, M, G or T"))
      }
      return Ok(size)
    }
  }
  Ok("")
}

proc experimental_conf(c: prov_sys.Context) -> Result[prov_sys.Managed, Error] {
  let location = prov_sys.at(c, "/etc/conf.d/experimental-cgroup")
  var budget = ""
  if prov_sys.is_file(location)? {
    for line in location.read_text()?.lines() {
      budget = if NICEFORGE_BUDGET.matches(line) { line + "\n" } else { budget }
    }
  }
  let size = memory_reserved(c)?
  let reserve = if size == "" { "" } else { f"experimental_memory_reserved=\"{size}\"\n" }
  Ok(rendered(c, "/etc/conf.d/experimental-cgroup", 0o644, "experimental_owner=\"" + c.user.name + "\"\n" + reserve + budget))
}

# Whether every line is one the provisioner writes or keeps, so that only the host's reserve can differ.
pure kept_conf(c: prov_sys.Context, text: Str) -> Bool {
  let owner = f"experimental_owner=\"{c.user.name}\""
  [line for line in text.lines() if line != owner and !NICEFORGE_BUDGET.matches(line) and !RESERVE.matches(line)].is_empty()
}

# Whether the memory.low that services/ctrs sets reaches the containers below it. Every cgroup2 mount made from the
# host's cgroup namespace replaces these options for the whole host, so a started service does not prove them.
proc recursiveprot_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  var options: List[Str] = []
  for line in prov_sys.text_or_empty(prov_sys.at(c, "/proc/mounts"))?.lines() {
    let fields = line.fields()
    if fields.len() > 3 and fields[1] == "/sys/fs/cgroup" and fields[2] == "cgroup2" { options = fields[3].split(",") }
  }
  let held = "memory_recursiveprot" in options
  Ok(prov_sys.verdict(held, if held { "/sys/fs/cgroup has memory_recursiveprot" } else { "/sys/fs/cgroup is not mounted with memory_recursiveprot, so memory.low protects no container" }))
}

proc experimental_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let conf = experimental_conf(c)?
  let result = prov_sys.managed_probe(c, conf)?
  if result.conflict and prov_sys.is_plain_file(conf.path)? {
    if kept_conf(c, conf.path.read_text()?) { return Ok(prov_sys.verdict(false, f"{conf.path} does not hold this host's declared reserve")) }
    return Ok(prov_sys.clash(f"{conf.path} delegates the tree to a different user or holds lines home does not keep (only experimental_owner and one experimental_niceforge_memory_max=\"SIZE\"); fix or remove it to provision {c.user.name}"))
  }
  Ok(prov_sys.combined([
    result,
    prov_sys.managed_probe(c, experimental_service(c))?,
    prov_sys.service_probe(c, "experimental-cgroup", "default", true)?,
    recursiveprot_probe(c)?,
  ]))
}

proc experimental_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  prov_sys.managed_apply(c, experimental_conf(c)?)?
  prov_sys.managed_apply(c, experimental_service(c))?
  # During a boot, which is when a resumed setup runs, OpenRC does not start what a new service needs.
  let _ = prov_sys.checked(c, ["rc-service", "--ifstopped", "cgroups", "start"])?
  let running = prov_sys.service_started(c, "experimental-cgroup")?
  prov_sys.ensure_service(c, "experimental-cgroup", "default", true)?
  if running { let _ = prov_sys.checked(c, ["rc-service", "experimental-cgroup", "restart"])? }
  Ok()
}

proc launcher_pin(c: prov_sys.Context) -> Result[launcher_pins.Pin, Error] {
  launcher_pins.read(Path(c.usr), c.arch)
}

# The release is private and a control-plane host holds no credential for it, so the operator brings the file.
proc launcher_file() -> Result[Str, Error] {
  env.get_or("LAUNCHER_FILE", "")
}

# The bytes of the operator's file, only when they are the pinned program.
proc launcher_bytes(pin: launcher_pins.Pin, file: Str) -> Result[Bytes, Error] {
  if !prov_sys.is_plain_file(Path(file))? { return Err(prov_sys.ProvisionError.Runtime(f"LAUNCHER_FILE {file} is not a regular file")) }
  let content = Path(file).read_bytes()?
  let found = content.sha256().hex()
  if found != pin.sha256 { return Err(prov_sys.ProvisionError.Runtime(f"LAUNCHER_FILE {file} has digest {found}, not the pinned {pin.sha256}")) }
  Ok(content)
}

proc launcher_installed(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let location = prov_sys.at(c, LAUNCHER)
  let pin = launcher_pin(c)?
  if !prov_sys.present(location)? { return Ok(prov_sys.verdict(false, f"{location} is missing")) }
  if !prov_sys.is_plain_file(location)? { return Ok(prov_sys.clash(f"{location} exists and is not a regular file; move it aside")) }
  let found = location.read_bytes()?.sha256().hex()
  if found != pin.sha256 { return Ok(prov_sys.verdict(false, f"{location} has digest {found}, not the pinned {pin.sha256}")) }
  if !prov_sys.root_owned(c, location, 0o755)? { return Ok(prov_sys.verdict(false, f"{location} needs root ownership and mode 755")) }
  Ok(prov_sys.verdict(true, pin.tag))
}

# Without the pinned file nothing can be repaired, so that is a conflict, which stops the run before its first change.
proc launcher_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let file = launcher_file()?
  if file != "" {
    if let Err(failure) = launcher_bytes(launcher_pin(c)?, file) { return Ok(prov_sys.clash(failure.message)) }
  }
  let installed = launcher_installed(c)?
  if installed.current or installed.conflict or file != "" { return Ok(installed) }
  Ok(prov_sys.clash(f"{installed.detail}; set LAUNCHER_FILE to the program of {launcher_pin(c)?.tag} (docs/host-admission.md)"))
}

proc launcher_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  prov_sys.write_atomic(c, prov_sys.at(c, LAUNCHER), launcher_bytes(launcher_pin(c)?, launcher_file()?)?, 0o755)
}

pure ctrs_launcher(c: prov_sys.Context) -> prov_sys.Managed {
  sourced(c, "/usr/local/bin/docker", 0o755, f"{c.usr}/dotfiles/base/.local/bin/docker")
}

proc ctrs_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let source = match prov_ctrs.release_for(c) {
    Ok(found) => found
    Err(failure) => {
      if failure is prov_sys.ProvisionError.Runtime { return Ok(prov_sys.verdict(false, failure.message)) }
      return Err(failure)
    }
  }
  let engine = prov_ctrs.binaries_probe(c, source)?
  if !engine.current { return Ok(engine) }
  if !prov_sys.member(c, "ctrs")? { return Ok(prov_sys.verdict(false, f"{c.user.name} is not in ctrs")) }
  Ok(prov_sys.combined([
    prov_sys.managed_probe(c, ctrs_service(c))?,
    prov_sys.managed_probe(c, ctrs_launcher(c))?,
    prov_sys.service_probe(c, "ctrs", "default", true)?,
  ]))
}

proc ctrs_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  prov_ctrs.install(c)?
  if !prov_sys.succeeds(c, ["getent", "group", "ctrs"])? { let _ = prov_sys.checked(c, ["addgroup", "-S", "ctrs"])? }
  if !prov_sys.member(c, "ctrs")? {
    let _ = prov_sys.checked(c, ["addgroup", c.user.name, "ctrs"])?
    print f"home: added {c.user.name} to ctrs; log out and back in to reach the engine as docker"
  }
  prov_sys.managed_apply(c, ctrs_service(c))?
  prov_sys.managed_apply(c, ctrs_launcher(c))?
  prov_sys.ensure_service(c, "ctrs", "default", true)
}

proc ctrs_verify(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let result = ctrs_probe(c)?
  if !result.current { return Ok(result) }
  let script = "'" + ctrs_launcher(c).path.display() + "' info --format '{{.DockerRootDir}}'"
  for _ in range(30) {
    let info = prov_sys.as_user_capture(c, script)?
    if info.code == 0 and info.stdout.trim() == CTRS_DATA_DIR {
      return Ok(prov_sys.verdict(true, f"{result.detail}; docker info reached it as {c.user.name}"))
    }
    time.sleep(c.pause)?
  }
  Ok(prov_sys.verdict(false, f"docker info as {c.user.name} does not reach the ctrs engine within 30 seconds"))
}

# The directory the linked Cargo configuration passes to clang with -B, which runs the ld there, and the path that XSH's
# and Laputa's container builds mount as their linker.
const MOLD_LINKS = ["/usr/local/libexec/mold/ld", "/usr/local/bin/mold"]

pure mold_target(c: prov_sys.Context) -> Str {
  f"{c.user.home}/.local/bin/mold"
}

proc mold_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let target = mold_target(c)
  var missing = ""
  for name in MOLD_LINKS {
    let link = prov_sys.at(c, name)
    if !prov_sys.present(link)? {
      missing = f"{link} is missing"
    } else if prov_sys.kind_at(link, false)? != "symlink" or link.readlink()?.display() != target {
      return Ok(prov_sys.clash(f"{link} does not link to {target}; move it aside"))
    }
  }
  return Ok(prov_sys.verdict(false, missing)) when missing != ""
  Ok(prov_sys.verdict(true, f"selects {target}"))
}

proc mold_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  for name in MOLD_LINKS {
    let link = prov_sys.at(c, name)
    if !prov_sys.present(link)? {
      link.parent().mkdir(parents: true)?
      link.symlink(to: Path(mold_target(c)))?
    }
  }
  Ok()
}

proc clang_major(c: prov_sys.Context) -> Result[Int?, Error] {
  if !(prov_sys.kind_at(prov_sys.at(c, "/usr/bin/clang"), true)? != "missing") { return Ok(null) }
  let version = prov_sys.capture(c, ["clang", "-dumpversion"])?
  if version.code != 0 { return Ok(null) }
  Ok(version.stdout.split(".")[0].parse_int()?)
}

proc clang_files(c: prov_sys.Context) -> Result[List[prov_sys.Managed]?, Error] {
  let major = clang_major(c)?
  let found = if let value = major { value } else { return Ok(null) }
  Ok([sourced(c, f"/etc/clang{found}/{name}", 0o644, here_source(c, "config/clang.cfg")) for name in ["clang.cfg", "clang++.cfg"]])
}

proc clang_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let managed = if let files = clang_files(c)? { files } else { return Ok(prov_sys.verdict(false, "clang is not installed yet")) }
  var results: List[prov_sys.Probe] = []
  for file in managed { results += [prov_sys.managed_probe(c, file)?] }
  Ok(prov_sys.combined(results))
}

proc clang_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  let major = clang_major(c)?
  let found = if let value = major { value } else { return fail("clang None is older than 23; check the edge repositories") }
  if found < 23 { return fail(f"clang {found} is older than 23; check the edge repositories") }
  for file in clang_files(c)? ?? [] { prov_sys.managed_apply(c, file)? }
  Ok()
}

proc builds_and_runs(c: prov_sys.Context, compiler: Str, lang: Str, source: Str) -> Result[Bool, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let dir = scratch.host_path()?
  let input = fp"{dir}/t.src"
  input.write(source)?
  let exe = fp"{dir}/t"
  let built = prov_sys.capture(c, [compiler, "-x", lang, input.display(), "-o", exe.display()])?
  if built.code != 0 { return Ok(false) }
  prov_sys.succeeds(c, [exe.display()])
}

proc clang_verify(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let result = clang_probe(c)?
  if !result.current { return Ok(result) }
  let c_source = "int main(void){return 0;}\n"
  let cxx_source = "#include <cstdio>\nint main(){std::puts(\"\");}\n"
  for build in [{compiler: "clang", lang: "c", source: c_source}, {compiler: "clang++", lang: "c++", source: cxx_source}] {
    if !builds_and_runs(c, build.compiler, build.lang, build.source)? {
      return Ok(prov_sys.verdict(false, f"{build.compiler} cannot build and run a program with lld and compiler-rt"))
    }
  }
  Ok(result)
}

pure install_mode_file(c: prov_sys.Context) -> prov_sys.Managed {
  rendered(c, "/etc/home/install-mode", 0o644, f"{c.mode}\n")
}

pure skip_file(c: prov_sys.Context) -> prov_sys.Managed {
  rendered(c, "/etc/home/skip", 0o644, skip_text(c.skipped))
}

proc install_mode_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let file = install_mode_file(c)
  let result = prov_sys.managed_probe(c, file)?
  var mode_probe = prov_sys.Probe(current: result.current, detail: if result.current { f"{file.path} records {c.mode}" } else { result.detail }, conflict: result.conflict)
  if prov_sys.is_plain_file(file.path)? {
    let recorded = (prov_sys.read_text(file.path)? ?? "").trim()
    if recorded != c.mode { mode_probe = prov_sys.verdict(false, f"{file.path} records {recorded}, not {c.mode}") }
  }
  let skip_managed = skip_file(c)
  var skip_probe = prov_sys.managed_probe(c, skip_managed)?
  if skip_probe.conflict and prov_sys.is_plain_file(skip_managed.path)? {
    let text = prov_sys.text_or_empty(skip_managed.path)?
    if unknown_step(text) == "" {
      skip_probe = prov_sys.verdict(false, f"{skip_managed.path} records {skip_tokens(text).join(" ")}")
    }
  }
  Ok(prov_sys.combined([mode_probe, skip_probe]))
}

proc dotfiles_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let plan = prov_sys.as_user_capture(c, sync_cmd(c, "plan --json", false))?
  let links = match json.decode(plan.stdout) {
    Ok(decoded) => match decoded.require(SyncPlan) {
      Ok(found) => [item for item in found.tasks if item.name == "links"]
      Err(_) => []
    }
    Err(_) => []
  }
  if links.is_empty() {
    let shown = last_chars((if plan.stderr != "" { plan.stderr } else { plan.stdout }).trim(), 300)
    return Ok(prov_sys.clash(f"sh {c.usr}/sync plan failed: {shown}"))
  }
  if links[0].state == "conflict" {
    return Ok(prov_sys.clash(f"dotfile links conflict with existing files; run sh {c.usr}/sync plan as {c.user.name} and resolve each CONFLICT"))
  }
  Ok(prov_sys.verdict(links[0].state == "current", links[0].detail))
}

## The default tools whose launchers are missing for the configured user.
export proc missing_tools(c: prov_sys.Context) -> Result[List[Str], Error] {
  let tools = prov_sys.as_user(c, sync_cmd(c, "list", true))?.stdout.fields()
  if tools.is_empty() { return Err(prov_sys.ProvisionError.Runtime(f"sh {c.usr}/sync list printed no tools for {c.user.name}")) }
  let launchers = prov_sys.as_user(c, sync_cmd(c, f"launchers {spaced(tools)}", false))?.stdout.lines()
  if launchers.len() != tools.len() { return Err(prov_sys.ProvisionError.Runtime(f"sync launchers mapped {launchers.len()} of {tools.len()} tools")) }
  var missing: List[Str] = []
  for line in launchers {
    let names = line.fields()
    var absent = false
    for name in names[1..] {
      if !(fs.access(fp"{c.user.home}/.local/bin/{name}", execute: true) ?? false) { absent = true }
    }
    if absent { missing += [names[0]] }
  }
  Ok(missing)
}

proc tools_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let missing = missing_tools(c)?
  Ok(prov_sys.verdict(missing.is_empty(), if missing.is_empty() { "installed" } else { "missing: " + spaced(missing) }))
}

proc tools_verify(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let result = tools_probe(c)?
  # Alpine's own python3 serves a CPU older than x86-64-v3.
  if !result.current or sync_net.portable()? { return Ok(result) }
  let python = fp"{c.user.home}/.local/bin/python3"
  if !prov_sys.user_ok(c, f"'{python}' -c 'import sqlite3, ssl'")? {
    return Ok(prov_sys.verdict(false, f"{python} cannot import sqlite3 and ssl"))
  }
  Ok(result)
}

proc module_active(c: prov_sys.Context, module_name: Str) -> Result[Bool, Error] {
  if module_name == "tun" { return Ok(prov_sys.kind_at(prov_sys.at(c, "/dev/net/tun"), true)? == "char") }
  if module_name == "tcp_bbr" {
    return Ok("bbr" in prov_sys.text_or_empty(prov_sys.at(c, "/proc/sys/net/ipv4/tcp_available_congestion_control"))?.fields())
  }
  Ok(prov_sys.present(prov_sys.at(c, f"/sys/module/{module_name}"))?)
}

proc modules_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let location = prov_sys.at(c, "/etc/modules")
  let missing = tuning.modules_missing(prov_sys.text_or_empty(location)?, MODULES)
  if !missing.is_empty() { return Ok(prov_sys.verdict(false, f"{location} lacks " + spaced(missing))) }
  var inactive: List[Str] = []
  for name in MODULES {
    if !module_active(c, name)? { inactive += [name] }
  }
  if !inactive.is_empty() { return Ok(prov_sys.verdict(false, "not loaded: " + spaced(inactive))) }
  prov_sys.service_probe(c, "modules", "boot", false)
}

proc modules_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  let location = prov_sys.at(c, "/etc/modules")
  let text = prov_sys.text_or_empty(location)?
  let missing = tuning.modules_missing(text, MODULES)
  if !missing.is_empty() {
    let separator = if text == "" or text.ends_with("\n") { "" } else { "\n" }
    location.write(text + separator + [name + "\n" for name in missing].join(""))?
  }
  prov_sys.ensure_service(c, "modules", "boot", false)?
  for name in MODULES {
    if !module_active(c, name)? and !prov_sys.succeeds(c, ["modprobe", name])? {
      return fail(f"could not load {name} for the running kernel; reboot after a kernel upgrade")
    }
  }
  Ok()
}

pure sysctl_file(c: prov_sys.Context) -> prov_sys.Managed {
  sourced(c, "/etc/sysctl.d/90-home.conf", 0o644, here_source(c, "config/sysctl.conf"))
}

proc sysctl_live(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let text = prov_sys.content_of(sysctl_file(c))?.utf8() ?? ""
  let wanted = tuning.parse_sysctl(text)?
  var values: Map[Str] = {}
  for key in wanted.keys {
    if let actual = prov_sys.read_text(prov_sys.at(c, tuning.sysctl_path(key)))? { values[key] = actual }
  }
  let drift = tuning.sysctl_drift(wanted, values)
  Ok(prov_sys.verdict(drift.is_empty(), if drift.is_empty() { f"{wanted.keys.len()} values live" } else { drift.join("; ") }))
}

proc sysctl_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  Ok(prov_sys.combined([
    prov_sys.managed_probe(c, sysctl_file(c))?,
    prov_sys.service_probe(c, "sysctl", "boot", false)?,
    sysctl_live(c)?,
  ]))
}

proc sysctl_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  let file = sysctl_file(c)
  prov_sys.managed_apply(c, file)?
  prov_sys.ensure_service(c, "sysctl", "boot", false)?
  let _ = prov_sys.checked(c, ["sysctl", "-q", "-p", file.path.display()])?
  Ok()
}

proc sysctl_verify(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  Ok(prov_sys.combined([prov_sys.managed_probe(c, sysctl_file(c))?, sysctl_live(c)?]))
}

pure power_tool(c: prov_sys.Context) -> prov_sys.Managed {
  sourced(c, "/usr/local/sbin/power-policy", 0o755, f"{c.usr}/dotfiles/linux/.local/bin/power-policy")
}

pure power_start(c: prov_sys.Context) -> prov_sys.Managed {
  sourced(c, "/etc/local.d/home-power-policy.start", 0o755, here_source(c, "config/power-policy.start"))
}

proc power_live(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let mode = if c.mode == "desktop" { "auto" } else { "performance" }
  let drift = prov_sys.capture(c, [power_tool(c).path.display(), "diff", mode])?
  let changes = [line for line in drift.stdout.lines() if " -> " in line]
  if drift.code != 0 or !changes.is_empty() {
    let shown = if !changes.is_empty() { changes.join("; ") } else if drift.stderr.trim() != "" { drift.stderr.trim() } else { f"power-policy diff {mode} failed" }
    return Ok(prov_sys.verdict(false, shown))
  }
  Ok(prov_sys.verdict(true, f"CPU policy {mode}"))
}

proc power_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let policies = prov_sys.at(c, "/sys/devices/system/cpu/cpufreq").glob("policy*")?
  if policies.is_empty() { return Ok(prov_sys.verdict(true, "no cpufreq policies")) }
  Ok(prov_sys.combined([
    prov_sys.managed_probe(c, power_tool(c))?,
    prov_sys.managed_probe(c, power_start(c))?,
    prov_sys.service_probe(c, "local", "default", false)?,
    power_live(c)?,
  ]))
}

proc power_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  prov_sys.managed_apply(c, power_tool(c))?
  prov_sys.managed_apply(c, power_start(c))?
  prov_sys.ensure_service(c, "local", "default", false)?
  let _ = prov_sys.checked(c, [power_start(c).path.display()])?
  Ok()
}

pure lid_handler(c: prov_sys.Context) -> prov_sys.Managed {
  sourced(c, "/etc/acpi/LID/00000080", 0o755, here_source(c, "config/lid-close"))
}

pure lid_zzz(c: prov_sys.Context) -> Path {
  prov_sys.at(c, "/usr/local/sbin/zzz")
}

# acpid runs the handler as root, so it gets a copy that the user's own programs cannot replace.
proc zzz_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let copy = lid_zzz(c)
  if !prov_sys.is_plain_file(copy)? { return Ok(prov_sys.verdict(false, f"{copy} is missing")) }
  if copy.read_bytes()? != fp"{c.user.home}/.local/bin/zzz".read_bytes()? { return Ok(prov_sys.verdict(false, f"{copy} is another version of zzz")) }
  if !prov_sys.root_owned(c, copy, 0o755)? { return Ok(prov_sys.verdict(false, f"{copy} needs root ownership and mode 0755")) }
  Ok(prov_sys.verdict(true, "zzz"))
}

proc lid_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  if prov_sys.at(c, "/sys/bus/acpi/devices").glob("PNP0C0D:*")?.is_empty() { return Ok(prov_sys.verdict(true, "no lid")) }
  if !prov_sys.is_file(fp"{c.user.home}/.local/bin/zzz")? { return Ok(prov_sys.verdict(false, "zzz is not installed")) }
  Ok(prov_sys.combined([
    zzz_probe(c)?,
    prov_sys.managed_probe(c, lid_handler(c))?,
    prov_sys.service_probe(c, "acpid", "default", true)?,
  ]))
}

proc lid_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  if sync_net.portable()? { let _ = prov_sys.as_user(c, sync_cmd(c, "tools zzz", false))? }
  prov_sys.write_atomic(c, lid_zzz(c), fp"{c.user.home}/.local/bin/zzz".read_bytes()?, 0o755)?
  prov_sys.managed_apply(c, lid_handler(c))?
  prov_sys.ensure_service(c, "acpid", "default", true)
}

proc bootloader(c: prov_sys.Context) -> Result[Loader?, Error] {
  let loaders = [
    Loader(defaults: "/etc/default/grub", key: "GRUB_CMDLINE_LINUX_DEFAULT", generated: "/boot/grub/grub.cfg",
           regenerate: ["grub-mkconfig", "-o", "/boot/grub/grub.cfg"], microcode: true),
    Loader(defaults: "/etc/update-extlinux.conf", key: "default_kernel_opts", generated: "/boot/extlinux.conf",
           regenerate: ["update-extlinux"], microcode: false),
  ]
  for loader in loaders {
    if prov_sys.is_file(prov_sys.at(c, loader.defaults))? { return Ok(loader) }
  }
  Ok(null)
}

proc microcode_images(c: prov_sys.Context) -> Result[List[Str], Error] {
  let found = prov_sys.at(c, "/boot").glob("*-ucode.img")?
  Ok([image.name() for image in found] |> sort())
}

# Whether the disk under / takes discards. A partition has no queue of its own; its disk's is one level up.
proc root_discards(c: prov_sys.Context) -> Result[Bool, Error] {
  let number = tuning.root_device(prov_sys.text_or_empty(prov_sys.at(c, "/proc/self/mountinfo"))?)
  if number == "" { return Ok(false) }
  let device = prov_sys.at(c, f"/sys/dev/block/{number}")
  if !prov_sys.is_dir(device)? { return Ok(false) }
  let real = device.resolve()?
  let disk = if prov_sys.is_file(fp"{real}/partition")? { real.parent() } else { real }
  let limit = prov_sys.text_or_empty(fp"{disk}/queue/discard_max_bytes")?.trim()
  Ok(limit != "" and limit.parse_int()? > 0)
}

## The kernel options this host needs.
export proc kernel_options(c: prov_sys.Context) -> Result[List[Str], Error] {
  Ok(tuning.required_options(c.cpu, root_discards(c)?))
}

proc options_update(c: prov_sys.Context, loader: Loader) -> Result[Update, Error] {
  let text = prov_sys.at(c, loader.defaults).read_text()?
  let required = kernel_options(c)?
  let options = tuning.parse_options(text, loader.key, required)?
  Ok(Update(missing: tuning.missing(options, required), content: tuning.with_required(options, required)))
}

proc boot_options_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let required = kernel_options(c)?
  if required.is_empty() { return Ok(prov_sys.verdict(true, "no kernel options required")) }
  let loader = if let found = bootloader(c)? { found } else {
    return Ok(prov_sys.clash("no /etc/default/grub or /etc/update-extlinux.conf; add " + spaced(required) + " to the kernel command line by hand"))
  }
  match options_update(c, loader) {
    Ok(update) => Ok(prov_sys.verdict(update.missing.is_empty(), if update.missing.is_empty() { f"{loader.key} has " + spaced(required) } else { f"{loader.key} lacks " + spaced(update.missing) }))
    Err(failure) => {
      if failure is tuning.OptionsError.Unsafe {
        return Ok(prov_sys.clash(f"{prov_sys.at(c, loader.defaults)}: {failure.message}; fix {loader.key}, then rerun"))
      }
      Err(failure)
    }
  }
}

proc boot_menu_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let loader = if let found = bootloader(c)? { found } else { return Ok(prov_sys.verdict(true, "no managed bootloader")) }
  let generated = prov_sys.at(c, loader.generated)
  if !prov_sys.is_file(generated)? {
    return Ok(prov_sys.clash(f"{generated} is missing; {prov_sys.at(c, loader.defaults)} does not configure the installed bootloader"))
  }
  let microcode = if loader.microcode { microcode_images(c)? } else { [] }
  let lacking = tuning.boot_config_stale(generated.read_text()?, kernel_options(c)?, microcode)
  Ok(prov_sys.verdict(lacking.is_empty(), if lacking.is_empty() { f"{generated} current" } else { f"{generated} lacks " + spaced(lacking) }))
}

proc boot_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  Ok(prov_sys.combined([boot_options_probe(c)?, boot_menu_probe(c)?]))
}

proc boot_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  let loader = if let found = bootloader(c)? { found } else { return fail("no bootloader to configure") }
  let defaults = prov_sys.at(c, loader.defaults)
  if !boot_options_probe(c)?.current {
    let update = options_update(c, loader)?
    let mode = fs.stat(defaults, follow_symlinks: true)?.mode % 4096
    prov_sys.write_atomic(c, defaults, bytes.from_text(update.content), mode)?
    print f"home: added {spaced(update.missing)} to {loader.key} in {defaults}"
  }
  if !boot_menu_probe(c)?.current {
    let _ = prov_sys.checked(c, loader.regenerate)?
    print f"home: regenerated {prov_sys.at(c, loader.generated)}"
  }
  Ok()
}

## Apply the same boot policy before the edge kernel's first start.
export proc prepare_edge_boot(c: prov_sys.Context) -> Result[Unit, Error] {
  let before = boot_probe(c)?
  if before.conflict { return Err(prov_sys.ProvisionError.Refusal(before.detail)) }
  if before.current { return Ok() }
  boot_apply(c)?
  let after = boot_probe(c)?
  if !after.current { return fail(after.detail) }
  Ok()
}

proc tailscale_socket(c: prov_sys.Context) -> Path {
  prov_sys.at(c, "/run/tailscale/tailscaled.sock")
}

proc tailscale_state(c: prov_sys.Context) -> Result[Str, Error] {
  let status = prov_sys.capture(c, ["tailscale", "status", "--json"])?
  match json.decode(if status.stdout == "" { "{}" } else { status.stdout }) {
    Ok(decoded) => match decoded.require(Map[Any]) {
      Ok(fields) => match (fields.get("BackendState") ?? null).require(Str) {
        Ok(backend) => Ok(backend)
        Err(_) => Ok("Unknown")
      }
      Err(_) => Ok("Unknown")
    }
    Err(_) => Ok("Unknown")
  }
}

proc tailscale_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let service = prov_sys.service_probe(c, "tailscale", "default", true)?
  if !service.current { return Ok(service) }
  let sock = tailscale_socket(c)
  if prov_sys.kind_at(sock, true)? != "socket" { return Ok(prov_sys.verdict(false, f"{sock} is missing")) }
  let current = tailscale_state(c)?
  if current == "Running" {
    let ssh_on = prov_sys.capture(c, ["tailscale", "get", "ssh"])?.stdout.trim()
    return Ok(prov_sys.verdict(ssh_on == "true", if ssh_on == "true" { "online with Tailscale SSH" } else { "Tailscale SSH is off" }))
  }
  if current == "NeedsLogin" {
    if c.authkey != "" or unix.isatty(2) { return Ok(prov_sys.verdict(false, "logged out")) }
    return Ok(prov_sys.verdict(true, "logged out; run: doas tailscale up --ssh"))
  }
  Ok(prov_sys.verdict(false, f"tailscaled is in state {current}"))
}

proc tailscale_wait(c: prov_sys.Context) -> Result[Unit, Error] {
  for _ in range(20) {
    if prov_sys.kind_at(tailscale_socket(c), true)? == "socket" and tailscale_state(c)? in ["Running", "NeedsLogin"] { return Ok() }
    time.sleep(c.pause)?
  }
  fail(f"tailscaled is in state {tailscale_state(c)?}; see /var/log/tailscaled.log")
}

proc tailscale_up_with_key(c: prov_sys.Context) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let key = fp"{scratch.host_path()?}/tailscale-authkey"
  key.write(c.authkey, 0o600)?
  let _ = prov_sys.checked(c, ["tailscale", "up", "--ssh", f"--auth-key=file:{key}", "--timeout=60s"])?
  Ok()
}

proc tailscale_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  prov_sys.ensure_service(c, "tailscale", "default", true)?
  tailscale_wait(c)?
  if tailscale_state(c)? == "Running" {
    let _ = prov_sys.checked(c, ["tailscale", "set", "--ssh"])?
  } else if c.authkey != "" {
    tailscale_up_with_key(c)?
  } else if unix.isatty(2) {
    eprint "home: Tailscale device authorization is required; open the URL printed below"
    if !prov_sys.interactive(c, ["tailscale", "up", "--ssh", "--timeout=120s"])? {
      eprint "home: Tailscale authorization did not finish"
    }
  }
  Ok()
}

## What the operator still has to run while the node is logged out, or nothing.
export proc tailscale_reminder(c: prov_sys.Context) -> Result[Str, Error] {
  Ok(if tailscale_state(c)? == "NeedsLogin" { "Tailscale is logged out. Run: doas tailscale up --ssh" } else { "" })
}

proc tailscale_verify(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let result = tailscale_probe(c)?
  if !result.current and tailscale_state(c)? == "NeedsLogin" {
    return Ok(prov_sys.verdict(true, "logged out; run: doas tailscale up --ssh"))
  }
  Ok(result)
}

proc foot_installed(c: prov_sys.Context) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for name in FOOT {
    if prov_sys.succeeds(c, ["apk", "info", "-e", name])? { found += [name] }
  }
  Ok(found)
}

proc desktop_packages_probe(c: prov_sys.Context, specs: List[Str]) -> Result[prov_sys.Probe, Error] {
  let foot = foot_installed(c)?
  if !foot.is_empty() { return Ok(prov_sys.verdict(false, "remove " + spaced(foot))) }
  apk_probe(c, specs)
}

proc desktop_packages_apply(c: prov_sys.Context, specs: List[Str]) -> Result[Unit, Error] {
  apk_apply(c, specs)?
  let foot = foot_installed(c)?
  if !foot.is_empty() { let _ = prov_sys.checked(c, ["apk", "del", "--quiet"] + foot)? }
  Ok()
}

pure udev_conf(c: prov_sys.Context) -> prov_sys.Managed {
  sourced(c, "/etc/rc.conf.d/10-home-udev.conf", 0o644, here_source(c, "config/udev.conf"))
}

# Why udevd is not running, or null when it is.
proc udev_fault(c: prov_sys.Context) -> Result[Str?, Error] {
  let pid = prov_sys.text_or_empty(prov_sys.at(c, "/run/udev.pid"))?.trim()
  if pid == "" { return Ok("/run/udev.pid names no process") }
  let comm = prov_sys.text_or_empty(prov_sys.at(c, f"/proc/{pid}/comm"))?.trim()
  if comm == "" { return Ok(f"process {pid} is gone") }
  if comm != "udevd" { return Ok(f"process {pid} is {comm}") }
  if !prov_sys.service_started(c, "udev")? { return Ok(f"udevd runs as {pid}, but OpenRC does not count it as started") }
  Ok(null)
}

proc udev_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let conf = prov_sys.managed_probe(c, udev_conf(c))?
  if conf.conflict { return Ok(conf) }
  for service in ["udev", "udev-trigger", "udev-settle"] {
    if !prov_sys.in_runlevel(c, service, "sysinit")? { return Ok(prov_sys.verdict(false, f"{service} is not in the sysinit runlevel")) }
  }
  if prov_sys.in_any_runlevel(c, "mdev")? { return Ok(prov_sys.verdict(false, "mdev is enabled")) }
  if let fault = udev_fault(c)? { return Ok(prov_sys.verdict(false, f"udev is not running: {fault}")) }
  for service in ["udev-trigger", "udev-settle"] {
    if !prov_sys.service_started(c, service)? { return Ok(prov_sys.verdict(false, f"{service} is not running")) }
  }
  let hotplug = prov_sys.text_or_empty(prov_sys.at(c, "/proc/sys/kernel/hotplug"))?
  if prov_sys.service_started(c, "mdev")? or "mdev" in hotplug { return Ok(prov_sys.verdict(false, "mdev is running")) }
  if !conf.current { return Ok(conf) }
  Ok(prov_sys.verdict(true, "udev manages devices"))
}

proc udev_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  let _ = prov_sys.checked(c, ["setup-devd", "udev"])?
  prov_sys.managed_apply(c, udev_conf(c))?
  let _ = prov_sys.succeeds(c, ["rc-update", "-a", "del", "mdev"])?
  let _ = prov_sys.succeeds(c, ["rc-service", "--ifstarted", "mdev", "stop"])?
  Ok()
}

type AutomountRuntime = {digest: Str, content: Bytes, location: Path}

proc automount_runtime(c: prov_sys.Context) -> Result[AutomountRuntime, Error] {
  let target = f"{c.arch}-unknown-linux-musl"
  let pin = if sync_net.portable()? { "xsh-runtime-portable.lock" } else { "xsh-runtime.lock" }
  let lock = fp"{c.usr}/bootstrap/{pin}".read_text()?.lines()
  let rows = [line.fields() for line in lock if line.starts_with(target + " ")]
  if rows.len() != 1 or rows[0].len() != 5 { return Err(prov_sys.ProvisionError.Refusal("invalid XSH runtime pin")) }
  let content = p"/proc/self/exe".read_bytes()?
  let digest = hash.sha256(content).hex()
  if rows[0][2].parse_int()? != content.len() or rows[0][3] != digest {
    return Err(prov_sys.ProvisionError.Refusal("running XSH does not match the pinned runtime"))
  }
  Ok(AutomountRuntime(digest:, content:, location: prov_sys.at(c, f"/usr/local/libexec/xsh-{digest}")))
}

proc automount_runtime_probe(c: prov_sys.Context, runtime: AutomountRuntime) -> Result[prov_sys.Probe, Error] {
  let location = runtime.location
  return Ok(prov_sys.verdict(false, "pinned automount XSH is missing")) unless prov_sys.present(location)?
  if !prov_sys.is_plain_file(location)? or location.read_bytes()? != runtime.content {
    return Ok(prov_sys.clash(f"{location} does not match the pinned runtime"))
  }
  return Ok(prov_sys.verdict(false, "pinned automount XSH needs root ownership and mode")) unless prov_sys.root_owned(c, location, 0o755)?
  Ok(prov_sys.verdict(true, location.display()))
}

proc automount_script(c: prov_sys.Context, runtime: AutomountRuntime) -> Result[prov_sys.Managed, Error] {
  let text = Path(here_source(c, "config/automount-usb")).read_text()?
  let rendered_text = text.replace("__HOME_UID__", with: f"{c.user.uid}").replace("__HOME_GID__", with: f"{c.user.gid}").replace("__XSH_DIGEST__", with: runtime.digest)
  Ok(rendered(c, "/usr/local/libexec/automount-usb", 0o755, rendered_text))
}

proc automount_script_probe(c: prov_sys.Context, script: prov_sys.Managed) -> Result[prov_sys.Probe, Error] {
  let probe = prov_sys.managed_probe(c, script)?
  return Ok(probe) unless probe.conflict
  return Ok(probe) unless prov_sys.is_plain_file(script.path)?
  let text = script.path.read_text()?
  let rendered_ids = f"uid={c.user.uid},gid={c.user.gid},umask=0022"
  let normalized = text.replace(rendered_ids, with: "uid=__HOME_UID__,gid=__HOME_GID__,umask=0022")
  let digest = hash.sha256(bytes.from_text(normalized)).hex()
  if digest in ["d0c5de1c15e766d9d68c0d4b2cab1da8b96e492d6a1280f425458d3f69747832", "28414a6e0c34033d30786f20f4b1ad8b32c0f5688e598d70c0101ccf0517b1ea"] {
    return Ok(prov_sys.verdict(false, "older automount helper"))
  }
  let source = Path(here_source(c, "config/automount-usb"))
  let restored = rx"^#!/usr/local/libexec/xsh-[0-9a-f]{64}".replace(normalized, with: "#!/usr/local/libexec/xsh-__XSH_DIGEST__")
  if restored != normalized and prov_sys.committed(c, source, bytes.from_text(restored))? {
    return Ok(prov_sys.verdict(false, "older committed automount helper"))
  }
  Ok(probe)
}

pure automount_rule(c: prov_sys.Context) -> prov_sys.Managed {
  sourced(c, "/etc/udev/rules.d/99-automount-usb.rules", 0o644, here_source(c, "config/99-automount-usb.rules"))
}

pure automount_module(c: prov_sys.Context) -> prov_sys.Managed {
  sourced(c, "/usr/local/libexec/automount.xsh", 0o644, here_source(c, "automount.xsh"))
}

proc automount_checked(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let runtime = automount_runtime(c)?
  let checks = [automount_runtime_probe(c, runtime)?, prov_sys.managed_probe(c, automount_module(c))?, automount_script_probe(c, automount_script(c, runtime)?)?, prov_sys.managed_probe(c, automount_rule(c))?]
  for check in checks { return Ok(check) when check.conflict }
  Ok(prov_sys.combined(checks))
}

proc automount_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  match automount_checked(c) {
    Ok(found) => Ok(found)
    Err(_) => Ok(prov_sys.clash("cannot verify the automount runtime or managed files"))
  }
}

proc automount_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  if automount_checked(c)?.conflict { return Err(prov_sys.ProvisionError.Refusal("automount managed files conflict")) }
  let runtime = automount_runtime(c)?
  let state = automount_runtime_probe(c, runtime)?
  if state.conflict { return Err(prov_sys.ProvisionError.Refusal("automount runtime conflicts")) }
  if !state.current { prov_sys.write_atomic(c, runtime.location, runtime.content, 0o755)? }
  prov_sys.managed_apply(c, automount_module(c))?
  prov_sys.managed_apply(c, automount_script(c, runtime)?)?
  prov_sys.managed_apply(c, automount_rule(c))?
  let _ = prov_sys.checked(c, ["udevadm", "control", "--reload-rules"])?
  Ok()
}

proc dwl_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let dwl = prov_sys.at(c, "/usr/local/bin/dwl")
  if prov_sys.kind_at(dwl, true)? == "missing" { return Ok(prov_sys.verdict(false, "dwl is not built")) }
  let version = prov_sys.capture(c, [dwl.display(), "-v"])?
  let actual = (version.stdout + version.stderr).trim()
  if !rx"^dwl .*-home\.".matches(actual) { return Ok(prov_sys.clash(f"{dwl} was not built by home; move it aside")) }
  let want = prov_sys.checked(c, ["sh", "build/dwl.sh", "--version"])?.stdout.trim()
  if actual != want { return Ok(prov_sys.verdict(false, f"{actual} differs from {want}")) }
  if prov_sys.succeeds(c, ["apk", "info", "-e", ".home-dwl-build"])? { return Ok(prov_sys.verdict(false, "dwl build dependencies remain")) }
  Ok(prov_sys.verdict(true, actual))
}

proc ghostty_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let binary = prov_sys.at(c, "/usr/local/bin/ghostty-custom")
  let tag = prov_sys.at(c, "/usr/local/share/home/ghostty-custom.tag")
  if prov_sys.present(binary)? {
    if !prov_sys.is_plain_file(binary)? { return Ok(prov_sys.clash(f"{binary} exists and is not a regular file; move it aside")) }
    if !prov_sys.is_file(tag)? { return Ok(prov_sys.clash(f"{binary} was not installed by home; move it aside")) }
    return Ok(prov_sys.verdict(true, (prov_sys.read_text(tag)? ?? "").trim()))
  }
  Ok(prov_sys.verdict(false, "ghostty-custom is not installed"))
}

proc ghostty_verify(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let result = ghostty_probe(c)?
  let binary = prov_sys.at(c, "/usr/local/bin/ghostty-custom")
  if result.current and !prov_sys.succeeds(c, [binary.display(), "--version"])? {
    return Ok(prov_sys.verdict(false, "ghostty-custom does not run"))
  }
  Ok(result)
}

proc helium_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let link = prov_sys.at(c, "/usr/local/bin/helium")
  let current = prov_sys.at(c, "/usr/local/lib/helium/current")
  if prov_sys.present(link)? {
    let managed = prov_sys.kind_at(link, false)? == "symlink" and link.readlink()?.display() == f"{current}/helium-wrapper"
    if !managed { return Ok(prov_sys.clash(f"{link} exists and is not a home-managed symlink; move it aside")) }
  }
  if prov_sys.present(current)? and prov_sys.kind_at(current, false)? != "symlink" {
    return Ok(prov_sys.clash(f"{current} exists and is not a home-managed symlink; move it aside"))
  }
  if c.arch != "x86_64" { return Ok(prov_sys.verdict(true, f"helium is not built for {c.arch}")) }
  let installed = prov_sys.kind_at(link, false)? == "symlink"
  Ok(prov_sys.verdict(installed, if installed { "installed" } else { "helium is not installed" }))
}

proc conf_managed(c: prov_sys.Context) -> prov_sys.Managed {
  rendered(c, "/etc/conf.d/home-runtime", 0o644, "home_user=\"" + c.user.name + "\"\n")
}

proc conf_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let conf = conf_managed(c)
  let result = prov_sys.managed_probe(c, conf)?
  if result.conflict and prov_sys.is_file(conf.path)? {
    return Ok(prov_sys.clash(f"{conf.path} configures a different user or was not written by home; remove it to provision {c.user.name}"))
  }
  Ok(result)
}

proc seat_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  if !prov_sys.member(c, "seat")? { return Ok(prov_sys.verdict(false, f"{c.user.name} is not in seat")) }
  Ok(prov_sys.combined([
    prov_sys.service_probe(c, "seatd", "default", true)?,
    prov_sys.service_probe(c, "home-runtime", "default", true)?,
  ]))
}

proc seat_apply(c: prov_sys.Context) -> Result[Unit, Error] {
  if !prov_sys.member(c, "seat")? { let _ = prov_sys.checked(c, ["addgroup", c.user.name, "seat"])? }
  for service in ["seatd", "home-runtime"] { prov_sys.ensure_service(c, service, "default", true)? }
  Ok()
}

proc bridge_probe(c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  let configured = prov_sys.user_ok(c, f"sh '{c.usr}/tools/sync/run-xsh.sh' bridge_worker claude check")?
  Ok(prov_sys.verdict(configured, if configured { "Claude MCP bridge configured" } else { "Claude MCP bridge is not configured" }))
}

proc script_probe(c: prov_sys.Context, script: Str) -> Result[prov_sys.Probe, Error] {
  let out = prov_sys.capture(c, ["sh", script])?
  Ok(prov_sys.Probe(current: out.code == 0, detail: out.stdout.trim(), conflict: out.code == 2))
}

## What a task's current state asks of the provisioner.
export proc probe_of(c: prov_sys.Context, t: dag.Task) -> Result[prov_sys.Probe, Error] {
  match t.kind {
    "apk-index" => Ok(prov_sys.verdict(false, "refresh"))
    "apk" => apk_probe(c, t.items)
    "rustup" => rustup_probe(c)
    "doas" => doas_probe(c)
    "sudo-shim" => prov_sys.managed_probe(c, sudo_shim(c))
    "github-key" => github_key_probe(c)
    "ctrs" => ctrs_probe(c)
    "experimental-cgroup" => experimental_probe(c)
    "launcher" => launcher_probe(c)
    "clang-config" => clang_probe(c)
    "mold-link" => mold_probe(c)
    "install-mode" => install_mode_probe(c)
    "dotfiles" => dotfiles_probe(c)
    "tools" => tools_probe(c)
    "managed" => prov_sys.managed_probe(c, managed_from(c, t.items)?)
    "kernel-modules" => modules_probe(c)
    "sysctl" => sysctl_probe(c)
    "cpu-policy" => power_probe(c)
    "lid" => lid_probe(c)
    "boot-config" => boot_probe(c)
    "tailscale" => tailscale_probe(c)
    "desktop-packages" => desktop_packages_probe(c, t.items)
    "udev" => udev_probe(c)
    "automount" => automount_probe(c)
    "dwl" => dwl_probe(c)
    "tinyland" => prov_tinyland.probe(c)
    "ghostty" => ghostty_probe(c)
    "helium" => helium_probe(c)
    "home-runtime-conf" => conf_probe(c)
    "seat" => seat_probe(c)
    "bridge" => bridge_probe(c)
    "scripted" => script_probe(c, t.items[0])
    else => Err(prov_sys.ProvisionError.Runtime(f"unknown task kind {t.kind}"))
  }
}

proc run_script(c: prov_sys.Context, script: Str) -> Result[Unit, Error] {
  let _ = prov_sys.checked(c, ["sh", script])?
  Ok()
}

## Change the host so a task's probe holds.
export proc apply_of(c: prov_sys.Context, t: dag.Task) -> Result[Unit, Error] {
  match t.kind {
    "apk-index" => {
      if !prov_sys.succeeds(c, ["apk", "update", "--quiet"])? { return fail("apk update failed; check networking and /etc/apk/repositories") }
      Ok()
    }
    "apk" => apk_apply(c, t.items)
    "rustup" => {
      let _ = prov_sys.as_user(c, "rustup-init -y --no-modify-path --default-toolchain none")?
      Ok()
    }
    "doas" => prov_sys.managed_apply(c, doas_policy(c))
    "sudo-shim" => prov_sys.managed_apply(c, sudo_shim(c))
    "github-key" => github_key_apply(c)
    "ctrs" => ctrs_apply(c)
    "experimental-cgroup" => experimental_apply(c)
    "launcher" => launcher_apply(c)
    "clang-config" => clang_apply(c)
    "mold-link" => mold_apply(c)
    "install-mode" => {
      prov_sys.managed_apply(c, install_mode_file(c))?
      prov_sys.managed_apply(c, skip_file(c))
    }
    "dotfiles" => {
      let _ = prov_sys.as_user(c, sync_cmd(c, "links", false))?
      Ok()
    }
    "tools" => {
      let _ = prov_sys.as_user(c, sync_cmd(c, "tools " + spaced(missing_tools(c)?), false))?
      Ok()
    }
    "managed" => prov_sys.managed_apply(c, managed_from(c, t.items)?)
    "kernel-modules" => modules_apply(c)
    "sysctl" => sysctl_apply(c)
    "cpu-policy" => power_apply(c)
    "lid" => lid_apply(c)
    "boot-config" => boot_apply(c)
    "tailscale" => tailscale_apply(c)
    "desktop-packages" => desktop_packages_apply(c, t.items)
    "udev" => udev_apply(c)
    "automount" => automount_apply(c)
    "tinyland" => prov_tinyland.install(c)
    "dwl" => {
      let _ = prov_sys.checked(c, ["sh", "build/dwl.sh"])?
      Ok()
    }
    "ghostty" => {
      let _ = prov_sys.checked(c, ["sh", "build/ghostty.sh"])?
      Ok()
    }
    "helium" => {
      let _ = prov_sys.checked_with(c, ["sh", "build/helium.sh"], {USER_NAME: c.user.name})?
      Ok()
    }
    "home-runtime-conf" => prov_sys.managed_apply(c, conf_managed(c))
    "seat" => seat_apply(c)
    "bridge" => {
      let _ = prov_sys.as_user(c, sync_cmd(c, "bridge", false))?
      Ok()
    }
    "scripted" => run_script(c, t.items[1])
    else => fail(f"unknown task kind {t.kind}")
  }
}

## Whether a task's postcondition holds after apply.
export proc verify_of(c: prov_sys.Context, t: dag.Task) -> Result[prov_sys.Probe, Error] {
  match t.kind {
    "apk-index" => Ok(prov_sys.verdict(true, "refreshed"))
    "doas" => doas_verify(c)
    "sudo-shim" => sudo_verify(c)
    "ctrs" => ctrs_verify(c)
    "launcher" => launcher_installed(c)
    "clang-config" => clang_verify(c)
    "tools" => tools_verify(c)
    "sysctl" => sysctl_verify(c)
    "tailscale" => tailscale_verify(c)
    "ghostty" => ghostty_verify(c)
    "scripted" => script_probe(c, t.items[2])
    else => probe_of(c, t)
  }
}

proc guarded(outcome: Result[prov_sys.Probe, Error]) -> prov_sys.Probe {
  match outcome {
    Ok(found) => found
    Err(failure) => prov_sys.failed_check(failure)
  }
}

## A probe that cannot run reports a failed check instead of aborting the whole plan.
export proc probe_guarded(c: prov_sys.Context, t: dag.Task) -> prov_sys.Probe {
  guarded(probe_of(c, t))
}

## A verification that cannot run reports a failed check.
export proc verify_guarded(c: prov_sys.Context, t: dag.Task) -> prov_sys.Probe {
  guarded(verify_of(c, t))
}

proc execute_checked(c: prov_sys.Context, t: dag.Task) -> Result[dag.Outcome, Error] {
  let previous = probe_guarded(c, t)
  if previous.conflict { return Ok(dag.Outcome(name: t.name, state: "failed", detail: previous.detail)) }
  if previous.current and !t.reconcile { return Ok(dag.Outcome(name: t.name, state: "current", detail: previous.detail)) }
  apply_of(c, t)?
  let actual = verify_guarded(c, t)
  if actual.conflict or !actual.current {
    return Ok(dag.Outcome(name: t.name, state: "failed", detail: if actual.detail != "" { actual.detail } else { "postcondition not satisfied" }))
  }
  Ok(dag.Outcome(name: t.name, state: "applied", detail: actual.detail))
}

proc execute(c: prov_sys.Context, t: dag.Task) -> dag.Outcome {
  match execute_checked(c, t) {
    Ok(outcome) => outcome
    Err(failure) => dag.Outcome(name: t.name, state: "failed", detail: f"{prov_sys.label(failure)}: {failure.message}")
  }
}

## Probe every task, concurrently, without changing anything; results follow dependency order.
export proc inspect(c: prov_sys.Context, tasks: List[dag.Task]) -> Result[List[Inspected], Error] {
  dag.validate(tasks)?
  let ordered = dag.order(tasks)
  let width = if ordered.len() > 8 { 8 } else if ordered.is_empty() { 1 } else { ordered.len() }
  let probes = ordered |> par-map(jobs: width) { |t| probe_guarded(c, t) }
  Ok([Inspected(task: ordered[i], probe: probes[i]) for i in range(ordered.len())])
}

## Run every task once its prerequisites finish, at most jobs at a time and never two that hold the same resource.
export proc run_graph(c: prov_sys.Context, tasks: List[dag.Task], jobs: Int) -> Result[List[dag.Outcome], Error] {
  dag.validate(tasks)?
  if jobs < 1 { return Err(dag.GraphError.Invalid("jobs must be positive")) }
  var states: Map[Str] = {}
  var outcomes: Map[dag.Outcome] = {}
  while states.len() < tasks.len() {
    let chosen = dag.pick(tasks, dag.ready(tasks, states), states, jobs)
    for item in chosen.blocked {
      states[item.name] = "blocked"
      outcomes[item.name] = item
    }
    let batch = [t for name in chosen.batch for t in tasks if t.name == name]
    if batch.is_empty() and chosen.blocked.is_empty() { return Err(dag.GraphError.Invalid("scheduler cannot make progress")) }
    let finished = if jobs == 1 { [execute(c, t) for t in batch] } else { batch |> par-map(jobs: jobs) { |t| execute(c, t) } }
    for item in finished {
      states[item.name] = item.state
      outcomes[item.name] = item
    }
  }
  Ok([outcomes.get(t.name)? for t in dag.order(tasks)])
}

pure managed_task(name: Str, needs: List[Str], location: Str, mode: Int, source: Str) -> dag.Task {
  dag.task(name, needs, "managed", file_item(location, mode, source))
}

## What this host goes without, one skipped line each: declined steps, a launcher nobody delivered, and what its CPU cannot run.
export proc left_out(c: prov_sys.Context) -> Result[List[sync_report.TaskLine], Error] {
  let declined = [step for step in c.skipped if mode_has_step(c.mode, step)]
  var lines = [sync_report.TaskLine(name: step, state: "skipped", detail: "skipped optional step; add it later by rerunning setup.sh and answering y for it")
               for step in declined]
  if memory_reserved(c)? != "" and !launcher_wanted(c)? {
    lines += [sync_report.TaskLine(name: "launcher", state: "skipped", detail: f"its release is private; set LAUNCHER_FILE to the program of {launcher_pin(c)?.tag} (docs/host-admission.md)")]
  }
  if c.mode == "control-plane" or !sync_net.portable()? { return Ok(lines) }
  Ok(lines + [sync_report.TaskLine(name: row[0], state: "skipped", detail: f"this CPU is older than x86-64-v3: {row[1]}")
      for row in NEEDS_V3 if c.mode == "desktop" or row[0] in DEVELOPMENT])
}

proc launcher_wanted(c: prov_sys.Context) -> Result[Bool, Error] {
  Ok(launcher_file()? != "" or prov_sys.present(prov_sys.at(c, LAUNCHER))?)
}

## The task graph for a mode.
export proc graph(c: prov_sys.Context) -> Result[List[dag.Task], Error] {
  let development = c.mode != "control-plane"
  let reserving = memory_reserved(c)? != ""
  let portable = sync_net.portable()?
  let specs = prov_sys.list_file(c, "packages-desktop.txt")?
  var tasks = [
    dag.holding(dag.task("apk-index", [], "apk-index", []), ["apk"]),
    dag.holding(dag.task("packages", ["apk-index"], "apk", prov_sys.packages(c)?), ["apk"]),
    dag.task("rustup", ["packages"], "rustup", []),
    dag.task("doas", [], "doas", []),
    dag.task("sudo-shim", ["doas"], "sudo-shim", []),
    dag.task("github-key", [], "github-key", []),
    dag.task("ctrs", ["packages", "experimental-cgroup"], "ctrs", []),
    dag.task("experimental-cgroup", ["packages"], "experimental-cgroup", []),
    dag.task("clang-config", ["packages"], "clang-config", []),
    dag.task("mold-link", ["packages"], "mold-link", []),
    dag.task("install-mode", [], "install-mode", []),
    dag.task("dotfiles", ["install-mode"], "dotfiles", []),
    dag.task("tools", ["dotfiles", "rustup", "packages"], "tools", []),
    managed_task("login-hook", [if development { "tools" } else { "dotfiles" }], "/etc/profile.d/home-session.sh", 0o644,
                 if portable and development { "config/profile-portable.sh" } else { "config/profile.sh" }),
    dag.task("kernel-modules", ["packages"], "kernel-modules", []),
    dag.task("sysctl", ["kernel-modules"], "sysctl", []),
    dag.task("cpu-policy", ["install-mode"], "cpu-policy", []),
    dag.task("boot-config", ["packages"], "boot-config", []),
  ]
  if !development { tasks = [t for t in tasks if t.name not in DEVELOPMENT or (reserving and t.name == "experimental-cgroup")] }
  if launcher_wanted(c)? { tasks += [dag.task("launcher", [], "launcher", [])] }
  if c.mode == "desktop" {
    tasks += [
      dag.holding(if c.arch == "x86_64" {
        dag.task("desktop-packages", ["packages"], "apk", specs + ["foot"] + (if portable { ["chromium"] } else { [] }))
      } else {
        dag.task("desktop-packages", ["packages"], "desktop-packages", specs)
      }, ["apk"]),
      dag.task("udev", ["desktop-packages"], "udev", []),
      dag.task("automount", ["udev"], "automount", []),
      dag.holding(dag.task("dwl", ["desktop-packages", "clang-config"], "dwl", []), ["apk"]),
      dag.reconciling(dag.holding(dag.task("ghostty", ["desktop-packages"], "ghostty", []), ["apk"])),
      dag.reconciling(dag.holding(dag.task("helium", ["desktop-packages"], "helium", []), ["apk"])),
      managed_task("volume", ["desktop-packages"], "/usr/local/bin/volume", 0o755, "config/volume"),
      managed_task("home-session", ["desktop-packages"], "/usr/local/bin/home-session", 0o755, "config/home-session"),
      managed_task("home-runtime", ["desktop-packages"], "/etc/init.d/home-runtime", 0o755, "services/home-runtime"),
      dag.task("home-runtime-conf", ["home-runtime"], "home-runtime-conf", []),
      dag.task("seat", ["home-runtime-conf", "home-session", "udev"] + (if c.arch == "x86_64" { ["tinyland"] } else { ["dwl", "ghostty"] }), "seat", []),
      dag.task("lid", ["tools"], "lid", []),
      dag.task("bridge", ["tools"], "bridge", []),
    ]
    if c.arch == "x86_64" {
      tasks += [managed_task("browser", ["desktop-packages"], "/usr/local/bin/browser", 0o755, if portable { "config/browser-portable" } else { "config/browser" })]
      tasks += [dag.task("tinyland", ["home-session", "volume"] + (if portable { ["terminal", "files-entry", "browser-entry"] } else { [] }), "tinyland", [])]
    }
  }
  if portable {
    if c.mode == "desktop" {
      tasks += [
        managed_task("terminal", ["desktop-packages"], "/usr/local/bin/ghostty-custom", 0o755, "config/terminal-portable"),
        managed_task("files-entry", ["desktop-packages"], "/usr/share/applications/home-view.desktop", 0o644, "config/home-view.desktop"),
        managed_task("browser-entry", ["browser"], "/usr/share/applications/home-browser.desktop", 0o644, "config/home-browser.desktop"),
      ]
    }
    let omitted = [row[0] for row in NEEDS_V3]
    tasks = [dag.needing(t, [need for need in t.needs if need not in omitted]) for t in tasks if t.name not in omitted]
  }
  let omitted = skipped_tasks(c.skipped)
  if !omitted.is_empty() {
    tasks = [dag.needing(t, [need for need in t.needs if need not in omitted]) for t in tasks if t.name not in omitted]
  }
  let others = [t.name for t in tasks]
  if "tailscale" not in omitted { tasks += [dag.task("tailscale", others, "tailscale", [])] }
  Ok(tasks)
}

pure check_of(label: Str, kind: Str, arg: Str) -> Check {
  Check(label: label, kind: kind, arg: arg, capability: "none")
}

pure check_cap(label: Str, kind: Str, arg: Str, capability: Str) -> Check {
  Check(label: label, kind: kind, arg: arg, capability: capability)
}

## Whether the capability a check needs is present on this host. "none"
## always applies; "intel-dri" requires an Intel GPU behind renderD128.
export proc capability_available(c: prov_sys.Context, capability: Str) -> Result[Bool, Error] {
  if capability == "none" { return Ok(true) }
  if capability == "intel-dri" {
    return Ok(prov_sys.text_or_empty(prov_sys.at(c, "/sys/class/drm/renderD128/device/vendor"))?.trim() == "0x8086")
  }
  Ok(false)
}

## Runtime properties the task postconditions do not already establish.
## Hardware checks (VA-API decode) carry their capability and are reported
## as skipped when the capability is absent; software integrity checks
## always run.
export proc checks(c: prov_sys.Context) -> Result[List[Check], Error] {
  let common = [
    check_of("no getty autologin", "no-autologin", ""),
    check_of("no other passwordless doas rules", "no-extra-nopass", ""),
    check_of("sudo package not installed", "apk-absent", "sudo"),
  ]
  if c.mode == "control-plane" {
    return Ok(
      [check_of(f"{name} installed", "command", name) for name in ["curl", "git", "ssh", "tmux"]]
      + [check_of(f"{name} starts at boot", "default-service", name) for name in ["chronyd", "sshd"]]
      + [check_of(f"{name} is absent", "command-absent", name) for name in ["clang", "gcc", "rustup", "docker"]]
      + common,
    )
  }
  let home = c.user.home
  var found: List[Check] = []
  for name in ["curl", "bash", "jq", "unzip", "zipinfo", "file", "ssh", "uv", "make", "dash", "shellcheck"] {
    found += [check_of(f"{name} installed", "command", name)]
  }
  for tool in ["clang", "ld.lld", "llc"] { found += [check_of(f"{tool} is version 23 or newer", "version23", tool)] }
  found += common
  let portable = sync_net.portable()?
  if portable {
    for name in ["fd", "rg", "git", "gh", "sshd", "less"] { found += [check_of(f"{name} installed", "command", name)] }
  }
  var tools: List[Str] = []
  if "tools" not in c.skipped { tools = prov_sys.as_user_capture(c, sync_cmd(c, "list", true))?.stdout.fields() }
  if "ffmpeg" in tools {
    for name in ["ffmpeg", "ffprobe"] { found += [check_of(f"{name} reports version", "user-ok", f"'{home}/.local/bin/{name}' -version")] }
  }
  if "nodejs" in tools {
    for name in ["node", "npm", "pnpm"] { found += [check_of(f"{name} runs", "user-ok", f"PATH='{home}/.local/bin':$PATH '{home}/.local/bin/{name}' --version")] }
  }
  if "ish" in tools {
    found += [check_of("ish reports version", "user-ok", f"'{home}/.local/bin/ish' --version")]
  }
  if c.mode != "desktop" { return Ok(found) }
  found += [
    check_of("dwl shared libraries resolve", "libraries", "/usr/local/bin/dwl"),
    check_of("ghostty-custom release tracked", "tag-matches", "/usr/local/share/home/ghostty-custom.tag"),
    check_of("ghostty-custom installed, root 0755", "root-file", "/usr/local/bin/ghostty-custom"),
    check_of("ghostty-custom shared libraries resolve", "libraries", "/usr/local/bin/ghostty-custom"),
    check_of("ghostty-custom shows config", "runs", "/usr/local/bin/ghostty-custom"),
    check_of("ghostty terminfo installed", "file", "/usr/share/terminfo/x/xterm-ghostty"),
    check_of("ghostty build dependencies removed", "apk-absent", ".home-ghostty-build"),
    check_of("amixer installed", "command", "amixer"),
  ]
  if c.arch == "x86_64" { found += [check_of("foot installed", "command", "foot")] }
  if portable {
    found = [check for check in found if !check.label.starts_with("ghostty")] + [
      check_of("chromium reports version", "user-ok", "/usr/local/bin/browser --version"),
    ]
  }
  for name in ["bemenu-run", "wl-copy", "wl-paste"] { found += [check_of(f"{name} installed", "command", name)] }
  found += [
    check_of("Vulkan ICD installed", "any-json", "/usr/share/vulkan/icd.d"),
    check_of("linux-lts not installed", "apk-absent", "linux-lts"),
    check_of("running linux-stable", "linux-stable", ""),
    check_of(f"/run/user/{c.user.uid} private to {c.user.name}", "private-dir", f"/run/user/{c.user.uid}"),
  ]
  if "player" in tools {
    found += [
      check_of("player shared libraries resolve", "libraries", f"{home}/.local/bin/player"),
      check_of("player reports version", "user-ok", f"'{home}/.local/bin/player' --version"),
    ]
  }
  if c.arch == "x86_64" and !portable {
    found += [
      check_of("helium tag recorded", "tag-matches", "/usr/local/share/home/helium.tag"),
      check_of("helium shared libraries resolve", "helium-libraries", "/usr/local/lib/helium/current"),
      check_of("helium reports version", "user-ok", "/usr/local/bin/helium --version"),
      check_of("VA-API Intel driver installed", "file", "/usr/lib/dri/i965_drv_video.so"),
    ]
    found += [check_cap("VA-API H.264 decode available to user", "user-ok", "vainfo 2>/dev/null | grep -q VAProfileH264", "intel-dri")]
  }
  Ok(found)
}

proc command_found(c: prov_sys.Context, name: Str) -> Result[Bool, Error] {
  let dirs = env.get_or("PATH", "/usr/bin:/bin")?.split(":") + ["/usr/sbin", "/sbin"]
  for dir in dirs {
    if fs.access(Path(f"{dir}/{name}"), execute: true) ?? false { return Ok(true) }
  }
  Ok(false)
}

proc major_at_least(c: prov_sys.Context, minimum: Int, tool: Str) -> Result[Bool, Error] {
  let shown = prov_sys.capture(c, [tool, "--version"])?.stdout
  let seen = rx"([0-9]+)\.[0-9]+\.[0-9]+".captures(shown)
  if seen.is_empty() { return Ok(false) }
  Ok((seen[1].parse_int() ?? 0) >= minimum)
}

proc libraries_resolve(c: prov_sys.Context, binary: Path, overlay: Map[Str]) -> Result[Bool, Error] {
  if prov_sys.kind_at(binary, true)? == "missing" { return Ok(false) }
  let shown = prov_sys.launch(c, ["ldd", binary.resolve()?.display()], overlay)?
  Ok("not found" not in (shown.stdout + shown.stderr))
}

proc no_extra_nopass(c: prov_sys.Context) -> Result[Bool, Error] {
  var texts = [prov_sys.text_or_empty(prov_sys.at(c, "/etc/doas.conf"))?]
  for file in prov_sys.at(c, "/etc/doas.d").glob("*.conf")? { texts += [file.read_text()?] }
  for text in texts {
    for raw in text.lines() {
      let line = raw.split("#")[0].trim()
      if "nopass" in line and line != f"permit nopass {c.user.name} as root" and !("tailscale as root cmd /usr/sbin/resolvconf" in line) {
        return Ok(false)
      }
    }
  }
  Ok(true)
}

proc root_file(c: prov_sys.Context, location: Path, mode: Int) -> Result[Bool, Error] {
  if !prov_sys.is_plain_file(location)? { return Ok(false) }
  prov_sys.root_owned(c, location, mode)
}

## Whether one verify-only check passes.
export proc run_check(c: prov_sys.Context, check: Check) -> Result[Bool, Error] {
  let target = prov_sys.at(c, check.arg)
  match check.kind {
    "command" => command_found(c, check.arg)
    "command-absent" => Ok(!command_found(c, check.arg)?)
    "default-service" => prov_sys.in_runlevel(c, check.arg, "default")
    "version23" => major_at_least(c, 23, check.arg)
    "no-autologin" => Ok(!rx"--autologin|\s-a\s".matches(prov_sys.text_or_empty(prov_sys.at(c, "/etc/inittab"))?))
    "no-extra-nopass" => no_extra_nopass(c)
    "apk-absent" => Ok(!prov_sys.succeeds(c, ["apk", "info", "-e", check.arg])?)
    "user-ok" => prov_sys.user_ok(c, check.arg)
    "libraries" => libraries_resolve(c, target, {})
    "helium-libraries" => libraries_resolve(c, fp"{target}/helium", {LD_LIBRARY_PATH: f"{target}/lib"})
    "tag-matches" => {
      let text = prov_sys.text_or_empty(target)?
      let pattern = if check.arg.ends_with("helium.tag") { rx"^helium-[0-9].*\n?$" } else { rx"^release-[0-9a-f]+\n?$" }
      Ok(pattern.matches(text))
    }
    "root-file" => root_file(c, target, 0o755)
    "runs" => prov_sys.succeeds(c, [target.display(), "+show-config"])
    "file" => prov_sys.is_file(target)
    "any-json" => Ok(!target.glob("*.json")?.is_empty())
    "linux-stable" => Ok(system.uname()?.release.ends_with("-stable"))
    "private-dir" => {
      if !prov_sys.is_dir(target)? { return Ok(false) }
      let found = prov_sys.owned_by(target)?
      Ok(found.uid == c.user.uid and found.mode == 0o700)
    }
    else => Err(prov_sys.ProvisionError.Runtime(f"unknown check kind {check.kind}"))
  }
}
