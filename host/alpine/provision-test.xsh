use automount
use dag
use prov_cli
use prov_ctrs
use prov_sys
use prov_tasks
use prov_tinyland
use sync_inventory
use tuning

error TestError = Failed

type Rig = {here: Str, usr: Str, scratch: Str}
type Sand = {dir: Str, root: Str, bin: Str}

const EDGE = "https://dl-cdn.alpinelinux.org/alpine/edge"
const GUEST_DIGEST = "0000000000000000000000000000000000000000000000000000000000000000"

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(TestError.Failed(detail)) when !condition
  Ok()
}

proc same(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected [{want}], got [{got}]")
}

proc same_list(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected [{want.join(", ")}], got [{got.join(", ")}]")
}

proc contains(label: Str, text: Str, needle: Str) -> Result[Unit, Error] {
  expect(needle in text, f"{label}: expected [{needle}] in [{text}]")
}

pure index_of(items: List[Str], item: Str) -> Int {
  for i in range(items.len()) {
    if items[i] == item { return i }
  }
  -1
}

proc sand(rig: Rig, name: Str) -> Result[Sand, Error] {
  let dir = fp"{rig.scratch}/{name}"
  fp"{dir}/root".mkdir(parents: true)?
  fp"{dir}/bin".mkdir(parents: true)?
  Ok(Sand(dir: dir.display(), root: fp"{dir}/root".display(), bin: fp"{dir}/bin".display()))
}

proc put(box: Sand, location: Str, text: Str) -> Result[Unit, Error] {
  let target = Path(box.root + location)
  target.parent().mkdir(parents: true)?
  target.write(text)?
  Ok()
}

proc fake(box: Sand, name: Str, body: Str) -> Result[Unit, Error] {
  fp"{box.bin}/{name}".write("#!/bin/sh\n" + body, 0o755)?
  Ok()
}

proc fake_su(box: Sand) -> Result[Unit, Error] {
  fake(box, "su", "exec /bin/sh -c \"$5\"\n")
}

proc path_with(box: Sand) -> Result[Map[Str], Error] {
  Ok({PATH: f"{box.bin}:{env.get_or("PATH", "/usr/bin:/bin")?}"})
}

proc context(rig: Rig, root: Str, mode: Str, arch: Str) -> Result[prov_sys.Context, Error] {
  let facts = if arch == "x86_64" { "flags: constant_tsc nonstop_tsc\n" } else { "" }
  let me = unix.id()?
  Ok(prov_sys.Context(mode: mode, user: prov_sys.Account(name: "josh", uid: 1000, gid: 1000, home: p"/home/josh"), arch: arch,
                      cpu: tuning.parse_cpuinfo(arch, facts), authkey: "", root: root, usr: rig.usr, here: rig.here,
                      owner_uid: me.uid, owner_gid: me.gid, pause: 0ms, skipped: []))
}

proc host_for(rig: Rig, box: Sand, name: Str) -> Result[prov_cli.Host, Error] {
  let me = unix.id()?
  Ok(prov_cli.Host(root: box.root, usr: fp"{box.dir}/usr".display(), here: rig.here, euid: 0, min_uid: 0, reflink: false,
                   owner_uid: me.uid, owner_gid: me.gid, pause: 0ms))
}

proc scripted(box: Sand, name: Str, needs: List[Str], state: Str) -> Result[dag.Task, Error] {
  let log = fp"{box.dir}/applied.log"
  let probe = fp"{box.dir}/{name}.probe.sh"
  let apply = fp"{box.dir}/{name}.apply.sh"
  probe.write(f"if [ -e '{state}' ]; then echo current; exit 0; fi\necho pending\nexit 1\n")?
  apply.write(f"echo {name} >> '{log}'\n: > '{state}'\n")?
  Ok(dag.task(name, needs, "scripted", [probe.display(), apply.display(), probe.display()]))
}

proc applied_names(box: Sand) -> Result[List[Str], Error] {
  let log = fp"{box.dir}/applied.log"
  if !(log.exists() ?? false) { return Ok([]) }
  Ok(log.read_text()?.lines())
}

proc graph_tasks(rig: Rig, mode: Str, arch: Str) -> Result[List[dag.Task], Error] {
  let c = context(rig, rig.scratch, mode, arch)?
  Ok(dag.order(prov_tasks.graph(c)?))
}

proc graph_names(rig: Rig, mode: Str, arch: Str) -> Result[List[Str], Error] {
  Ok([t.name for t in graph_tasks(rig, mode, arch)?])
}

proc before(ordered: List[dag.Task], first: Str, then: Str) -> Result[Unit, Error] {
  var needed = [then]
  for i in range(ordered.len()) {
    let t = ordered[ordered.len() - 1 - i]
    if t.name in needed { needed += t.needs }
  }
  expect(first != then and first in needed, f"{then} must need {first}")
}

proc graph_shape(rig: Rig) -> Result[Unit, Error] {
  let server = graph_names(rig, "server", "x86_64")?
  for name in ["packages", "sysctl", "boot-config", "cpu-policy", "kernel-modules", "tools", "tailscale", "sudo-shim", "ctrs"] {
    expect(name in server, f"server graph lacks {name}")?
  }
  for name in ["desktop-packages", "dwl", "ghostty", "seat", "bridge", "lid"] {
    expect(name not in server, f"server graph has desktop task {name}")?
  }
  print "ok: the server graph has no desktop tasks"

  let desktop = graph_names(rig, "desktop", "x86_64")?
  expect([name for name in server if name not in desktop].is_empty() and desktop.len() > server.len(), "the desktop graph does not layer on the server graph")?
  print "ok: the desktop graph layers on the server graph"

  let tasks = graph_tasks(rig, "desktop", "x86_64")?
  before(tasks, "apk-index", "packages")?
  before(tasks, "packages", "clang-config")?
  before(tasks, "packages", "boot-config")?
  before(tasks, "doas", "sudo-shim")?
  before(tasks, "kernel-modules", "sysctl")?
  before(tasks, "install-mode", "dotfiles")?
  before(tasks, "dotfiles", "tools")?
  before(tasks, "rustup", "tools")?
  before(tasks, "tools", "login-hook")?
  before(tasks, "packages", "ctrs")?
  before(tasks, "clang-config", "dwl")?
  before(tasks, "tinyland", "seat")?
  same("the last task", desktop[desktop.len() - 1], "tailscale")?
  print "ok: tasks run in dependency order and tailscale runs last"

  let specs = prov_sys.packages(context(rig, rig.scratch, "server", "x86_64")?)?
  expect("amd-ucode" in specs and "intel-ucode" in specs, "microcode must ship for both x86 vendors")?
  expect("amd-ucode" not in prov_sys.packages(context(rig, rig.scratch, "server", "aarch64")?)?, "aarch64 must not install amd-ucode")?
  print "ok: microcode ships for both x86 vendors"
  Ok()
}

# A CPU older than x86-64-v3, as bootstrap/xsh-run reports it.
proc portable_graph(rig: Rig) -> Result[Unit, Error] {
  let old: Map[Str] = {SYNC_CPU: "portable"}
  for case in [
    {mode: "server", dropped: ["ctrs", "mold-link"], added: []},
    {mode: "desktop", dropped: ["ctrs", "mold-link", "ghostty", "helium", "bridge"], added: ["terminal", "files-entry", "browser-entry"]},
    {mode: "control-plane", dropped: [], added: []},
  ] {
    let c = context(rig, rig.scratch, case.mode, "x86_64")?
    let usual = graph_names(rig, case.mode, "x86_64")?
    let names = env (old) { graph_names(rig, case.mode, "x86_64")? }?
    same_list(f"the {case.mode} tasks an old CPU drops", [name for name in usual if name not in names] |> sort(), case.dropped |> sort())?
    same_list(f"the {case.mode} tasks an old CPU adds", [name for name in names if name not in usual], case.added)?
    let named = env (old) { prov_tasks.left_out(c)? }?
    same_list(f"the {case.mode} skipped lines", [line.name for line in named if line.state == "skipped"], case.dropped)?
    expect(prov_tasks.left_out(c)?.is_empty(), "a modern CPU leaves nothing out")?
  }
  let c = context(rig, rig.scratch, "desktop", "x86_64")?
  let tasks = env (old) { prov_tasks.graph(c)? }?
  let desktop = [t for t in tasks if t.name == "desktop-packages"][0]
  expect(desktop.kind == "apk" and "foot" in desktop.items, "an old CPU's desktop must install foot, not remove it")?
  expect("chromium" in desktop.items, "a portable desktop needs Alpine Chromium")?
  let modern = [t for t in prov_tasks.graph(c)? if t.name == "desktop-packages"][0]
  expect(modern.kind == "apk" and "foot" in modern.items, "Tinyland needs foot on modern x86_64")?
  expect("chromium" not in modern.items, "modern desktops already install Helium")?
  let packages = [t for t in tasks if t.name == "packages"][0].items
  for row in sync_inventory.ALPINE_TOOLS {
    expect(row[1] in packages, f"sync leaves {row[0]} to the Alpine package {row[1]}, which no list installs")?
  }
  expect("ripgrep" not in prov_sys.packages(c)?, "a modern CPU gets ripgrep from sync")?
  print "ok: a CPU older than x86-64-v3 drops what it cannot run, names it, and installs what sync leaves to Alpine"
  Ok()
}

proc tinyland_generations(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "desktop-generations")?
  let c = context(rig, box.root, "desktop", "x86_64")?
  let source = fp"{box.dir}/payload"
  source.mkdir()?
  let bundle = fp"{box.dir}/bundle.tar.gz"
  let current = fp"{box.root}/usr/local/lib/home-tinyland/current"
  var members: List[Path] = []
  for name in ["tinyland", "tinyland-launcher", "tinyland-bar", "view", "see", "desktop.conf", "LICENSE", "LICENSING.md"] {
    members += [Path(name)]
    fp"{source}/{name}".write(name, if "." in name or name == "LICENSE" { 0o644 } else { 0o755 })?
  }
  archive.create(bundle, source, members, .Tar, .Gzip)?
  let first = digest_of(bundle.display())?
  prov_tinyland.activate(c, bundle, first)?
  prov_tinyland.activate(c, bundle, first)?
  same("active desktop", current.read_text()?, first + "\n")?
  bundle.remove()?
  archive.create(bundle, source, [p"view"], .Tar, .Gzip)?
  expect(prov_tinyland.activate(c, bundle, first) is Err(_), "reject a changed archive")?
  expect(prov_tinyland.activate(c, bundle, digest_of(bundle.display())?) is Err(_), "reject a partial desktop")?
  same("failed upgrade preserves desktop", current.read_text()?, first + "\n")?
  current.write("unmanaged\n")?
  expect(prov_tinyland.probe(c)?.conflict, "refuse an unknown generation pointer")?
  print "ok: Tinyland activation preserves the prior generation on invalid upgrades"
  Ok()
}

proc failed_probe_is_a_failed_check(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "failed-probe")?
  fake(box, "su", "echo boom >&2\nexit 1\n")?
  let c = context(rig, box.root, "server", "x86_64")?
  let task = dag.task("tools", [], "tools", [])
  env (path_with(box)?) {
    let want = prov_sys.Probe(current: false, detail: "RuntimeError: su exited 1: boom", conflict: false)
    expect(prov_tasks.probe_guarded(c, task) == want, f"probe: {prov_tasks.probe_guarded(c, task).detail}")?
    expect(prov_tasks.verify_guarded(c, task) == want, f"verify: {prov_tasks.verify_guarded(c, task).detail}")?
  }?
  print "ok: a failed probe command is a failed check"
  Ok()
}

proc preflight_in(box: Sand, host: prov_cli.Host, mode: Str = "server") -> Result[prov_sys.Context, Error] {
  env (path_with(box)?) { prov_cli.preflight(host, mode, "josh")? }
}

proc recognizes_a_checkout(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "preflight")?
  let me = unix.id()?
  let home = fp"{box.dir}/home"
  home.mkdir()?
  put(box, "/etc/os-release", "ID=alpine\n")?
  put(box, "/etc/apk/repositories", f"{EDGE}/main\n{EDGE}/community\n")?
  put(box, "/proc/mounts", "/dev/root / xfs rw 0 0\n")?
  put(box, "/etc/shadow", "josh:$fixture:\n")?
  put(box, "/etc/passwd", f"josh:x:{me.uid}:{me.gid}::{home}:/bin/sh\n")?
  fp"{box.dir}/usr/tools/sync".mkdir(parents: true)?
  fp"{box.dir}/usr/sync".touch()?
  fp"{box.dir}/usr/tools/sync/sync.xsh".touch()?
  fake(box, "apk", "case \"$1\" in --print-arch) echo x86_64 ;; *) exit 1 ;; esac\n")?
  fake(box, "git", "case \"$*\" in *rev-parse*) echo false ;; *get-url*) echo https://github.com/joshuarli/usr ;; esac\n")?
  fake_su(box)?
  let host = host_for(rig, box, "preflight")?
  let found = preflight_in(box, host)?
  same("the user", found.user.name, "josh")?
  expect(found.user.uid == me.uid and found.user.home == home, "the resolved user is not the passwd entry")?
  expect(found.arch == "x86_64", "the architecture is not read from apk")?
  print "ok: preflight recognizes a checkout with the XSH executor"
  let stable = "https://mirror.test/alpine/v3.24/main\n"
  put(box, "/etc/apk/repositories.setup-edge", stable)?
  env (path_with(box)?) {
    expect(prov_cli.preflight(host, "server", "josh", preparing_edge_boot: true) is Err(_), "boot accepted a staged stable repository")?
    put(box, "/etc/apk/repositories", stable)?
    put(box, "/etc/apk/repositories.setup-edge", f"{EDGE}/main\n{EDGE}/community\n")?
    let _ = prov_cli.preflight(host, "server", "josh", preparing_edge_boot: true)?
    expect(prov_cli.preflight(host, "server", "josh") is Err(_), "provisioning accepted staged repositories before the upgrade finished")?
  }?
  put(box, "/etc/apk/repositories", f"{EDGE}/main\n{EDGE}/community\n")?
  for case in [
    {shadow: "*", mode: "control-plane", says: ""},
    {shadow: "", mode: "control-plane", says: "has an empty password"},
    {shadow: "!", mode: "control-plane", says: "sshd refuses its keys too"},
    {shadow: "*", mode: "desktop", says: "no usable password"},
    {shadow: "$fixture", mode: "desktp", says: "not desktp"},
  ] {
    put(box, "/etc/shadow", f"josh:{case.shadow}:\n")?
    let said = match preflight_in(box, host, case.mode) {
      Ok(_) => ""
      Err(failure) => failure.message
    }
    expect(if case.says == "" { said == "" } else { case.says in said }, f"a {case.mode} host with the password field [{case.shadow}] said: {said}")?
  }
  print "ok: only a control-plane host may do without a password, and never with an open or locked account"
  Ok()
}

proc exec(cwd: Str, argv: List[Str]) -> Result[prov_sys.Ran, Error] {
  let out = cd (Path(cwd)) { run.capture --text @argv < /dev/null }?
  Ok(prov_sys.Ran(code: out.status.shell_code()?, stdout: out.stdout, stderr: out.stderr))
}

proc git(dir: Str, args: List[Str]) -> Result[Unit, Error] {
  let found = exec(dir, ["git", "-c", "user.name=fixture", "-c", "user.email=fixture@example.com", "-c", "commit.gpgsign=false"] + args)?
  expect(found.code == 0, f"git {args.join(" ")} failed: {found.stderr}")
}

proc rebased(c: prov_sys.Context, usr: Str, here: Str, uid: Int, gid: Int) -> prov_sys.Context {
  prov_sys.Context(mode: c.mode, user: c.user, arch: c.arch, cpu: c.cpu, authkey: c.authkey, root: c.root, usr: usr, here: here,
                   owner_uid: uid, owner_gid: gid, pause: c.pause, skipped: c.skipped)
}

proc isolated(rig: Rig, box: Sand, mode: Str, arch: Str) -> Result[prov_sys.Context, Error] {
  let c = context(rig, box.root, mode, arch)?
  let usr = fp"{box.dir}/usr"
  fp"{usr}/host/alpine/config".mkdir(parents: true)?
  Ok(rebased(c, usr.display(), fp"{usr}/host/alpine".display(), c.owner_uid, c.owner_gid))
}

proc fixed(box: Sand, name: Str, needs: List[Str], probe_out: Str, probe_code: Int, verify_out: Str, verify_code: Int) -> Result[dag.Task, Error] {
  let log = fp"{box.dir}/applied.log"
  let probe = fp"{box.dir}/{name}.probe.sh"
  let apply = fp"{box.dir}/{name}.apply.sh"
  let verify = fp"{box.dir}/{name}.verify.sh"
  probe.write(f"printf '%s' '{probe_out}'\nexit {probe_code}\n")?
  verify.write(f"printf '%s' '{verify_out}'\nexit {verify_code}\n")?
  apply.write(f"echo {name} >> '{log}'\n")?
  Ok(dag.task(name, needs, "scripted", [probe.display(), apply.display(), verify.display()]))
}

proc lines_of(named: Str) -> Result[List[Str], Error] {
  let location = Path(named)
  if !(location.exists() ?? false) { return Ok([]) }
  Ok(location.read_text()?.lines())
}

proc check_before_change(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "check-before-change")?
  let c = context(rig, box.root, "server", "x86_64")?
  let first = fixed(box, "first", [], "pending", 1, "ok", 0)?
  let later = fixed(box, "later", ["first"], "foreign file", 2, "ok", 0)?
  expect(prov_cli.apply_with(c, [first, later], false)? == 1, "a conflict must exit 1")?
  expect(applied_names(box)?.is_empty(), "nothing may be applied while a conflict stands")?
  print "ok: any conflict stops before the first apply"

  let clean = sand(rig, "clean-plan")?
  let quiet = context(rig, clean.root, "server", "aarch64")?
  let state = fp"{clean.dir}/state"
  state.mkdir()?
  let one = scripted(clean, "first", [], f"{state}/first")?
  let two = scripted(clean, "later", ["first"], f"{state}/later")?
  let updates = fp"{clean.dir}/rc-update.log"
  fake(clean, "rc-update", f"echo \"$*\" >> '{updates}'\n")?
  expect(env (path_with(clean)?) { prov_cli.apply_with(quiet, [two, one], false)? }? == 0, "a clean plan must exit 0")?
  same_list("applied order", applied_names(clean)?, ["first", "later"])?
  print "ok: a clean plan applies in dependency order"
  same_list("OpenRC's cache rebuilds", lines_of(updates.display())?, ["-u"])?
  expect(env (path_with(clean)?) { prov_cli.apply_with(quiet, [two, one], false)? }? == 0, "a current host must exit 0")?
  same_list("rebuilds after a run without changes", lines_of(updates.display())?, ["-u"])?
  print "ok: a run that changed something rebuilds OpenRC's dependency cache once"
  Ok()
}

proc managed_files(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "managed")?
  let c = isolated(rig, box, "server", "x86_64")?
  let absent = prov_sys.Managed(path: fp"{box.dir}/absent", mode: 0o644, source: "", rendered: "x\n")
  expect(prov_sys.managed_probe(c, absent)? == prov_sys.Probe(current: false, detail: f"{box.dir}/absent is missing", conflict: false), "a missing file is pending")?
  print "ok: a missing file is pending"

  let source = fp"{c.here}/config/profile.sh"
  source.write("echo current\n")?
  let foreign = fp"{box.dir}/home-session.sh"
  foreign.write("echo unmanaged\n")?
  let clash = prov_sys.managed_probe(c, prov_sys.Managed(path: foreign, mode: 0o644, source: source.display(), rendered: ""))?
  expect(clash.conflict, "foreign content must conflict")?
  contains("foreign content", clash.detail, "was not installed by home")?
  print "ok: foreign content is a conflict"

  git(c.usr, ["init", "-q"])?
  source.write("echo old\n")?
  git(c.usr, ["add", "."])?
  git(c.usr, ["commit", "-q", "-m", "old"])?
  let older = fp"{box.dir}/older.sh"
  older.write("echo old\n")?
  source.write("echo new\n")?
  git(c.usr, ["commit", "-q", "-a", "-m", "new"])?
  let update = prov_sys.managed_probe(c, prov_sys.Managed(path: older, mode: 0o644, source: source.display(), rendered: ""))?
  expect(!update.conflict and !update.current, "an older committed version is a pending update")?
  contains("older version", update.detail, "older version")?
  print "ok: an older committed version is an update"

  let target = fp"{box.dir}/conf"
  target.write("x\n", 0o644)?
  let me = unix.id()?
  let as_root = rebased(c, c.usr, c.here, 0, 0)
  let matching = prov_sys.managed_probe(as_root, prov_sys.Managed(path: target, mode: 0o644, rendered: "x\n", source: ""))?
  expect(matching.current == (me.euid == 0), "matching content is current only when owned by the managed-file owner")?
  expect(!matching.conflict, "matching content is not a conflict")?
  print "ok: matching content needs root ownership"

  let link = fp"{box.dir}/link"
  link.symlink(to: fp"{box.dir}/elsewhere")?
  expect(prov_sys.managed_probe(c, prov_sys.Managed(path: link, mode: 0o644, rendered: "x\n", source: ""))?.conflict, "a symlink must conflict")?
  print "ok: a symlink is a conflict"
  Ok()
}

proc sudo_shim_tests(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "sudo")?
  let shim = fp"{rig.here}/config/sudo"
  let args = fp"{box.dir}/args"
  fake(box, "doas", f"printf '%s\\n' \"$@\" > '{args}'\n")?
  let ran = env (path_with(box)?) { exec(box.dir, ["/bin/sh", shim.display(), "-n", "apk", "add", "curl"])? }?
  expect(ran.code == 0, f"the shim failed: {ran.stderr}")?
  same_list("forwarded arguments", args.read_text()?.lines(), ["-n", "apk", "add", "curl"])?
  print "ok: the shim forwards arguments to doas"

  let c = context(rig, box.root, "server", "x86_64")?
  let installed = fp"{box.root}/usr/local/bin/sudo"
  installed.parent().mkdir(parents: true)?
  installed.write(shim.read_bytes()?, 0o755)?
  let code = fp"{box.dir}/su.code"
  fake(box, "su", f"exit \"$(cat '{code}')\"\n")?
  let task = [t for t in prov_tasks.graph(c)? if t.name == "sudo-shim"][0]
  env (path_with(box)?) {
    code.write("1")?
    expect(!prov_tasks.verify_guarded(c, task).current, "verify must fail when doas cannot run a command")?
    code.write("0")?
    expect(prov_tasks.verify_guarded(c, task).current, "verify must pass when doas runs a command")?
  }?
  print "ok: verify checks doas, not only the file"
  Ok()
}

proc cache_dir() -> Result[Str, Error] {
  let given = env.get_or("SYNC_XSH_CACHE", "")?
  if given != "" { return Ok(given) }
  let xdg = env.get_or("XDG_CACHE_HOME", "")?
  Ok((if xdg != "" { xdg } else { env.get_or("HOME", "")? + "/.cache" }) + "/usr-xsh")
}

proc tool_launchers(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "launchers")?
  let me = unix.id()?
  let home = fp"{box.dir}/home"
  fp"{home}/.local/bin".mkdir(parents: true)?
  let c = context(rig, box.root, "server", "x86_64")?
  let ctx = prov_sys.Context(mode: c.mode, user: prov_sys.Account(name: "fixture", uid: me.uid, gid: me.gid, home: home), arch: c.arch,
                             cpu: c.cpu, authkey: "", root: c.root, usr: rig.usr, here: rig.here, owner_uid: me.uid, owner_gid: me.gid, pause: 0ms, skipped: [])
  fake_su(box)?
  let silent = fp"{box.dir}/silent-sh"
  silent.mkdir()?
  fp"{silent}/sh".write("#!/bin/sh\nexit 0\n", 0o755)?
  let base = {HOME: home.display(), XDG_DATA_HOME: fp"{home}/.local/share".display(), XDG_CONFIG_HOME: fp"{home}/.config".display(), XDG_STATE_HOME: fp"{box.dir}/state".display(), SYNC_XSH_CACHE: cache_dir()?, PATH: f"{box.bin}:{env.get_or("PATH", "/usr/bin:/bin")?}"}
  env (base) {
    let tools = prov_sys.as_user(ctx, prov_tasks.sync_cmd(ctx, "list", true))?.stdout.fields()
    expect(!tools.is_empty(), "sync list printed no tools")?
    let listed = prov_sys.as_user(ctx, prov_tasks.sync_cmd(ctx, f"launchers {tools.join(" ")}", false))?.stdout
    var launchers: Map[List[Str]] = {}
    for line in listed.lines() {
      let names = line.fields()
      if !names.is_empty() { launchers[names[0]] = names[1..] }
    }
    for tool in launchers.keys() {
      for name in launchers.get(tool)? { fp"{home}/.local/bin/{name}".write("#!/bin/sh\nexit 0\n", 0o755)? }
    }

    env ({PATH: f"{silent}:{base.get("PATH")?}"}) {
      match prov_tasks.missing_tools(ctx) {
        Ok(_) => { return Err(TestError.Failed("an unusable sync must be an error, not an empty profile")) }
        Err(failure) => { contains("unusable sync", failure.message, "printed no tools")? }
      }
    }?
    print "ok: an unusable sync is an error, not an empty profile"

    expect("shuck" in launchers.keys(), "the default tools no longer include shuck")?
    same_list("a complete profile", prov_tasks.missing_tools(ctx)?, [])?
    print "ok: a complete profile needs nothing"

    let removed = fp"{box.dir}/removed"
    for tool in launchers.keys() {
      for name in launchers.get(tool)? {
        let launcher = fp"{home}/.local/bin/{name}"
        launcher.rename(to: removed, overwrite: false)?
        let found = prov_tasks.missing_tools(ctx)
        removed.rename(to: launcher, overwrite: false)?
        same_list(f"missing launcher {name} of {tool}", found?, [tool])?
      }
    }
    print "ok: each missing launcher selects its tool"
  }?
  Ok()
}

proc keygen(box: Sand, name: Str, kind: Str, passphrase: Str, comment: Str) -> Result[Str, Error] {
  let location = fp"{box.dir}/{name}"
  let made = exec(box.dir, ["ssh-keygen", "-q", "-t", kind, "-N", passphrase, "-f", location.display(), "-C", comment])?
  expect(made.code == 0, f"ssh-keygen failed: {made.stderr}")?
  Ok(location.display())
}

proc pub_file(box: Sand, name: Str, text: Str) -> Result[Str, Error] {
  let location = fp"{box.dir}/{name}"
  location.write(text)?
  Ok(location.display())
}

proc matches(c: prov_sys.Context, private: Str, public: Str) -> Result[Bool, Error] {
  prov_tasks.public_key_matches(c, Path(private), Path(public))
}

proc github_key_match(rig: Rig) -> Result[Unit, Error] {
  if process.which("ssh-keygen") is Err(_) {
    print "skip: ssh-keygen is required for the GitHub key tests"
    return Ok()
  }
  let box = sand(rig, "github-key")?
  let c = context(rig, box.root, "server", "x86_64")?
  let key = keygen(box, "github", "ed25519", "", "original")?
  let public_text = Path(key + ".pub").read_text()?
  let parts = public_text.fields()
  let material = parts[0] + " " + parts[1]
  expect(matches(c, key, key + ".pub")?, "a key matches its own public file")?
  expect(matches(c, key, pub_file(box, "bare.pub", material + "\n")?)?, "a bare public key matches")?
  expect(matches(c, key, pub_file(box, "other.pub", material + " a different comment\n")?)?, "a different comment matches")?
  let bare = keygen(box, "nocomment", "ed25519", "", "")?
  expect(matches(c, bare, bare + ".pub")?, "a key without a comment matches")?
  print "ok: comments are ignored"

  let other = keygen(box, "other", "ed25519", "", "original")?
  let kind = parts[0]
  let tail = parts[1][parts[1].byte_len() - 1..]
  let flipped = parts[1].byte_slice(0, length: parts[1].byte_len() - 1) + (if tail == "A" { "B" } else { "A" })
  let rsa = keygen(box, "rsa", "rsa", "", "original")?
  let encrypted = keygen(box, "encrypted", "ed25519", "secret", "original")?
  expect(!matches(c, key, other + ".pub")?, "another key's public file must be refused")?
  expect(!matches(c, key, pub_file(box, "tampered.pub", f"{kind} {flipped}\n")?)?, "tampered material must be refused")?
  expect(!matches(c, rsa, key + ".pub")?, "a different key type must be refused")?
  expect(!matches(c, encrypted, encrypted + ".pub")?, "an encrypted key must be refused")?
  expect(!matches(c, key, pub_file(box, "garbage.pub", "not a public key\n")?)?, "garbage must be refused")?
  expect(!matches(c, key, pub_file(box, "empty.pub", "")?)?, "an empty public file must be refused")?
  print "ok: mismatches are refused"
  Ok()
}

proc desktop_checks(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "desktop-checks")?
  let c = context(rig, box.root, "desktop", "aarch64")?
  fake(box, "su", "echo ffmpeg ghostty\n")?
  let names = env (path_with(box)?) { [check.label for check in prov_tasks.checks(c)?] }?
  expect("player reports version" not in names, "a player check appears without the player")?
  expect("player shared libraries resolve" not in names, "a player library check appears without the player")?
  fake(box, "su", "echo ffmpeg player\n")?
  let listed = env (path_with(box)?) { [check.label for check in prov_tasks.checks(c)?] }?
  expect("player reports version" in listed and "player shared libraries resolve" in listed, "the player checks are missing when it is listed")?
  print "ok: the player is checked only when listed"

  let release = fp"{box.root}/home/josh/.local/share/player/bin"
  release.mkdir(parents: true)?
  fp"{release}/player".write("", 0o755)?
  fp"{box.root}/home/josh/.local/bin".mkdir(parents: true)?
  fp"{box.root}/home/josh/.local/bin/player".symlink(to: fp"{release}/player")?
  fake(box, "ldd", "case $1 in */share/player/bin/player) echo ok ;; *) echo 'symbol not found' ;; esac\n")?
  let resolved = env (path_with(box)?) {
    [prov_tasks.run_check(c, check)? for check in prov_tasks.checks(c)? if check.label == "player shared libraries resolve"]
  }?
  expect(resolved == [true], "ldd must see the real binary, not the symlink")?
  print "ok: bundled libraries are checked beside the real binary"

  let vendor = fp"{box.root}/sys/class/drm/renderD128/device/vendor"
  vendor.parent().mkdir(parents: true)?
  let desktop = context(rig, box.root, "desktop", "x86_64")?
  for id in ["0x1af4", "0x8086"] {
    vendor.write(id + "\n")?
    let shown = env (path_with(box)?) { [check.label for check in prov_tasks.checks(desktop)?] }?
    expect("foot installed" in shown, "verify Tinyland's terminal on modern x86_64")?
    expect("VA-API H.264 decode available to user" in shown, f"VA-API decode check must be listed for GPU vendor {id}")?
    let available = env (path_with(box)?) { prov_tasks.capability_available(desktop, "intel-dri")? }?
    expect(available == (id == "0x8086"), f"intel-dri capability for GPU vendor {id}")?
  }
  print "ok: VA-API decode is capability-gated on an Intel GPU"

  fake(box, "su", "exit 0\n")?
  let old = env (merged(path_with(box)?, {SYNC_CPU: "portable"})) { [check.label for check in prov_tasks.checks(desktop)?] }?
  let absent = [label for label in old if "ghostty" in label or "helium" in label or "VA-API" in label]
  expect(absent.is_empty() and "foot installed" in old and "gh installed" in old, f"an old CPU verifies {old.join(", ")}")?
  expect("chromium reports version" in old, "verify the portable browser as the login user")?
  print "ok: an old CPU verifies the packages that replace what it leaves out"
  Ok()
}


proc udev_sand(rig: Rig, name: Str) -> Result[Sand, Error] {
  let box = sand(rig, name)?
  let levels = f"{box.dir}/levels"
  let running = f"{box.dir}/running"
  fp"{levels}".mkdir(parents: true)?
  fp"{running}".mkdir(parents: true)?
  fake(box, "rc-update", f"if [ \"$1\" = show ]; then\n  if [ -n \"$2\" ]; then cat '{levels}/'\"$2\" 2>/dev/null; else cat '{levels}/all' 2>/dev/null; fi\nfi\nexit 0\n")?
  fake(box, "rc-service", f"if [ -e '{running}/'\"$1\" ]; then exit 0; fi\nexit 3\n")?
  let conf = fp"{box.root}/etc/rc.conf.d/10-home-udev.conf"
  conf.parent().mkdir(parents: true)?
  conf.write(fp"{rig.here}/config/udev.conf".read_text()?, 0o644)?
  fp"{box.root}/run".mkdir(parents: true)?
  fp"{box.root}/run/udev.pid".write("123\n")?
  fp"{box.root}/proc/123".mkdir(parents: true)?
  fp"{box.root}/proc/123/comm".write("udevd\n")?
  fp"{levels}/sysinit".write("udev\nudev-trigger\nudev-settle\n")?
  fp"{levels}/all".write("udev\nudev-trigger\nudev-settle\n")?
  for service in ["udev", "udev-trigger", "udev-settle"] { fp"{running}/{service}".write("")? }
  Ok(box)
}

proc udev_state(box: Sand, c: prov_sys.Context, verify: Bool = false) -> Result[prov_sys.Probe, Error] {
  let task = dag.task("udev", [], "udev", [])
  env (path_with(box)?) {
    if verify { prov_tasks.verify_of(c, task)? } else { prov_tasks.probe_of(c, task)? }
  }
}

proc udev_manages_devices(rig: Rig) -> Result[Unit, Error] {
  let box = udev_sand(rig, "udev")?
  let c = context(rig, box.root, "desktop", "aarch64")?
  let levels = f"{box.dir}/levels"
  let running = f"{box.dir}/running"
  let conf = fp"{box.root}/etc/rc.conf.d/10-home-udev.conf"
  let hotplug = fp"{box.root}/proc/sys/kernel/hotplug"
  let comm = fp"{box.root}/proc/123/comm"

  let good = udev_state(box, c)?
  expect(good.current and good.detail == "udev manages devices", f"the device manager must be current: {good.detail}")?
  print "ok: udev linked, started and owning dev is current"

  fp"{levels}/all".write("udev\nudev-trigger\nudev-settle\nmdev\n")?
  let enabled = udev_state(box, c)?
  expect(!enabled.current and "mdev is enabled" in enabled.detail, f"an enabled mdev must fail: {enabled.detail}")?
  fp"{levels}/all".write("udev\nudev-trigger\nudev-settle\n")?

  fp"{running}/mdev".write("")?
  let mdev = udev_state(box, c)?
  expect(!mdev.current and "mdev is running" in mdev.detail, f"a running mdev must fail: {mdev.detail}")?
  fp"{running}/mdev".remove()?

  hotplug.parent().mkdir(parents: true)?
  hotplug.write("/sbin/mdev\n")?
  let hot = udev_state(box, c)?
  expect(!hot.current and "mdev is running" in hot.detail, f"an mdev hotplug handler must fail: {hot.detail}")?
  hotplug.write("\n")?

  fp"{running}/udev".remove()?
  let stopped = udev_state(box, c)?
  expect(!stopped.current and stopped.detail == "udev is not running: udevd runs as 123, but OpenRC does not count it as started", f"a stopped udev must fail: {stopped.detail}")?
  let verified = udev_state(box, c, true)?
  expect(!verified.current and verified.detail == stopped.detail, f"verify must fail on a stopped udev: {verified.detail}")?
  fp"{running}/udev".write("")?

  comm.write("other\n")?
  let dead = udev_state(box, c)?
  expect(!dead.current and dead.detail == "udev is not running: process 123 is other", f"a reused udevd PID must fail: {dead.detail}")?
  comm.remove()?
  let gone = udev_state(box, c)?
  expect(!gone.current and gone.detail == "udev is not running: process 123 is gone", f"a dead udevd must fail: {gone.detail}")?
  comm.write("udevd\n")?

  fp"{running}/udev-trigger".remove()?
  let trigger = udev_state(box, c)?
  expect(!trigger.current and trigger.detail == "udev-trigger is not running", f"a stopped udev-trigger must fail: {trigger.detail}")?
  fp"{running}/udev-trigger".write("")?

  fp"{running}/udev-settle".remove()?
  let settle = udev_state(box, c)?
  expect(!settle.current and settle.detail == "udev-settle is not running", f"a stopped udev-settle must fail: {settle.detail}")?
  fp"{running}/udev-settle".write("")?

  fp"{levels}/sysinit".write("udev-trigger\nudev-settle\n")?
  let unlinked = udev_state(box, c)?
  expect(!unlinked.current and "udev is not in the sysinit runlevel" in unlinked.detail, f"an unlinked udev must fail: {unlinked.detail}")?
  fp"{levels}/sysinit".write("udev\nudev-trigger\nudev-settle\n")?

  conf.remove()?
  let missing = udev_state(box, c)?
  expect(!missing.current and "missing" in missing.detail, f"a missing mdev override must fail: {missing.detail}")?
  conf.write("rc_mdev_provide=\"dev\"\n")?
  let clash = udev_state(box, c)?
  expect(clash.conflict, f"a foreign mdev override must conflict: {clash.detail}")?
  print "ok: a stopped udev, a running or enabled mdev, and a wrong override all fail verify"
  Ok()
}

proc automount_task(rig: Rig) -> Result[Unit, Error] {
  if !p"/proc/self/exe".exists()? { print "skip: automount runtime installation requires Linux procfs"; return Ok() }
  let box = sand(rig, "automount-task")?
  let log = fp"{box.dir}/udevadm.log"
  fake(box, "udevadm", f"printf '%s\\n' \"$*\" >> '{log}'\nexit 0\n")?
  let machine = (run.text uname -m).trim()
  let arch = if machine == "arm64" { "aarch64" } else { machine }
  let c = context(rig, box.root, "desktop", arch)?
  let task = dag.task("automount", [], "automount", [])
  let legacy = "#!/bin/sh\n" + fp"{rig.here}/tests/fixtures/automount-current.txt".read_text()?
  let old = legacy.replace("__HOME_UID__", with: "1000").replace("__HOME_GID__", with: "1000")
  put(box, "/usr/local/libexec/automount-usb", old + "# local change\n")?
  let blocked = prov_tasks.probe_guarded(c, task)
  expect(blocked.conflict, "a foreign helper must conflict even when the runtime is missing")?
  put(box, "/usr/local/libexec/automount-usb", old)?
  let first = env (path_with(box)?) { prov_tasks.run_graph(c, [task], 1)? }?
  same("the first run", [f"{item.name}:{item.state}" for item in first if item.name == "automount"].join(","), "automount:applied")?
  let script = fp"{box.root}/usr/local/libexec/automount-usb"
  let runtime = applet.current_exe()?.read_bytes()?
  let digest = hash.sha256(runtime).hex()
  let installed = fp"{box.root}/usr/local/libexec/xsh-{digest}"
  expect(installed.read_bytes()? == runtime, "the installed runtime must match the pinned provisioner")?
  let launched = run.capture --text env -i PATH=/usr/bin:/bin DEVNAME= ACTION=remove XSH_PREPARED_CACHE=off $installed $script
  expect(launched.status.ok and launched.stdout == "", "the installed runtime must load the helper on an empty event")?
  let want = fp"{rig.here}/config/automount-usb".read_text()?.replace("__HOME_UID__", with: "1000").replace("__HOME_GID__", with: "1000").replace("__XSH_DIGEST__", with: digest)
  same("the rendered script", script.read_text()?, want)?
  expect("uid=1000,gid=1000" in script.read_text()?, "the script must mount vfat for the configured user")?
  expect(fp"{box.root}/etc/udev/rules.d/99-automount-usb.rules".read_bytes()? == fp"{rig.here}/config/99-automount-usb.rules".read_bytes()?, "the rule is not the managed one")?
  expect("control --reload-rules" in log.read_text()?, "apply must reload the udev rules")?
  expect(fp"{box.root}/usr/local/libexec/automount.xsh".read_bytes()? == fp"{rig.here}/automount.xsh".read_bytes()?, "the automount module must be installed")?
  let second = env (path_with(box)?) { prov_tasks.run_graph(c, [task], 1)? }?
  same("the rerun", [f"{item.name}:{item.state}" for item in second if item.name == "automount"].join(","), "automount:current")?
  let earliest = "#!/bin/sh\n" + fp"{rig.here}/tests/fixtures/automount-first.txt".read_text()?
  script.write(earliest.replace("__HOME_UID__", with: "1000").replace("__HOME_GID__", with: "1000"))?
  let prior = prov_tasks.probe_guarded(c, task)
  expect(!prior.conflict and !prior.current, "the first shipped helper must be recognized for upgrade")?
  script.write(old + "# local change\n")?
  let changed = prov_tasks.probe_guarded(c, task)
  expect(changed.conflict, "an altered legacy helper must conflict")?
  script.write(want)?
  installed.write("not the pinned executable")?
  let damaged = prov_tasks.probe_guarded(c, task)
  expect(damaged.conflict, "a corrupted content-addressed runtime must conflict")?
  let wrong_arch = context(rig, box.root, "desktop", if arch == "x86_64" { "aarch64" } else { "x86_64" })?
  let wrong_pin = prov_tasks.probe_guarded(wrong_arch, task)
  expect(wrong_pin.conflict, "a running runtime for another architecture must block before changes")?
  print "ok: the provisioner installs the automount helper and rule for the configured user, reloads the rules, and a rerun changes nothing"
  Ok()
}

proc automount_events(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "automount-events")?
  let partition_attachment = automount.attachment_for_event("/dev/sde1", "35", "partition", "/devices/virtual/block/sde/sde1")
  expect(partition_attachment.diskseq == "35" and partition_attachment.device == "sde", "a partition event must identify its whole disk attachment")?
  let fallback_attachment = automount.attachment_for_event("/dev/sde1", "", "partition", "/devices/virtual/block/sde/sde1")
  expect(fallback_attachment.diskseq == "" and fallback_attachment.device == "sde", "a kernel without DISKSEQ must identify the whole disk by name")?
  let log = fp"{box.dir}/mount.log"
  fake(box, "mount", f"printf '%s\\n' \"$*\" >> '{log}'\n")?
  let mounts = fp"{box.dir}/mounts"
  let media = fp"{box.dir}/media"
  let inhibit = fp"{box.dir}/inhibit"
  let attachment = automount.DiskAttachment(diskseq: "26", device: "sdb")
  mounts.write("")?
  inhibit.mkdir()?
  let vfat = "rw,uid=1000,gid=1000,umask=0022"
  let marker = inhibit / f"{process.current_pid()?}"
  marker.write("")?
  env (path_with(box)?) { automount.handle("/dev/sdb1", "add", "vfat", "A@B?C", "", vfat, attachment, mounts, inhibit, media)? }?
  expect(!(log.exists()?), "a live inhibitor must prevent the mount")?
  marker.remove()?
  (inhibit / "0").write("")?
  env (path_with(box)?) { automount.handle("/dev/sdb1", "add", "vfat", "A@B?C", "", vfat, attachment, mounts, inhibit, media)? }?
  expect(!(log.exists()?), "an unclassifiable inhibitor must prevent the mount")?
  (inhibit / "0").remove()?
  if process.kill(1, signal: "0") is Err(is PermissionDenied) {
    (inhibit / "1").write("")?
    env (path_with(box)?) { automount.handle("/dev/sdb1", "add", "vfat", "A@B?C", "", vfat, attachment, mounts, inhibit, media)? }?
    expect(!(log.exists()?), "a permission-denied process must preserve inhibition")?
    (inhibit / "1").remove()?
  }
  if p"/proc/self".exists()? { (inhibit / "99999999").write("")? }
  env (path_with(box)?) { automount.handle("/dev/sdb1", "add", "vfat", "A@B?C", "", vfat, attachment, mounts, inhibit, media)? }?
  if p"/proc/self".exists()? { expect(!(inhibit / "99999999").exists()?, "a stale inhibitor must be removed")? }
  expect(f"-t vfat -o {vfat} /dev/sdb1 {media}/A_B_C" in log.read_text()?, "the label and options must reach mount")?
  let before_inhibited = log.read_text()?
  marker.write("D:26\nN:sdb\n")?
  env (path_with(box)?) { automount.handle("/dev/sdb1", "add", "vfat", "A@B?C", "", vfat, attachment, mounts, inhibit, media)? }?
  expect(log.read_text()? == before_inhibited, "a matching disk attachment must remain inhibited")?
  let unrelated = automount.DiskAttachment(diskseq: "35", device: "sde")
  env (path_with(box)?) { automount.handle("/dev/sde1", "add", "vfat", "Other", "", vfat, unrelated, mounts, inhibit, media)? }?
  contains("an unrelated disk must mount while another disk is inhibited", log.read_text()?, "/dev/sde1")?
  marker.remove()?
  env (path_with(box)?) { automount.handle("/dev/sdb2", "add", "iso9660", "", "", vfat, attachment, mounts, inhibit, media)? }?
  expect(f"-t iso9660 -o ro /dev/sdb2 {media}/sdb2" in log.read_text()?, "an unlabeled optical filesystem must use a read-only device name")?
  let before_swap = log.read_text()?
  env (path_with(box)?) { automount.handle("/dev/sdb3", "add", "swap", "swap", "", vfat, attachment, mounts, inhibit, media)? }?
  expect(log.read_text()? == before_swap, "swap must not be mounted")?
  let unmount_log = fp"{box.dir}/umount.log"
  fake(box, "umount", f"printf '%s\\n' \"$*\" >> '{unmount_log}'\n[ \"$1\" = -l ]\n")?
  fake(box, "rmdir", "exit 0\n")?
  mounts.write(f"/dev/sdb1 {media}/A_B_C vfat rw 0 0\n")?
  env (path_with(box)?) { automount.handle("/dev/sdb1", "remove", "", "", "", vfat, attachment, mounts, inhibit, media)? }?
  same("unmount fallback", unmount_log.read_text()?, "/dev/sdb1\n-l /dev/sdb1\n")?
  mounts.write("")?
  let target = media / "linked"
  target.symlink(to: fp"{box.dir}/elsewhere")?
  let linked = env (path_with(box)?) { automount.handle("/dev/sdb1", "add", "vfat", "linked", "", vfat, attachment, mounts, inhibit, media) }?
  expect(linked is Err(_), "a symlink destination must be refused")?
  let dots = env (path_with(box)?) { automount.handle("/dev/sdb1", "add", "vfat", "..", "", vfat, attachment, mounts, inhibit, media) }?
  expect(dots is Err(_), "dot-dot must not name a mount destination")?
  let dot = env (path_with(box)?) { automount.handle("/dev/sdb1", "add", "vfat", ".", "", vfat, attachment, mounts, inhibit, media) }?
  expect(dot is Err(_), "dot must not name a mount destination")?
  mounts.write(f"/dev/other {media}/used xfs rw 0 0\n/dev/third {media}/used-sdb1 xfs rw 0 0\n")?
  let occupied = env (path_with(box)?) { automount.handle("/dev/sdb1", "add", "vfat", "used", "", vfat, attachment, mounts, inhibit, media) }?
  expect(occupied is Err(_), "an occupied suffixed destination must be refused")?
  Ok()
}

proc automount_history(rig: Rig) -> Result[Unit, Error] {
  if !p"/proc/self/exe".exists()? { print "skip: automount runtime history requires Linux procfs"; return Ok() }
  let box = sand(rig, "automount-history")?
  let checkout = fp"{box.dir}/usr"
  let source = checkout / "host/alpine/config/automount-usb"
  source.parent().mkdir(parents: true)?
  source.write(fp"{rig.here}/config/automount-usb".read_text()?)?
  (checkout / "bootstrap").mkdir()?
  let pin = if env.get_or("SYNC_CPU", "")? == "portable" { "xsh-runtime-portable.lock" } else { "xsh-runtime.lock" }
  let running = fp"{rig.usr}/bootstrap/{pin}".read_text()?
  (checkout / "bootstrap/xsh-runtime.lock").write(running)?
  (checkout / "host/alpine/automount.xsh").write(fp"{rig.here}/automount.xsh".read_text()?)?
  (checkout / "host/alpine/config/99-automount-usb.rules").write(fp"{rig.here}/config/99-automount-usb.rules".read_text()?)?
  git(checkout.display(), ["init", "-q"])?
  git(checkout.display(), ["add", "."])?
  git(checkout.display(), ["commit", "-q", "-m", "fixture"])?
  fake(box, "udevadm", "exit 0\n")?
  let fixture = Rig(here: fp"{checkout}/host/alpine".display(), usr: checkout.display(), scratch: rig.scratch)
  let machine = (run.text uname -m).trim()
  let c = context(fixture, box.root, "desktop", if machine == "arm64" { "aarch64" } else { machine })?
  let task = dag.task("automount", [], "automount", [])
  let _ = env (path_with(box)?) { prov_tasks.run_graph(c, [task], 1)? }?
  let script = fp"{box.root}/usr/local/libexec/automount-usb"
  let digest = hash.sha256(p"/proc/self/exe".read_bytes()?).hex()
  let portable = checkout / "bootstrap/xsh-runtime-portable.lock"
  let old: Map[Str] = {SYNC_CPU: "portable"}
  let missing = env (old) { prov_tasks.probe_guarded(c, task) }
  expect(missing.conflict, "portable automount must never trust the standard pin")?
  portable.write(running)?
  let verified = env (old) { prov_tasks.probe_guarded(c, task) }
  expect(verified.current, "portable automount must verify its own runtime pin")?
  let prior = script.read_text()?.replace(digest, with: "0000000000000000000000000000000000000000000000000000000000000000")
  script.write(prior)?
  let update = prov_tasks.probe_guarded(c, task)
  expect(!update.current and !update.conflict, "a committed helper with a previous runtime must be an update")?
  script.write(prior + "# local change\n")?
  let foreign = prov_tasks.probe_guarded(c, task)
  expect(foreign.conflict, "a modified previous helper must conflict")?
  Ok()
}

proc build_env(box: Sand) -> Result[Map[Str], Error] {
  fp"{box.dir}/home".mkdir(parents: true)?
  Ok({HOME: fp"{box.dir}/home".display(), TMPDIR: box.dir, PATH: f"{box.bin}:{env.get_or("PATH", "/usr/bin:/bin")?}"})
}

# Copy the build script NAME and the fetch helper it sources into the box; returns the copied script.
proc build_script(rig: Rig, box: Sand, name: Str) -> Result[Path, Error] {
  let build = fp"{box.dir}/build"
  build.mkdir(parents: true)?
  for file in [f"{name}.sh", "fetch.sh"] { fp"{build}/{file}".write(fp"{rig.here}/build/{file}".read_bytes()?, 0o644)? }
  Ok(fp"{build}/{name}.sh")
}

proc version_of(rig: Rig, box: Sand, name: Str, overlay: Map[Str] = {}) -> Result[prov_sys.Ran, Error] {
  let script = build_script(rig, box, name)?
  var vars = build_env(box)?
  for entry in overlay { vars[entry.key] = entry.value }
  env (vars) { exec(box.dir, ["sh", script.display(), "--version"])? }
}

proc build_version_commands(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "build-versions")?
  fake(box, "apk", "printf '%s\\n' x86_64\n")?
  for pair in [["ghostty", "release-abc"], ["helium", "helium-123"]] {
    let name = pair[0]
    let tag = pair[1]
    let feed = f"<entry>\n<updated>2026-01-01</updated>\n<link href=\"https://example/releases/tag/{tag}\"\n</entry>\n"
    fake(box, "curl", f"cat <<'EOF'\n{feed}EOF\nexit 7\n")?
    let broken = version_of(rig, box, name)?
    expect(broken.code != 0, f"{name}: a failed feed must fail the version: {broken.stdout}")?
    expect(tag not in broken.stdout, f"{name}: a failed feed returned the partial tag")?
    fake(box, "curl", f"cat <<'EOF'\n{feed}EOF\n")?
    let good = version_of(rig, box, name)?
    expect(good.code == 0, f"{name}: {good.stderr}")?
    same(f"{name} version", good.stdout.trim(), tag)?
    let staged = fp"{box.dir}/{name}-feed.xml"
    staged.write(feed)?
    let repository = if name == "ghostty" { "https://github.com/joshuarli/ghostty" } else { "https://github.com/laputa-systems/chromium-build" }
    let urls = fp"{box.dir}/{name}-urls.json"
    var served: Map[Map[Str]] = {}
    served[f"{repository}/releases.atom"] = {path: staged.display()}
    urls.write(json.encode(served)?)?
    fake(box, "curl", "echo 'the network was used' >&2\nexit 7\n")?
    let offline = version_of(rig, box, name, {SYNC_XSH_OFFLINE_URLS: urls.display()})?
    expect(offline.code == 0, f"{name}: a staged feed must stand in for the network: {offline.stderr}")?
    same(f"{name} staged version", offline.stdout.trim(), tag)?
    urls.write("{}")?
    let unstaged = version_of(rig, box, name, {SYNC_XSH_OFFLINE_URLS: urls.display()})?
    let named = f"{repository}/releases.atom is not staged" in unstaged.stderr
    expect(unstaged.code != 0 and named, f"{name}: an unstaged feed must fail and name it: {unstaged.stderr}")?
  }
  print "ok: a release feed failure does not return a partial tag, and an offline map stands in for the network"

  let config = fp"{box.dir}/config"
  config.mkdir()?
  fp"{config}/dwl.h".write("configuration\n")?
  let missing = version_of(rig, box, "dwl")?
  expect(missing.code != 0, f"dwl without its patch must fail: {missing.stdout}")?
  fp"{config}/dwl-relative-tags.patch".write("patch\n")?
  let result = version_of(rig, box, "dwl")?
  expect(result.code == 0, f"dwl: {result.stderr}")?
  let inputs = bytes.concat([fp"{box.dir}/build/dwl.sh".read_bytes()?, fp"{config}/dwl.h".read_bytes()?, fp"{config}/dwl-relative-tags.patch".read_bytes()?])
  let digest = hash.sha256(inputs).hex()
  same("the dwl version", result.stdout.trim(), f"dwl 0.9-home.{digest.byte_slice(0, length: 12)}")?
  print "ok: the dwl version requires all build inputs"
  Ok()
}

proc dwl_interrupt(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "dwl-interrupt")?
  let vars = build_env(box)?
  let script = build_script(rig, box, "dwl")?
  fake(box, "cat", "printf 'ready\\n' >&2\nsleep 30\n")?
  let log = fp"{box.dir}/stderr.log"
  let home = vars.get("HOME")?
  let tmp = vars.get("TMPDIR")?
  let path_value = vars.get("PATH")?
  let child = spawn run HOME=$home TMPDIR=$tmp PATH=$path_value sh $script --version > /dev/null 2> $log?
  var reached = false
  for _ in range(50) {
    if (log.exists() ?? false) and "ready" in log.read_text()? {
      reached = true
      break
    }
    time.sleep(100ms)?
  }
  if !reached {
    process.kill_group(child.pid, "KILL")?
    let _ = wait child?
    return Err(TestError.Failed("fixture did not reach the input read"))
  }
  process.kill_group(child.pid, "TERM")?
  let status = wait child?
  expect(status.signaled() and status.signal_number()? == 15, "the interrupted script must retain the TERM signal")?
  let leftovers = [entry.name for entry in fs.children(Path(box.dir))? if entry.name.starts_with("tmp.")]
  same_list("staged inputs left behind", leftovers, [])?
  print "ok: a dwl interrupt removes staged inputs and retains the signal"
  Ok()
}

proc edge_repositories() -> Result[Unit, Error] {
  same("edge main and community", prov_cli.repository_refusal(f"# mirror\n{EDGE}/main\n{EDGE}/community/\n"), "")?
  print "ok: edge main and community are accepted"
  let stable = "https://dl-cdn.alpinelinux.org/alpine/v3.25"
  let cases = [
    ["", "empty"],
    [f"{stable}/main\n{stable}/community\n", "only edge"],
    [f"{EDGE}/main\n{stable}/community\n", "only edge"],
    [f"{EDGE}/main\n", "community"],
  ]
  for entry in cases {
    let refusal = prov_cli.repository_refusal(entry[0])
    expect(refusal != "", f"[{entry[0]}] must be refused")?
    contains(f"[{entry[0]}]", refusal, entry[1])?
  }
  print "ok: stable and partial repositories are refused"
  Ok()
}

# The root disk decides the discard option: a partition answers through its disk, and no answer means no option.
proc root_discard(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "root-discard")?
  let c = context(rig, box.root, "server", "aarch64")?
  same("an unknown root disk", prov_tasks.kernel_options(c)?.join(" "), "")?
  put(box, "/proc/self/mountinfo", "25 1 259:3 / / rw - xfs /dev/nvme0n1p3 rw\n")?
  put(box, "/sys/devices/nvme0n1/queue/discard_max_bytes", "2199023255040\n")?
  put(box, "/sys/devices/nvme0n1/nvme0n1p3/partition", "3\n")?
  fp"{box.root}/sys/dev/block".mkdir(parents: true)?
  fs.symlink(Path("../../devices/nvme0n1/nvme0n1p3"), fp"{box.root}/sys/dev/block/259:3")?
  fs.symlink(Path("../../devices/nvme0n1"), fp"{box.root}/sys/dev/block/259:0")?
  same("a partition of a disk that takes discards", prov_tasks.kernel_options(c)?.join(" "), "rootflags=ro,discard")?
  put(box, "/proc/self/mountinfo", "25 1 259:0 / / rw - xfs /dev/nvme0n1 rw\n")?
  same("a whole disk that takes discards", prov_tasks.kernel_options(c)?.join(" "), "rootflags=ro,discard")?
  put(box, "/sys/devices/nvme0n1/queue/discard_max_bytes", "0\n")?
  same("a disk without discard", prov_tasks.kernel_options(c)?.join(" "), "")?
  print "ok: root discard follows the root disk"
  Ok()
}

proc reflink_home(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "reflink")?
  let home = fp"{box.dir}/home"
  home.mkdir()?
  let message = prov_cli.reflink_refusal(home, "Operation not supported")
  contains("the refusal", message, "ROOTFS=xfs MKFS_OPTS_ROOT='-m reflink=1'")?
  contains("the refusal", message, f"the filesystem holding {home} cannot share file extents (Operation not supported)")?
  match prov_cli.ensure_reflink(home) {
    Ok(_) => print "note: this filesystem shares file extents"
    Err(failure) => contains("a refusal", failure.message, "ROOTFS=xfs MKFS_OPTS_ROOT='-m reflink=1'")?
  }
  expect([entry.name for entry in fs.children(home)?].is_empty(), "the probe left files behind")?
  let tmpfs = fp"/dev/shm/usr-py3-reflink"
  if fs.stat(Path("/dev/shm"), follow_symlinks: true) is Ok(_) {
    tmpfs.mkdir(parents: true)?
    let outcome = prov_cli.ensure_reflink(tmpfs)
    let leftovers = [entry.name for entry in fs.children(tmpfs)?]
    tmpfs.remove()?
    match outcome {
      Ok(_) => { return Err(TestError.Failed("a tmpfs without shared extents must be refused")) }
      Err(failure) => contains("the tmpfs refusal", failure.message, "ROOTFS=xfs MKFS_OPTS_ROOT='-m reflink=1'")?
    }
    expect(leftovers.is_empty(), "the tmpfs probe left files behind")?
    print "ok: a home without shared extents is refused and left empty"
  } else {
    print "skip: no tmpfs at /dev/shm; the unsupported-filesystem refusal is checked by message only"
  }
  print "ok: the reflink probe leaves nothing in the home"
  Ok()
}

proc rootfs_is_xfs_only(rig: Rig) -> Result[Unit, Error] {
  same("xfs root is accepted", prov_cli.rootfs_refusal("xfs"), "")?
  for bad in ["ext4", "btrfs", "tmpfs", "ramfs", ""] {
    let refusal = prov_cli.rootfs_refusal(bad)
    expect(refusal != "", f"rootfs {bad} must be refused")?
    contains(f"rootfs {bad} refusal", refusal, "not xfs")?
  }
  same("root filesystem from mounts", prov_cli.root_filesystem("/dev/root / xfs rw 0 0\n/dev/sda1 /boot vfat rw 0 0\n"), "xfs")?
  same("non-xfs root from mounts", prov_cli.root_filesystem("/dev/root / ext4 rw 0 0\n"), "ext4")?
  same("no root in mounts", prov_cli.root_filesystem("/dev/sda1 /boot vfat rw 0 0\n"), "")?
  print "ok: only an xfs root is accepted"

  let box = sand(rig, "rootfs-ext4")?
  let me = unix.id()?
  let home = fp"{box.dir}/home"
  home.mkdir()?
  put(box, "/etc/os-release", "ID=alpine\n")?
  put(box, "/etc/apk/repositories", f"{EDGE}/main\n{EDGE}/community\n")?
  put(box, "/proc/mounts", "/dev/root / ext4 rw 0 0\n")?
  put(box, "/etc/shadow", "josh:$fixture:\n")?
  put(box, "/etc/passwd", f"josh:x:{me.uid}:{me.gid}::{home}:/bin/sh\n")?
  fp"{box.dir}/usr/tools/sync".mkdir(parents: true)?
  fp"{box.dir}/usr/sync".touch()?
  fp"{box.dir}/usr/tools/sync/sync.xsh".touch()?
  fake(box, "apk", "case \"$1\" in --print-arch) echo x86_64 ;; *) exit 1 ;; esac\n")?
  fake(box, "git", "echo called > '" + box.dir + "/git-called'; exit 1\n")?
  fake_su(box)?
  let host = host_for(rig, box, "rootfs-ext4")?
  match preflight_in(box, host) {
    Ok(_) => return Err(TestError.Failed("preflight accepted an ext4 root"))
    Err(failure) => {
      contains("ext4 root refusal", failure.message, "not xfs")?
      expect(!(fp"{box.dir}/git-called".exists() ?? false), "ext4 root must be refused before the checkout is probed")
    }
  }
  print "ok: an ext4 root is refused before any other check"
  Ok()
}

const TAG = "release-2222222222222222222222222222222222222222"
const TRIPLE = "x86_64-unknown-linux-musl"

proc le(value: Int, width: Int) -> Result[Bytes, Error] {
  bytes.pack_le(value, width)
}

proc zip_of(member: Str, payload: Bytes) -> Result[Bytes, Error] {
  let label = bytes.from_text(member)
  let crc = hash.crc32(payload)
  let size = payload.len()
  let member_record = bytes.concat([le(67324752, 4)?, le(20, 2)?, le(0, 2)?, le(0, 2)?, le(0, 2)?, le(33, 2)?, le(crc, 4)?, le(size, 4)?, le(size, 4)?,
                            le(label.len(), 2)?, le(0, 2)?, label, payload])
  let central = bytes.concat([le(33639248, 4)?, le(20, 2)?, le(20, 2)?, le(0, 2)?, le(0, 2)?, le(0, 2)?, le(33, 2)?, le(crc, 4)?, le(size, 4)?,
                              le(size, 4)?, le(label.len(), 2)?, le(0, 2)?, le(0, 2)?, le(0, 2)?, le(0, 2)?, le(0o100755 * 65536, 4)?, le(0, 4)?, label])
  let tail = bytes.concat([le(101010256, 4)?, le(0, 2)?, le(0, 2)?, le(1, 2)?, le(1, 2)?, le(central.len(), 4)?, le(member_record.len(), 4)?, le(0, 2)?])
  Ok(bytes.concat([member_record, central, tail]))
}

proc archive_of(box: Sand, name: Str, member: Str, payload: Str, form: Str) -> Result[Unit, Error] {
  let dest = fp"{box.dir}/serve/{name}"
  if dest.exists() ?? false { dest.remove()? }
  if form == "zip" {
    dest.write(zip_of(member, bytes.from_text(payload))?)?
    return Ok()
  }
  let tree = fp"{box.dir}/tree-{name}"
  tree.mkdir(parents: true)?
  fp"{tree}/{member}".write(payload, 0o755)?
  archive.create(dest, tree, [Path(member)], .Tar, .Xz)?
  Ok()
}

proc digest_of(location: Str) -> Result[Str, Error] {
  Ok(hash.digest_file(Path(location), "sha256")?.hex())
}

proc offline_map(box: Sand, base: Str, names: List[Str]) -> Result[Unit, Error] {
  let entries = [f"\"{base}/{name}\": {{\"path\": \"{box.dir}/serve/{name}\"}}" for name in names]
  fp"{box.dir}/offline.json".write("{" + entries.join(", ") + "}")?
  Ok()
}

proc release(box: Sand, tag: Str, binary: Str, init: Str, mismatch: Str, form: Str, only_sums: Bool) -> Result[Unit, Error] {
  fp"{box.dir}/serve".mkdir(parents: true)?
  let base = f"https://ctrs.test/releases/download/{tag}"
  let binary_name = f"ctrs-{TRIPLE}.{form}"
  let init_name = f"ctrs-init-{TRIPLE}.{form}"
  archive_of(box, binary_name, f"ctrs-{TRIPLE}", binary, form)?
  archive_of(box, init_name, f"ctrs-init-{TRIPLE}", init, form)?
  let binary_digest = digest_of(f"{box.dir}/serve/{binary_name}")?
  let init_digest = digest_of(f"{box.dir}/serve/{init_name}")?
  let pinned_init = if mismatch == "sums" { "1111111111111111111111111111111111111111111111111111111111111111" } else { init_digest }
  fp"{box.dir}/ctrs.pin.json".write(f"{{\"schema\": 1, \"repo\": \"joshuarli/ctrs\", \"tag\": \"{tag}\", \"release_url\": \"{base}/\", \"targets\": {{\"{TRIPLE}\": {{\"binary\": {{\"archive\": \"{binary_name}\", \"sha256\": \"{binary_digest}\"}}, \"init\": {{\"archive\": \"{init_name}\", \"sha256\": \"{pinned_init}\"}}}}}}, \"guest\": {{\"archive\": \"ctrs-guest-aarch64.tar.gz\", \"sha256\": \"{GUEST_DIGEST}\"}}}}")?
  fp"{box.dir}/serve/SHA256SUMS".write(f"{binary_digest}  {binary_name}\n{init_digest}  {init_name}\n")?
  if mismatch == "archive" { archive_of(box, init_name, f"ctrs-init-{TRIPLE}", "tampered\n", form)? }
  offline_map(box, base, if only_sums { ["SHA256SUMS"] } else { ["SHA256SUMS", binary_name, init_name] })
}

proc ctrs_box(rig: Rig, name: Str) -> Result[Sand, Error] {
  let box = sand(rig, name)?
  put(box, "/etc/group", "ctrs:x:101:josh\n")?
  fp"{box.dir}/info".write("/var/lib/ctrs\n")?
  fake(box, "su", f"cat '{box.dir}/info'\n")?
  fake(box, "rc-update", "if [ \"$1\" = show ]; then echo ctrs; fi\nexit 0\n")?
  for name in ["rc-service", "getent", "addgroup"] { fake(box, name, "exit 0\n")? }
  release(box, TAG, "engine\n", "agent\n", "", "zip", false)?
  Ok(box)
}

proc ctrs_env(box: Sand) -> Result[Map[Str], Error] {
  Ok({PATH: f"{box.bin}:{env.get_or("PATH", "/usr/bin:/bin")?}", USR_CTRS_RELEASE_PIN: f"{box.dir}/ctrs.pin.json", SYNC_XSH_OFFLINE_URLS: f"{box.dir}/offline.json"})
}

proc ctrs_task() -> dag.Task {
  dag.task("ctrs", ["packages"], "ctrs", [])
}

proc ctrs_state(box: Sand, c: prov_sys.Context) -> Result[Str, Error] {
  let packages = fixed(box, "packages", [], "installed", 0, "installed", 0)?
  let results = env (ctrs_env(box)?) { prov_tasks.run_graph(c, [packages, ctrs_task()], 1)? }?
  let ours = [f"{item.name}:{item.state}" for item in results if item.name == "ctrs"]
  Ok(ours.join(","))
}

proc libexec_of(box: Sand) -> Str {
  box.root + "/usr/local/libexec/ctrs"
}

proc mode_of(location: Str) -> Result[Int, Error] {
  Ok(prov_sys.owned_by(Path(location))?.mode)
}

proc ctrs_probe_of(box: Sand, c: prov_sys.Context) -> Result[prov_sys.Probe, Error] {
  env (ctrs_env(box)?) { prov_tasks.probe_of(c, ctrs_task())? }
}

proc ctrs_engine(rig: Rig) -> Result[Unit, Error] {
  let box = ctrs_box(rig, "ctrs-missing")?
  let c = context(rig, box.root, "server", "x86_64")?
  let libexec = libexec_of(box)
  let want = prov_sys.Probe(current: false, detail: f"{libexec} is empty", conflict: false)
  let found = env (ctrs_env(box)?) { prov_ctrs.binaries_probe(c, prov_ctrs.release_for(c)?)? }?
  expect(found == want, f"the engine probe: {found.detail}")?
  expect(ctrs_probe_of(box, c)? == want, "the task probe must report the missing engine")?
  print "ok: the probe reports the missing engine"

  let applied = ctrs_box(rig, "ctrs-apply")?
  let ac = context(rig, applied.root, "server", "x86_64")?
  let dir = libexec_of(applied)
  same("the first run", ctrs_state(applied, ac)?, "ctrs:applied")?
  same("the engine", fp"{dir}/ctrs".read_text()?, "engine\n")?
  same("the agent", fp"{dir}/ctrs-init".read_text()?, "agent\n")?
  expect(mode_of(f"{dir}/ctrs")? == 0o755 and mode_of(f"{dir}/ctrs-init")? == 0o755, "the binaries must be mode 755")?
  let source = env (ctrs_env(applied)?) { prov_ctrs.release_for(ac)? }?
  same("the release record", fp"{dir}/release".read_text()?, prov_ctrs.record_of(source) + "\n")?
  expect(fp"{applied.root}/etc/init.d/ctrs".read_bytes()? == fp"{rig.here}/services/ctrs".read_bytes()?, "the service is not the managed one")?
  expect(fp"{applied.root}/usr/local/bin/docker".read_bytes()? == fp"{rig.usr}/dotfiles/base/.local/bin/docker".read_bytes()?, "the launcher is not the managed one")?
  offline_map(applied, "https://ctrs.test/releases/download/" + TAG, [])?
  same("the rerun", ctrs_state(applied, ac)?, "ctrs:current")?
  print "ok: apply installs the pinned engine and a rerun requests nothing"

  let only_archives = ctrs_box(rig, "ctrs-first-request")?
  let oc = context(rig, only_archives.root, "server", "x86_64")?
  offline_map(only_archives, "https://ctrs.test/releases/download/" + TAG, [f"ctrs-{TRIPLE}.zip", f"ctrs-init-{TRIPLE}.zip"])?
  match env (ctrs_env(only_archives)?) { prov_ctrs.install(oc) }? {
    Ok(_) => { return Err(TestError.Failed("the install must request SHA256SUMS first")) }
    Err(failure) => contains("the first request", failure.message, "SHA256SUMS")?
  }
  print "ok: the first request is SHA256SUMS"
  Ok()
}

proc ctrs_variants(rig: Rig) -> Result[Unit, Error] {
  let box = ctrs_box(rig, "ctrs-xz")?
  let c = context(rig, box.root, "server", "x86_64")?
  let dir = libexec_of(box)
  same("the zip install", ctrs_state(box, c)?, "ctrs:applied")?
  release(box, TAG, "xz engine\n", "xz agent\n", "", "tar.xz", false)?
  contains("the swapped pin", ctrs_probe_of(box, c)?.detail, f"holds {TAG}, not the pinned {TAG}")?
  same("the tar.xz install", ctrs_state(box, c)?, "ctrs:applied")?
  same("the engine", fp"{dir}/ctrs".read_text()?, "xz engine\n")?
  same("the agent", fp"{dir}/ctrs-init".read_text()?, "xz agent\n")?
  expect(mode_of(f"{dir}/ctrs-init")? == 0o755, "the agent must be mode 755")?
  contains("the release record", fp"{dir}/release".read_text()?, f"ctrs-init-{TRIPLE}.tar.xz=")?
  offline_map(box, "https://ctrs.test/releases/download/" + TAG, [])?
  same("the rerun", ctrs_state(box, c)?, "ctrs:current")?
  print "ok: a tar.xz pin replaces a zip install of the same tag"

  let tampered = ctrs_box(rig, "ctrs-tampered")?
  let tc = context(rig, tampered.root, "server", "x86_64")?
  let held = libexec_of(tampered)
  same("the first install", ctrs_state(tampered, tc)?, "ctrs:applied")?
  let before = fp"{held}/ctrs".read_text()?
  release(tampered, "release-3333333333333333333333333333333333333333", "engine\n", "agent\n", "archive", "zip", false)?
  let refused = env (ctrs_env(tampered)?) { prov_ctrs.install(tc) }?
  match refused {
    Ok(_) => { return Err(TestError.Failed("a tampered archive must be refused")) }
    Err(failure) => contains("the tampered archive", failure.message, "not the pinned")?
  }
  same("the kept engine", fp"{held}/ctrs".read_text()?, before)?
  same("the kept agent", fp"{held}/ctrs-init".read_text()?, "agent\n")?
  print "ok: a tampered archive is refused and keeps the installed engine"

  let sums = ctrs_box(rig, "ctrs-sums")?
  let sc = context(rig, sums.root, "server", "x86_64")?
  release(sums, TAG, "engine\n", "agent\n", "sums", "zip", true)?
  let mismatch = env (ctrs_env(sums)?) { prov_ctrs.install(sc) }?
  match mismatch {
    Ok(_) => { return Err(TestError.Failed("a SHA256SUMS mismatch must be refused")) }
    Err(failure) => {
      contains("the SHA256SUMS mismatch", failure.message, "SHA256SUMS does not list ctrs-init-")?
      contains("the SHA256SUMS mismatch", failure.message, " with the pinned digest")?
    }
  }
  expect(!(Path(libexec_of(sums)).exists() ?? false), "nothing may be installed after a SHA256SUMS mismatch")?
  print "ok: a SHA256SUMS mismatch is refused before any download"

  let pins = ctrs_box(rig, "ctrs-pins")?
  let pc = context(rig, pins.root, "server", "x86_64")?
  let pin = fp"{pins.dir}/ctrs.pin.json"
  pin.write(pin.read_text()?.replace(TAG, with: "0000000000000000000000000000000000000000"))?
  contains("the bad tag", ctrs_probe_of(pins, pc)?.detail, "tag must be a release-<commit> prerelease")?
  release(pins, TAG, "engine\n", "agent\n", "", "zip", false)?
  let riscv = context(rig, pins.root, "server", "riscv64")?
  contains("the unpinned target", ctrs_probe_of(pins, riscv)?.detail, "pins no ctrs engine and agent for riscv64")?
  print "ok: pin errors and unpinned targets are failed probes"

  let verify = ctrs_box(rig, "ctrs-verify")?
  let vc = context(rig, verify.root, "server", "x86_64")?
  same("the install", ctrs_state(verify, vc)?, "ctrs:applied")?
  let task = ctrs_task()
  fp"{verify.dir}/info".write("/var/lib/docker\n")?
  let failed = env (ctrs_env(verify)?) { prov_tasks.verify_of(vc, task)? }?
  expect(!failed.current, "docker info for another engine must fail verify")?
  contains("the failed verify", failed.detail, "does not reach the ctrs engine")?
  fp"{verify.dir}/info".write("/var/lib/ctrs\n")?
  let passed = env (ctrs_env(verify)?) { prov_tasks.verify_of(vc, task)? }?
  expect(passed.current, "docker info reaching the engine must pass verify")?
  contains("the passed verify", passed.detail, "docker info reached it as josh")?
  print "ok: verify proves docker info reaches the ctrs engine"

  let resume = ctrs_box(rig, "ctrs-resume")?
  let rc = context(rig, resume.root, "server", "x86_64")?
  same("the install", ctrs_state(resume, rc)?, "ctrs:applied")?
  fp"{libexec_of(resume)}/ctrs-init".remove()?
  let partial = ctrs_probe_of(resume, rc)?
  expect(!partial.conflict, "an interrupted install must not conflict")?
  contains("the interrupted install", partial.detail, "ctrs-init is missing")?
  same("the resume", ctrs_state(resume, rc)?, "ctrs:applied")?
  same("the agent", fp"{libexec_of(resume)}/ctrs-init".read_text()?, "agent\n")?
  print "ok: an interrupted install resumes instead of conflicting"

  let foreign = ctrs_box(rig, "ctrs-foreign")?
  let fc = context(rig, foreign.root, "server", "x86_64")?
  same("the install", ctrs_state(foreign, fc)?, "ctrs:applied")?
  let service = fp"{foreign.root}/etc/init.d/ctrs"
  service.write("#!/sbin/openrc-run\necho foreign\n")?
  let clash = ctrs_probe_of(foreign, fc)?
  expect(clash.conflict, "a foreign service must conflict")?
  contains("the foreign service", clash.detail, "was not installed by home")?
  service.write(fp"{rig.here}/services/ctrs".read_bytes()?, 0o755)?
  fp"{libexec_of(foreign)}/release".remove()?
  let stray = ctrs_probe_of(foreign, fc)?
  expect(stray.conflict, "binaries without a release record must conflict")?
  contains("the unrecorded binaries", stray.detail, f"{libexec_of(foreign)} was not installed by home")?
  print "ok: foreign files are a conflict"
  Ok()
}

proc ctrs_launcher_and_service(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "ctrs-launcher")?
  let mocks = fp"{box.dir}/mock"
  mocks.mkdir()?
  fp"{mocks}/uname".write("#!/bin/sh\nprintf '%s\\n' Linux\n", 0o755)?
  let argv = fp"{box.dir}/argv"
  let host = fp"{box.dir}/host"
  let stub = fp"{mocks}/ctrs"
  stub.write(f"#!/bin/sh\nprintf '%s\\n' \"$@\" > '{argv}'\nprintf '%s\\n' \"${{DOCKER_HOST-}}\" > '{host}'\n", 0o755)?
  let launched = env ({HOME: box.dir, PATH: f"{mocks}:/usr/bin:/bin", CTRS_BIN: stub.display(), DOCKER_HOST: "", DOCKER_CONTEXT: ""}) {
    exec(box.dir, ["/bin/sh", f"{rig.usr}/dotfiles/base/.local/bin/docker", "--help"])?
  }?
  expect(launched.code == 0, f"the launcher exited {launched.code}: {launched.stderr}")?
  same_list("the ctrs arguments", argv.read_text()?.lines(), ["client", "--help"])?
  same("the Docker host", host.read_text()?.trim(), "unix:///run/ctrs/docker.sock")?
  expect(launched.stdout.trim().ends_with("Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"),
         f"the launcher footer is missing: {launched.stdout}")?
  contains("the launcher footer", launched.stdout, "docker here is ctrs")?
  print "ok: the root launcher runs the ctrs client with the Linux socket and footer"

  let service = fp"{rig.here}/services/ctrs".read_text()?.lines()
  same("the interpreter", service[0], "#!/sbin/openrc-run")?
  expect(regex.compile(".*joshuarli/ctrs examples/openrc/ctrs at [0-9a-f]{40}.*")?.matches(service[1]), f"the upstream revision is not recorded: {service[1]}")?
  let body = service.join("\n")
  contains("the service", body, "command_args=\"daemon\"")?
  contains("the service", body, "CTRS_SOCKET:=/run/ctrs/docker.sock")?
  contains("the service", body, "CTRS_SOCKET_GROUP:=ctrs")?
  print "ok: the service records its upstream revision"
  Ok()
}

# A shell that stands in for OpenRC and the kernel: it supplies the helpers openrc-run
# provides and gives each cgroup directory the control files the kernel creates.
const OPENRC_HARNESS = r"""service=$1; shift
mkdir() {
  command mkdir "$@" || return 1
  for dir; do
    case $dir in -*) continue ;; esac
    for control in cgroup.procs cgroup.threads cgroup.subtree_control; do : >>"$dir/$control"; done
  done
}
ebegin() { :; }
eend() { return "$1"; }
eerror() { printf '%s\n' "$*" >&2; }
einfo() { printf '%s\n' "$*"; }
ewarn() { printf '%s\n' "$*" >&2; }
. "$service"
RC_SVCNAME=${SERVICE_NAME-}
[ -z "${LATE_DIR-}" ] || { sleep 1; mkdir -p "$LATE_DIR"; } &
"$@"
status=$?
wait
exit $status
"""

proc openrc_run(rig: Rig, box: Sand, service: Str, extra: Map[Str], action: Str) -> Result[prov_sys.Ran, Error] {
  let harness = fp"{box.dir}/harness.sh"
  harness.write(OPENRC_HARNESS)?
  env (merged({PATH: f"{box.bin}:{env.get_or("PATH", "/usr/bin:/bin")?}"}, extra)) {
    exec(box.dir, ["/bin/sh", harness.display(), f"{rig.here}/services/{service}", action])?
  }
}

proc cgroup_text(root: Str, relative: Str) -> Result[Str, Error] {
  fp"{root}/{relative}".read_text()
}

proc experimental_cgroup_service(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "experimental-cgroup")?
  let owner = exec(box.dir, ["id", "-un"])?.stdout.trim()
  let mounts = fp"{box.dir}/mounts"
  mounts.write(f"cgroup2 {box.root} cgroup2 rw,nosuid,nodev,noexec,relatime,nsdelegate 0 0\ntmpfs /tmp tmpfs rw 0 0\n")?
  let mount_log = fp"{box.dir}/mount.log"
  fake(box, "mount", f"printf '%s\\n' \"$*\" >> '{mount_log}'\n[ ! -e '{box.dir}/mount.fail' ]\n")?
  let conf: Map[Str] = {SERVICE_NAME: "experimental-cgroup", experimental_root: box.root, experimental_owner: owner, experimental_mounts: mounts.display()}
  let started = openrc_run(rig, box, "experimental-cgroup", conf, "start")?
  expect(started.code == 0, f"start exited {started.code}: {started.stderr}")?
  let top = "experimental"
  for pair in [["memory.max", "32G"], ["memory.high", "28G"], ["memory.swap.max", "0"], ["cpu.weight", "50"], ["pids.max", "32768"],
               ["cgroup.subtree_control", "+cpu +memory +pids"], ["niceforge/memory.max", "16G"],
               ["niceforge/cgroup.subtree_control", "+cpu +memory +pids"]] {
    same(f"{top}/{pair[0]}", cgroup_text(box.root, f"{top}/{pair[0]}")?.trim(), pair[1])?
  }
  for class in ["bench", "agent", "qualification"] {
    same(f"{class} controllers", cgroup_text(box.root, f"{top}/{class}/cgroup.subtree_control")?.trim(), "+cpu +memory +pids")?
    expect(!fp"{box.root}/{top}/{class}/memory.max".exists()?, f"{class} must not set a memory limit of its own")?
  }
  print "ok: the tree carries the experimental limits and delegates the three classes"
  same_list("the remount keeps nsdelegate", mount_log.read_text()?.lines(), [f"-o remount,nsdelegate,memory_recursiveprot {box.root}"])?
  print "ok: the hierarchy is remounted once with memory_recursiveprot and the options it already had"

  mounts.write(f"cgroup2 {box.root} cgroup2 rw,nsdelegate,memory_recursiveprot 0 0\n")?
  mount_log.remove()?
  let current = openrc_run(rig, box, "experimental-cgroup", conf, "start")?
  expect(current.code == 0 and !mount_log.exists()?, "a hierarchy that already has memory_recursiveprot must not be remounted")?
  mounts.write(f"cgroup2 {box.root} cgroup2 rw,nsdelegate 0 0\n")?
  fp"{box.dir}/mount.fail".write("")?
  let refused = openrc_run(rig, box, "experimental-cgroup", conf, "start")?
  expect(refused.code != 0, "a failed remount must fail the start: the ctrs protection depends on it")?
  mounts.write("tmpfs /tmp tmpfs rw 0 0\n")?
  let elsewhere = openrc_run(rig, box, "experimental-cgroup", conf, "start")?
  expect(elsewhere.code != 0, "a root that is not a cgroup2 mount must fail the start")?
  mounts.write(f"cgroup2 {box.root} cgroup2 rw,nsdelegate,memory_recursiveprot 0 0\n")?
  fp"{box.dir}/mount.fail".remove()?
  let absent = openrc_run(rig, box, "experimental-cgroup", merged(conf, {experimental_root: "/dev/null"}), "start")?
  expect(absent.code != 0, "a tree that cannot be created must fail the start")?
  print "ok: no remount when memory_recursiveprot is on; a failed remount, a foreign root or a missing tree fails the start"

  fp"{box.root}/{top}/bench/job".mkdir()?
  fp"{box.root}/{top}/bench/job/memory.max".write("2G\n")?
  let again = openrc_run(rig, box, "experimental-cgroup", conf, "start")?
  expect(again.code == 0, f"a second start exited {again.code}: {again.stderr}")?
  let stopped = openrc_run(rig, box, "experimental-cgroup", conf, "stop")?
  expect(stopped.code == 0, f"stop exited {stopped.code}: {stopped.stderr}")?
  same("a task budget", cgroup_text(box.root, f"{top}/bench/job/memory.max")?.trim(), "2G")?
  same("the limit after stop", cgroup_text(box.root, f"{top}/memory.max")?.trim(), "32G")?
  print "ok: starting again changes nothing and stop leaves the tree and its tasks"

  let reserving = sand(rig, "experimental-cgroup-reserve")?
  let reserve_mounts = fp"{reserving.dir}/mounts"
  reserve_mounts.write(f"cgroup2 {reserving.root} cgroup2 rw,nsdelegate,memory_recursiveprot 0 0\n")?
  let meminfo = fp"{reserving.dir}/meminfo"
  meminfo.write("MemTotal:         986112 kB\nMemFree:          500000 kB\n")?
  let small = merged(conf, {experimental_root: reserving.root, experimental_mounts: reserve_mounts.display(), experimental_meminfo: meminfo.display(), experimental_memory_reserved: "448M"})
  let reserved = openrc_run(rig, reserving, "experimental-cgroup", small, "start")?
  expect(reserved.code == 0, f"a start with a reserve exited {reserved.code}: {reserved.stderr}")?
  for pair in [["memory.max", f"{986112 * 1024 - 448 * 1048576}"], ["memory.high", "max"], ["memory.swap.max", "0"], ["niceforge/memory.max", "0"]] {
    same(f"a reserve's {pair[0]}", cgroup_text(reserving.root, f"{top}/{pair[0]}")?.trim(), pair[1])?
  }
  let greedy = sand(rig, "experimental-cgroup-greedy")?
  let nothing = openrc_run(rig, greedy, "experimental-cgroup", merged(small, {experimental_root: greedy.root, experimental_memory_reserved: "1G"}), "start")?
  expect(nothing.code != 0 and !fp"{greedy.root}/{top}".exists()?, "a reserve that leaves nothing must fail the start and create nothing")?
  print "ok: a declared reserve leaves the tree the rest of the memory, and one that leaves nothing is refused"

  let stranger = sand(rig, "experimental-cgroup-owner")?
  let other: Map[Str] = {experimental_root: stranger.root, experimental_owner: "no-such-user-here"}
  let unknown = openrc_run(rig, stranger, "experimental-cgroup", merged(conf, other), "start")?
  expect(unknown.code != 0, "an unknown owner must fail the start")?
  expect(!fp"{stranger.root}/{top}".exists()?, "an unknown owner must leave nothing behind")?
  print "ok: an unknown owner is refused before anything is created"
  Ok()
}

# The mount table a sandboxed host shows, with the cgroup hierarchy mounted with OPTIONS.
proc cgroup_mounted(box: Sand, options: Str) -> Result[Path, Error] {
  let mounts = fp"{box.root}/proc/mounts"
  fp"{box.root}/proc".mkdir(parents: true)?
  mounts.write(f"tmpfs /tmp tmpfs rw,memory_recursiveprot 0 0\ncgroup2 /sys/fs/cgroup cgroup2 {options} 0 0\n")?
  Ok(mounts)
}

proc experimental_cgroup_mount(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "experimental-mount")?
  let mounts = cgroup_mounted(box, "rw,nosuid,nsdelegate,memory_recursiveprot")?
  let log = fp"{box.dir}/rc-service.log"
  let restores = fp"{box.dir}/restores"
  fake(box, "rc-update", "if [ \"$1\" = show ]; then echo experimental-cgroup; fi\nexit 0\n")?
  fake(box, "rc-service", f"printf '%s\\n' \"$*\" >> '{log}'\nif [ \"$2\" = restart ] && [ -e '{restores}' ]; then cp '{restores}' '{mounts}'; fi\nexit 0\n")?
  restores.write(mounts.read_text()?)?
  let c = context(rig, box.root, "server", "x86_64")?
  let task = dag.task("experimental-cgroup", [], "experimental-cgroup", [])
  let here = path_with(box)?
  same("the first run", env (here) { prov_tasks.run_graph(c, [task], 1)? }?[0].state, "applied")?
  expect(env (here) { prov_tasks.verify_guarded(c, task) }.current, "a mount with memory_recursiveprot must verify")?

  for options in ["rw,nosuid,nodev,noexec,relatime", "rw,nsdelegate", "rw,nsdelegate,memory_localevents"] {
    let _ = cgroup_mounted(box, options)?
    let cleared = env (here) { prov_tasks.verify_guarded(c, task) }
    expect(!cleared.current and !cleared.conflict and "memory_recursiveprot" in cleared.detail, f"a mount with {options} gave: {cleared.detail}")?
  }
  mounts.write("tmpfs /tmp tmpfs rw,memory_recursiveprot 0 0\n")?
  expect(!(env (here) { prov_tasks.verify_guarded(c, task) }).current, "a host without a cgroup2 mount must not verify")?
  print "ok: verify fails when the cgroup hierarchy has lost memory_recursiveprot"

  let _ = cgroup_mounted(box, "rw,nsdelegate")?
  log.remove()?
  same("a cleared option", env (here) { prov_tasks.run_graph(c, [task], 1)? }?[0].state, "applied")?
  expect("experimental-cgroup restart" in log.read_text()?, "a cleared option must restart the service that sets it")?
  expect("--ifstopped cgroups start" in log.read_text()?, "the hierarchy must be mounted before the tree is made")?
  restores.remove()?
  let _ = cgroup_mounted(box, "rw,nsdelegate")?
  same("a restart that restores nothing", env (here) { prov_tasks.run_graph(c, [task], 1)? }?[0].state, "failed")?
  print "ok: the provisioner restarts the service to restore the option and fails when it stays off"
  Ok()
}

proc experimental_cgroup_task(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "experimental-task")?
  fake(box, "rc-update", "if [ \"$1\" = show ]; then echo experimental-cgroup; fi\nexit 0\n")?
  fake(box, "rc-service", "exit 0\n")?
  let _ = cgroup_mounted(box, "rw,nsdelegate,memory_recursiveprot")?
  let c = context(rig, box.root, "server", "x86_64")?
  let packages = fixed(box, "packages", [], "installed", 0, "installed", 0)?
  let task = dag.task("experimental-cgroup", ["packages"], "experimental-cgroup", [])
  let first = env (path_with(box)?) { prov_tasks.run_graph(c, [packages, task], 1)? }?
  same("the first run", [f"{item.name}:{item.state}" for item in first if item.name == "experimental-cgroup"].join(","), "experimental-cgroup:applied")?
  expect(fp"{box.root}/etc/init.d/experimental-cgroup".read_bytes()? == fp"{rig.here}/services/experimental-cgroup".read_bytes()?, "the service is not the managed one")?
  same("the delegated user", fp"{box.root}/etc/conf.d/experimental-cgroup".read_text()?, "experimental_owner=\"josh\"\n")?
  let second = env (path_with(box)?) { prov_tasks.run_graph(c, [packages, task], 1)? }?
  same("the rerun", [f"{item.name}:{item.state}" for item in second if item.name == "experimental-cgroup"].join(","), "experimental-cgroup:current")?
  let conf = fp"{box.root}/etc/conf.d/experimental-cgroup"
  let budgeted = "experimental_owner=\"josh\"\nexperimental_niceforge_memory_max=\"8G\"\n"
  conf.write(budgeted)?
  let kept = env (path_with(box)?) { prov_tasks.run_graph(c, [packages, task], 1)? }?
  same("a host's niceforge budget", [f"{item.name}:{item.state}" for item in kept if item.name == "experimental-cgroup"].join(","), "experimental-cgroup:current")?
  same("the kept budget", conf.read_text()?, budgeted)?
  for foreign in ["experimental_owner=\"josh\"\nexperimental_niceforge_memory_max=\"lots\"\n", "experimental_owner=\"josh\"\nexperimental_memory_max=\"64G\"\n"] {
    conf.write(foreign)?
    let refused = env (path_with(box)?) { prov_tasks.run_graph(c, [packages, task], 1)? }?
    same(f"the foreign conf {foreign}", [f"{item.name}:{item.state}" for item in refused if item.name == "experimental-cgroup"].join(","), "experimental-cgroup:failed")?
    same("the untouched file", conf.read_text()?, foreign)?
  }
  print "ok: the provisioner installs the service for the configured user, keeps a host's niceforge budget and a rerun changes nothing"
  Ok()
}

const PROGRAM = "the pinned launcher\n"
type Reserving = {box: Sand, c: prov_sys.Context}

# A checkout whose registry reserves memory on the host named small, and whose pin is PROGRAM.
proc reserving_host(rig: Rig, name: Str, node: Str) -> Result[Reserving, Error] {
  let box = sand(rig, name)?
  fake(box, "uname", f"echo {node}.example\n")?
  fake(box, "rc-update", "if [ \"$1\" = show ]; then echo experimental-cgroup; fi\nexit 0\n")?
  fake(box, "rc-service", f"printf '%s\\n' \"$*\" >> '{box.dir}/rc-service.log'\nexit 0\n")?
  let _ = cgroup_mounted(box, "rw,nsdelegate,memory_recursiveprot")?
  let base = context(rig, box.root, "control-plane", "x86_64")?
  let usr = fp"{box.dir}/usr"
  fp"{usr}/tools/sync".mkdir(parents: true)?
  fp"{usr}/tools/sync/hosts.json".write("{\"hosts\": [{\"name\": \"small\", \"memory_reserved\": \"448M\"}, {\"name\": \"large\", \"memory_reserved\": null}]}")?
  fp"{usr}/tools/sync/launcher.pin.json".write(json.encode({schema: 2, targets: {
    x86_64: {tag: "launcher-fixture", target: "x86_64-unknown-linux-musl", sha256: bytes.from_text(PROGRAM).sha256().hex()},
    aarch64: {tag: "launcher-arm", target: "aarch64-unknown-linux-musl", sha256: bytes.from_text("arm launcher").sha256().hex()}
  }})?)?
  Ok({box: box, c: rebased(base, usr.display(), rig.here, base.owner_uid, base.owner_gid)})
}

proc mold_link_task(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "mold-link")?
  let c = context(rig, box.root, "server", "x86_64")?
  let task = dag.task("mold-link", [], "mold-link", [])
  let link = fp"{box.root}/usr/local/libexec/mold/ld"
  let program = fp"{box.root}/usr/local/bin/mold"
  same("the first run", prov_tasks.run_graph(c, [task], 1)?[0].state, "applied")?
  for each in [link, program] { same(f"{each.name}", each.readlink()?.display(), "/home/josh/.local/bin/mold")? }
  same("the rerun", prov_tasks.run_graph(c, [task], 1)?[0].state, "current")?
  program.remove()?
  same("a host with one link", prov_tasks.run_graph(c, [task], 1)?[0].state, "applied")?
  same("the second link", program.readlink()?.display(), "/home/josh/.local/bin/mold")?
  link.remove()?
  link.symlink(to: p"../../bin/mold")?
  same("a hand-made link", prov_tasks.run_graph(c, [task], 1)?[0].state, "failed")?
  same("the untouched link", link.readlink()?.display(), "../../bin/mold")?
  link.remove()?
  program.remove()?
  program.write("another mold")?
  same("a hand-installed mold", prov_tasks.run_graph(c, [task], 1)?[0].state, "failed")?
  same("the untouched mold", program.read_text()?, "another mold")?
  print "ok: the provisioner links both mold paths to the user's mold and refuses another file there"
  Ok()
}

proc launcher_install(rig: Rig) -> Result[Unit, Error] {
  let {box, c} = reserving_host(rig, "launcher", "small")?
  let here = path_with(box)?
  let installed = fp"{box.root}/usr/local/bin/smolrunners-launcher"
  let good = fp"{box.dir}/good"
  good.write(PROGRAM)?
  let bad = fp"{box.dir}/bad"
  bad.write("the pinned launcheR\n")?
  let link = fp"{box.dir}/link"
  fs.symlink(good, link)?
  let task = dag.task("launcher", [], "launcher", [])
  let other = scripted(box, "other", [], f"{box.dir}/changed")?
  for refused in [{file: "", says: "set LAUNCHER_FILE"}, {file: bad.display(), says: "not the pinned"}, {file: f"{box.dir}/absent", says: "is not a regular file"}, {file: link.display(), says: "is not a regular file"}] {
    let overlay = merged(here, {LAUNCHER_FILE: refused.file})
    let probe = env (overlay) { prov_tasks.probe_of(c, task)? }?
    expect(probe.conflict and refused.says in probe.detail, f"LAUNCHER_FILE=[{refused.file}] gave: {probe.detail}")?
    same("the refused run", f"{env (overlay) { prov_cli.apply_with(c, [other, task], false)? }?}", "1")?
    expect(!installed.exists()? and applied_names(box)?.is_empty(), "a refused launcher must change nothing")?
  }
  print "ok: a missing, corrupted or linked launcher file stops the run before its first change"

  let given = merged(here, {LAUNCHER_FILE: good.display()})
  let state = env (given) { prov_tasks.run_graph(c, [task], 1)? }?
  same("the install", state[0].state, "applied")?
  same("the program", installed.read_text()?, PROGRAM)?
  expect(mode_of(installed.display())? == 0o755, "the launcher must be mode 755")?
  same("the rerun without a file", env (here) { prov_tasks.run_graph(c, [task], 1)? }?[0].state, "current")?
  expect(env (merged(here, {LAUNCHER_FILE: bad.display()})) { prov_tasks.probe_of(c, task)? }?.conflict, "a corrupted file must be refused even when the pin is installed")?
  installed.write("another build\n")?
  let replaced = env (here) { prov_tasks.probe_of(c, task)? }?
  expect(replaced.conflict and "set LAUNCHER_FILE" in replaced.detail, f"another build without a file gave: {replaced.detail}")?
  same("the replacement", env (given) { prov_tasks.run_graph(c, [task], 1)? }?[0].state, "applied")?
  print "ok: the pinned launcher is installed from the file, and replaces another build"
  let arm = rebased(context(rig, box.root, "control-plane", "aarch64")?, c.usr, c.here, c.owner_uid, c.owner_gid)
  expect(env (given) { prov_tasks.probe_of(arm, task)? }?.conflict, "ARM must reject the x86 launcher")?
  good.write("arm launcher")?
  same("the ARM installation", env (given) { prov_tasks.run_graph(arm, [task], 1)? }?[0].state, "applied")?
  same("the ARM program", installed.read_text()?, "arm launcher")?
  expect(env (given) { prov_tasks.probe_of(c, task)? }?.conflict, "x86 must reject the ARM launcher")?
  Ok()
}

proc reserving_control_plane(rig: Rig) -> Result[Unit, Error] {
  let {box, c} = reserving_host(rig, "reserving", "small")?
  let here = path_with(box)?
  let names = env (here) { [t.name for t in prov_tasks.graph(c)?] }?
  expect("experimental-cgroup" in names and "launcher" not in names and "ctrs" not in names, f"a reserving control-plane host has {names.join(", ")}")?
  let left = env (here) { prov_tasks.left_out(c)? }?
  same_list("what a host without the private launcher skips", [line.name for line in left], ["launcher"])?
  contains("the skipped launcher", left[0].detail, "set LAUNCHER_FILE")?
  let delivered = env (merged(here, {LAUNCHER_FILE: f"{box.dir}/launcher"})) { [t.name for t in prov_tasks.graph(c)?] }?
  expect("launcher" in delivered, f"a host with LAUNCHER_FILE has {delivered.join(", ")}")?
  let unreserved = reserving_host(rig, "unreserved", "large")?
  let plain = env (path_with(unreserved.box)?) { [t.name for t in prov_tasks.graph(unreserved.c)?] }?
  expect("experimental-cgroup" not in plain and "launcher" not in plain, f"a control-plane host without a reserve has {plain.join(", ")}")?
  expect(env (path_with(unreserved.box)?) { prov_tasks.left_out(unreserved.c)? }?.is_empty(), "a host without a reserve skips a launcher")?

  let task = dag.task("experimental-cgroup", [], "experimental-cgroup", [])
  let conf = fp"{box.root}/etc/conf.d/experimental-cgroup"
  same("the first run", env (here) { prov_tasks.run_graph(c, [task], 1)? }?[0].state, "applied")?
  let want = "experimental_owner=\"josh\"\nexperimental_memory_reserved=\"448M\"\n"
  same("the reserve", conf.read_text()?, want)?
  same("the rerun", env (here) { prov_tasks.run_graph(c, [task], 1)? }?[0].state, "current")?
  conf.write(want.replace("448M", with: "256M"))?
  let log = fp"{box.dir}/rc-service.log"
  log.remove()?
  same("a changed reserve", env (here) { prov_tasks.run_graph(c, [task], 1)? }?[0].state, "applied")?
  same("the new reserve", conf.read_text()?, want)?
  expect("experimental-cgroup restart" in log.read_text()?, "a changed reserve must reach the live tree")?
  print "ok: a control-plane host has a tree only when the registry reserves its memory, and skips a launcher that nobody delivered"
  Ok()
}

proc ctrs_protection(rig: Rig) -> Result[Unit, Error] {
  let source = fp"{rig.here}/services/ctrs".read_text()?
  expect("oom_score_adj" not in source, "the engine must keep the default oom_score_adj: containers inherit it")?
  let protections = [["memory.low", "4G"], ["cpu.weight", "1000"]]

  let late = sand(rig, "ctrs-late")?
  fp"{late.root}/openrc.ctrs".mkdir(parents: true)?
  let late_conf: Map[Str] = {SERVICE_NAME: "ctrs", CTRS_CGROUP_ROOT: late.root, CTRS_PROTECT_WAIT: "10", LATE_DIR: f"{late.root}/openrc.ctrs/ctrs"}
  let waited = openrc_run(rig, late, "ctrs", late_conf, "start_post")?
  expect(waited.code == 0, f"start_post exited {waited.code}: {waited.stderr}")?
  for cgroup in ["openrc.ctrs", "openrc.ctrs/ctrs"] {
    for pair in protections { same(f"{cgroup}/{pair[0]}", cgroup_text(late.root, f"{cgroup}/{pair[0]}")?.trim(), pair[1])? }
  }
  print "ok: the container cgroup the agent creates after the start is protected once it appears"

  let never = sand(rig, "ctrs-never")?
  fp"{never.root}/openrc.ctrs".mkdir(parents: true)?
  let never_conf: Map[Str] = {SERVICE_NAME: "ctrs", CTRS_CGROUP_ROOT: never.root, CTRS_PROTECT_WAIT: "1"}
  let gave_up = openrc_run(rig, never, "ctrs", never_conf, "start_post")?
  expect(gave_up.code == 0, "start_post must not fail the engine's start")?
  contains("the warning", gave_up.stderr, "only the service cgroup is protected")?
  for pair in protections { same(f"openrc.ctrs/{pair[0]}", cgroup_text(never.root, f"openrc.ctrs/{pair[0]}")?.trim(), pair[1])? }
  expect(!fp"{never.root}/ctrs".exists()? and !fp"{never.root}/openrc.ctrs/ctrs".exists()?, "start_post must not create the container cgroups")?
  print "ok: without container cgroups the service cgroup is protected and the start goes on"

  let bare = sand(rig, "ctrs-unprotected")?
  let skipped = openrc_run(rig, bare, "ctrs", {SERVICE_NAME: "ctrs", CTRS_CGROUP_ROOT: bare.root, CTRS_PROTECT_WAIT: "0"}, "start_post")?
  expect(skipped.code == 0, f"a host without the cgroups must still start the engine: {skipped.stderr}")?
  expect(!fp"{bare.root}/openrc.ctrs".exists()?, "start_post must not create the service cgroup")?
  print "ok: a host without the cgroups starts the engine unprotected"
  Ok()
}

proc merged(first: Map[Str], second: Map[Str]) -> Map[Str] {
  var found = first
  for key in second.keys() { found[key] = second.get(key) ?? "" }
  found
}

proc user_default(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "user-default")?
  put(box, "/etc/os-release", "ID=alpine\n")?
  put(box, "/etc/apk/repositories", f"{EDGE}/main\n{EDGE}/community\n")?
  put(box, "/proc/mounts", "/dev/root / xfs rw 0 0\n")?
  put(box, "/etc/shadow", "josh:$fixture:\n")?
  put(box, "/etc/passwd", "")?
  fp"{box.dir}/usr/tools/sync".mkdir(parents: true)?
  fp"{box.dir}/usr/sync".touch()?
  fp"{box.dir}/usr/tools/sync/sync.xsh".touch()?
  fake(box, "apk", "case \"$1\" in --print-arch) echo x86_64 ;; *) exit 1 ;; esac\n")?
  fake(box, "git", "case \"$*\" in *rev-parse*) echo false ;; *get-url*) echo https://github.com/joshuarli/usr ;; esac\n")?
  let host = host_for(rig, box, "user-default")?
  for command in ["apply", "verify", "plan"] {
    let stopped = env (merged(path_with(box)?, {USER_NAME: ""})) { prov_cli.entry([command, "server"], host)? }?
    expect(stopped.code == 1, f"{command} must stop at the missing user: {stopped.message}")?
    contains(f"{command} with an empty USER_NAME", stopped.message, "user josh does not exist")?
  }
  print "ok: an empty user name resolves the default user"
  let named = env (merged(path_with(box)?, {USER_NAME: "ada"})) { prov_cli.entry(["apply", "server"], host)? }?
  contains("a set USER_NAME", named.message, "user ada does not exist")?
  print "ok: a set user name is kept"
  Ok()
}

const KEY = "tskey-auth-kSECRET123-0123456789abcdef"

proc auth_key_handling(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "authkey")?
  let c = context(rig, box.root, "server", "x86_64")?
  fake(box, "su", r"""printf 'user|%s|%s\n' "${TS_AUTHKEY-unset}" "${USER_NAME-unset}"
""")?
  fake(box, "show", r"""printf 'run|%s|%s\n' "${TS_AUTHKEY-unset}" "${USER_NAME-unset}"
""")?
  let outputs = env (merged(path_with(box)?, {TS_AUTHKEY: KEY})) {
    [prov_sys.as_user_capture(c, "true")?.stdout, prov_sys.capture(c, ["show"])?.stdout,
     prov_sys.checked_with(c, ["show"], {USER_NAME: "josh"})?.stdout]
  }?
  same("a user command", outputs[0], "user|unset|unset\n")?
  same("a plain command", outputs[1], "run|unset|unset\n")?
  same("a command with extra variables", outputs[2], "run|unset|josh\n")?
  let attached = env (merged(path_with(box)?, {TS_AUTHKEY: KEY})) {
    prov_sys.interactive(c, ["sh", "-c", r"""test -z "${TS_AUTHKEY+set}" """])?
  }?
  expect(attached, "an interactive child inherited the key")?
  print "ok: children do not inherit the key"

  let ts = sand(rig, "ts")?
  let keyed = prov_sys.Context(mode: c.mode, user: c.user, arch: c.arch, cpu: c.cpu, authkey: KEY, root: ts.root, usr: c.usr, here: c.here,
                               owner_uid: c.owner_uid, owner_gid: c.owner_gid, pause: 0ms, skipped: [])
  let calls = fp"{ts.dir}/calls"
  let seen = fp"{ts.dir}/seen"
  fake(ts, "rc-update", "if [ \"$1\" = show ]; then echo tailscale; fi\nexit 0\n")?
  fake(ts, "rc-service", "exit 0\n")?
  fake(ts, "tailscale", f"echo \"$*\" >> '{calls}'\nif [ \"$1 $2\" = 'status --json' ]; then echo '{{\"BackendState\": \"NeedsLogin\"}}'; fi\nfor a in \"$@\"; do\n  case \"$a\" in\n    --auth-key=file:*)\n      f=${{a#--auth-key=file:}}\n      printf '%s\\n' \"$f\" > '{seen}.path'\n      cat \"$f\" > '{seen}.key'\n      ls -l \"$f\" | cut -c1-10 > '{seen}.mode'\n      ;;\n  esac\ndone\nexit 0\n")?
  let sock = fp"{ts.root}/run/tailscale/tailscaled.sock"
  sock.parent().mkdir(parents: true)?
  let agent = spawn run ssh-agent -D -a $sock > /dev/null 2> /dev/null?
  var listening = false
  for _ in range(50) {
    if fs.stat(sock, follow_symlinks: true) is Ok(_) {
      listening = true
      break
    }
    time.sleep(100ms)?
  }
  if !listening {
    process.kill_group(agent.pid, "TERM")?
    let _ = wait agent?
    return Err(TestError.Failed("the fixture socket did not appear"))
  }
  let applied = env (path_with(ts)?) { prov_tasks.apply_of(keyed, dag.task("tailscale", [], "tailscale", [])) }
  process.kill_group(agent.pid, "TERM")?
  let _ = wait agent?
  let _ = applied?
  let argvs = lines_of(calls.display())?
  let ups = [line for line in argvs if line.starts_with("up ")]
  expect(ups.len() == 1, f"expected one tailscale up, saw {ups.len()}")?
  expect(KEY not in argvs.join("\n"), "the key reached an argument vector")?
  same("the key file contents", fp"{seen}.key".read_text()?.trim(), KEY)?
  same("the key file mode", fp"{seen}.mode".read_text()?.trim(), "-rw-------")?
  expect(!(Path(fp"{seen}.path".read_text()?.trim()).exists() ?? false), "the key file outlived the command")?
  print "ok: tailscale up reads the key from a private file, not argv"

  let logged_out = env (path_with(ts)?) { prov_tasks.tailscale_reminder(keyed)? }?
  same("the reminder of a logged-out node", logged_out, "Tailscale is logged out. Run: doas tailscale up --ssh")?
  fake(ts, "tailscale", "echo '{\"BackendState\": \"Running\"}'\n")?
  let online = env (path_with(ts)?) { prov_tasks.tailscale_reminder(keyed)? }?
  same("the reminder of a node that is online", online, "")?
  print "ok: a run ends with the command that logs in to tailscale until the node is"
  Ok()
}

const GOLDEN_SERVER = ["apk-index", "doas", "github-key", "install-mode", "packages", "sudo-shim", "dotfiles", "cpu-policy", "rustup", "experimental-cgroup", "clang-config", "mold-link", "kernel-modules", "boot-config", "tools", "ctrs", "sysctl", "login-hook", "tailscale"]
const GOLDEN_DESKTOP = ["apk-index", "doas", "github-key", "install-mode", "packages", "sudo-shim", "dotfiles", "cpu-policy", "rustup", "experimental-cgroup", "clang-config", "mold-link", "kernel-modules", "boot-config", "desktop-packages", "tools", "ctrs", "sysctl", "udev", "dwl", "ghostty", "helium",
                        "volume", "home-session", "home-runtime", "browser", "login-hook", "lid", "bridge", "automount", "tinyland", "home-runtime-conf", "seat", "tailscale"]

proc graph_order_matches_graphlib(rig: Rig) -> Result[Unit, Error] {
  for arch in ["x86_64", "aarch64"] {
    same_list(f"the server order on {arch}", graph_names(rig, "server", arch)?, GOLDEN_SERVER)?
    let expected = [name for name in GOLDEN_DESKTOP if arch == "x86_64" or name not in ["browser", "tinyland"]]
    same_list(f"the desktop order on {arch}", graph_names(rig, "desktop", arch)?, expected)?
  }
  print "ok: the graph order is the order graphlib gave the Python provisioner"
  let control = graph_names(rig, "control-plane", "x86_64")?
  same_list("the control-plane tasks", control, ["apk-index", "doas", "install-mode", "packages", "sudo-shim", "dotfiles", "cpu-policy",
                                                 "kernel-modules", "boot-config", "login-hook", "sysctl", "tailscale"])?
  let specs = prov_sys.packages(context(rig, rig.scratch, "control-plane", "x86_64")?)?
  for name in ["openssh", "tmux", "tailscale", "git"] { expect(name in specs, f"a control-plane host lacks {name}")? }
  print "ok: a control-plane host has nothing to build or run containers with"
  Ok()
}

proc lid_suspends(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "lid")?
  let home = fp"{box.dir}/home"
  let c = {...context(rig, box.root, "desktop", "x86_64")?, user: prov_sys.Account(name: "josh", uid: 1000, gid: 1000, home: home)}
  let t = dag.task("lid", [], "lid", [])
  let level = fp"{box.dir}/default"
  let started = fp"{box.dir}/started"
  fake(box, "rc-update", f"case $1 in show) cat '{level}' 2>/dev/null ;; add) echo \"$2 | $3\" > '{level}' ;; esac\nexit 0\n")?
  fake(box, "rc-service", f"if [ \"$2\" = status ]; then [ -e '{started}' ]; exit; fi\n: > '{started}'\n")?
  env (path_with(box)?) {
    let bare = prov_tasks.probe_of(c, t)?
    expect(bare.current and bare.detail == "no lid", "a machine without a lid was given a lid handler")?

    fp"{box.root}/sys/bus/acpi/devices/PNP0C0D:00".mkdir(parents: true)?
    expect(!prov_tasks.probe_of(c, t)?.current, "a lid without zzz is current")?
    fp"{home}/.local/bin".mkdir(parents: true)?
    fp"{home}/.local/bin/zzz".write("#!/bin/sh\necho first\n", 0o711)?
    prov_tasks.apply_of(c, t)?
    let done = prov_tasks.probe_of(c, t)?
    expect(done.current, f"the lid is not current after it was applied: {done.detail}")?
    expect(started.exists()?, "acpid was not started")?
    same("the runlevel of acpid", level.read_text()?.trim(), "acpid | default")?
    let handler = fp"{box.root}/etc/acpi/LID/00000080"
    same("the mode of the handler", f"{mode_of(handler.display())?}", f"{0o755}")?

    fp"{home}/.local/bin/zzz".write("#!/bin/sh\necho second\n", 0o711)?
    expect(!prov_tasks.probe_of(c, t)?.current, "an older copy of zzz is current")?
    prov_tasks.apply_of(c, t)?
    same("the copy of zzz", fp"{box.root}/usr/local/sbin/zzz".read_text()?, "#!/bin/sh\necho second\n")?
    print "ok: a laptop suspends with a root-owned copy of the user's zzz, and a machine without a lid is left alone"

    let calls = fp"{box.dir}/calls"
    fp"{box.root}/usr/local/sbin/zzz".write(f"#!/bin/sh\necho \"$0 $*\" >> '{calls}'\n", 0o755)?
    let moved = fp"{box.dir}/lid-close"
    moved.write(handler.read_text()?.replace("/proc/acpi", with: f"{box.root}/proc/acpi").replace("/usr/local/sbin", with: f"{box.root}/usr/local/sbin"), 0o755)?
    let state = fp"{box.root}/proc/acpi/button/lid/LID/state"
    fp"{box.root}/proc/acpi/button/lid/LID".mkdir(parents: true)?
    state.write("state:      open\n")?
    same("the result with an open lid", f"{exec(box.dir, [moved.display()])?.code}", "0")?
    expect(!(calls.exists()?), "a lid that was opened again suspended the machine")?
    state.write("state:      closed\n")?
    same("the result with a closed lid", f"{exec(box.dir, [moved.display()])?.code}", "0")?
    same("what a closed lid runs", calls.read_text()?.trim(), f"{box.root}/usr/local/sbin/zzz -z")?
    print "ok: closing the lid runs zzz to suspend to memory, unless the lid is open again"
    Ok()
  }
}

proc lid_on_old_cpu(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "lid-portable")?
  let home = fp"{box.dir}/home"
  let c = {...context(rig, box.root, "desktop", "x86_64")?, user: prov_sys.Account(name: "josh", uid: 1000, gid: 1000, home: home)}
  let t = dag.task("lid", [], "lid", [])
  let calls = fp"{box.dir}/calls"
  let level = fp"{box.dir}/default"
  let program = "#!/bin/sh\necho baseline\n"
  fake(box, "rc-update", f"case $1 in show) cat '{level}' 2>/dev/null ;; add) echo \"$2 | $3\" > '{level}' ;; esac\nexit 0\n")?
  fake(box, "rc-service", "exit 0\n")?
  fake(box, "su", f"printf '%s\\n' \"$5\" >> '{calls}'\nmkdir -p '{home}/.local/bin'\nprintf '%s\\n' '{program}' > '{home}/.local/bin/zzz'\n")?
  fp"{box.root}/sys/bus/acpi/devices/PNP0C0D:00".mkdir(parents: true)?
  let old = merged(path_with(box)?, {SYNC_CPU: "portable"})
  let names = env (old) { [task.name for task in prov_tasks.graph(c)?] }?
  expect("lid" in names, "an old CPU left the lid task out")?
  env (old) {
    expect(!prov_tasks.probe_of(c, t)?.current, "a lid without zzz is current")?
    prov_tasks.apply_of(c, t)?
    let done = prov_tasks.probe_of(c, t)?
    expect(done.current, f"the lid is not current after it was applied: {done.detail}")?
  }
  expect(calls.read_text()?.trim().ends_with(" tools zzz"), "an old CPU did not install zzz through sync")?
  same("the copy of zzz", fp"{box.root}/usr/local/sbin/zzz".read_text()?.trim(), program.trim())?
  print "ok: an old CPU installs the plain x86-64 zzz release for the lid"
  Ok()
}

proc executor_matches_buildlib(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "executor")?
  let c = context(rig, box.root, "server", "x86_64")?
  let tasks = [
    fixed(box, "j", ["d"], "pending", 1, "ok", 0)?,
    fixed(box, "i", ["g"], "pending", 1, "ok", 0)?,
    fixed(box, "h", [], "pending", 1, "", 1)?,
    fixed(box, "g", [], "pending", 1, "still wrong", 1)?,
    fixed(box, "f", [], "fine", 0, "ok", 0)?,
    dag.reconciling(fixed(box, "e", ["b"], "there", 0, "ok", 0)?),
    fixed(box, "d", ["b", "c"], "pending", 1, "ok", 0)?,
    fixed(box, "c", ["a"], "foreign", 2, "ok", 0)?,
    fixed(box, "b", ["a"], "pending", 1, "ok", 0)?,
    fixed(box, "a", [], "pending", 1, "ok", 0)?,
  ]
  same_list("the order", [t.name for t in dag.order(tasks)], ["g", "h", "f", "a", "i", "c", "b", "e", "d", "j"])?
  let results = prov_tasks.run_graph(c, tasks, 1)?
  same_list("the applied order", applied_names(box)?, ["a", "b", "g", "e", "h"])?
  same_list("the results", [f"{item.name} {item.state} {item.detail}" for item in results], [
    "g failed still wrong", "h failed postcondition not satisfied", "f current fine", "a applied ok", "i blocked failed prerequisites: g",
    "c failed foreign", "b applied ok", "e applied ok", "d blocked failed prerequisites: c", "j blocked failed prerequisites: d",
  ])?
  print "ok: the executor reproduces buildlib.dag ordering, blocking, reconcile and postconditions"
  Ok()
}

proc resource_locks(rig: Rig) -> Result[Unit, Error] {
  let box = sand(rig, "resources")?
  let c = context(rig, box.root, "server", "x86_64")?
  let trace = fp"{box.dir}/trace"
  var tasks: List[dag.Task] = []
  for name in ["a", "b", "c"] {
    let probe = fp"{box.dir}/{name}.probe.sh"
    let apply = fp"{box.dir}/{name}.apply.sh"
    let verify = fp"{box.dir}/{name}.verify.sh"
    probe.write("echo pending\nexit 1\n")?
    verify.write("exit 0\n")?
    apply.write(f"echo start {name} >> '{trace}'\nsleep 0.4\necho end {name} >> '{trace}'\n")?
    let task = dag.task(name, [], "scripted", [probe.display(), apply.display(), verify.display()])
    tasks += [if name == "c" { task } else { dag.holding(task, ["apk"]) }]
  }
  let results = prov_tasks.run_graph(c, tasks, 2)?
  same_list("the outcomes", [f"{item.name} {item.state}" for item in results], ["a applied", "b applied", "c applied"])?
  let events = lines_of(trace.display())?
  var running: List[Str] = []
  for event in events {
    let parts = event.fields()
    if parts[0] == "start" and parts[1] in ["a", "b"] {
      expect([name for name in running if name in ["a", "b"]].is_empty(), f"two tasks holding apk ran together: {events.join(", ")}")?
    }
    if parts[0] == "start" { running += [parts[1]] } else { running = [name for name in running if name != parts[1]] }
  }
  expect(index_of(events, "start c") < index_of(events, "end a") and index_of(events, "start a") < index_of(events, "end c"),
         f"independent tasks did not overlap: {events.join(", ")}")?
  print "ok: tasks holding one resource never run together, others overlap"
  Ok()
}

proc graph_validation() -> Result[Unit, Error] {
  let one = dag.task("one", [], "scripted", [])
  expect(dag.validate([one, one]) is Err(_), "a duplicate name must be refused")?
  match dag.validate([dag.task("a", ["gone"], "scripted", [])]) {
    Ok(_) => { return Err(TestError.Failed("a missing prerequisite must be refused")) }
    Err(failure) => contains("the missing prerequisite", failure.message, "missing task prerequisites: gone")?
  }
  match dag.validate([dag.task("a", ["b"], "scripted", []), dag.task("b", ["a"], "scripted", [])]) {
    Ok(_) => { return Err(TestError.Failed("a cycle must be refused")) }
    Err(failure) => contains("the cycle", failure.message, "task dependency cycle")?
  }
  print "ok: duplicate names, missing prerequisites and cycles are refused"
  Ok()
}

proc with_skipped(c: prov_sys.Context, skipped: List[Str]) -> prov_sys.Context {
  prov_sys.Context(mode: c.mode, user: c.user, arch: c.arch, cpu: c.cpu, authkey: c.authkey, root: c.root, usr: c.usr, here: c.here,
                   owner_uid: c.owner_uid, owner_gid: c.owner_gid, pause: c.pause, skipped: skipped)
}

proc graph_with_skips(rig: Rig, mode: Str, skipped: List[Str]) -> Result[List[Str], Error] {
  let c = context(rig, rig.scratch, mode, "x86_64")?
  let tasks = prov_tasks.graph(with_skipped(c, skipped))?
  dag.validate(tasks)?
  Ok([t.name for t in tasks])
}

proc optional_steps(rig: Rig) -> Result[Unit, Error] {
  for mode in prov_sys.MODES {
    let base = graph_with_skips(rig, mode, [])?
    for step in prov_tasks.STEPS {
      let names = graph_with_skips(rig, mode, [step])?
      let removed = [name for name in prov_tasks.skipped_tasks([step]) if name in base]
      same_list(f"the {mode} tasks when {step} is skipped", names, [name for name in base if name not in removed])?
      if !prov_tasks.mode_has_step(mode, step) { same_list(f"the {mode} tasks when it has no {step}", names, base)? }
      let c = with_skipped(context(rig, rig.scratch, mode, "x86_64")?, [step])
      let lines = prov_tasks.left_out(c)?
      let shown = [line for line in lines if line.name == step and line.state == "skipped"]
      if prov_tasks.mode_has_step(mode, step) {
        let called = [line.name for line in lines].join(", ")
        expect(shown.len() == 1, f"{mode} skipping {step} is not reported skipped: {called}")
        contains(f"the {mode} report for {step}", shown[0].detail, "add")?
      } else {
        expect(shown.is_empty(), f"{mode} reports skipped {step}, which it never had")?
      }
    }
    let all = graph_with_skips(rig, mode, prov_tasks.STEPS)?
    var removed: List[Str] = []
    for step in prov_tasks.STEPS {
      for name in prov_tasks.skipped_tasks([step]) { if name in base and name not in removed { removed += [name] } }
    }
    same_list(f"the {mode} tasks when every step is skipped", all, [name for name in base if name not in removed])?
  }
  print "ok: every optional step removes only its tasks in each mode, and nothing changes when none is skipped"

  for mode in ["server", "desktop"] {
    let box = sand(rig, f"optional-checks-{mode}")?
    fake(box, "su", "echo ffmpeg nodejs player\n")?
    let c = context(rig, box.root, mode, "x86_64")?
    let full = env (path_with(box)?) { [check.label for check in prov_tasks.checks(c)?] }?
    let cut = env (path_with(box)?) { [check.label for check in prov_tasks.checks(with_skipped(c, ["tools"]))?] }?
    var tool_checks = ["ffmpeg reports version", "node runs"]
    if mode == "desktop" { tool_checks += ["player reports version"] }
    for label in tool_checks {
      expect(label in full, f"{mode} lacks the tool check {label}")?
      expect(label not in cut, f"{mode} skipped tools but checks {label}")?
    }
  }
  print "ok: skipping tools removes its checks in every mode that has them"

  let box = sand(rig, "optional-record")?
  let c = with_skipped(context(rig, box.root, "server", "x86_64")?, ["github", "tailscale"])
  let task = [t for t in prov_tasks.graph(c)? if t.name == "install-mode"][0]
  same("recording the skipped steps", prov_tasks.run_graph(c, [task], 1)?[0].state, "applied")?
  let recorded = fp"{box.root}/etc/home/skip"
  same("the recorded skip file", recorded.read_text()?, "tailscale\ngithub\n")?
  same("a rerun with the same steps", prov_tasks.run_graph(c, [task], 1)?[0].state, "current")?
  let open = with_skipped(context(rig, box.root, "server", "x86_64")?, [])
  same("a rerun that skips nothing", prov_tasks.run_graph(open, [task], 1)?[0].state, "applied")?
  same("the emptied skip file", recorded.read_text()?, "")?
  expect(prov_cli.skipped_summary(c) == "skipped optional steps: tailscale github; add them later by rerunning setup.sh and answering y for them",
         f"the skip report: {prov_cli.skipped_summary(c)}")?
  print "ok: the provisioner records the skipped steps and reports how to add them later"

  let rules = sand(rig, "optional-recorded")?
  put(rules, "/etc/home/skip", "tailscale\n")?
  let host = host_for(rig, rules, "optional-recorded")?
  same_list("the recorded answer as the default", prov_cli.resolve_skips(host, "server", false)?, ["tailscale"])?
  expect(env ({SETUP_SKIP: ""}) { prov_cli.resolve_skips(host, "server", false)? }? == [], "SETUP_SKIP empty must decline nothing")?
  same_list("SETUP_SKIP set", env ({SETUP_SKIP: "github"}) { prov_cli.resolve_skips(host, "server", false)? }?, ["github"])?
  let refused = env ({SETUP_SKIP: "tailscale nope"}) { prov_cli.resolve_skips(host, "server", false) }?
  match refused {
    Ok(_) => { return Err(TestError.Failed("an unknown optional step was accepted")) }
    Err(failure) => contains("an unknown optional step rejection", failure.message, "unknown optional step nope")?
  }
  let declined_c = with_skipped(context(rig, rules.root, "server", "x86_64")?, ["github", "containers", "tailscale", "tools"])
  let planned = [line.name for line in prov_cli.plan_lines(declined_c, prov_tasks.graph(declined_c)?)?]
  for name in ["github-key", "ctrs", "tailscale", "tools", "bridge"] {
    expect(name not in planned, f"plan still plans {name} when its step is skipped")?
  }
  expect("github" in [line.name for line in prov_tasks.left_out(declined_c)? if line.state == "skipped"], "plan does not report the skipped steps")?
  print "ok: plan and verify leave out the tasks of skipped steps and refuse an unknown name"
  Ok()
}

proc note(failures: List[Str], name: Str, outcome: Result[Unit, Error]) -> List[Str] {
  match outcome {
    Ok(_) => failures
    Err(failure) => {
      eprint f"FAIL {name}: {failure.message}"
      failures + [name]
    }
  }
}

proc suite(rig: Rig) -> Result[List[Str], Error] {
  fp"{rig.scratch}".mkdir(parents: true)?
  var failed: List[Str] = []
  failed = note(failed, "graph shape", graph_shape(rig))
  failed = note(failed, "old CPU graph", portable_graph(rig))
  failed = note(failed, "graph order", graph_order_matches_graphlib(rig))
  failed = note(failed, "Tinyland generations", tinyland_generations(rig))
  failed = note(failed, "failed probe", failed_probe_is_a_failed_check(rig))
  failed = note(failed, "checkout preflight", recognizes_a_checkout(rig))
  failed = note(failed, "check before change", check_before_change(rig))
  failed = note(failed, "executor", executor_matches_buildlib(rig))
  failed = note(failed, "resource locks", resource_locks(rig))
  failed = note(failed, "graph validation", graph_validation())
  failed = note(failed, "managed files", managed_files(rig))
  failed = note(failed, "sudo shim", sudo_shim_tests(rig))
  failed = note(failed, "tool launchers", tool_launchers(rig))
  failed = note(failed, "github key match", github_key_match(rig))
  failed = note(failed, "desktop checks", desktop_checks(rig))
  failed = note(failed, "udev device manager", udev_manages_devices(rig))
  failed = note(failed, "usb automount", automount_task(rig))
  failed = note(failed, "usb automount events", automount_events(rig))
  failed = note(failed, "usb automount history", automount_history(rig))
  failed = note(failed, "build version commands", build_version_commands(rig))
  failed = note(failed, "dwl interrupt", dwl_interrupt(rig))
  failed = note(failed, "edge repositories", edge_repositories())
  failed = note(failed, "root discard", root_discard(rig))
  failed = note(failed, "reflink home", reflink_home(rig))
  failed = note(failed, "xfs root only", rootfs_is_xfs_only(rig))
  failed = note(failed, "ctrs engine", ctrs_engine(rig))
  failed = note(failed, "ctrs variants", ctrs_variants(rig))
  failed = note(failed, "ctrs launcher and service", ctrs_launcher_and_service(rig))
  failed = note(failed, "experimental cgroup service", experimental_cgroup_service(rig))
  failed = note(failed, "experimental cgroup mount", experimental_cgroup_mount(rig))
  failed = note(failed, "experimental cgroup task", experimental_cgroup_task(rig))
  failed = note(failed, "mold link task", mold_link_task(rig))
  failed = note(failed, "lid", lid_suspends(rig))
  failed = note(failed, "lid on an old CPU", lid_on_old_cpu(rig))
  failed = note(failed, "launcher install", launcher_install(rig))
  failed = note(failed, "reserving control plane", reserving_control_plane(rig))
  failed = note(failed, "ctrs protection", ctrs_protection(rig))
  failed = note(failed, "optional steps", optional_steps(rig))
  failed = note(failed, "user default", user_default(rig))
  failed = note(failed, "auth key handling", auth_key_handling(rig))
  Ok(failed)
}

match suite(Rig(here: args[0], usr: args[1], scratch: args[2])) {
  Ok(failed) => {
    if failed.is_empty() {
      print "provision tests passed"
      exit 0
    }
    eprint f"provision tests failed: {failed.join(", ")}"
    exit 1
  }
  Err(failure) => {
    eprint f"provision tests could not run: {failure.message}"
    exit 1
  }
}
