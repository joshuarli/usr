##! The public launcher on disposable checkouts with fake leaf installers, offline: `sync links`, `layers`, `tools`, `plan`, `doctor`, `apply` and `bridge`, checked against the recordings under `fixtures/test_integration/`.

use xsh_prepared as xp

const MODULE = "test_integration"
const CACHE = ".local/share/buildlib/cache"
const PLAN_TARGET = "aarch64-apple-darwin"
const LINKS = "XshLinksIntegrationTests"
const TOOLS_CLASS = "XshToolsIntegrationTests"
const HOME_CLASS = "XshHomeIntegrationTests"
const REFUSE_ALL = "XshLinksIntegrationTests.test_links_refuse_all"
const CORRUPTED = "XshLinksIntegrationTests.test_a_corrupted_fixture_fails_the_replay"
const LEASE = "XshLinksIntegrationTests.test_a_world_readable_writer_lease_is_narrowed_in_place"
const PLAIN_SCRIPT = "#!/bin/sh\nexit 0\n"

type Tool = {name: Str, repository: Str, version: Str, members: List[Str]}

const BUNDLES = [
  Tool(name: "fd", repository: "laputa-systems/fd", version: "", members: ["fd"]),
  Tool(name: "gluon", repository: "laputa-systems/gluon", version: "", members: ["gluon-build", "meson", "ninja"]),
  Tool(name: "git", repository: "laputa-systems/git-build", version: "2.50.0",
       members: ["bin/git", "bin/git-shell", "bin/git-upload-archive", "bin/git-upload-pack", "bin/git-receive-pack"]),
  Tool(name: "cpython", repository: "laputa-systems/python-build", version: "3.15.1", members: ["bin/python3.15"]),
]

type Rig = {root: Path, home: Path, found: Map[Str], triple: Str, lock: Path}

pure with_var(rig: Rig, name: Str, value: Str) -> Rig {
  Rig(root: rig.root, home: rig.home, found: rig.found.set(name, value), triple: rig.triple, lock: rig.lock)
}

proc script(root: Path, relative: Str, body: Str) -> Result[Unit, Error] {
  let location = fp"{root}/{Path(relative)}"
  location.parent().mkdir(parents: true)?
  location.write(body, mode: 0o755)
}

proc git(rig: Rig, arguments: List[Str]) -> Result[Unit, Error] {
  let ran = xp.exec(["/usr/bin/git"] + arguments, rig.found, rig.root)?
  xp.expect(ran.code == 0, f"git {arguments.join(separator: " ")}: {ran.err}")
}

pure last_of(text: Str) -> Str {
  let all = text.lines()
  if all.len() == 0 { "" } else { all[all.len() - 1] }
}

pure without_last(text: Str) -> List[Str] {
  let all = text.lines()
  if all.len() == 0 { [] } else { all[0..all.len() - 1] }
}

proc report_of(ran: xp.Run) -> Result[Map[Any], Error] {
  Ok(json.decode(last_of(ran.out))?.require(Map[Any])?)
}

proc tasks_of(ran: xp.Run) -> Result[List[Any], Error] {
  Ok(report_of(ran)?.get("tasks")?.require(List[Any])?)
}

proc field(item: Any, name: Str) -> Result[Str, Error] {
  Ok(item.require(Map[Any])?.get(name)?.require(Str)?)
}

proc states_of(tasks: List[Any]) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for item in tasks { found = found.push(field(item, "state")?) }
  Ok(found)
}

proc names_of(tasks: List[Any]) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for item in tasks { found = found.push(field(item, "name")?) }
  Ok(found)
}

pure repeated(word: Str, count: Int) -> List[Str] {
  [word for _ in range(count)]
}

proc sync(rig: Rig, arguments: List[Str], status: Int = 0) -> Result[xp.Run, Error] {
  xp.verify(rig.found, rig.root)?
  let ran = xp.exec(["/bin/sh", f"{rig.root}/sync"] + arguments, rig.found, rig.root)?
  xp.expect(ran.code == status, f"sync {arguments.join(separator: " ")}: expected status {status}, got {ran.code}\n{ran.out}{ran.err}")?
  xp.lacks("sync stderr", ran.err, "python-attempted")?
  Ok(ran)
}

proc copy_into(source: Path, destination: Path) -> Result[Unit, Error] {
  destination.parent().mkdir(parents: true)?
  let _ = fs.copy_file(source, destination)?
  Ok()
}

proc copy_sources(root: Path, extra: List[Str] = []) -> Result[Unit, Error] {
  let source = fp"{xp.repository()?}/tools/sync"
  for item in fs.children(source)? {
    if item.kind == "file" and item.name.ends_with(".xsh") and !item.name.starts_with("test_") { copy_into(item.path, fp"{root}/tools/sync/{item.name}")? }
  }
  for name in extra { copy_into(fp"{source}/{name}", fp"{root}/tools/sync/{name}")? }
  Ok()
}

proc checkout(c: xp.Case) -> Result[Rig, Error] {
  let root = c.root
  for relative in ["tools/sync", "dotfiles/base", "dotfiles/linux", "bin", "home", "host-root", "bootstrap"] { fp"{root}/{relative}".mkdir(parents: true)? }
  let repository = xp.repository()?
  let switches = json.read(fp"{repository}/harnesses.json")?.require(Map[Any])?
  fp"{root}/harnesses.json".write(json.encode({name: true for name in switches.keys()})?)?
  copy_into(fp"{repository}/sync", fp"{root}/sync")?
  script(root, "bootstrap/buildlib-run", "#!/bin/sh\necho python-attempted >&2\nexit 99\n")?
  script(root, "bin/uname", "#!/bin/sh\nprintf \"Linux\\n\"\n")?
  let runtime = xp.runtime()?
  let home = fp"{root}/home"
  let found = xp.environment(root, {DL_PROFILE: "server", TARGET: home.display(), SYNC_HOST_ROOT: f"{root}/host-root"}, search: [fp"{root}/bin"])?
  Ok(Rig(root: root, home: home, found: found.set("SYNC_FD_XSH", runtime.exe).set("SYNC_FD_XSH_ENTRY", f"{runtime.library}/install.xsh"),
         triple: "", lock: fp"{root}/tools.lock.json"))
}

pure splitlines(text: Str) -> List[Str] {
  text.lines()
}

proc home_state(rig: Rig) -> Result[Map[Str], Error] {
  xp.tree(rig.home, rig.root, [], xp.sorted_ownership)
}

pure octal_value(text: Str) -> Int {
  var total = 0
  for index in range(text.byte_len()) { total = total * 8 + ((text.byte_at(index) ?? 48) - 48) }
  total
}

proc links_rig(c: xp.Case) -> Result[Rig, Error] {
  let rig = checkout(c)?
  copy_sources(rig.root)?
  script(rig.root, "bin/uname", "#!/bin/sh\ncase \"$1\" in -m) echo x86_64 ;; *) echo Linux ;; esac\n")?
  let layers: List[List[Str]] = [["base/.bashrc", "bash"], ["base/.config/mpv/mpv.conf", "mpv"], ["base/agent/.sym-dir", ""],
                                 ["base/agent/keep", "keep"], ["base/.codex/AGENTS.md", "agents"], ["linux/.profile", "profile"]]
  for layer in layers {
    let location = fp"{rig.root}/dotfiles/{Path(layer[0])}"
    location.parent().mkdir(parents: true)?
    location.write(layer[1])?
  }
  fp"{rig.root}/dotfiles/base/.claude".mkdir()?
  fp"{rig.root}/dotfiles/base/.claude/AGENTS.md".symlink(to: Path("../.codex/AGENTS.md"))?
  git(rig, ["init", "-q", rig.root.display()])?
  git(rig, ["-C", rig.root.display(), "add", "dotfiles"])?
  Ok(rig)
}

proc lease_of(rig: Rig) -> Path {
  fp"{rig.home}/.local/state/sync/dl-owned.lock"
}

proc links_report_and_state(c: xp.Case) -> Result[Unit, Error] {
  let rig = links_rig(c)?
  let first = sync(rig, ["links", "--json"])?
  let report = json.decode(xp.host_text(first.out)?)?
  let progress = xp.host_text(first.err)?.lines()
  let observed: List[Any] = [progress, report, home_state(rig)?]
  xp.check(c.fixture, observed)?
  let lease = fs.stat(lease_of(rig))?
  let repeat = tasks_of(sync(rig, ["links", "--json"])?)?
  xp.same_json("repeat", [[field(item, "name")?, field(item, "state")?] for item in repeat], [["links", "current"]])?
  let repeated = fs.stat(lease_of(rig))?
  xp.expect(repeated.ino == lease.ino and repeated.mtime_ns == lease.mtime_ns, "the repeat rewrote the writer lease")?
  xp.check(c.fixture, xp.host_text(sync(rig, ["links", "--show-all"])?.out)?)
}

proc a_world_readable_writer_lease_is_narrowed_in_place(c: xp.Case) -> Result[Unit, Error] {
  let rig = links_rig(c)?
  let lease = lease_of(rig)
  lease.parent().mkdir(parents: true)?
  lease.write("")?
  let widened = xp.exec(["/bin/chmod", "644", lease.display()], rig.found, rig.root)?
  xp.expect(widened.code == 0, f"chmod 644 {lease}: {widened.err}")?
  let before = fs.stat(lease)?
  let _ = sync(rig, ["links"])?
  let after = fs.stat(lease)?
  xp.same_int("lease mode", after.mode.bit_and(4095), 0o600)?
  xp.same_int("lease inode", after.ino, before.ino)
}

proc links_converge_before_and_after_source_removal(c: xp.Case) -> Result[Unit, Error] {
  let rig = links_rig(c)?
  let _ = sync(rig, ["links"])?
  let produced = home_state(rig)?
  let repeat = tasks_of(sync(rig, ["links", "--json"])?)?
  xp.same("state", field(repeat[0], "state")?, "current")?
  xp.same_json("state tree", home_state(rig)?, produced)?
  xp.check(c.fixture, produced)?
  fp"{rig.root}/dotfiles/base/.bashrc".unlink()?
  let _ = sync(rig, ["links"])?
  let removed = tasks_of(sync(rig, ["links", "--json"])?)?
  xp.same("state after removal", field(removed[0], "state")?, "current")?
  xp.expect(".bashrc" not in home_state(rig)?, ".bashrc survived the source removal")?
  xp.check(c.fixture, home_state(rig)?)
}

# Journals a link at `.bashrc` as a killed run leaves it: `staged` keeps the staged link, otherwise the destination already is that link.
proc journal_link(rig: Rig, staged: Bool) -> Result[Path, Error] {
  let dest = fp"{rig.home}/.bashrc"
  let text = dest.readlink()?
  let stage = ".sync-link-" + repeated("0", 32).join("")
  let link = if staged { fp"{rig.home}/{stage}" } else { dest }
  if staged { link.symlink(to: text)? }
  let meta = fs.stat(link, follow_symlinks: false)?
  let folder = fp"{rig.home}/.local/state/sync/dl-owned.pending-links"
  folder.mkdir()?
  let journal = fp"{folder}/{hash.sha256(bytes.from_text(dest.display())).hex()}.json"
  journal.write(json.encode({path: dest.display(), target: rig.home.display(), stage: stage, text: text.display(), device: meta.dev, inode: meta.ino})? + "\n",
                mode: 0o600)?
  Ok(journal)
}

proc links_replan_what_an_interrupted_run_was_changing(c: xp.Case) -> Result[Unit, Error] {
  let rig = links_rig(c)?
  let _ = sync(rig, ["links"])?
  let journal = journal_link(rig, true)?
  fp"{rig.root}/dotfiles/base/.bashrc".rename(to: fp"{rig.root}/dotfiles/linux/.bashrc")?
  git(rig, ["-C", rig.root.display(), "add", "dotfiles"])?
  let _ = sync(rig, ["links"])?
  xp.expect(!xp.has_entry(journal), "the journal was not removed")?
  xp.same("link", fp"{rig.home}/.bashrc".resolve()?.display(), f"{rig.root}/dotfiles/linux/.bashrc")
}

proc uninstall_refuses_an_unfinished_link(c: xp.Case) -> Result[Unit, Error] {
  let rig = links_rig(c)?
  let _ = sync(rig, ["links"])?
  let dest = fp"{rig.home}/.bashrc"
  let journal = journal_link(rig, false)?
  let owned = fp"{rig.home}/.local/state/sync/dl-owned"
  owned.write([line + "\n" for line in owned.read_text()?.lines() if line != f"F\t{dest}"].join(""))?
  xp.has("the refusal", sync(rig, ["uninstall"], status: 1)?.err, f"an interrupted run left links unfinished: {dest}; run `sh sync links` first")?
  xp.expect(xp.has_entry(dest) and xp.has_entry(owned), "the refused uninstall removed something")?
  let _ = sync(rig, ["links"])?
  let _ = sync(rig, ["uninstall"])?
  xp.expect(!xp.has_entry(dest) and !xp.has_entry(journal), "the finished link survived uninstall")
}

proc a_killed_runs_copy_of_the_claude_settings_is_removed(c: xp.Case) -> Result[Unit, Error] {
  let rig = links_rig(c)?
  let _ = sync(rig, ["links"])?
  let settings = fp"{rig.home}/.claude.json"
  settings.write("{\"mcpServers\": {\"mine\": {\"command\": \"x\"}, \"agent-mail\": {\"type\": \"stdio\", \"command\": \"agent-mail\", \"args\": [\"mcp\"]}}}\n", mode: 0o600)?
  let copy = fp"{rig.home}/..claude.json.aB3dE6.tmp"
  copy.write(settings.read_text()?, mode: 0o600)?
  let mine = fp"{rig.home}/..claude.json.original"
  mine.write("mine")?
  let _ = sync(rig, ["uninstall"])?
  let after = settings.read_text()?
  xp.has("the user's server", after, "mine")?
  xp.lacks("sync's server", after, "agent-mail")?
  xp.expect(!xp.has_entry(copy), "a killed run's copy of the settings was left")?
  xp.same("a user's own copy", mine.read_text()?, "mine")
}

proc conflict_and_tolerance(c: xp.Case) -> Result[Unit, Error] {
  let rig = links_rig(c)?
  fp"{rig.home}/.bashrc".write("custom")?
  xp.check(c.fixture, xp.host_text(sync(rig, ["links"], status: 1)?.out)?)?
  let tolerant = with_var(rig, "SYNC_TOLERATE", "links")
  xp.check(c.fixture, xp.host_text(sync(tolerant, ["links"])?.out)?)?
  xp.same("custom file", fp"{rig.home}/.bashrc".read_text()?, "custom")
}

proc links_create_parent_directories_with_private_write_access(c: xp.Case) -> Result[Unit, Error] {
  let rig = links_rig(c)?
  let _ = sync(rig, ["links"])?
  var directories: Map[Str] = {}
  for pair in home_state(rig)? {
    if pair.value.starts_with("dir ") { directories = directories.set(pair.key, pair.value) }
  }
  xp.check(c.fixture, directories)?
  xp.expect(directories.len() > 0, "no directory was listed")?
  var writable: List[Str] = []
  for pair in directories {
    if octal_value(pair.value.split(" ")[1]).bit_and(0o022) != 0 { writable = writable.push(pair.key) }
  }
  xp.same_json("group or world writable", writable, [])
}

proc layers_reject_duplicate_owners(c: xp.Case) -> Result[Unit, Error] {
  let rig = links_rig(c)?
  let _ = sync(rig, ["layers"])?
  fp"{rig.root}/dotfiles/linux/.bashrc".write("duplicate")?
  git(rig, ["-C", rig.root.display(), "add", "dotfiles"])?
  let detail = last_of(sync(rig, ["layers"], status: 1)?.err)
  xp.check(c.fixture, detail)?
  xp.same("detail", detail, "sync: duplicate link owner: .bashrc")
}

proc refuse_all(c: xp.Case, fixture: xp.Fixture) -> Result[Unit, Error] {
  let rig = links_rig(c)?
  let refusal = sync(rig, ["links", "--all"], status: 1)?
  xp.check(fixture, last_of(refusal.err))?
  xp.has("refusal", refusal.err, "links --all: --all selects all machines")
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  let recorded = json.read(fp"{xp.fixtures()?}/{MODULE}/{REFUSE_ALL}.json")?.require(List[Any])?
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  let document: List[Any] = [recorded[0].require(Str)? + " changed"]
  fp"{directory}/{REFUSE_ALL}.json".write(json.encode(document)?)?
  let fixture = xp.open_fixture(MODULE, REFUSE_ALL, c.root, fp"{c.scratch}/corrupted-observed", directory)?
  match refuse_all(c, fixture) {
    Ok(_) => xp.fail("the corrupted recording replayed")
    Err(failure) => xp.has("corrupted", failure.message, "observation 1")
  }
}

pure digest_of(text: Str) -> Str {
  hash.sha256(bytes.from_text(text)).hex()
}

pure asset_name(tool: Tool, triple: Str) -> Str {
  if tool.version != "" { f"{tool.name}-{tool.version}-{triple}.tar.xz" } else { f"{tool.name}-{triple}.tar.xz" }
}

proc triple_of() -> Result[Str, Error] {
  let host = system.uname()?
  let machine = if host.machine == "arm64" { "aarch64" } else { host.machine }
  Ok(if host.sysname == "Darwin" { f"{machine}-apple-darwin" } else { f"{machine}-unknown-linux-musl" })
}

proc lock_document(triple: Str, plan_target: Bool) -> Result[Str, Error] {
  var entries: Map[Any] = {}
  for tool in BUNDLES {
    var assets: Map[Any] = {}
    assets = assets.set(triple, {name: asset_name(tool, triple), size: 1, sha256: digest_of(tool.name)})
    if plan_target and triple != PLAN_TARGET {
      assets = assets.set(PLAN_TARGET, {name: asset_name(tool, triple).replace(triple, with: PLAN_TARGET), size: 1, sha256: digest_of(tool.name)})
    }
    entries = entries.set(tool.name, {repository: tool.repository, tag: "release-test", product: tool.name, version: tool.version, assets: assets})
  }
  json.encode({schema: 1, tools: entries})
}

proc seed(rig: Rig) -> Result[Unit, Error] {
  for tool in BUNDLES {
    for member in tool.members { script(rig.home, f"{CACHE}/{tool.name}/{digest_of(tool.name)}/{member}", "#!/bin/sh\nexit 0\n")? }
  }
  fp"{rig.home}/{CACHE}/cpython/{digest_of("cpython")}/bin/python3".symlink(to: Path("python3.15"))
}

proc reset_home(rig: Rig) -> Result[Unit, Error] {
  rig.home.remove()?
  rig.home.mkdir()?
  seed(rig)
}

proc tools_rig(c: xp.Case, plan_target: Bool = false) -> Result[Rig, Error] {
  let base = checkout(c)?
  copy_sources(base.root, ["usr-hook.pin.json", "omp.pin.json", "omp-release-key.pem", "omp-config.yml", "omp-launch.sh"])?
  fp"{base.root}/bin/uname".remove()?
  let triple = triple_of()?
  let lock = base.lock
  lock.write(lock_document(triple, plan_target)?)?
  for name in ["launchctl", "codesign", "xattr"] { script(base.root, f"bin/{name}", PLAIN_SCRIPT)? }
  let rig = Rig(root: base.root, home: base.home, triple: triple, lock: lock,
                found: base.found.set("USR_BUILDLIB_LOCK", lock.display()).set("SYNC_JOBS", "4"))
  seed(rig)?
  Ok(rig)
}

proc report(rig: Rig, tools: List[Str], status: Int = 0) -> Result[List[Any], Error] {
  tasks_of(sync(rig, ["tools"] + tools + ["--json"], status: status)?)
}

proc tool_tree(rig: Rig) -> Result[Map[Str], Error] {
  xp.tree(rig.home, rig.root, [CACHE], xp.sorted_ownership)
}

proc locked_layouts(c: xp.Case) -> Result[Unit, Error] {
  let rig = tools_rig(c)?
  let tools = ["python3", "git", "gluon", "fd"]
  let tasks = report(rig, tools)?
  let state = tool_tree(rig)?
  let observed: List[Any] = [tasks, state]
  xp.check(c.fixture, observed)?
  xp.same_json("applied", states_of(tasks)?, repeated("applied", 4))?
  let repeat = report(rig, tools)?
  xp.same_json("current", states_of(repeat)?, repeated("current", 4))?
  xp.same_json("details", [[field(item, "name")?, field(item, "detail")?] for item in repeat], [[field(item, "name")?, field(item, "detail")?] for item in tasks])?
  xp.same_json("tree", tool_tree(rig)?, state)
}

proc upgrade_locked(rig: Rig, generation: Int, tools: List[Str]) -> Result[List[Str], Error] {
  var document = json.read(rig.lock)?.require(Map[Any])?
  var digests: List[Str] = []
  let stamp = (1700000000 + generation * 1000) * 1000000000
  for tool in tools {
    let digest = digest_of(f"{tool}{generation}")
    document = deep_set(document, ["tools", tool, "assets", rig.triple, "sha256"], digest)?
    let payload = fp"{rig.home}/{CACHE}/{tool}/{digest}"
    for bundle in BUNDLES {
      if bundle.name == tool {
        for member in bundle.members { script(payload, member, PLAIN_SCRIPT)? }
      }
    }
    if tool == "cpython" { fp"{payload}/bin/python3".symlink(to: Path("python3.15"))? }
    fs.set_times(payload, atime_ns: stamp, mtime_ns: stamp)?
    digests = digests.push(digest)
  }
  rig.lock.write(json.encode(document)?)?
  Ok(digests)
}

proc deep_set(node: Map[Any], keys: List[Str], value: Any) -> Result[Map[Any], Error] {
  let head = keys[0]
  if keys.len() == 1 { return Ok(node.set(head, value)) }
  Ok(node.set(head, deep_set(node.get(head)?.require(Map[Any])?, keys[1..keys.len()], value)?))
}

proc deep_remove(node: Map[Any], keys: List[Str]) -> Result[Map[Any], Error] {
  let head = keys[0]
  if keys.len() == 1 { return Ok(node.remove(head)) }
  Ok(node.set(head, deep_remove(node.get(head)?.require(Map[Any])?, keys[1..keys.len()])?))
}

proc locked_payloads_keep_the_current_tree_and_one_previous(c: xp.Case) -> Result[Unit, Error] {
  let rig = tools_rig(c)?
  let tools = ["git", "python3"]
  let locks = ["git", "cpython"]
  let cache = fp"{rig.home}/{CACHE}"
  let stage = fp"{cache}/git/.tmp1234"
  stage.mkdir(parents: true)?
  let first = 1700000000 * 1000000000
  var generations: Map[List[Str]] = {git: [digest_of("git")], python3: [digest_of("cpython")]}
  fs.set_times(fp"{cache}/git/{generations.get("git")?[0]}", atime_ns: first, mtime_ns: first)?
  fs.set_times(fp"{cache}/cpython/{generations.get("python3")?[0]}", atime_ns: first, mtime_ns: first)?
  let _ = report(rig, tools)?
  for generation in [2, 3] {
    let digests = upgrade_locked(rig, generation, locks)?
    generations = generations.set("git", generations.get("git")? + [digests[0]]).set("python3", generations.get("python3")? + [digests[1]])
    let _ = report(rig, tools)?
  }
  for index in range(2) {
    let kept = [name for name in names_in(fp"{cache}/{locks[index]}")? if !name.starts_with(".")]
    xp.same_json(f"kept {tools[index]}", kept, generations.get(tools[index])?[1..3] |> sort() |> collect())?
  }
  xp.expect(xp.has_dir(stage), "the staging directory was removed")?
  let owned = fp"{rig.home}/.local/state/sync/dl-owned".read_text()?
  for index in range(2) {
    let ledger = generations.get(tools[index])?
    xp.lacks("owned", owned, f"{cache}/{locks[index]}/{ledger[0]}")?
    xp.has("owned", owned, f"{cache}/{locks[index]}/{ledger[2]}")?
  }
  Ok()
}

proc names_in(directory: Path) -> Result[List[Str], Error] {
  Ok([entry.name for entry in fs.children(directory)? |> collect()] |> sort() |> collect())
}

proc a_killed_run_leaves_no_claims_lease_behind(c: xp.Case) -> Result[Unit, Error] {
  let rig = tools_rig(c)?
  let state = fp"{rig.home}/.local/state/sync"
  state.mkdir(parents: true)?
  fp"{state}/dl-owned.999999.claims".write("")?
  fp"{state}/dl-owned.notes".write("kept")?
  let _ = report(rig, ["fd"])?
  xp.same_json("state", names_in(state)?, ["dl-owned", "dl-owned.lock", "dl-owned.notes", "dl-owned.verified.json"])
}

proc retired_git_layout_and_legacy_releases(c: xp.Case) -> Result[Unit, Error] {
  let rig = tools_rig(c)?
  let home = rig.home
  fp"{home}/.local/share/git/releases/old".mkdir(parents: true)?
  fp"{home}/.local/bin".mkdir(parents: true)?
  fp"{home}/.local/bin/git-sh-setup".symlink(to: fp"{home}/.local/share/git/current/git-sh-setup")?
  let exclude = fp"{home}/.local/share/git-core/templates/info/exclude"
  exclude.parent().mkdir(parents: true)?
  exclude.write("# git ls-files --others --exclude-from=.git/info/exclude\n# Lines that start with '#' are comments.\n")?
  let owned = fp"{home}/.local/state/sync/dl-owned"
  owned.parent().mkdir(parents: true)?
  owned.write(f"D\t{home}/.local/share/git/releases\nF\t{home}/.bashrc\n")?
  let observed: List[Any] = [report(rig, ["git"])?, tool_tree(rig)?]
  xp.check(c.fixture, observed)?
  xp.expect(!xp.has_entry(fp"{home}/.local/share/git/releases"), "the retired releases directory is still there")?
  xp.expect(xp.kind_at(fp"{home}/.local/bin/git-sh-setup") != "symlink", "the retired git-sh-setup link is still there")?
  xp.expect(!xp.has_entry(fp"{home}/.local/share/git-core"), "the retired templates are still there")?
  let lines = owned.read_lines()?
  xp.expect(f"F\t{home}/.bashrc" in lines, "the unrelated claim was dropped")?
  xp.expect(f"D\t{home}/.local/share/git/releases" not in lines, "the retired claim is still recorded")
}

proc pin_usr_hook(rig: Rig, seed_text: Str = "usr-hook") -> Result[Rig, Error] {
  let digest = digest_of(seed_text)
  let pin = fp"{rig.root}/usr-hook.pin.json"
  let tag = "usr-hook-release-" + repeated("a", 40).join(separator: "")
  pin.write(json.encode({schema: 1, repository: "joshuarli/usr", tag: tag, assets: {[rig.triple]: {name: f"usr-hook-{rig.triple}.tar.xz", size: 1, sha256: digest}}})?)?
  script(rig.home, f"{CACHE}/usr-hook/{digest}/usr-hook", "#!/bin/sh\nprintf 'usr-hook 0.1.0\\n'\n")?
  fp"{rig.home}/{CACHE}/usr-hook/{digest}/THIRD-PARTY-NOTICES.txt".write("notices\n")?
  Ok(with_var(rig, "USR_HOOK_PIN", pin.display()))
}

pure payload_of(rig: Rig, seed_text: Str) -> Path {
  fp"{rig.home}/{CACHE}/usr-hook/{digest_of(seed_text)}"
}

proc usr_hook_install_and_retirement(c: xp.Case) -> Result[Unit, Error] {
  var rig = tools_rig(c)?
  rig = pin_usr_hook(rig, "one")?
  let tampered = payload_of(rig, "one")
  let installed = report(rig, ["usr-hook"])?
  let state = tool_tree(rig)?
  fp"{rig.home}/.local/state/dl/usr-hook".unlink()?
  let repeat = report(rig, ["usr-hook"])?
  let restored = tool_tree(rig)?
  rig = pin_usr_hook(rig, "two")?
  let claimed = payload_of(rig, "two")
  let _ = report(rig, ["usr-hook"])?
  rig = pin_usr_hook(rig, "three")?
  let active = payload_of(rig, "three")
  let _ = report(rig, ["usr-hook"])?
  rig = pin_usr_hook(rig, "stray")?
  let stray = payload_of(rig, "stray")
  fp"{tampered}/THIRD-PARTY-NOTICES.txt".write("changed\n")?
  rig = with_var(rig, "USR_HOOK_PIN", f"{rig.root}/absent.pin.json")
  let retired = report(rig, ["usr-hook"])?
  let kept = [xp.has_entry(item) for item in [tampered, claimed, active, stray]]
  let after = tool_tree(rig)?
  let observed: List[Any] = [installed, state, repeat, restored, retired, after, kept]
  xp.check(c.fixture, observed)?
  xp.same_json("states", states_of(installed + repeat + retired)?, repeated("applied", 3))?
  xp.expect(regex.compile("^usr-hook [0-9a-f]{12} is current$")?.matches(field(repeat[0], "detail")?), "the repeat detail is not the current line")?
  xp.same_json("restored", restored, state)?
  xp.expect(state.get(".local/bin/usr-hook")?.ends_with("/usr-hook"), "the launcher does not name usr-hook")?
  xp.expect(".local/bin/usr-hook" not in after, "the launcher survived retirement")?
  xp.expect(".local/state/dl/usr-hook" not in after, "the state record survived retirement")?
  xp.same_json("kept", kept, [true, false, false, true])
}

proc usr_hook_retirement_keeps_an_unexpected_payload(c: xp.Case) -> Result[Unit, Error] {
  var rig = tools_rig(c)?
  rig = pin_usr_hook(rig)?
  let payload = payload_of(rig, "usr-hook")
  fp"{payload}/extra".write("unexpected\n")?
  let state = fp"{rig.home}/.local/state/dl/usr-hook"
  state.parent().mkdir(parents: true)?
  state.write(payload.name() + "\n")?
  rig = with_var(rig, "USR_HOOK_PIN", f"{rig.root}/absent.pin.json")
  let tasks = report(rig, ["usr-hook"])?
  let kept = names_in(payload)?
  let observed: List[Any] = [tasks, xp.has_entry(state), kept]
  xp.check(c.fixture, observed)?
  xp.expect(!xp.has_entry(state), "the state record was kept")?
  xp.same_json("kept", kept, ["THIRD-PARTY-NOTICES.txt", "extra", "usr-hook"])
}

proc serve(rig: Rig, urls: Map[Any]) -> Result[Rig, Error] {
  let location = fp"{rig.root}/urls.json"
  location.write(json.encode(urls)?)?
  Ok(with_var(rig, "SYNC_XSH_OFFLINE_URLS", location.display()))
}

proc usr_hook_release(rig: Rig, members: List[List[Str]]) -> Result[Rig, Error] {
  let staging = fp"{rig.root}/release-src"
  staging.remove()?
  staging.mkdir(parents: true)?
  var entries: List[Path] = []
  for member in members {
    fp"{staging}/{member[0]}".write(member[1], mode: 0o644)?
    entries = entries.push(Path(member[0]))
  }
  let archive_path = fp"{rig.root}/release/usr-hook-{rig.triple}.tar.xz"
  archive_path.parent().mkdir(parents: true)?
  archive_path.remove()?
  archive.create(archive_path, staging, entries, .Tar)?
  let size = fs.stat(archive_path)?.size
  let digest = hash.sha256(archive_path.read_bytes()?).hex()
  let tag = "usr-hook-release-" + repeated("b", 40).join(separator: "")
  let pin = fp"{rig.root}/usr-hook.pin.json"
  pin.write(json.encode({schema: 1, repository: "joshuarli/usr", tag: tag, assets: {[rig.triple]: {name: archive_path.name(), size: size, sha256: digest}}})?)?
  let url = f"https://github.com/joshuarli/usr/releases/download/{tag}/{archive_path.name()}"
  serve(with_var(rig, "USR_HOOK_PIN", pin.display()), {[url]: {path: archive_path.display()}})
}

pure replaced_first(first: Map[Any], tasks: List[Any]) -> List[Any] {
  var shown: List[Any] = [first]
  for index in range(1, tasks.len()) { shown = shown.push(tasks[index]) }
  shown
}

type Served = {members: List[List[Str]], status: Int, detail: Str}

proc usr_hook_download_and_staging(c: xp.Case) -> Result[Unit, Error] {
  let program = "#!/bin/sh\nprintf 'usr-hook 0.2.0\\n'\n"
  let stem = f"usr-hook-{triple_of()?}"
  let notices = [stem, program]
  let cases = [
    Served(members: [notices, ["THIRD-PARTY-NOTICES.txt", "notices\n"]], status: 0, detail: "is current"),
    Served(members: [notices, ["THIRD-PARTY-NOTICES.txt", "n\n"], ["extra", ""]], status: 1, detail: "must contain exactly"),
    Served(members: [[stem, "#!/bin/sh\necho nope\n"], ["THIRD-PARTY-NOTICES.txt", "n\n"]], status: 1, detail: "the release binary does not run"),
    Served(members: [notices, ["THIRD-PARTY-NOTICES.txt", "notices\n"]], status: 1, detail: "served sha256"),
    Served(members: [notices, ["THIRD-PARTY-NOTICES.txt", "notices\n"]], status: 1, detail: "bytes, pinned"),
    Served(members: [notices, ["THIRD-PARTY-NOTICES.txt", "notices\n"]], status: 1, detail: "served more than the pinned"),
  ]
  var rig = tools_rig(c)?
  let stage = regex.compile("/usr-hook/\\.[^/]+/")?
  for each in cases {
    reset_home(rig)?
    rig = usr_hook_release(rig, each.members)?
    let archive_path = fp"{rig.root}/release/usr-hook-{rig.triple}.tar.xz"
    let pinned = archive_path.read_bytes()?
    let checksum = hash.sha256(pinned).hex()
    let count = pinned.len()
    if each.detail == "served sha256" { archive_path.write(bytes.concat([pinned[0..count - 1], bytes.from_ints([0])?]))? }
    if each.detail == "bytes, pinned" { archive_path.write(pinned[0..count - 1])? }
    if each.detail == "served more than the pinned" { archive_path.write(bytes.concat([pinned, bytes.from_ints([0])?]))? }
    if each.status == 0 {
      script(rig.home, f"{CACHE}/usr-hook/{checksum}/usr-hook", "#!/bin/sh\nexit 3\n")?
      fp"{rig.home}/{CACHE}/usr-hook/{checksum}/stale".write("stale\n")?
    }
    let ran = sync(rig, ["tools", "usr-hook", "--json"], status: each.status)?
    let cached = fp"{rig.home}/{CACHE}/usr-hook"
    let tree = xp.tree(cached, rig.root)?
    let tasks = json.decode(stage.replace(last_of(ran.out), with: "/usr-hook/<stage>/"))?.require(Map[Any])?.get("tasks")?.require(List[Any])?
    let first = tasks[0].require(Map[Any])?
    let found = first.get("detail")?.require(Str)?
    xp.has("detail", found, each.detail)?
    let served = archive_path.read_bytes()?
    let detail = found.replace(rig.triple, with: "<target>").replace(checksum, with: "<pinned-sha256>").replace(checksum[0..12], with: "<pinned-short-sha256>")
      .replace(hash.sha256(served).hex(), with: "<served-sha256>").replace(f"served {served.len()} bytes", with: "served <served-size> bytes")
      .replace(f"pinned {count}", with: "pinned <pinned-size>")
    let shown = replaced_first(first.set("detail", detail), tasks)
    let progress = [line.replace(rig.triple, with: "<target>") for line in without_last(ran.out)]
    var listed: Map[Str] = {}
    for pair in tree { listed = listed.set(pair.key.replace(checksum, with: "<pinned-sha256>"), pair.value) }
    let observed: List[Any] = [shown, progress, listed]
    xp.check(c.fixture, observed)?
  }
  Ok()
}

proc usr_hook_refusals(c: xp.Case) -> Result[Unit, Error] {
  var rig = tools_rig(c)?
  reset_home(rig)?
  rig = pin_usr_hook(rig)?
  let launcher = fp"{rig.home}/.local/bin/usr-hook"
  launcher.parent().mkdir(parents: true)?
  launcher.write("#!/bin/sh\n")?
  let foreign = report(rig, ["usr-hook"], status: 1)?
  xp.check(c.fixture, foreign)?
  xp.same("foreign state", field(foreign[0], "state")?, "failed")?
  xp.has("foreign detail", field(foreign[0], "detail")?, "is not a sync-managed symlink")?
  reset_home(rig)?
  rig = pin_usr_hook(rig)?
  let pin = fp"{rig.root}/usr-hook.pin.json"
  pin.write(json.encode(json.read(pin)?.require(Map[Any])?.set("schema", 2))?)?
  let invalid = report(rig, ["usr-hook"], status: 1)?
  xp.check(c.fixture, invalid)?
  xp.same("invalid state", field(invalid[0], "state")?, "failed")?
  xp.has("invalid detail", field(invalid[0], "detail")?, "unsupported schema")
}

proc missing_asset_failure_and_tolerance(c: xp.Case) -> Result[Unit, Error] {
  var rig = tools_rig(c)?
  let other = if "darwin" in rig.triple { "x86_64-unknown-linux-musl" } else { "aarch64-apple-darwin" }
  var document = json.read(rig.lock)?.require(Map[Any])?
  document = deep_remove(document, ["tools", "fd", "assets", rig.triple])?
  document = deep_set(document, ["tools", "fd", "assets", other], {name: f"fd-{other}.tar.xz", size: 1, sha256: repeated("0", 64).join(separator: "")})?
  rig.lock.write(json.encode(document)?)?
  let rows: List[List[Str]] = [["", "1", "failed"], ["tool:fd", "0", "tolerated"]]
  for row in rows {
    let tolerant = with_var(rig, "SYNC_TOLERATE", row[0])
    reset_home(tolerant)?
    let tasks = report(tolerant, ["fd", "gluon"], status: row[1].parse_int() ?? -1)?
    let first = tasks[0].require(Map[Any])?
    let found = first.get("detail")?.require(Str)?.replace(other, with: "<other-target>").replace(rig.triple, with: "<target>")
    let shown = replaced_first(first.set("detail", found), tasks)
    xp.check(c.fixture, shown)?
    xp.same_json("states", states_of(tasks)?, [row[2], "applied"])?
    xp.has("detail", found, "tools.lock.json has no fd asset")?
  }
  Ok()
}

proc disabled_and_unported_tools_fail_without_python(c: xp.Case) -> Result[Unit, Error] {
  let rig = tools_rig(c)?
  let switches = json.read(fp"{rig.root}/harnesses.json")?.require(Map[Any])?
  fp"{rig.root}/harnesses.json".write(json.encode(switches.set("codex", false))?)?
  let detail = last_of(sync(rig, ["tools", "codex"], status: 1)?.err)
  xp.check(c.fixture, detail)?
  xp.same("detail", detail, "sync: disabled in harnesses.json: codex")?
  let refusal = sync(rig, ["tools", "unported-example"], status: 2)?
  xp.has("refusal", refusal.err, "does not support tool:unported-example")?
  xp.expect(!xp.has_entry(fp"{rig.home}/.local/bin"), "a refused run created .local/bin")
}

proc bare_tools_attempts_the_macos_app_tools(c: xp.Case) -> Result[Unit, Error] {
  let rig = tools_rig(c)?
  fp"{rig.root}/host/alpine".mkdir(parents: true)?
  fp"{rig.root}/host/alpine/tools-server.txt".write("fd\nmactop\n")?
  xp.same_json("tasks", names_of(report(rig, [], status: 1)?)? |> sort() |> collect(), ["tool:fd", "tool:mactop"])?
  xp.expect(!xp.has_entry(fp"{rig.home}/Applications"), "an application directory was created")
}

proc home_rig(c: xp.Case) -> Result[Rig, Error] {
  let base = tools_rig(c, true)?
  for relative in ["host/alpine/tools-server.txt", "host/macos/Brewfile"] { copy_into(fp"{xp.repository()?}/{relative}", fp"{base.root}/{relative}")? }
  script(base.root, "bin/brew", "#!/bin/sh\nexit 1\n")?
  script(base.root, "bin/uname", "#!/bin/sh\ncase \"$1\" in -m) echo arm64 ;; *) echo Darwin ;; esac\n")?
  Ok(base)
}

proc observe(c: xp.Case, rig: Rig, arguments: List[Str], status: Int = 0, with_home: Bool = true, with_stderr: Bool = false) -> Result[List[Any], Error] {
  let ran = sync(rig, arguments, status: status)?
  let target = if xp.has_entry(fp"{rig.root}/bin/uname") { PLAN_TARGET } else { "<target>" }
  let output = xp.host_text(ran.out)?.replace(rig.triple, with: target)
  var tasks: List[Any] = []
  var shown: Any = output
  if "--json" in arguments {
    let report = json.decode(last_of(output))?
    shown = [without_last(output), report]
    tasks = report.require(Map[Any])?.get("tasks")?.require(List[Any])?
  }
  var observation: Map[Any] = {stdout: shown}
  if with_home { observation = observation.set("home", xp.tree(rig.home, rig.root, [CACHE, "Library"])?) }
  if with_stderr {
    let all = ran.err.lines()
    observation = observation.set("stderr", if all.len() == 0 { [] } else { [all[all.len() - 1]] })
  }
  xp.check(c.fixture, observation)?
  Ok(tasks)
}

proc switch(rig: Rig, changes: Map[Bool]) -> Result[Unit, Error] {
  let location = fp"{rig.root}/harnesses.json"
  var switches = json.read(location)?.require(Map[Any])?
  for pair in changes { switches = switches.set(pair.key, pair.value) }
  location.write(json.encode(switches)?)
}

proc plan_report(c: xp.Case) -> Result[Unit, Error] {
  let rig = home_rig(c)?
  xp.expect("links" in names_of(observe(c, rig, ["plan", "--json"])?)?, "links is not planned")?
  let _ = observe(c, rig, ["plan", "--show-all"])?
  Ok()
}

proc plan_leaves_an_empty_home_empty(c: xp.Case) -> Result[Unit, Error] {
  let rig = home_rig(c)?
  let _ = sync(rig, ["plan"])?
  xp.same_json("created", xp.tree(rig.home, rig.root, [".local/share/buildlib"])?, {".local": "dir 755", ".local/share": "dir 755"})
}

proc plan_checks_a_current_reconciled_task(c: xp.Case) -> Result[Unit, Error] {
  let rig = home_rig(c)?
  let _ = sync(rig, ["tools", "fd"])?
  let tasks = observe(c, rig, ["plan", "--json"], with_home: false)?
  for item in tasks {
    if field(item, "name")? == "tool:fd" { return xp.same("tool:fd", field(item, "state")?, "check") }
  }
  xp.fail("tool:fd is not planned")
}

proc doctor_fails_on_unapplied_tasks_after_a_passing_legacy_doctor(c: xp.Case) -> Result[Unit, Error] {
  let rig = home_rig(c)?
  let _ = observe(c, rig, ["doctor", "--json"], status: 1)?
  Ok()
}

proc plan_inspects_an_existing_zig_state(c: xp.Case) -> Result[Unit, Error] {
  let rig = home_rig(c)?
  fp"{rig.home}/.local/state/dl/zig".mkdir(parents: true)?
  xp.expect("tool:zig" in names_of(observe(c, rig, ["plan", "--json"], with_home: false)?)?, "tool:zig is not planned")
}

proc linux_home_without_host_setup(c: xp.Case) -> Result[Unit, Error] {
  let base = tools_rig(c)?
  let bin = fp"{base.root}/commands"
  bin.mkdir()?
  for program in [p"/usr/bin/dirname", p"/bin/uname", p"/bin/sh", p"/usr/bin/git"] {
    fp"{bin}/{program.name()}".symlink(to: program)?
  }
  let rig = with_var(base, "PATH", bin.display())
  let etc = fp"{rig.root}/host-root/etc"
  etc.mkdir()?
  fp"{etc}/resolv.conf".write("nameserver 192.0.2.1\n")?
  fp"{rig.root}/host/alpine".mkdir(parents: true)?
  fp"{rig.root}/host/alpine/tools-server.txt".write("fd\n")?
  script(rig.root, "host/setup-linux", "#!/bin/sh\necho attempted > \"$SYNC_HOST_ROOT/etc/attempt\"\nexit 99\n")?
  fp"{rig.root}/dotfiles/linux/.profile".write("profile\n")?
  git(rig, ["init", "-q"])?
  git(rig, ["add", "dotfiles"])?
  for id in ["alpine", "debian"] {
    fp"{etc}/os-release".write(f"ID={id}\n")?
    let before = xp.tree(etc, rig.root)?
    let plan = tasks_of(sync(rig, ["plan", "--json"])?)?
    xp.same_json("home plan", names_of(plan)? |> sort() |> collect(), ["links", "tool:fd"])?
    let applied = tasks_of(sync(rig, ["apply", "--json"])?)?
    xp.same_json("installed", states_of(applied)?, ["applied", "applied"])?
    xp.same("profile", fp"{rig.home}/.profile".read_text()?, "profile\n")?
    xp.expect(xp.has_file(fp"{rig.home}/.local/bin/fd"), "fd missing")?
    xp.same_json("repeat", states_of(tasks_of(sync(rig, ["apply", "--json"])?)?)?, ["current", "current"])?
    let portable = with_var(rig, "SYNC_CPU", "portable")
    let tasks = tasks_of(sync(portable, ["apply", "--json"])?)?
    xp.expect(alpine_of(tasks)? == null, "portable sync scheduled host setup")?
    xp.same_json("host files", xp.tree(etc, rig.root)?, before)?
    reset_home(rig)?
  }
  Ok()
}

proc alpine_of(tasks: List[Any]) -> Result[List[Str]?, Error] {
  for item in tasks {
    if field(item, "name")? == "host:alpine" { return Ok([field(item, "state")?, field(item, "detail")?]) }
  }
  Ok(null)
}

proc alpine_host_setup_from_the_host_root(c: xp.Case) -> Result[Unit, Error] {
  let rig = home_rig(c)?
  fp"{rig.root}/bin/uname".remove()?
  # The real uname stays, so the libc must not come from the machine that runs the test: OMP is planned on musl Linux only.
  script(rig.root, "bin/ldd", "#!/bin/sh\nprintf 'ldd (GNU libc) 2.39\\n'\n")?
  xp.expect(alpine_of(observe(c, rig, ["plan", "--json"])?)? == null, "host:alpine is planned on a bare host root")?
  let host_root = fp"{rig.root}/host-root"
  fp"{host_root}/etc/unbound".mkdir(parents: true)?
  fp"{host_root}/etc/os-release".write("ID=alpine\n")?
  let found = alpine_of(observe(c, rig, ["plan", "--json"])?)?
  xp.expect(found == null, "the home plan schedules Alpine host setup")
}

proc planned(rig: Rig, status: Int) -> Result[List[Any], Error] {
  json.decode(last_of(sync(rig, ["plan", "--json"], status: status)?.out))?.require(Map[Any])?.get("tasks")?.require(List[Any])
}

proc laputa_host_verifies_its_generation(c: xp.Case) -> Result[Unit, Error] {
  let rig = with_var(home_rig(c)?, "DL_PROFILE", "")
  fp"{rig.root}/bin/uname".remove()?
  fp"{rig.root}/host-root/etc".mkdir(parents: true)?
  fp"{rig.root}/host-root/etc/os-release".write("NAME=\"Laputa Linux\"\nID=laputa\n")?
  let shipped = fp"{xp.repository()?}/host/laputa/required.txt".read_text()?.words()
  xp.expect("git" in shipped and "ssh" in shipped, "the required commands lack git or ssh")?
  let required = fp"{rig.root}/host/laputa/required.txt"
  required.parent().mkdir(parents: true)?
  required.write("sh laputa-absent-command\n")?
  xp.same("default tools", sync(rig, ["list"])?.out, "")?
  let tasks = planned(rig, 1)?
  xp.expect([name for name in names_of(tasks)? if name.starts_with("tool:") or name == "host:alpine"].is_empty(), "a Laputa host plans tool installs")?
  xp.expect("mail-mcp" in names_of(tasks)?, "a Laputa host does not plan the agent-mail registration")?
  let refused = [item for item in tasks if field(item, "name")? == "host:laputa"]
  xp.expect(refused.len() == 1, "host:laputa is not planned")?
  xp.same("state", field(refused[0], "state")?, "conflict")?
  xp.has("detail", field(refused[0], "detail")?, "this Laputa generation lacks laputa-absent-command;")?
  let _ = sync(rig, ["apply"], status: 1)?
  xp.expect(!xp.has_entry(fp"{rig.home}/.config"), "a refused run linked the home")?
  required.write("sh\n")?
  # Whether the home shares file extents depends on the filesystem that runs the test.
  let shares = fs.copy_file(required, fp"{rig.root}/clone", reflink: "always") is Ok(_)
  let found = [item for item in planned(rig, if shares { 0 } else { 1 })? if field(item, "name")? == "host:laputa"]
  xp.same("complete generation", field(found[0], "state")?, if shares { "current" } else { "conflict" })?
  xp.has("complete detail", field(found[0], "detail")?, if shares { "carries the required commands" } else { "cannot share file extents" })
}

proc bridge_report(c: xp.Case) -> Result[Unit, Error] {
  let rig = home_rig(c)?
  switch(rig, {pi: false, claude: false})?
  let _ = observe(c, rig, ["bridge", "--json"])?
  let _ = observe(c, rig, ["bridge", "--show-all"])?
  Ok()
}

proc bridge_applies_mail_registration(c: xp.Case) -> Result[Unit, Error] {
  let rig = home_rig(c)?
  switch(rig, {pi: false, codex: false, claude: true})?
  let tasks = observe(c, rig, ["bridge", "--json"])?
  xp.same_json("states", states_of(tasks)?, ["current", "current", "applied"])?
  xp.expect(xp.has_file(fp"{rig.home}/.claude.json"), "the Claude registration was not written")
}

proc doctor_report(c: xp.Case) -> Result[Unit, Error] {
  let rig = home_rig(c)?
  script(rig.root, "bin/readlink", "#!/bin/sh\nif [ \"$#\" -eq 1 ] && [ \"$1\" = /private/var/select/sh ]; then\n    printf \"%s\\n\" /bin/bash\nelse\n    PATH=/usr/bin:/bin:/usr/sbin:/sbin exec readlink \"$@\"\nfi\n")?
  let _ = observe(c, rig, ["doctor", "--json"], status: 1, with_stderr: true)?
  Ok()
}

proc desktop(rig: Rig) -> Result[Rig, Error] {
  let desktop_rig = with_var(rig, "DL_PROFILE", "desktop")
  let switches = json.read(fp"{rig.root}/harnesses.json")?.require(Map[Any])?
  switch(rig, {name: true for name in switches.keys()})?
  copy_into(fp"{xp.repository()?}/dotfiles/base/.pi/agent/settings.json", fp"{rig.root}/dotfiles/base/.pi/agent/settings.json")?
  Ok(desktop_rig)
}

proc details_of(tasks: List[Any]) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  for item in tasks { found = found.set(field(item, "name")?, field(item, "detail")?) }
  Ok(found)
}

proc desktop_plan_with_every_switch_on(c: xp.Case) -> Result[Unit, Error] {
  let rig = desktop(home_rig(c)?)?
  let details = details_of(observe(c, rig, ["plan", "--json"])?)?
  xp.same("claude-mcp", details.get("claude-mcp")?, "sync: Claude worker bridge: Pi SDK worker dependency is not installed")?
  xp.same("pi-mcp", details.get("pi-mcp")?, "sync: Pi worker bridge: Pi SDK worker dependency is not installed")?
  let _ = observe(c, rig, ["plan", "--show-all"])?
  Ok()
}

proc desktop_plan_reports_a_disabled_bridge(c: xp.Case) -> Result[Unit, Error] {
  let rig = desktop(home_rig(c)?)?
  switch(rig, {"subagent-bridge": false})?
  let details = details_of(observe(c, rig, ["plan", "--json"])?)?
  xp.same("claude-mcp", details.get("claude-mcp")?, "bridge absent (disabled)")?
  xp.same("pi-mcp", details.get("pi-mcp")?, "bridge absent (disabled)")
}

proc desktop_apply_attempts_every_default_tool_on_macos(c: xp.Case) -> Result[Unit, Error] {
  let rig = desktop(home_rig(c)?)?
  let ran = sync(rig, ["apply"], status: 1)?
  xp.lacks("stderr", ran.err, "does not support")?
  let row = regex.compile("^\\s*(\\S+)\\s+(\\S+)\\s+(.*)$")?
  var found: Map[Str] = {}
  for line in ran.out.lines() {
    if line.starts_with("  failed ") or line.starts_with("  applied ") or line.starts_with("  blocked ") {
      let parts = row.captures(line)
      found = found.set(parts[2], parts[3])
    }
  }
  for tool in ["mactop", "view", "ghostty-custom"] {
    let reason = if tool == "ghostty-custom" { "no prerelease found" } else { "no release found" }
    xp.same(f"tool:{tool}", found.get(f"tool:{tool}")?, f"RuntimeError: install {tool} skipped: {reason}")?
  }
  xp.expect(!xp.has_entry(fp"{rig.home}/Applications"), "an application directory was created")?
  xp.expect(!xp.has_entry(fp"{rig.home}/Library/LaunchAgents/com.mactop.plist"), "the mactop agent was written")
}

const CASES = [
  "XshLinksIntegrationTests.test_links_report_and_state",
  "XshLinksIntegrationTests.test_links_converge_before_and_after_source_removal",
  "XshLinksIntegrationTests.test_links_replan_what_an_interrupted_run_was_changing",
  "XshLinksIntegrationTests.test_uninstall_refuses_an_unfinished_link",
  "XshLinksIntegrationTests.test_a_killed_runs_copy_of_the_claude_settings_is_removed",
  "XshLinksIntegrationTests.test_conflict_and_tolerance",
  "XshLinksIntegrationTests.test_links_create_parent_directories_with_private_write_access",
  "XshLinksIntegrationTests.test_layers_reject_duplicate_owners",
  "XshLinksIntegrationTests.test_links_refuse_all",
  "XshToolsIntegrationTests.test_locked_layouts",
  "XshToolsIntegrationTests.test_locked_payloads_keep_the_current_tree_and_one_previous",
  "XshToolsIntegrationTests.test_a_killed_run_leaves_no_claims_lease_behind",
  "XshToolsIntegrationTests.test_retired_git_layout_and_legacy_releases",
  "XshToolsIntegrationTests.test_usr_hook_install_and_retirement",
  "XshToolsIntegrationTests.test_usr_hook_retirement_keeps_an_unexpected_payload",
  "XshToolsIntegrationTests.test_usr_hook_download_and_staging",
  "XshToolsIntegrationTests.test_usr_hook_refusals",
  "XshToolsIntegrationTests.test_missing_asset_failure_and_tolerance",
  "XshToolsIntegrationTests.test_disabled_and_unported_tools_fail_without_python",
  "XshHomeIntegrationTests.test_plan_report",
  "XshHomeIntegrationTests.test_plan_leaves_an_empty_home_empty",
  "XshHomeIntegrationTests.test_plan_checks_a_current_reconciled_task",
  "XshHomeIntegrationTests.test_doctor_fails_on_unapplied_tasks_after_a_passing_legacy_doctor",
  "XshHomeIntegrationTests.test_plan_inspects_an_existing_zig_state",
  "XshHomeIntegrationTests.test_bridge_report",
  "XshHomeIntegrationTests.test_bridge_applies_mail_registration",
  "XshHomeIntegrationTests.test_doctor_report",
  "XshHomeIntegrationTests.test_desktop_plan_with_every_switch_on",
  "XshHomeIntegrationTests.test_desktop_plan_reports_a_disabled_bridge",
] 
const LINUX_CASES = ["XshHomeIntegrationTests.test_linux_home_without_host_setup", "XshHomeIntegrationTests.test_alpine_host_setup_from_the_host_root", "XshHomeIntegrationTests.test_laputa_host_verifies_its_generation"]
const DARWIN_CASES = ["XshToolsIntegrationTests.test_bare_tools_attempts_the_macos_app_tools",
                      "XshHomeIntegrationTests.test_desktop_apply_attempts_every_default_tool_on_macos"]
const REPLAY_CASES = [LEASE, CORRUPTED]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "XshLinksIntegrationTests.test_links_report_and_state" => links_report_and_state(c)
    "XshLinksIntegrationTests.test_links_converge_before_and_after_source_removal" => links_converge_before_and_after_source_removal(c)
    "XshLinksIntegrationTests.test_links_replan_what_an_interrupted_run_was_changing" => links_replan_what_an_interrupted_run_was_changing(c)
    "XshLinksIntegrationTests.test_uninstall_refuses_an_unfinished_link" => uninstall_refuses_an_unfinished_link(c)
    "XshLinksIntegrationTests.test_a_killed_runs_copy_of_the_claude_settings_is_removed" => a_killed_runs_copy_of_the_claude_settings_is_removed(c)
    "XshLinksIntegrationTests.test_conflict_and_tolerance" => conflict_and_tolerance(c)
    "XshLinksIntegrationTests.test_links_create_parent_directories_with_private_write_access" => links_create_parent_directories_with_private_write_access(c)
    "XshLinksIntegrationTests.test_layers_reject_duplicate_owners" => layers_reject_duplicate_owners(c)
    "XshLinksIntegrationTests.test_links_refuse_all" => refuse_all(c, c.fixture)
    "XshLinksIntegrationTests.test_a_world_readable_writer_lease_is_narrowed_in_place" => a_world_readable_writer_lease_is_narrowed_in_place(c)
    "XshLinksIntegrationTests.test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    "XshToolsIntegrationTests.test_locked_layouts" => locked_layouts(c)
    "XshToolsIntegrationTests.test_locked_payloads_keep_the_current_tree_and_one_previous" => locked_payloads_keep_the_current_tree_and_one_previous(c)
    "XshToolsIntegrationTests.test_a_killed_run_leaves_no_claims_lease_behind" => a_killed_run_leaves_no_claims_lease_behind(c)
    "XshToolsIntegrationTests.test_retired_git_layout_and_legacy_releases" => retired_git_layout_and_legacy_releases(c)
    "XshToolsIntegrationTests.test_usr_hook_install_and_retirement" => usr_hook_install_and_retirement(c)
    "XshToolsIntegrationTests.test_usr_hook_retirement_keeps_an_unexpected_payload" => usr_hook_retirement_keeps_an_unexpected_payload(c)
    "XshToolsIntegrationTests.test_usr_hook_download_and_staging" => usr_hook_download_and_staging(c)
    "XshToolsIntegrationTests.test_usr_hook_refusals" => usr_hook_refusals(c)
    "XshToolsIntegrationTests.test_missing_asset_failure_and_tolerance" => missing_asset_failure_and_tolerance(c)
    "XshToolsIntegrationTests.test_disabled_and_unported_tools_fail_without_python" => disabled_and_unported_tools_fail_without_python(c)
    "XshToolsIntegrationTests.test_bare_tools_attempts_the_macos_app_tools" => bare_tools_attempts_the_macos_app_tools(c)
    "XshHomeIntegrationTests.test_plan_report" => plan_report(c)
    "XshHomeIntegrationTests.test_plan_leaves_an_empty_home_empty" => plan_leaves_an_empty_home_empty(c)
    "XshHomeIntegrationTests.test_plan_checks_a_current_reconciled_task" => plan_checks_a_current_reconciled_task(c)
    "XshHomeIntegrationTests.test_doctor_fails_on_unapplied_tasks_after_a_passing_legacy_doctor" => doctor_fails_on_unapplied_tasks_after_a_passing_legacy_doctor(c)
    "XshHomeIntegrationTests.test_plan_inspects_an_existing_zig_state" => plan_inspects_an_existing_zig_state(c)
    "XshHomeIntegrationTests.test_linux_home_without_host_setup" => linux_home_without_host_setup(c)
    "XshHomeIntegrationTests.test_alpine_host_setup_from_the_host_root" => alpine_host_setup_from_the_host_root(c)
    "XshHomeIntegrationTests.test_laputa_host_verifies_its_generation" => laputa_host_verifies_its_generation(c)
    "XshHomeIntegrationTests.test_bridge_report" => bridge_report(c)
    "XshHomeIntegrationTests.test_bridge_applies_mail_registration" => bridge_applies_mail_registration(c)
    "XshHomeIntegrationTests.test_doctor_report" => doctor_report(c)
    "XshHomeIntegrationTests.test_desktop_plan_with_every_switch_on" => desktop_plan_with_every_switch_on(c)
    "XshHomeIntegrationTests.test_desktop_plan_reports_a_disabled_bridge" => desktop_plan_reports_a_disabled_bridge(c)
    "XshHomeIntegrationTests.test_desktop_apply_attempts_every_default_tool_on_macos" => desktop_apply_attempts_every_default_tool_on_macos(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

let sysname = match system.uname() {
  Ok(found) => found.sysname
  Err(_) => ""
}
let gated = if sysname == "Linux" { LINUX_CASES } else if sysname == "Darwin" { DARWIN_CASES } else { [] }

exit xp.suite(MODULE, CASES + gated, REPLAY_CASES, dispatch, args)
