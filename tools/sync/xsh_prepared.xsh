##! The hermetic child environment, the recorded fixtures and the case runner every XSH sync test uses.
##!
##! A test module names its cases, dispatches each to a proc and ends with `exit suite(MODULE, CASES, REPLAY_CASES, dispatch, args)`; `sh tools/sync/run-xsh.sh MODULE [CLASS.TEST ...]` starts it on the pinned runtime and buildlib modules. `environment()` builds a child environment from no inherited
##! variable, with a fixed `PATH`, every redirect inside the test root and an empty offline URL map; `verify()` rejects an environment that reaches outside its test root. `Fixture` checks observations against the recordings under `fixtures/MODULE/`, or stages new ones when `SYNC_UPDATE_FIXTURES` names a directory; `tree()` lists a home in the portable form fixtures hold.

## A test expectation did not hold.
export error TestError = Failed

## A test environment names a place outside its test root.
export error LeakedEnvironment = Leaked

use sync_json_text
use sync_ownership

## The root of the test's scratch tree in every recorded observation.
export const ROOT_TOKEN = "$ROOT"
## The longest file a tree listing records as text.
export const TEXT_LIMIT = 4096

const UPDATE = "SYNC_UPDATE_FIXTURES"
## Names the directory of staged recordings the updater replays before it writes them.
export const OVERLAY = "SYNC_FIXTURE_OVERLAY"
const SYSTEM_PATH = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
const REDIRECTS = ["HOME", "TMPDIR", "XSH_PREPARED_CACHE", "SYNC_HOST_ROOT", "SYNC_APPLICATIONS_DIR", "GHOSTTY_APPLICATIONS_DIR"]
const SEARCH_PATHS = ["PATH", "XSH_MODULE_PATH"]
const SETGID = 1024

## Exit code (the negated signal number after a death by signal), standard output and standard error of one process.
export type Run = {code: Int, out: Str, err: Str}

proc oops(detail: Str) -> Error {
  TestError.Failed(detail)
}

## Fails with detail.
export proc fail(detail: Str) -> Result[Unit, Error] {
  Err(TestError.Failed(detail))
}

## Fails with detail unless condition holds.
export proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(TestError.Failed(detail)) when !condition
  Ok()
}

## Fails unless both strings are equal.
export proc same(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected {json.encode(want)?}, got {json.encode(got)?}")
}

## Fails unless both integers are equal.
export proc same_int(label: Str, got: Int, want: Int) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected {want}, got {got}")
}

## Fails unless both JSON values encode alike: map keys are sorted, and an integer-valued float reads as an integer.
export proc same_json(label: Str, got: Any, want: Any) -> Result[Unit, Error] {
  let first = json.encode(got)?
  let second = json.encode(want)?
  expect(first == second, f"{label}: expected {second}, got {first}")
}

## Fails unless text contains needle.
export proc has(label: Str, text: Str, needle: Str) -> Result[Unit, Error] {
  expect(needle in text, f"{label}: expected {json.encode(needle)?} in {json.encode(text)?}")
}

## Fails when text contains needle.
export proc lacks(label: Str, text: Str, needle: Str) -> Result[Unit, Error] {
  expect(needle not in text, f"{label}: unexpected {json.encode(needle)?} in {json.encode(text)?}")
}

## Fails unless outcome is an error.
export proc refused(label: Str, outcome: Result[Unit, Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => fail(f"{label}: expected a failure")
    Err(_) => Ok()
  }
}

## The kind of the entry at location without following a final symlink ("file", "dir", "symlink"), or an empty string when there is none.
export proc kind_at(location: Path) -> Str {
  match fs.stat(location) {
    Ok(found) => found.kind
    Err(_) => ""
  }
}

## The kind of the entry at location, following symlinks, or an empty string when there is none.
export proc followed_kind(location: Path) -> Str {
  match fs.stat(location, follow_symlinks: true) {
    Ok(found) => found.kind
    Err(_) => ""
  }
}

## Whether anything, even a dangling symlink, is at location.
export proc has_entry(location: Path) -> Bool {
  kind_at(location) != ""
}

## Whether a regular file is at location, following symlinks.
export proc has_file(location: Path) -> Bool {
  followed_kind(location) == "file"
}

## Whether a directory is at location, following symlinks.
export proc has_dir(location: Path) -> Bool {
  followed_kind(location) == "dir"
}

## The permission bits of location without following a final symlink.
export proc mode_at(location: Path) -> Result[Int, Error] {
  Ok(fs.stat(location)?.mode.bit_and(4095))
}

## The read, write and execute bits of location. A directory also takes a set-group-ID bit from its
## parent, so what `mode_at` returns depends on where the test root is.
export proc access_at(location: Path) -> Result[Int, Error] {
  Ok(mode_at(location)?.bit_and(0o777))
}

## Prints the outcome of one named case and says whether it passed.
export proc report(name: Str, outcome: Result[Unit, Error]) -> Bool {
  match outcome {
    Ok(_) => {
      print f"PASS {name}"
      true
    }
    Err(failure) => {
      eprint f"FAIL {name}: {failure.message}"
      false
    }
  }
}

pure octal(value: Int) -> Str {
  return "0" when value == 0
  var rest = value
  var digits = ""
  while rest > 0 {
    digits = f"{rest % 8}" + digits
    rest = rest / 8
  }
  digits
}

## The runtime this process runs on, and its buildlib module directory.
export type Runtime = {exe: Str, library: Str}

## The running XSH executable and the buildlib module directory `run-xsh.sh` put on `XSH_MODULE_PATH`.
export proc runtime() -> Result[Runtime, Error] {
  let library = (env.get("XSH_MODULE_PATH") ?? "").split(":")[0]
  Ok(Runtime(exe: applet.current_exe()?.display(), library: library))
}

## The repository root: the working directory `run-xsh.sh` starts the test in.
export proc repository() -> Result[Path, Error] {
  Ok(p".".resolve()?)
}

## The directory of the sync sources and test modules.
export proc source() -> Result[Path, Error] {
  Ok(fp"{repository()?}/tools/sync")
}

## The recordings directory.
export proc fixtures() -> Result[Path, Error] {
  Ok(fp"{source()?}/fixtures")
}

## The `XSH_MODULE_PATH` a child needs to run the sync modules: the buildlib modules and the sync sources.
export proc module_path() -> Result[Str, Error] {
  Ok(f"{runtime()?.library}:{source()?}")
}

## This process's XSH prepared-program cache, shared by its children: `suite()` removes it after each case, because a case runs its own copy of a program and no other case can reuse what that stored.
export proc prepared_cache() -> Result[Str, Error] {
  let base = env.get("TMPDIR") ?? "/tmp"
  let found = fp"{Path(base).resolve()?}/xsh-prepared-{process.current_pid()?}"
  found.mkdir(parents: true)?
  sync_ownership.make_private(found)?
  Ok(found.display())
}

proc inputs(name: Str) -> Result[List[Str], Error] {
  let known = runtime()?
  return Ok(SYSTEM_PATH) when name == "PATH"
  return Ok([known.library, f"{source()?}"]) when name == "XSH_MODULE_PATH"
  Ok([known.exe, known.library, f"{known.library}/install.xsh"])
}

proc inside(value: Str, root: Path) -> Result[Bool, Error] {
  return Ok(false) when !value.starts_with("/")
  let base = root.resolve()?.display()
  let found = Path(value).normalize().display()
  Ok(found == base or found.starts_with(base + "/"))
}

## Fails with LeakedEnvironment unless every variable in REDIRECTS, whose absence would send sync to a host location, is set inside root, and every other absolute path in found lies inside root or is a read-only input: a system directory on PATH, the XSH runtime and its modules, and the repository's sync sources on XSH_MODULE_PATH. The names in unchecked are skipped.
export proc verify(found: Map[Str], root: Path, unchecked: List[Str] = []) -> Result[Unit, Error] {
  var problems: List[Str] = []
  let cache = prepared_cache()?
  for name in REDIRECTS {
    continue when name in unchecked
    if name not in found {
      problems = problems.push(f"{name} is unset")
      continue
    }
    let value = found.get(name)?
    if !inside(value, root)? and !(name == "XSH_PREPARED_CACHE" and value == cache) {
      problems = problems.push(f"{name}={value}")
    }
  }
  for pair in found {
    continue when pair.key in REDIRECTS or pair.key in unchecked
    let parts = if pair.key in SEARCH_PATHS { pair.value.split(":") } else { [pair.value] }
    let allowed = inputs(pair.key)?
    for part in parts {
      if part.starts_with("/") and !inside(part, root)? and part not in allowed {
        problems = problems.push(f"{pair.key}={part}")
      }
    }
  }
  return Err(LeakedEnvironment.Leaked(f"test environment reaches outside {root}: " + problems.join(separator: ", "))) when problems.len() > 0
  Ok()
}

## A child environment for the test rooted at root, with variables applied last and the names in drop removed.
##
## Nothing is inherited. PATH holds search then the system directories. HOME (default root/home), the XDG directories, TMPDIR, the host root, the application directories and the XSH prepared cache point inside the test root (the cache, this process's), and SYNC_XSH_OFFLINE_URLS names an empty map, so no download reaches the network. The names in unchecked are not verified.
export proc environment(root: Path, variables: Map[Str] = {}, drop: List[Str] = [], home: Path? = null, search: List[Path] = [], unchecked: List[Str] = []) -> Result[Map[Str], Error] {
  let place = home ?? fp"{root}/home"
  let temporary = fp"{root}/tmp"
  temporary.mkdir(parents: true)?
  let urls = fp"{root}/offline-urls.json"
  if !has_entry(urls) { urls.write("{}")? }
  var found: Map[Str] = {
    LC_ALL: "C.UTF-8",
    HOME: place.display(),
    XDG_CONFIG_HOME: f"{place}/.config",
    XDG_CACHE_HOME: f"{place}/.cache",
    XDG_DATA_HOME: f"{place}/.local/share",
    XDG_STATE_HOME: f"{place}/.local/state",
    TMPDIR: temporary.display(),
    XSH_PREPARED_CACHE: prepared_cache()?,
    SYNC_HOST_ROOT: f"{root}/host-root",
    SYNC_APPLICATIONS_DIR: f"{place}/Applications",
    GHOSTTY_APPLICATIONS_DIR: f"{place}/Applications",
    SYNC_XSH_OFFLINE_URLS: urls.display(),
    PATH: ([item.display() for item in search] + SYSTEM_PATH).join(separator: ":"),
  }
  for pair in variables { found = found.set(pair.key, pair.value) }
  for name in drop { found = found.remove(name) }
  verify(found, root, unchecked)?
  Ok(found)
}

## NAME=value words for every variable in found.
export pure assignments_for(found: Map[Str]) -> List[Str] {
  [f"{pair.key}={pair.value}" for pair in found]
}

pure assignments(found: Map[Str]) -> List[Str] {
  [f"{pair.key}={pair.value}" for pair in found]
}

## Runs argv, an absolute executable and its arguments, in dir with exactly the environment found, feeding input on standard input.
export proc exec(argv: List[Str], found: Map[Str], dir: Path, input: Str = "", limit: Duration = 120s) -> Result[Run, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let temp = scratch.host_path()?
  let out = fp"{temp}/stdout"
  let err = fp"{temp}/stderr"
  let words = ["/usr/bin/env", "-i"] + assignments(found) + argv
  let status = process.run(process.command_argv("/usr/bin/env", words, cwd: dir, stdin: bytes.from_text(input), stdout: out, stderr: err, timeout: limit))?
  let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
  Ok(Run(code: code, out: out.read_text()?, err: err.read_text()?))
}

## Runs the XSH script with its arguments under exec. The script runs on the running executable, and the child's XSH_MODULE_PATH is found's, or module_path() when it holds none.
export proc run_script(script: Path, arguments: List[Str], found: Map[Str], dir: Path, input: Str = "", limit: Duration = 120s) -> Result[Run, Error] {
  let known = runtime()?
  let modules = if "XSH_MODULE_PATH" in found { found } else { found.set("XSH_MODULE_PATH", module_path()?) }
  exec([known.exe, script.display(), "--"] + arguments, modules, dir, input: input, limit: limit)
}

## Each captured line of text with the host name made portable, as the executors print it.
export proc host_text(text: Str) -> Result[Str, Error] {
  let host = system.uname()?.nodename.split(".")[0]
  let tasks = regex.compile("(?m)^(sync \\S+  )" + host + "$")?
  let named = regex.compile("(\"host\"\\s*:\\s*)" + json.encode(host)?)?
  Ok(named.replace(tasks.replace(text, with: r"${1}<host>"), with: r"${1}" + "\"<host>\""))
}

## The recorded observations of one case, and where this run keeps what it observed.
export type Fixture = {owner: Str, root: Str, path: Path, recorded: List[Any]?, store: Path, staging: Str}

proc updating() -> Bool {
  (env.get(UPDATE) ?? "") != ""
}

proc resolve(owner: Str, directory: Path, overlay: Str, filename: Str) -> Path {
  if overlay != "" {
    let staged = fp"{overlay}/{owner}/{filename}"
    return staged when has_file(staged)
  }
  fp"{directory}/{filename}"
}

## The recording a case replays: `NAME.json`, or this host's branch of the `NAME.darwin.json` and `NAME.linux.json` pair. A staged copy under overlay wins.
export proc reference(owner: Str, name: Str, directory: Path, overlay: Str, staging: Bool) -> Result[Path, Error] {
  let shared = resolve(owner, directory, overlay, f"{name}.json")
  let host = system.uname()?.sysname.lower()
  let hosts = ["darwin", "linux"]
  let branches = [resolve(owner, directory, overlay, f"{name}.{each}.json") for each in hosts]
  return Ok(shared) when !(has_file(branches[0]) or has_file(branches[1]))
  if has_entry(shared) { fail(f"{shared} conflicts with platform recordings")? }
  for index in range(2) {
    if !has_file(branches[index]) and !(staging and hosts[index] == host) {
      fail(f"missing {branches[index]}; run sh tools/sync/fixtures/update {owner} {name} on {hosts[index]}")?
    }
  }
  Ok(branches[if host == "darwin" { 0 } else { 1 }])
}

## Opens the recordings of case name under library (default: the fixtures directory), where staged copies from the updater win. A directory replaces fixtures/OWNER and ignores staged copies.
export proc open_fixture(owner: Str, name: Str, root: Path, store: Path, directory: Path? = null, library: Path? = null) -> Result[Fixture, Error] {
  store.mkdir(parents: true)?
  let recordings = library ?? fixtures()?
  let found = directory ?? fp"{recordings}/{owner}"
  let overlay = if directory == null { env.get(OVERLAY) ?? "" } else { "" }
  let staging = env.get(UPDATE) ?? ""
  let recording = reference(owner, name, found, overlay, staging != "")?
  var recorded: List[Any]? = null
  if has_file(recording) { recorded = json.read(recording)?.require(List[Any])? }
  Ok(Fixture(owner: owner, root: root.display(), path: recording, recorded: recorded, store: store, staging: staging))
}

proc observed(fx: Fixture) -> Result[Int, Error] {
  Ok((fs.children(fx.store)? |> collect()).len())
}

proc portable(fx: Fixture, observation: Any) -> Result[Str, Error] {
  let text = json.encode(observation)?.replace(fx.root, with: ROOT_TOKEN)
  Ok(json.encode(json.decode(text)?)?)
}

proc keep(fx: Fixture, index: Int, text: Str) -> Result[Unit, Error] {
  fp"{fx.store}/{index}.json".write(text)?
  Ok()
}

## Checks the next observation, with the test root replaced by ROOT_TOKEN, against the recording; when staging updates it stores the observation instead.
export proc check(fx: Fixture, observation: Any) -> Result[Unit, Error] {
  let text = portable(fx, observation)?
  let index = observed(fx)?
  keep(fx, index, text)?
  return Ok() when fx.staging != ""
  guard let recorded = fx.recorded else {
    return fail(f"no recorded fixture {fx.path}; update it with sh tools/sync/fixtures/update {fx.owner}")
  }
  expect(index < recorded.len(), f"{fx.path} holds {recorded.len()} observations and the test made more; update it")?
  let want = json.encode(recorded[index])?
  expect(text == want, f"observation {index + 1} of {fx.path}: expected {want}, got {text}")
}

## Uses and retains the next recorded observation as a test input.
export proc given(fx: Fixture) -> Result[Any, Error] {
  let index = observed(fx)?
  guard let recorded = fx.recorded else { return Err(oops(f"{fx.path} holds no input observation {index + 1}")) }
  expect(index < recorded.len(), f"{fx.path} holds no input observation {index + 1}")?
  keep(fx, index, json.encode(recorded[index])?)?
  Ok(recorded[index])
}

pure spaces(count: Int) -> Str {
  var found = ""
  for _ in range(count) { found += " " }
  found
}

pure leading(line: Str) -> Int {
  var count = 0
  while line.starts_with(spaces(count + 1)) { count += 1 }
  count
}

pure halved(line: Str) -> Str {
  let lead = leading(line)
  spaces(lead / 2) + line[lead..line.byte_len()]
}

pure indented_once(pretty: Str) -> Str {
  [halved(line) for line in pretty.split("\n")].join(separator: "\n")
}

proc leaks(text: Str) -> Result[List[Str], Error] {
  let home = env.get("HOME") ?? ""
  let temporary = Path(env.get("TMPDIR") ?? "/tmp").resolve()?.display()
  var found: List[Str] = []
  for place in [temporary, home] {
    continue when place.split("/").len() < 3
    let pieces = text.split(place)
    for index in range(pieces.len() - 1) {
      if !pieces[index].ends_with(ROOT_TOKEN) and place not in found { found = found.push(place) }
    }
  }
  Ok(found)
}

proc stage(fx: Fixture, count: Int) -> Result[Unit, Error] {
  return Ok() when count == 0
  var items: List[Str] = []
  for index in range(count) { items = items.push(fp"{fx.store}/{index}.json".read_text()?) }
  let document = json.decode("[" + items.join(separator: ",") + "]")?
  let text = indented_once(json.encode(document, true)?) + "\n"
  let outside = leaks(text)?
  expect(outside.len() == 0, f"{fx.path.name()} would write absolute paths outside the test root: " + outside.join(separator: ", "))?
  let target = fp"{fx.staging}/{fx.owner}/{fx.path.name()}"
  target.parent().mkdir(parents: true)?
  target.write(text)?
  Ok()
}

## Ends a case's fixture: the staged observations are written when updating; otherwise every recorded observation must have been made.
export proc finish(fx: Fixture) -> Result[Unit, Error] {
  let count = observed(fx)?
  return stage(fx, count) when fx.staging != ""
  guard let recorded = fx.recorded else { return Ok() }
  expect(count >= recorded.len(), f"{fx.path} holds {recorded.len()} observations and the test made {count}; update it")
}

## One test case: its name, its scratch directory, its test root inside it, and its recordings.
export type Case = {name: Str, scratch: Path, root: Path, fixture: Fixture}

## What a test module does for the case its argument names.
export type Dispatch = proc(c: Case) -> Result[Unit, Error]

proc run_case(owner: Str, name: Str, dispatch: Dispatch) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  let base = scratch.host_path()?.resolve()?
  let root = fp"{base}/root"
  root.mkdir(parents: true)?
  let fixture = open_fixture(owner, name, root, fp"{base}/observed")?
  dispatch(Case(name: name, scratch: base, root: root, fixture: fixture))?
  finish(fixture)
}

## Runs the named cases, or every case when none is named, prints one PASS or FAIL line each, and returns the exit status: 1 when a case failed or a name matched none. The replay-only cases check the replay itself and are skipped while the fixture updater runs.
export proc suite(owner: Str, recorded: List[Str], replay_only: List[Str], dispatch: Dispatch, selected: List[Str]) -> Int {
  let names = if updating() { recorded } else { recorded + replay_only }
  var failures = 0
  var ran = 0
  for wanted in selected {
    if wanted not in names {
      eprint f"FAIL {wanted}: no such case in {owner}"
      failures += 1
    }
  }
  for name in names {
    continue when selected.len() > 0 and name not in selected
    ran += 1
    if !report(name, run_case(owner, name, dispatch)) { failures += 1 }
    let cache = prepared_cache() ?? ""
    if cache != "" { let _ = run.capture --text rm -rf $cache }
  }
  return 1 when failures > 0
  print f"{ran} cases passed"
  0
}

## Reads a file for `tree()`: its bytes, or null for one that cannot be read.
export type Reader = proc(location: Path) -> Result[Bytes?, Error]

## The bytes of a file.
export proc plain(location: Path) -> Result[Bytes?, Error] {
  let content: Bytes? = location.read_bytes()?
  Ok(content)
}

## The bytes of a file, with an ownership record's lines in sorted order.
export proc sorted_ownership(location: Path) -> Result[Bytes?, Error] {
  let data = location.read_bytes()?
  let found: Bytes? = if location.name() == "dl-owned" { sorted_lines(data)? } else { data }
  Ok(found)
}

proc sorted_lines(data: Bytes) -> Result[Bytes, Error] {
  let text = data.utf8()?
  let pieces = text.split("\n")
  let ended = text.ends_with("\n")
  let lines = if ended { pieces[0..pieces.len() - 1] } else { pieces }
  let kept = [if ended or index < lines.len() - 1 { lines[index] + "\n" } else { lines[index] } for index in range(lines.len())]
  Ok(bytes.from_text((kept |> sort() |> collect()).join(separator: "")))
}

## What an ownership claim covers: a whole file, a directory tree, a key file, or a file's mode and size.
export enum ClaimKind: Str { File = "F", Directory = "D", Key = "K", Shape = "S" }

proc has_python(item: Path) -> Result[Bool, Error] {
  for child in fs.children(item)? |> collect() {
    if child.name == "python" or child.name.starts_with("python3") { return Ok(true) }
    if child.kind == "file" and (child.name.ends_with(".py") or child.name == "pyvenv.cfg") { return Ok(true) }
    if child.kind == "dir" and child.name != "__pycache__" and has_python(child.path)? { return Ok(true) }
  }
  Ok(false)
}

proc visit(item: Path, label: Str, kind: ClaimKind, prune: Bool) -> Result[List[Bytes], Error] {
  let found = fs.stat(item)?
  let mode = octal(found.mode.bit_and(4095))
  if found.kind == "symlink" { return Ok([bytes.from_text(f"L {label} {mode} {item.readlink()?.display()}\n")]) }
  if found.kind == "file" {
    let header = bytes.from_text(f"F {label} {mode} {found.size}\n")
    return Ok(if kind == .Shape { [header] } else { [header, item.read_bytes()?] })
  }
  return Err(oops(f"unverifiable special file: {item}")) when found.kind != "dir"
  var chunks = [bytes.from_text(f"D {label} {mode}\n")]
  let children = fs.children(item)? |> sort-by { |entry| entry.name } |> collect()
  for child in children {
    continue when prune and child.name == "__pycache__" and child.kind == "dir"
    chunks = chunks + visit(child.path, f"{label}/{child.name}", kind, prune)?
  }
  Ok(chunks)
}

## The fingerprint the ownership manifest records for location claimed as kind: the test's reference for that format.
##
## It covers content, modes, relative paths and symlink destinations without following links; an "S" claim covers a file's mode and size, never its content, and a "D" claim over a Python tree leaves out `__pycache__` directories unless exact counts them, as proofs recorded before that did. Null when the location is absent or of the wrong kind.
export proc fingerprint(location: Path, kind: ClaimKind, exact: Bool = false) -> Result[Str?, Error] {
  let present = kind_at(location)
  return Ok(null) when present == ""
  return Ok(null) when kind == .Directory and present != "dir"
  return Ok(null) when kind != .Directory and present == "dir"
  let prune = kind == .Directory and !exact and has_python(location)?
  Ok(hash.sha256(bytes.concat(visit(location, ".", kind, prune)?)).hex())
}

proc text_field(table: Map[Any], name: Str) -> Str {
  match table.get(name) {
    Ok(value) => value.require(Str) ?? ""
    Err(_) => ""
  }
}

## A manifest's flat `json.dumps(sort_keys=True)` text, each fingerprint replaced by "current" or "stale" against the tree as `fingerprint()` sees it.
export proc verdicts(text: Str) -> Result[Str, Error] {
  let raw = match json.decode(text) {
    Ok(found) => found
    Err(_) => { return Ok(text) }
  }
  let manifest = raw.require(Map[Any])?
  var judged: Map[Any] = {}
  let listed: Map[Map[Any]] = match manifest.get("entries") {
    Ok(found) => found.require(Map[Map[Any]])?
    Err(_) => {}
  }
  for pair in listed {
    let found = match pair.value.get("kind") {
      Ok(recorded) => match recorded.require(ClaimKind) {
        Ok(kind) => fingerprint(Path(pair.key), kind)?
        Err(_) => null
      }
      Err(_) => null
    }
    let verdict = if found != null and found == text_field(pair.value, "fingerprint") { "current" } else { "stale" }
    judged = judged.set(pair.key, pair.value.set("fingerprint", verdict))
  }
  let judged_manifest = if "entries" in manifest { manifest.set("entries", judged) } else { manifest }
  Ok(sync_json_text.render_flat(sync_json_text.tokens(json.encode(judged_manifest)?)?, true)?)
}

proc content_text(content: Bytes, root: Path) -> Result[Str, Error] {
  match content.utf8() {
    Ok(text) => {
      let portable_text = text.replace(root.display(), with: ROOT_TOKEN)
      if portable_text.byte_len() <= TEXT_LIMIT { return Ok("text:" + portable_text) }
      Ok("sha256:" + hash.sha256(bytes.from_text(portable_text)).hex())
    }
    Err(_) => Ok("sha256:" + hash.sha256(content).hex())
  }
}

## Every entry below home except those at or below a skip path relative to it, in a form that does not depend on the test root or the host: "dir MODE", "link TARGET", and "file MODE text:TEXT" for UTF-8 text up to TEXT_LIMIT bytes or "file MODE sha256:HEX" otherwise, with root replaced by ROOT_TOKEN in targets and contents.
##
## A directory's set-group-ID bit is left out when home has it, since every directory below inherits it there (an Alpine adduser home). A verified manifest (`*.verified.json`) is its flat text with sorted keys and each fingerprint replaced by "current" or "stale" against the tree as `fingerprint()` sees it, because a fingerprint covers absolute symlink targets and host-dependent modes. A manifest that is not JSON is listed as its text. A custom reader can normalize file content or return null to record an unreadable file.
export proc tree(home: Path, root: Path, skip: List[Str] = [], reader: Reader = plain) -> Result[Map[Str], Error] {
  let inherited = fs.stat(home)?.mode.bit_and(SETGID)
  var found: Map[Str] = {}
  for entry in fs.walk(home, hidden: true, gitignore: false)? {
    continue when entry.path == home
    let relative = entry.path.relative_to(home).display()
    continue when [each for each in skip if relative == each or relative.starts_with(each + "/")].len() > 0
    let mode = entry.mode.bit_and(4095)
    if entry.kind == "symlink" {
      found = found.set(relative, "link " + entry.path.readlink()?.display().replace(root.display(), with: ROOT_TOKEN))
    } else if entry.kind == "dir" {
      found = found.set(relative, f"dir {octal(mode.clear_bits(inherited))}")
    } else if entry.kind == "file" {
      let read = reader(entry.path)?
      var shown = "unreadable"
      if let content = read {
        let judged = if entry.name.ends_with(".verified.json") { bytes.from_text(verdicts(content.utf8()?)?) } else { content }
        shown = content_text(judged, root)?
      }
      found = found.set(relative, f"file {octal(mode)} " + shown)
    } else {
      found = found.set(relative, f"other {octal(mode)}")
    }
  }
  Ok(found)
}
