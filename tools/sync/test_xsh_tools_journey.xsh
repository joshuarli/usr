##! Verify live installation and warm reuse of pinned tools on a disposable home.
##!
##! Usage: sh tools/sync/run-xsh.sh test_xsh_tools_journey RUNTIME ENTRY [TOOL...]
##!
##! RUNTIME is the absolute path of the xsh executable the pins name and ENTRY the absolute path of buildlib's install.xsh. The default tools are ast-grep, fd, jaq and rg. The journey downloads their locked releases, so it is not registered as a check. It prints a JSON receipt on success and exits 1 with "fd journey: REASON" on a failure; the disposable home stays under .work/tmp for inspection.

use xsh_prepared as xp

const COPIED = ["sync", "bootstrap/xsh-run", "tools/sync/tools.lock.json", "harnesses.json"]
const DEFAULT_TOOLS = ["ast-grep", "fd", "jaq", "rg"]
const SYSTEM_PATH = "/bin:/usr/bin:/usr/sbin:/sbin"
const NOT_RUN = 0

type Work = {dir: Path, fixture: Path, marker: Path, forbidden: Path, runtime: Path, entry: Path, lock: Path, cache: Path, size: Int, digest: Str}

proc triple() -> Result[Str, Error] {
  let host = system.uname()?
  let key = f"{host.sysname} {host.machine}"
  return Ok("aarch64-apple-darwin") when key == "Darwin arm64"
  return Ok("aarch64-unknown-linux-musl") when key == "Linux aarch64"
  return Ok("x86_64-unknown-linux-musl") when key == "Linux x86_64"
  xp.fail("unsupported host")?
  Ok("")
}

proc listing(location: Path) -> Result[Str, Error] {
  let ran = xp.exec(["/bin/ls", "-ilnd", "--", location.display()], {LC_ALL: "C", PATH: SYSTEM_PATH}, fp"{location.parent()}")?
  xp.expect(ran.code == 0, f"ls {location}: {ran.err}")?
  Ok(ran.out)
}

proc identity(home: Path, tools: List[Str]) -> Result[List[Str], Error] {
  var stamps: List[Str] = []
  for tool in tools {
    let launcher = fp"{home}/.local/bin/{tool}"
    let target = launcher.resolve()?
    let state = fp"{home}/.local/state/dl/{tool}"
    for item in [launcher, target, state] {
      let stat = fs.stat(item)?
      stamps = stamps.push(f"{stat.dev} {stat.ino} {stat.size} {stat.mtime_ns}")
    }
  }
  Ok(stamps)
}

proc revision_of(work: Work, triple_name: Str) -> Result[Str, Error] {
  let given = fp"{work.entry.parent()}/runtime.lock"
  if xp.has_file(given) { return Ok(given.read_text()?.trim()) }
  var found: List[Str] = []
  for row in fp"{xp.repository()?}/bootstrap/xsh-runtime.lock".read_lines()? {
    let fields = row.fields()
    if fields.len() == 5 and fields[0] == triple_name and fields[3] == work.digest { found = found.push(fields[4]) }
  }
  xp.expect(found.len() == 1, f"expected one pin for {triple_name} {work.digest} or a revision in {given}")?
  Ok(found[0])
}

proc prepare(runtime: Path, entry: Path, revision_for: Str) -> Result[Work, Error] {
  let scratch = fp"{xp.repository()?}/.work/tmp"
  scratch.mkdir(parents: true)?
  let dir = fp"{scratch}/fd-journey.{process.current_pid()?}"
  eprint f"fd journey: {dir}"
  dir.mkdir(parents: true)?
  fp"{dir}/tmp".mkdir(parents: true)?
  let fixture = fp"{dir}/checkout"
  fp"{fixture}/tools/sync".mkdir(parents: true)?
  fp"{fixture}/bootstrap".mkdir(parents: true)?
  fp"{fixture}/bootstrap/buildlib-run".write("printf \"%s\\n\" attempted > \"$FD_PYTHON_MARKER\"\nexit 99\n")?
  let root = xp.repository()?
  var relatives = COPIED
  for item in fs.children(fp"{root}/tools/sync")? {
    if item.kind == "file" and item.name.ends_with(".xsh") { relatives = relatives.push(f"tools/sync/{item.name}") }
  }
  for relative in relatives {
    let _ = fs.copy_file(fp"{root}/{relative}", fp"{fixture}/{relative}")?
  }
  let digest = hash.sha256(runtime)?.hex()
  let size = fs.stat(runtime, follow_symlinks: true)?.size
  Ok(Work(dir: dir, fixture: fixture, marker: fp"{dir}/python-attempted", forbidden: fp"{dir}/forbidden-cache", runtime: runtime, entry: entry,
          lock: fp"{dir}/xsh.lock", cache: fp"{dir}/runtime", size: size, digest: digest))
}

proc tasks_of(text: Str) -> Result[List[Any], Error] {
  Ok(json.decode(text)?.require(Map[Any])?.get("tasks")?.require(List[Any])?)
}

proc invoke(work: Work, tools: List[Str], lane: Str, phase: Str, partial: Str, expected_state: Str, pins: Map[Str]) -> Result[List[Any], Error] {
  let home = fp"{work.dir}/{lane}"
  home.mkdir(parents: true)?
  let seed = if partial != "" { work.runtime } else { fp"{work.dir}/no-seed" }
  let found: Map[Str] = {
    HOME: home.display(), PATH: SYSTEM_PATH, TMPDIR: f"{work.dir}/tmp", DL_PROFILE: "server", SYNC_XSH_LOCK: work.lock.display(),
    SYNC_XSH_BUILDLIB: work.entry.parent().display(), SYNC_XSH_CACHE: work.cache.display(), SYNC_XSH_ASSET: seed.display(),
    BUILDLIB_CACHE: work.forbidden.display(), FD_PYTHON_MARKER: work.marker.display(),
  }
  var names: List[Str] = []
  if partial != "" { names = [partial] } else { for tool in tools { names = [tool] + names } }
  let ran = xp.exec(["/bin/sh", fp"{work.fixture}/sync".display(), "tools"] + names + ["--json", "--show-all"], found, work.dir, limit: 90s)?
  let receipt = fp"{work.dir}/{phase}.json"
  receipt.write(ran.out)?
  let wanted = if partial != "" { 1 } else { 0 }
  xp.expect(ran.code == wanted and !xp.has_entry(work.marker) and !xp.has_entry(work.forbidden), f"{phase}: status {ran.code}, receipt {receipt}")?
  let tasks = tasks_of(ran.out)?
  if partial == "" {
    var expected: List[Any] = []
    for tool in tools {
      expected = expected.push({name: f"tool:{tool}", state: expected_state, detail: f"{tool} {pins.get(tool)?[0..12]} is current"})
    }
    xp.expect(json.encode(tasks)? == json.encode(expected)?, f"{phase}: unexpected task receipt: {json.encode(tasks)?}")?
  } else {
    let only = if tasks.len() == 1 { tasks[0].require(Map[Any])? } else { {} }
    xp.expect(tasks.len() == 1 and (only.get("name") ?? "") == f"tool:{partial}" and (only.get("state") ?? "") == "failed", f"{phase}: missing tool failure: {json.encode(tasks)?}")?
  }
  Ok(tasks)
}

proc claim(location: Path, kind: xp.ClaimKind) -> Result[Map[Str], Error] {
  Ok({kind: f"{kind}", fingerprint: xp.fingerprint(location, kind)? ?? ""})
}

proc run_journey(runtime: Path, entry: Path, tools: List[Str]) -> Result[Str, Error] {
  let target = triple()?
  let work = prepare(runtime, entry, target)?
  let revision = revision_of(work, target)?
  work.lock.write(f"{target} https://example.invalid/xsh {work.size} {work.digest} {revision}\n")?
  let locked = json.read(fp"{xp.repository()?}/tools/sync/tools.lock.json")?.require(Map[Any])?.get("tools")?.require(Map[Any])?
  var pins: Map[Str] = {}
  for tool in tools {
    pins = pins.set(tool, locked.get(tool)?.require(Map[Any])?.get("assets")?.require(Map[Any])?.get(target)?.require(Map[Any])?.get("sha256")?.require(Str)?)
  }
  let first = tools[0]
  fp"{work.dir}/partial/.local/share/buildlib/cache/{first}/{pins.get(first)?}".mkdir(parents: true)?
  let partial_tasks = invoke(work, tools, "partial", "xsh-partial-cache", first, "", pins)?
  let product = fp"{work.cache}/{work.digest}"
  let stamp = fp"{work.cache}/{work.digest}.stamp"
  let published = [item.name for item in fs.children(work.cache)? |> collect()] |> sort() |> collect()
  xp.expect(published == [work.digest, f"{work.digest}.stamp"] and xp.kind_at(product) != "symlink" and xp.kind_at(stamp) != "symlink",
            "runtime bootstrap did not publish exactly the pinned executable and its stamp")?
  xp.expect(stamp.read_text()? == f"{work.digest} {work.size} " + listing(product)?, "runtime stamp does not identify the pinned executable")?
  xp.expect(xp.kind_at(fp"{work.dir}/partial/.local/bin/{first}") != "symlink" and !xp.has_entry(fp"{work.dir}/partial/.local/state/dl/{first}"), "a partial cache was activated")?
  let cold = invoke(work, tools, "xsh", "xsh-cold", "", "applied", pins)?
  let before = identity(fp"{work.dir}/xsh", tools)?
  let repeat = invoke(work, tools, "xsh", "xsh-repeat", "", "current", pins)?
  xp.expect(before == identity(fp"{work.dir}/xsh", tools)?, "repeat reconciliation changed a launcher, state record, or cached executable")?
  let home = fp"{work.dir}/xsh"
  let records = fp"{home}/.local/state/sync/dl-owned"
  var owned: Map[Bool] = {}
  for line in records.read_lines()? {
    let pieces = line.split("\t", maxsplit: 2)
    if pieces.len() > 1 { owned = owned.set(pieces[1], true) }
  }
  let manifest = json.read(fp"{records}.verified.json")?
  var claims: Map[Map[Str]] = {}
  var binaries: Map[Any] = {}
  for tool in tools {
    let pin = pins.get(tool)?
    let cache = fp"{home}/.local/share/buildlib/cache/{tool}/{pin}"
    let launcher = fp"{home}/.local/bin/{tool}"
    let state = fp"{home}/.local/state/dl/{tool}"
    xp.expect(launcher.readlink()? == fp"{cache}/{tool}" and state.read_text()?.trim() == pin, f"wrong launcher target or state digest for {tool}")?
    claims = claims.set(cache.display(), claim(cache, .Directory)?)
    claims = claims.set(launcher.display(), claim(launcher, .File)?)
    claims = claims.set(state.display(), claim(state, .File)?)
    xp.expect([item.name for item in fs.children(fp"{cache}/..")? |> collect()] == [pin], f"cache contains unexpected {tool} entries")?
    let version = xp.exec([launcher.display(), "--version"], {PATH: SYSTEM_PATH, HOME: home.display()}, work.dir, limit: 5s)?
    xp.expect(version.code == 0, f"{tool} --version: {version.err}")?
    binaries = binaries.set(tool, {asset_sha256: pin, sha256: hash.sha256(launcher)?.hex(), version: version.out.trim()})
  }
  var covered = true
  for pair in claims { if pair.key not in owned { covered = false } }
  xp.expect(covered and json.encode(manifest)? == json.encode({schema: 1, entries: claims})?, "ownership records differ from the pinned installation")?
  let receipt = {target: target, runtime_sha256: work.digest, runtime_revision: revision,
                 runtime_cache: "verified preseed followed by warm reuse without a seed", binaries: binaries,
                 tasks: {"xsh-partial-cache": partial_tasks, "xsh-cold": cold, "xsh-repeat": repeat}}
  Ok(json.encode(receipt, true)?)
}

proc usage(detail: Str) -> Int {
  eprint "usage: test_xsh_tools_journey RUNTIME ENTRY [TOOL...]"
  eprint f"test_xsh_tools_journey: error: {detail}"
  2
}

proc entry_point(words: List[Str]) -> Int {
  return usage("the following arguments are required: runtime, entry") when words.len() < 2
  let runtime = Path(words[0])
  let entry = Path(words[1])
  return usage("runtime must be an absolute executable path") when !words[0].starts_with("/") or !xp.has_file(runtime)
  return usage("entry must be an absolute path to buildlib's install.xsh") when !words[1].starts_with("/") or !xp.has_file(entry)
  let chosen = if words.len() > 2 { words[2..words.len()] } else { DEFAULT_TOOLS }
  var unique: Map[Bool] = {}
  for tool in chosen { unique = unique.set(tool, true) }
  match run_journey(runtime, entry, unique.keys() |> sort() |> collect()) {
    Ok(receipt) => {
      print $receipt
      0
    }
    Err(failure) => {
      eprint f"fd journey: {failure.message}"
      1
    }
  }
}

exit entry_point(args)
