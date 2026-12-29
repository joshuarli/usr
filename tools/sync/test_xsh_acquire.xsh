##! The `sync` launcher's acquisition and verification of its pinned XSH runtime and buildlib library, ported from `test_xsh_acquire.py`.
##!
##! Every case runs `sh sync` from a scratch checkout on a disposable home. The runtime is preseeded from `xsh_prepared.runtime()`, the library is a wheel built from its modules and served through `SYNC_XSH_OFFLINE_URLS`, preseeded with `SYNC_XSH_LIBRARY_ASSET`, or served over HTTPS by an `xsh_acquire_server.xsh` child whose test CA `SSL_CERT_FILE` names. A `curl` shim records any runtime download; nothing reaches the network.
##!
##! Adaptation to XSH without threads: HTTPS responses come from a spawned XSH peer using `net.listen` and `tls_accept`; child processes replace Python's Popen and threading, and test CA/leaf certificates are still generated with openssl.

use xsh_prepared as xp

const MODULE = "test_xsh_acquire"
const WHEEL_URL = "https://pypi.invalid/wheels/laputa_buildlib-0-py3-none-any.whl"
const ARCHIVE_URL = "https://github.com/laputa-systems/buildlib/releases/download/release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb/buildlib-xsh.zip"
const OPT_IN = ["SYNC_XSH_LOCK", "SYNC_XSH_BUILDLIB", "SYNC_FD_XSH", "SYNC_FD_XSH_ENTRY"]
const SIGNALS = ["SIGHUP", "SIGINT", "SIGQUIT", "SIGTERM"]
const TRIPLES = ["aarch64-apple-darwin", "x86_64-unknown-linux-musl", "aarch64-unknown-linux-musl"]
const S_IFREG = 0o100000
const S_IFLNK = 0o120000
const SETGID = 1024

const CASES = [
  "PinnedXshAcquisitionTests.test_cold_fetch_then_warm_offline_launch_match_the_local_runtime",
  "PinnedXshAcquisitionTests.test_the_launchers_supply_the_system_path_to_the_runtime",
  "PinnedXshAcquisitionTests.test_the_install_mode_comes_from_the_host_root_not_the_real_host",
  "PinnedXshAcquisitionTests.test_preseeded_library_needs_no_fetch",
  "PinnedXshAcquisitionTests.test_an_archive_library_lock_acquires_top_level_modules_and_warms",
  "PinnedXshAcquisitionTests.test_an_archive_with_a_wrong_digest_or_module_is_refused",
  "PinnedXshAcquisitionTests.test_an_archive_missing_a_locked_module_is_refused_before_publishing",
  "PinnedXshAcquisitionTests.test_wrong_size_wrong_digest_and_truncated_wheels_are_refused",
  "PinnedXshAcquisitionTests.test_a_module_digest_the_wheel_does_not_match_is_refused_before_publishing",
  "PinnedXshAcquisitionTests.test_symlinked_and_corrupted_cache_entries_are_refused",
  "PinnedXshAcquisitionTests.test_a_lock_change_selects_a_new_library_and_leaves_the_old_one",
  "PinnedXshAcquisitionTests.test_members_escaping_the_destination_are_refused",
  "PinnedXshAcquisitionTests.test_unlisted_or_missing_modules_are_never_published",
  "PinnedXshAcquisitionTests.test_malformed_library_locks_are_refused_alike_by_the_launcher_and_the_acquisition_entry",
  "PinnedXshAcquisitionTests.test_published_modules_are_private_whatever_the_wheel_or_umask_says",
  "PinnedXshAcquisitionTests.test_caches_other_users_could_write_are_refused",
  "PinnedXshAcquisitionTests.test_an_interrupted_runtime_fetch_stops_curl_and_publishes_nothing",
  "PinnedXshAcquisitionTests.test_concurrent_first_launches_share_one_published_library",
  "PinnedXshAcquisitionTests.test_retired_selector_and_incomplete_overrides_fail_before_any_fetch",
  "PinnedXshAcquisitionTests.test_unpinned_or_unsupported_hosts_fail_closed",
  "PinnedXshAcquisitionTests.test_selected_path_executes_no_python",
  "HttpsLibraryFetchTests.test_absolute_and_relative_https_redirects_are_followed",
  "HttpsLibraryFetchTests.test_https_fetch_refuses_bad_statuses_bodies_and_redirects",
  "HttpsLibraryFetchTests.test_an_interrupted_library_fetch_stops_the_fetch_and_publishes_nothing",
  "HttpsLibraryFetchTests.test_a_stalled_body_fails_within_the_idle_bound",
  "HttpsLibraryFetchTests.test_the_system_curl_answers_like_the_runtime_client",
  "OldCpuTests.test_sync_leaves_out_what_the_cpu_cannot_run_and_says_why",
  "OldCpuTests.test_absolute_and_relative_https_redirects_are_followed",
  "OldCpuTests.test_https_fetch_refuses_bad_statuses_bodies_and_redirects",
  "OldCpuTests.test_an_interrupted_library_fetch_stops_the_fetch_and_publishes_nothing",
  "OldCpuTests.test_a_stalled_body_fails_within_the_idle_bound",
]

type Layout = {
  root: Path,
  checkout: Path,
  host: Path,
  home: Path,
  bin: Path,
  calls: Path,
  urls: Path,
  served: Path,
  cache: Path,
  env: Map[Str],
  runtime_row: Str,
  runtime_digest: Str,
  modules: Map[Bytes],
  members: Map[Bytes],
  wheel: Bytes,
  library_key: Str,
  triple: Str,
}

type Launch = {handle: ProcessHandle, out: Path, err: Path}
type Signalled = {code: Int, err: Str}
type ProcRow = {parent: Int, argv: Str, started: Str}
type Child = {pid: Int, started: Str, argv: Str}
type Launcher = {name: Str, args: List[Str]}
type Https = {layout: Layout, origin: Str, server: ProcessHandle, marker: Path}

proc failure(detail: Str) -> Error {
  xp.TestError.Failed(detail)
}

proc sha256(data: Bytes) -> Str {
  hash.sha256(data).hex()
}

proc le(value: Int, width: Int) -> List[Int] {
  var found: List[Int] = []
  var rest = value
  for _ in range(width) {
    found = found.push(rest.bit_and(255))
    rest = rest / 256
  }
  found
}

proc ints(values: List[Int]) -> Result[Bytes, Error] {
  Ok(bytes.from_ints(values)?)
}

proc wheel(modules: Map[Bytes], links: List[Str], file_mode: Int) -> Result[Bytes, Error] {
  let names = [pair.key for pair in modules] |> sort() |> collect()
  var pieces: List[Bytes] = []
  var central: List[Bytes] = []
  var offset = 0
  for name in names {
    let body = modules.get(name)?
    let name_bytes = bytes.from_text(name)
    let kind_mode = if name in links { S_IFLNK.bit_or(0o777) } else { S_IFREG.bit_or(file_mode) }
    let attrs = kind_mode * 65536
    let crc = hash.crc32(body)
    let fields = le(20, 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(33, 2) + le(crc, 4) + le(body.len(), 4) + le(body.len(), 4) + le(name_bytes.len(), 2) + le(0, 2)
    let local = bytes.concat([ints([80, 75, 3, 4] + fields)?, name_bytes, body])
    let entry = [80, 75, 1, 2] + le(788, 2) + le(20, 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(33, 2) + le(crc, 4) + le(body.len(), 4) + le(body.len(), 4) + le(name_bytes.len(), 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(attrs, 4) + le(offset, 4)
    central = central.push(bytes.concat([ints(entry)?, name_bytes]))
    pieces = pieces.push(local)
    offset += local.len()
  }
  let directory = bytes.concat(central)
  let ending = [80, 75, 5, 6] + le(0, 2) + le(0, 2) + le(names.len(), 2) + le(names.len(), 2) + le(directory.len(), 4) + le(offset, 4) + le(0, 2)
  Ok(bytes.concat(pieces + [directory, ints(ending)?]))
}

proc library_lock(body: Bytes, modules: Map[Bytes], kind: Str = "wheel", size: Int? = null, digest: Str? = null, url: Str = WHEEL_URL) -> Result[Str, Error] {
  let actual_size = size ?? body.len()
  let actual_digest = digest ?? sha256(body)
  var lock = f"{kind} {url} {actual_size} {actual_digest}\n"
  let names = [pair.key for pair in modules] |> sort() |> collect()
  for name in names {
    lock += f"module {name} {sha256(modules.get(name)?)}\n"
  }
  Ok(lock)
}

proc merge_bytes(left: Map[Bytes], right: Map[Bytes]) -> Map[Bytes] {
  var found = left
  for pair in right { found = found.set(pair.key, pair.value) }
  found
}

proc env_merge(base: Map[Str], extra: Map[Str]) -> Map[Str] {
  var found = base
  for pair in extra { found = found.set(pair.key, pair.value) }
  found
}

proc env_bytes(found: Map[Str]) -> Result[Map[Str, Bytes], Error] {
  var bytes_found: Map[Str, Bytes] = {}
  for pair in found { bytes_found = bytes_found.set(pair.key, bytes.from_text(pair.value)) }
  Ok(bytes_found)
}

proc triple_for(sysname: Str, machine: Str) -> Str {
  return "aarch64-apple-darwin" when sysname == "Darwin" and machine == "arm64"
  return "x86_64-unknown-linux-musl" when sysname == "Linux" and machine == "x86_64"
  return "aarch64-unknown-linux-musl" when sysname == "Linux" and (machine == "aarch64" or machine == "arm64")
  ""
}

proc other_triple(triple: Str) -> Str {
  for item in TRIPLES {
    if item != triple { return item }
  }
  "aarch64-apple-darwin"
}

proc script(location: Path, text: Str) -> Result[Unit, Error] {
  location.write(text)?
  location.chmod(0o755)?
  Ok()
}

proc copy_file_mode(source: Path, dest: Path) -> Result[Unit, Error] {
  let stat = fs.stat(source)?
  let mode = stat.mode.bit_and(0o7777)
  let _ = fs.copy_file(source, dest, mode: mode, overwrite: true)?
  dest.chmod(mode)?
  Ok()
}

proc serve(layout: Layout, urls: Map[Any]) -> Result[Unit, Error] {
  layout.urls.write(json.encode(urls)?)?
  Ok()
}

proc serve_empty(layout: Layout) -> Result[Unit, Error] {
  layout.urls.write("{}")?
  Ok()
}

proc serve_path(layout: Layout, url: Str) -> Result[Unit, Error] {
  var urls: Map[Any] = {}
  urls = urls.set(url, {path: layout.served.display()})
  serve(layout, urls)
}

proc serve_location(layout: Layout, url: Str, location: Str) -> Result[Unit, Error] {
  var urls: Map[Any] = {}
  urls = urls.set(url, {location: location})
  serve(layout, urls)
}

proc pin(layout: Layout, runtime: Str, library: Str) -> Result[Layout, Error] {
  fp"{layout.checkout}/bootstrap/xsh-runtime.lock".write(runtime)?
  fp"{layout.checkout}/bootstrap/xsh-library.lock".write(library)?
  Ok({...layout, runtime_row: runtime, library_key: sha256(bytes.from_text(library))})
}

proc library_of(layout: Layout) -> Path {
  fp"{layout.cache}/buildlib-{layout.library_key}"
}

proc stages(layout: Layout) -> Result[List[Str], Error] {
  match fs.stat(layout.cache, follow_symlinks: true) {
    Ok(stat) => {
      if stat.kind != "dir" { return Ok([]) }
      var names: List[Str] = []
      for entry in fs.children(layout.cache)? |> collect() {
        if entry.name.starts_with(".") { names = names.push(entry.name) }
      }
      Ok(names |> sort() |> collect())
    }
    Err(_) => Ok([])
  }
}

proc directory_map(directory: Path) -> Result[Map[Bytes], Error] {
  var found: Map[Bytes] = {}
  for entry in fs.children(directory)? |> collect() {
    found = found.set(entry.name, entry.path.read_bytes()?)
  }
  Ok(found)
}

proc published(layout: Layout) -> Result[Map[Bytes], Error] {
  directory_map(library_of(layout))
}

proc same_bytes_map(label: Str, got: Map[Bytes], want: Map[Bytes]) -> Result[Unit, Error] {
  let got_names = [pair.key for pair in got] |> sort() |> collect()
  let want_names = [pair.key for pair in want] |> sort() |> collect()
  xp.same_json(f"{label} names", got_names, want_names)?
  for name in want_names {
    xp.expect(got.get(name)? == want.get(name)?, f"{label}: {name} content differs")?
  }
  Ok()
}

proc assert_library(layout: Layout) -> Result[Unit, Error] {
  let got = published(layout)?
  same_bytes_map("published library", got, layout.modules)?
  xp.same_json("stages", stages(layout)?, [])
}

proc assert_refused(layout: Layout, ran: xp.Run, reason: Str) -> Result[Unit, Error] {
  xp.has("refusal", ran.err, reason)?
  let library = library_of(layout)
  xp.expect(xp.kind_at(library) == "", f"library was published at {library}")?
  xp.same_json("stages", stages(layout)?, [])
}

proc shim_text(name: Str, calls: Path) -> Str {
  let template = r"""#!/bin/sh
printf "%s\n" "NAME $*" >> "CALLS"
exit 97
"""
  template.replace("NAME", with: name).replace("CALLS", with: calls.display())
}

proc calls_absent(layout: Layout) -> Result[Unit, Error] {
  xp.expect(!xp.has_entry(layout.calls), "a shimmed downloader or interpreter was called")
}

proc setup(c: xp.Case) -> Result[Layout, Error] {
  let known = xp.runtime()?
  let uname = system.uname()?
  let triple = triple_for(uname.sysname, uname.machine)
  xp.expect(triple != "", f"no XSH target for this host: {uname.sysname} {uname.machine}")?
  let checkout = fp"{c.root}/usr"
  fp"{checkout}/tools/sync".mkdir(parents: true)?
  fp"{checkout}/bootstrap".mkdir()?
  fp"{checkout}/host/alpine".mkdir(parents: true)?
  let source = xp.source()?
  let repository = xp.repository()?
  for name in ["sync", "harnesses.json"] {
    copy_file_mode(fp"{repository}/{name}", fp"{checkout}/{name}")?
  }
  for name in ["xsh-run", "xsh-library-run"] {
    copy_file_mode(fp"{repository}/bootstrap/{name}", fp"{checkout}/bootstrap/{name}")?
  }
  for entry in fs.children(source)? |> collect() {
    if entry.kind == "file" and (entry.name.ends_with(".xsh") or entry.name == "tools.lock.json") {
      copy_file_mode(entry.path, fp"{checkout}/tools/sync/{entry.name}")?
    }
  }
  copy_file_mode(fp"{repository}/host/alpine/tools-server.txt", fp"{checkout}/host/alpine/tools-server.txt")?
  let host = fp"{c.root}/host-root"
  host.mkdir()?
  let home = fp"{c.root}/home"
  home.mkdir()?
  let bin = fp"{c.root}/bin"
  bin.mkdir()?
  let calls = fp"{c.root}/calls"
  for name in ["curl", "python", "python3", "python3.15"] {
    script(fp"{bin}/{name}", shim_text(name, calls))?
  }
  script(fp"{checkout}/bootstrap/buildlib-run", shim_text("buildlib-run", calls))?
  let served = fp"{c.root}/served.whl"
  let urls = fp"{c.root}/urls.json"
  let runtime = Path(known.exe).read_bytes()?
  let runtime_digest = sha256(runtime)
  let revision = "0000000000000000000000000000000000000000"
  let runtime_row = f"{triple} https://xsh.invalid/xsh {runtime.len()} {runtime_digest} {revision}\n"
  var modules: Map[Bytes] = {}
  for entry in fs.children(Path(known.library), ordered: true)? |> collect() {
    if entry.kind == "file" and entry.name.ends_with(".xsh") and !entry.name.ends_with("_test.xsh") {
      modules = modules.set(entry.name, entry.path.read_bytes()?)
    }
  }
  var members: Map[Bytes] = {}
  for pair in modules {
    members = members.set(f"buildlib/xsh/{pair.key}", pair.value)
  }
  var with_extras = members
  with_extras = with_extras.set("buildlib/__init__.py", bytes.from_text(""))
  with_extras = with_extras.set("buildlib/xsh/check_graph_test.xsh", bytes.from_text("unpinned"))
  let built = wheel(with_extras, [], 0o644)?
  served.write(built)?
  var initial_urls: Map[Any] = {}
  initial_urls = initial_urls.set(WHEEL_URL, {path: served.display()})
  urls.write(json.encode(initial_urls)?)?
  let cache = fp"{home}/.cache/usr-xsh"
  let env = xp.environment(c.root, {SYNC_XSH_ASSET: known.exe, SYNC_XSH_OFFLINE_URLS: urls.display()}, search: [bin])?
  var layout = Layout(
    root: c.root,
    checkout: checkout,
    host: host,
    home: home,
    bin: bin,
    calls: calls,
    urls: urls,
    served: served,
    cache: cache,
    env: env,
    runtime_row: runtime_row,
    runtime_digest: runtime_digest,
    modules: modules,
    members: members,
    wheel: built,
    library_key: "",
    triple: triple,
  )
  let lock = library_lock(built, modules)?
  layout = pin(layout, runtime_row, lock)?
  Ok(layout)
}

proc launch_env(c: xp.Case, layout: Layout, arguments: List[Str], environment: Map[Str], unchecked: List[Str] = [], limit: Duration = 300s) -> Result[xp.Run, Error] {
  xp.verify(environment, c.root, unchecked)?
  xp.exec(["/bin/sh", f"{layout.checkout}/sync"] + arguments, environment, xp.repository()?, limit: limit)
}

proc launch(c: xp.Case, layout: Layout, arguments: List[Str], extra: Map[Str] = {}, unchecked: List[Str] = []) -> Result[xp.Run, Error] {
  launch_env(c, layout, arguments, env_merge(layout.env, extra), unchecked, 300s)
}

proc sync_at(c: xp.Case, layout: Layout, arguments: List[Str], status: Int, extra: Map[Str] = {}, unchecked: List[Str] = []) -> Result[xp.Run, Error] {
  let ran = launch(c, layout, arguments, extra, unchecked)?
  if ran.code != status {
    let words = arguments.join(separator: " ")
    return Err(failure(f"sync {words} exited {ran.code}, wanted {status}: {ran.out}{ran.err}"))
  }
  Ok(ran)
}

proc warm_launch(c: xp.Case, layout: Layout, arguments: List[Str]) -> Result[xp.Run, Error] {
  let environment = layout.env.remove("SYNC_XSH_ASSET")
  launch_env(c, layout, arguments, environment)
}

proc reference_list(c: xp.Case, layout: Layout) -> Result[Str, Error] {
  let known = xp.runtime()?
  var environment = layout.env.remove("SYNC_XSH_ASSET")
  environment = environment.set("SYNC_FD_XSH", known.exe)
  environment = environment.set("SYNC_FD_XSH_ENTRY", f"{known.library}/install.xsh")
  let ran = launch_env(c, layout, ["list"], environment, [], 300s)?
  xp.expect(ran.code == 0, f"reference list exited {ran.code}: {ran.err}")?
  Ok(ran.out)
}

proc use_cache(layout: Layout, name: Str) -> Layout {
  let cache = fp"{layout.root}/caches/{name}"
  let env = layout.env.set("SYNC_XSH_CACHE", cache.display())
  {...layout, cache: cache, env: env}
}

proc busybox_sh() -> Bool {
  match Path("/bin/sh").resolve() {
    Ok(found) => found.display().ends_with("busybox")
    Err(_) => false
  }
}

proc died_by(signal_name: Str) -> Result[Int, Error] {
  let number = process.signal(signal_name)?.number
  if busybox_sh() and number == 3 { return Ok(128 + number) }
  Ok(0 - number)
}

proc start_process(c: xp.Case, layout: Layout, label: Str, environment: Map[Str]) -> Result[Launch, Error] {
  let out = fp"{c.root}/{label}.out"
  let err = fp"{c.root}/{label}.err"
  let bytes_env = env_bytes(environment)?
  let plan = process.command_argv(
    "sh",
    ["sh", f"{layout.checkout}/sync", "list"],
    cwd: xp.repository()?,
    env: bytes_env,
    env_clear: true,
    stdin: b"",
    stdout: out,
    stderr: err,
    new_session: true,
  )
  let handle = spawn plan?
  Ok(Launch(handle: handle, out: out, err: err))
}

proc process_table() -> Result[Map[Int, ProcRow], Error] {
  var found: Map[Int, ProcRow] = {}
  for row in process.list()? |> collect() {
    found = found.set(row.pid, ProcRow(parent: row.parent_pid, argv: row.argv, started: row.start_time))
  }
  Ok(found)
}

proc descendants(pid: Int) -> Result[List[Child], Error] {
  let table = process_table()?
  var found: List[Child] = []
  var pending: List[Int] = [pid]
  while pending.len() > 0 {
    let parent = pending[pending.len() - 1]
    pending = pending[0..pending.len() - 1]
    for pair in table {
      if pair.value.parent == parent {
        found = found.push(Child(pid: pair.key, started: pair.value.started, argv: pair.value.argv))
        pending = pending.push(pair.key)
      }
    }
  }
  Ok(found)
}

proc assert_gone(c: xp.Case, children: List[Child]) -> Result[Unit, Error] {
  let deadline = time.monotonic()? + 30000000000
  var survivors = children
  while survivors.len() > 0 and time.monotonic()? < deadline {
    let table = process_table()?
    var remaining: List[Child] = []
    for child in survivors {
      let alive = match table.get(child.pid) {
        Ok(row) => row.started == child.started and row.argv == child.argv
        Err(_) => false
      }
      if alive { remaining = remaining.push(child) }
    }
    survivors = remaining
    if survivors.len() > 0 { time.sleep(50ms)? }
  }
  xp.expect(survivors.len() == 0, "processes outlived the launcher by 30 s")?
  Ok()
}

proc status_code(status: Status) -> Result[Int, Error] {
  if status.signaled() { return Ok(0 - status.signal_number()?) }
  Ok(status.exit_code()?)
}

proc signal_launch(launch: Launch, signal_name: Str, group: Bool) -> Result[Signalled, Error] {
  if group {
    let _ = process.kill_group(launch.handle.pid, signal_name)?
  } else {
    let _ = process.kill(launch.handle.pid, signal: signal_name)?
  }
  let finished = process.wait_timeout([launch.handle], 30s)?
  if let done = finished {
    let code = status_code(done.status)?
    let err = launch.err.read_text()?
    return Ok(Signalled(code: code, err: err))
  }
  let left = descendants(launch.handle.pid)?
  let _ = process.kill_group(launch.handle.pid, "KILL")
  let wait_out = launch.out.read_text()?
  let wait_err = launch.err.read_text()?
  let _ = launch.handle.cancel(signal: "KILL", kill_after: 0ms)
  return Err(failure(f"the launcher outlived SIG{signal_name}; still running {left.len()} processes: {wait_out}{wait_err}"))
}

proc wait_for_file(launch: Launch, path: Path, seconds: Int, missing: Str) -> Result[Unit, Error] {
  let deadline = time.monotonic()? + seconds * 1000000000
  while !xp.has_file(path) {
    let finished = process.wait_timeout([launch.handle], 0ms)?
    if finished != null {
      let _ = process.kill_group(launch.handle.pid, "KILL")
      let out = launch.out.read_text()?
      let err = launch.err.read_text()?
      return Err(failure(f"{missing}: {out}{err}"))
    }
    if time.monotonic()? > deadline {
      let _ = process.kill_group(launch.handle.pid, "KILL")
      let out = launch.out.read_text()?
      let err = launch.err.read_text()?
      return Err(failure(f"{missing}: {out}{err}"))
    }
    time.sleep(50ms)?
  }
  Ok()
}

proc remove_tree(path: Path) -> Result[Unit, Error] {
  let _ = run.capture --text rm -rf -- $path
  Ok()
}

proc copy_tree(source: Path, dest: Path) -> Result[Unit, Error] {
  let _ = fs.copy_tree(source, dest)?
  Ok()
}

proc cold_fetch_warm_launch(c: xp.Case) -> Result[Unit, Error] {
  let layout = setup(c)?
  let cold = sync_at(c, layout, ["list"], 0)?
  assert_library(layout)?
  let reference = reference_list(c, layout)?
  xp.same("cold list output", cold.out, reference)?
  serve_empty(layout)?
  let warm = warm_launch(c, layout, ["list"])?
  xp.expect(warm.code == 0 and warm.out == cold.out, f"warm launch exited {warm.code} with different output: {warm.err}")?
  calls_absent(layout)?
  Ok()
}

proc launchers_supply_path(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  let _ = sync_at(c, layout, ["list"], 0)?
  let entry = fp"{layout.checkout}/tools/sync/path_driver.xsh"
  entry.write("print env.get(\"PATH\")?\n")?
  let launchers: List[Launcher] = [
    {name: "xsh-run", args: [f"{layout.checkout}/bootstrap/xsh-runtime.lock", entry.display()]},
    {name: "xsh-library-run", args: [f"{layout.checkout}/bootstrap/xsh-runtime.lock", f"{layout.checkout}/bootstrap/xsh-library.lock", entry.display()]},
  ]
  let environment = layout.env.set("PATH", "/usr/bin:/bin")
  xp.verify(environment, c.root)?
  for launcher in launchers {
    let ran = xp.exec(["/bin/sh", f"{layout.checkout}/bootstrap/{launcher.name}", layout.triple] + launcher.args, environment, xp.repository()?, limit: 300s)?
    xp.expect(ran.code == 0, f"{launcher.name} exited {ran.code}: {ran.err}")?
    let entries = ran.out.trim().split(":")
    xp.expect(entries.len() >= 2, f"{launcher.name} printed no PATH: {ran.out}")?
    xp.same_json(f"{launcher.name} PATH prefix", entries[0..2], ["/usr/bin", "/bin"])?
    xp.expect("/usr/sbin" in entries, f"{launcher.name} PATH lacks /usr/sbin: {ran.out}")?
    xp.expect("/sbin" in entries, f"{launcher.name} PATH lacks /sbin: {ran.out}")?
  }
  Ok()
}

proc install_mode_from_host_root(c: xp.Case) -> Result[Unit, Error] {
  let layout = setup(c)?
  let desktop = sync_at(c, layout, ["list"], 0)?
  fp"{layout.host}/etc/home".mkdir(parents: true)?
  fp"{layout.host}/etc/home/install-mode".write("server\n")?
  let server = sync_at(c, layout, ["list"], 0)?
  let reference = reference_list(c, layout)?
  xp.same("server install mode output", server.out, reference)?
  xp.expect(server.out != desktop.out, "the host-root install mode did not change the list output")?
  Ok()
}

proc preseeded_library_needs_no_fetch(c: xp.Case) -> Result[Unit, Error] {
  let layout = setup(c)?
  serve_empty(layout)?
  let relative = sync_at(c, layout, ["list"], 1, {SYNC_XSH_LIBRARY_ASSET: "preseed.whl"})?
  assert_refused(layout, relative, "SYNC_XSH_LIBRARY_ASSET must be an absolute path")?
  let preseed = fp"{c.root}/preseed.whl"
  preseed.write(layout.wheel)?
  let _ = sync_at(c, layout, ["list"], 0, {SYNC_XSH_LIBRARY_ASSET: preseed.display()})?
  assert_library(layout)?
  Ok()
}

proc archive_lock_acquires_and_warms(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  var archive_modules = layout.modules
  archive_modules = archive_modules.set("buildlib/xsh/check_graph_test.xsh", bytes.from_text("unpinned"))
  let archive = wheel(archive_modules, [], 0o644)?
  layout.served.write(archive)?
  serve_path(layout, ARCHIVE_URL)?
  let lock = library_lock(archive, layout.modules, kind: "archive", url: ARCHIVE_URL)?
  layout = pin(layout, layout.runtime_row, lock)?
  let cold = sync_at(c, layout, ["list"], 0)?
  assert_library(layout)?
  let reference = reference_list(c, layout)?
  xp.same("archive cold list output", cold.out, reference)?
  serve_empty(layout)?
  let warm = warm_launch(c, layout, ["list"])?
  xp.expect(warm.code == 0 and warm.out == cold.out, f"archive warm launch exited {warm.code} with different output: {warm.err}")?
  calls_absent(layout)?
  Ok()
}

proc archive_wrong_digest_or_module(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  let archive = wheel(layout.modules, [], 0o644)?
  layout.served.write(archive)?
  serve_path(layout, ARCHIVE_URL)?
  layout = pin(layout, layout.runtime_row, library_lock(archive, layout.modules, kind: "archive", digest: "0000000000000000000000000000000000000000000000000000000000000000", url: ARCHIVE_URL)?)?
  let wrong_digest = sync_at(c, layout, ["list"], 1)?
  assert_refused(layout, wrong_digest, "library size or SHA-256 mismatch")?
  layout = pin(layout, layout.runtime_row, library_lock(archive, layout.modules, kind: "archive", url: ARCHIVE_URL)?)?
  let good_lock = fp"{layout.checkout}/bootstrap/xsh-library.lock".read_text()?
  let changed = good_lock.replace(sha256(layout.modules.get("tool_cache.xsh")?), with: "0000000000000000000000000000000000000000000000000000000000000000")
  layout = pin(layout, layout.runtime_row, changed)?
  let wrong_module = sync_at(c, layout, ["list"], 1)?
  assert_refused(layout, wrong_module, "tool_cache.xsh SHA-256 differs from the lock")?
  layout = pin(layout, layout.runtime_row, library_lock(archive, layout.modules, kind: "archive", size: archive.len() + 1, url: ARCHIVE_URL)?)?
  let wrong_size = sync_at(c, layout, ["list"], 1)?
  assert_refused(layout, wrong_size, "library size or SHA-256 mismatch")?
  Ok()
}

proc archive_missing_module(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  let partial = layout.modules.remove("tool_cache.xsh")
  let archive = wheel(partial, [], 0o644)?
  layout.served.write(archive)?
  serve_path(layout, ARCHIVE_URL)?
  layout = pin(layout, layout.runtime_row, library_lock(archive, layout.modules, kind: "archive", url: ARCHIVE_URL)?)?
  let ran = sync_at(c, layout, ["list"], 1)?
  assert_refused(layout, ran, "modules differ from the lock")?
  Ok()
}

proc wrong_size_digest_truncated(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  let cases = [
    {name: "size", lock: library_lock(layout.wheel, layout.modules, size: layout.wheel.len() + 1)?, body: layout.wheel},
    {name: "digest", lock: library_lock(layout.wheel, layout.modules, digest: "0000000000000000000000000000000000000000000000000000000000000000")?, body: layout.wheel},
    {name: "truncated", lock: library_lock(layout.wheel, layout.modules)?, body: layout.wheel[0..layout.wheel.len() - 100]},
  ]
  for entry in cases {
    layout = pin(layout, layout.runtime_row, entry.lock)?
    layout.served.write(entry.body)?
    let ran = sync_at(c, layout, ["list"], 1)?
    assert_refused(layout, ran, "library size or SHA-256 mismatch")?
  }
  layout.served.write(bytes.concat([layout.wheel, bytes.from_text("x")]))?
  layout = pin(layout, layout.runtime_row, library_lock(layout.wheel, layout.modules)?)?
  let oversized = sync_at(c, layout, ["list"], 1)?
  assert_refused(layout, oversized, f"response body exceeds {layout.wheel.len()} bytes")?
  Ok()
}

proc module_digest_mismatch(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  let lock = library_lock(layout.wheel, layout.modules)?
  let changed = lock.replace(sha256(layout.modules.get("tool_cache.xsh")?), with: "0000000000000000000000000000000000000000000000000000000000000000")
  layout = pin(layout, layout.runtime_row, changed)?
  let ran = sync_at(c, layout, ["list"], 1)?
  assert_refused(layout, ran, "tool_cache.xsh SHA-256 differs from the lock")?
  Ok()
}

proc corrupt_entry(layout: Layout, name: Str, copy: Path, target: Path) -> Result[Unit, Error] {
  let library = library_of(layout)
  match name {
    "modified" => {
      let original = target.read_bytes()?
      target.write(bytes.concat([original[0..original.len() - 1], bytes.from_text("#")]))?
    }
    "missing" => target.unlink()?
    "extra" => fp"{library}/extra.xsh".write("")?
    "hidden" => fp"{library}/.extra".write("")?
    "missing plus hidden" => target.rename(to: fp"{library}/.check_graph.xsh")?
    "missing plus extra" => target.rename(to: fp"{library}/other.xsh")?
    "linked file" => {
      target.unlink()?
      target.symlink(to: fp"{copy}/check_graph.xsh")?
    }
    "directory" => {
      target.unlink()?
      target.mkdir()?
    }
    else => return Err(failure(f"unknown corruption {name}"))
  }
  Ok()
}

proc symlinked_and_corrupted_cache(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  let _ = sync_at(c, layout, ["list"], 0)?
  let library = library_of(layout)
  let copy = fp"{c.root}/copy"
  copy_tree(library, copy)?
  let target = fp"{library}/check_graph.xsh"
  let names = ["modified", "missing", "extra", "hidden", "missing plus hidden", "missing plus extra", "linked file", "directory"]
  for name in names {
    corrupt_entry(layout, name, copy, target)?
    let ran = sync_at(c, layout, ["list"], 1)?
    xp.has(f"corrupt {name}", ran.err, f"corrupt cached library: remove {library} and retry")?
    remove_tree(library)?
    copy_tree(copy, library)?
  }
  remove_tree(library)?
  library.symlink(to: copy)?
  let linked = sync_at(c, layout, ["list"], 1)?
  xp.has("symlink library", linked.err, "cached library is a symlink")?
  library.unlink()?
  let real_cache = fp"{c.root}/real-cache"
  layout.cache.rename(to: real_cache)?
  layout.cache.symlink(to: real_cache)?
  let linked_cache = sync_at(c, layout, ["list"], 1)?
  xp.has("symlink cache", linked_cache.err, "runtime cache is a symlink")?
  Ok()
}

proc lock_change_selects_new_library(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  let _ = sync_at(c, layout, ["list"], 0)?
  let old = library_of(layout)
  let lock = library_lock(layout.wheel, layout.modules)?
  let lines = [line for line in lock.split("\n") if line != ""]
  var reordered = lines[0] + "\n"
  var index = lines.len() - 1
  while index >= 1 {
    reordered = reordered + lines[index] + "\n"
    index -= 1
  }
  layout = pin(layout, layout.runtime_row, reordered)?
  xp.expect(library_of(layout).display() != old.display(), "a changed lock selected the same library")?
  let _ = sync_at(c, layout, ["list"], 0)?
  assert_library(layout)?
  let old_published = directory_map(old)?
  same_bytes_map("old library", old_published, layout.modules)?
  let dropped = layout.modules.remove("readiness.xsh")
  layout = pin(layout, layout.runtime_row, library_lock(layout.wheel, dropped)?)?
  let ran = launch(c, layout, ["list"], {}, [])?
  xp.lacks("dropped module run", ran.err, "corrupt cached library")?
  let published_now = published(layout)?
  same_bytes_map("dropped library", published_now, dropped)?
  Ok()
}

proc escaping_members(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  var parent_members = layout.members
  parent_members = parent_members.set("buildlib/xsh/../../../../escape.xsh", bytes.from_text("escaped"))
  let parent_body = wheel(parent_members, [], 0o644)?
  var absolute_members = layout.members
  absolute_members = absolute_members.set(f"/{c.root}/absolute.xsh", bytes.from_text("escaped"))
  let absolute_body = wheel(absolute_members, [], 0o644)?
  var link_members = layout.members
  link_members = link_members.set("buildlib/xsh/check_graph.xsh", bytes.from_text("../../../../escape.xsh"))
  let link_body = wheel(link_members, ["buildlib/xsh/check_graph.xsh"], 0o644)?
  let hostile = [
    {name: "parent", body: parent_body},
    {name: "absolute", body: absolute_body},
    {name: "symlink", body: link_body},
  ]
  for entry in hostile {
    layout.served.write(entry.body)?
    layout = pin(layout, layout.runtime_row, library_lock(entry.body, layout.modules)?)?
    let ran = sync_at(c, layout, ["list"], 1)?
    assert_refused(layout, ran, "buildlib XSH library acquisition failed")?
    var escaped: List[Str] = []
    for found in fs.walk(c.root, hidden: true, gitignore: false)? |> collect() {
      if found.name == "escape.xsh" or found.name == "absolute.xsh" {
        escaped = escaped.push(found.path.display())
      }
    }
    xp.same_json(f"escaped files for {entry.name}", escaped, [])?
  }
  Ok()
}

proc unlisted_or_missing_modules(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  let partial = layout.modules.remove("tool_cache.xsh")
  var wrapped: Map[Bytes] = {}
  for pair in partial { wrapped = wrapped.set(f"buildlib/xsh/{pair.key}", pair.value) }
  let body = wheel(wrapped, [], 0o644)?
  layout.served.write(body)?
  layout = pin(layout, layout.runtime_row, library_lock(body, layout.modules)?)?
  let ran = sync_at(c, layout, ["list"], 1)?
  assert_refused(layout, ran, "modules differ from the lock")?
  Ok()
}

proc malformed_locks(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  let digest = sha256(layout.wheel)
  let module = sha256(layout.modules.get("buildlib.xsh")?)
  let size = f"{layout.wheel.len()}"
  let zero_digest = "0000000000000000000000000000000000000000000000000000000000000000"
  let cases = [
    {name: "http URL", fields: ["http://pypi.invalid/w.whl", size, digest, "buildlib.xsh", module], reason: "library URL must use HTTPS"},
    {name: "zero size", fields: [WHEEL_URL, "0", digest, "buildlib.xsh", module], reason: "invalid library size"},
    {name: "padded size", fields: [WHEEL_URL, "0" + size, digest, "buildlib.xsh", module], reason: "invalid library size"},
    {name: "uppercase digest", fields: [WHEEL_URL, size, digest.upper(), "buildlib.xsh", module], reason: "invalid library SHA-256"},
    {name: "CRLF wheel row", fields: [WHEEL_URL, size, digest + "\r", "buildlib.xsh", module], reason: "invalid library SHA-256"},
    {name: "parent module", fields: [WHEEL_URL, size, digest, "../x.xsh", module], reason: "invalid library module name: ../x.xsh"},
    {name: "hidden module", fields: [WHEEL_URL, size, digest, ".x.xsh", module], reason: "invalid library module name: .x.xsh"},
    {name: "foreign module", fields: [WHEEL_URL, size, digest, "x.py", module], reason: "invalid library module name: x.py"},
    {name: "shell module", fields: [WHEEL_URL, size, digest, "a$b.xsh", module], reason: "invalid library module name: a$b.xsh"},
    {name: "short module digest", fields: [WHEEL_URL, size, digest, "buildlib.xsh", module[0..module.byte_len() - 1]], reason: "invalid SHA-256 for library module buildlib.xsh"},
    {name: "CRLF module row", fields: [WHEEL_URL, size, digest, "buildlib.xsh", module + "\r"], reason: "invalid SHA-256 for library module buildlib.xsh"},
    {name: "duplicate module", fields: [WHEEL_URL, size, digest, "buildlib.xsh", module, "buildlib.xsh", module], reason: "duplicate library module: buildlib.xsh"},
  ]
  let known = xp.runtime()?
  for entry in cases {
    let fields = entry.fields
    var lock = f"wheel {fields[0]} {fields[1]} {fields[2]}\n"
    var index = 3
    while index < fields.len() {
      lock += f"module {fields[index]} {fields[index + 1]}\n"
      index += 2
    }
    layout = pin(layout, layout.runtime_row, lock)?
    let launched = sync_at(c, layout, ["list"], 1)?
    let lines = launched.err.split("\n")
    let nonempty = [line for line in lines if line != ""]
    xp.same(f"{entry.name} launcher stderr", nonempty[nonempty.len() - 1], f"xsh-library-run: {entry.reason}")?
    xp.expect(!xp.has_entry(layout.cache), f"{entry.name}: launcher created the runtime cache")?
    let direct = xp.exec([known.exe, f"{layout.checkout}/tools/sync/sync_library.xsh", "--", f"{c.root}/stage", f"{c.root}/dest"] + fields, layout.env, xp.repository()?, limit: 120s)?
    xp.same_int(f"{entry.name} direct exit", direct.code, 2)?
    xp.same(f"{entry.name} direct stderr", direct.err, f"sync_library: {entry.reason}\n")?
  }
  let valid = f"wheel {WHEEL_URL} {size} {digest}\nmodule buildlib.xsh {module}\n"
  let second = [
    {name: "duplicate wheel", lock: valid + f"wheel {WHEEL_URL} {size} {digest}\n", reason: "duplicate library wheel"},
    {name: "extra field", lock: valid.replace(module, with: module + " extra"), reason: "invalid library lock record"},
    {name: "unknown record", lock: valid + "runtime x\n", reason: "invalid library lock record: runtime"},
    {name: "no modules", lock: f"wheel {WHEEL_URL} {size} {digest}\n", reason: "no library modules pinned in"},
  ]
  for entry in second {
    layout = pin(layout, layout.runtime_row, entry.lock)?
    let ran = sync_at(c, layout, ["list"], 1)?
    xp.has(entry.name, ran.err, entry.reason)?
    xp.expect(!xp.has_entry(layout.cache), f"{entry.name}: launcher created the runtime cache")?
  }
  Ok()
}

proc published_private(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  let body = wheel(layout.members, [], 0o666)?
  layout.served.write(body)?
  layout = pin(layout, layout.runtime_row, library_lock(body, layout.modules)?)?
  let home = layout.home
  home.chmod(0o2755)?
  let probe = fp"{home}/probe"
  probe.mkdir()?
  let private_mode = 0o700.bit_or(xp.mode_at(probe)?.bit_and(SETGID))
  let _ = sync_at(c, layout, ["list"], 0)?
  assert_library(layout)?
  xp.same_int("cache mode", xp.mode_at(layout.cache)?, private_mode)?
  xp.same_int("library mode", xp.mode_at(library_of(layout))?, private_mode)?
  for entry in fs.children(library_of(layout))? |> collect() {
    xp.same_int(f"module mode {entry.name}", xp.mode_at(entry.path)?, 0o600)?
  }
  Ok()
}

proc foreign_writable_caches(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  let home_cache = fp"{layout.home}/.cache"
  home_cache.mkdir(parents: true)?
  home_cache.chmod(0o2755)?
  let _ = sync_at(c, layout, ["list"], 0)?
  let _ = sync_at(c, layout, ["list"], 0)?
  let library = library_of(layout)
  let module = fp"{library}/check_graph.xsh"
  let product = fp"{layout.cache}/{layout.runtime_digest}"
  let uid = unix.id()?.uid
  let cases = [
    {name: "cache", path: layout.cache, unsafe: 0o1777, reason: "runtime cache must be owned by uid"},
    {name: "library", path: library, unsafe: 0o777, reason: "cached library must be owned by uid"},
    {name: "module", path: module, unsafe: 0o666, reason: "cached library module must be owned by uid"},
    {name: "runtime", path: product, unsafe: 0o777, reason: "cached runtime must be owned by uid"},
  ]
  for entry in cases {
    let safe = xp.mode_at(entry.path)?
    entry.path.chmod(entry.unsafe)?
    let ran = sync_at(c, layout, ["list"], 1)?
    xp.has(entry.name, ran.err, f"{entry.reason} {uid} and not group- or world-writable: {entry.path}\n")?
    entry.path.chmod(safe)?
  }
  script(fp"{layout.bin}/id", "#!/bin/sh\necho 4242\n")?
  let wrong_owner = sync_at(c, layout, ["list"], 1)?
  xp.has("id shim", wrong_owner.err, f"runtime cache must be owned by uid 4242 and not group- or world-writable: {layout.cache}")?
  remove_tree(layout.cache)?
  let shared = fp"{c.root}/shared"
  shared.mkdir()?
  shared.chmod(0o1777)?
  let shared_run = sync_at(c, layout, ["list"], 1, {SYNC_XSH_CACHE: shared.display()})?
  xp.has("shared cache", shared_run.err, f"runtime cache must be owned by uid 4242 and not group- or world-writable: {shared}")?
  let entries = fs.children(shared)? |> collect()
  xp.same_json("shared entries", [entry.name for entry in entries], [])?
  Ok()
}

proc interrupted_runtime_fetch(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  let curl_script = r"""#!/bin/sh
echo "$$" > "$CURL_PIDS.part"
mv "$CURL_PIDS.part" "$CURL_PIDS"
exec sleep 120
"""
  script(fp"{layout.bin}/curl", curl_script)?
  for phase in ["library cold", "library warm"] {
    let phase_name = phase.split(" ")[1]
    for group in [false, true] {
      for signal_name in SIGNALS {
        let group_name = if group { "group" } else { "launcher" }
        let name = f"{phase_name}-{signal_name}-{group_name}"
        layout = use_cache(layout, name)
        let product = fp"{layout.cache}/{layout.runtime_digest}"
        if phase == "library warm" {
          let _ = sync_at(c, layout, ["list"], 0)?
          product.unlink()?
          fp"{product}.stamp".unlink()?
        }
        let pids = fp"{c.root}/{name}.pids"
        var environment = layout.env.remove("SYNC_XSH_ASSET")
        environment = environment.set("CURL_PIDS", pids.display())
        let started = start_process(c, layout, name, environment)?
        wait_for_file(started, pids, 120, "the runtime fetch never started")?
        let pid_text = pids.read_text()?
        xp.expect(pid_text.ends_with("\n"), "the curl shim did not record its pid")?
        let curl_pid = pid_text.trim().parse_int()?
        let children = descendants(started.handle.pid)?
        xp.expect(curl_pid in [child.pid for child in children], f"curl pid {curl_pid} is not among the launcher's descendants")?
        let signalled = signal_launch(started, signal_name, group)?
        xp.same_int(f"{name} exit", signalled.code, died_by(signal_name)?)?
        assert_gone(c, children)?
        xp.expect(xp.kind_at(product) == "", f"{name}: the runtime was published")?
        let visible = [item for item in stages(layout)? if !item.starts_with(".xsh-stamp")]
        xp.same_json(f"{name} stages", visible, [])?
        let library_exists = xp.kind_at(library_of(layout)) != ""
        xp.expect(library_exists == (phase == "library warm"), f"{name}: library existence was {library_exists}")?
      }
    }
  }
  Ok()
}

proc concurrent_first_launches(c: xp.Case) -> Result[Unit, Error] {
  let layout = setup(c)?
  let out1 = fp"{c.root}/first.out"
  let err1 = fp"{c.root}/first.err"
  let out2 = fp"{c.root}/second.out"
  let err2 = fp"{c.root}/second.err"
  let bytes_env = env_bytes(layout.env)?
  let command = process.command_argv(
    "sh",
    ["sh", f"{layout.checkout}/sync", "list"],
    cwd: xp.repository()?,
    env: bytes_env,
    env_clear: true,
    stdin: b"",
    stdout: out1,
    stderr: err1,
  )
  let second_command = process.command_argv(
    "sh",
    ["sh", f"{layout.checkout}/sync", "list"],
    cwd: xp.repository()?,
    env: bytes_env,
    env_clear: true,
    stdin: b"",
    stdout: out2,
    stderr: err2,
  )
  let first = spawn command?
  let second = spawn second_command?
  let statuses = wait [first, second]?
  let first_code = status_code(statuses[0])?
  let second_code = status_code(statuses[1])?
  xp.same_json("concurrent exits", [first_code, second_code], [0, 0])?
  let first_out = out1.read_text()?
  let second_out = out2.read_text()?
  xp.same("concurrent outputs", first_out, second_out)?
  assert_library(layout)?
  Ok()
}

proc retired_selector_and_incomplete_overrides(c: xp.Case) -> Result[Unit, Error] {
  let layout = setup(c)?
  for name in OPT_IN {
    for selector in ["xsh", "python", "fast"] {
      var extra: Map[Str] = {SYNC_EXECUTOR: selector}
      extra = extra.set(name, "/opt/in")
      let ran = sync_at(c, layout, ["list"], 2, extra, [name])?
      xp.has("retired selector", ran.err, "XSH is the only sync executor")?
    }
  }
  let incomplete = sync_at(c, layout, ["list"], 2, {SYNC_FD_XSH: "/opt/in"}, ["SYNC_FD_XSH"])?
  let lines = [line for line in incomplete.err.split("\n") if line != ""]
  xp.same("incomplete override", lines[lines.len() - 1], "sync: set both SYNC_FD_XSH and SYNC_FD_XSH_ENTRY to absolute paths")?
  xp.expect(!xp.has_entry(layout.cache), "the override failure created the runtime cache")?
  xp.expect(!xp.has_entry(layout.calls), "the override failure ran a shimmed downloader")?
  let usage = xp.exec(["/bin/sh", f"{layout.checkout}/bootstrap/xsh-library-run", "only", "three", "args"], layout.env, xp.repository()?, limit: 60s)?
  xp.same_int("usage exit", usage.code, 2)?
  Ok()
}

proc unpinned_or_unsupported_hosts(c: xp.Case) -> Result[Unit, Error] {
  var layout = setup(c)?
  let other = other_triple(layout.triple)
  let moved_row = layout.runtime_row.replace(layout.triple, with: other)
  layout = pin(layout, moved_row, library_lock(layout.wheel, layout.modules)?)?
  let unpinned = sync_at(c, layout, ["list"], 1)?
  xp.has("unpinned runtime", unpinned.err, f"no runtime pinned for {layout.triple} in {layout.checkout}/bootstrap/xsh-runtime.lock")?
  assert_refused(layout, unpinned, "buildlib XSH library acquisition failed")?
  layout = pin(layout, layout.runtime_row, "")?
  let no_library = sync_at(c, layout, ["list"], 1)?
  xp.has("no library pinned", no_library.err, "no buildlib XSH library pinned in")?
  let uname_shim = r"""#!/bin/sh
case "$1" in -m) echo riscv64 ;; *) echo Linux ;; esac
"""
  script(fp"{layout.bin}/uname", uname_shim)?
  let unsupported = sync_at(c, layout, ["list"], 2)?
  xp.has("unsupported host", unsupported.err, "unsupported XSH host: Linux riscv64")?
  Ok()
}

proc selected_path_executes_no_python(c: xp.Case) -> Result[Unit, Error] {
  let layout = setup(c)?
  let uname = system.uname()?
  let strace = if uname.sysname == "Linux" {
    match process.which("strace") {
      Ok(found) => found.display()
      Err(_) => ""
    }
  } else {
    ""
  }
  var executed: List[Str] = []
  for phase in ["cold", "warm"] {
    let trace = fp"{c.root}/{phase}.trace"
    let command = ["sh", f"{layout.checkout}/sync", "list"]
    let argv = if strace != "" { [strace, "-f", "-qq", "-e", "trace=execve", "-o", trace.display()] + command } else { command }
    let result = xp.exec(argv, layout.env, xp.repository()?, limit: 300s)?
    xp.expect(result.code == 0, f"selected path {phase} exited {result.code}: {result.err}")?
    if strace != "" {
      for line in trace.read_text()?.split("\n") {
        if "execve(" in line and "\"" in line {
          let pieces = line.split("\"")
          if pieces.len() > 1 { executed = executed.push(pieces[1]) }
        }
      }
    }
  }
  xp.expect(!xp.has_entry(layout.calls), "the selected path ran a shimmed interpreter or downloader")?
  let python_paths = [path for path in executed if Path(path).name().starts_with("python")]
  xp.same_json("executed python paths", python_paths, [])?
  if strace != "" {
    xp.expect(f"{layout.cache}/{layout.runtime_digest}" in executed, "strace did not run the cached runtime")?
  }
  Ok()
}

proc openssl_available() -> Result[Bool, Error] {
  match process.which("openssl") {
    Ok(_) => Ok(true)
    Err(_) => Ok(false)
  }
}

proc run_openssl(layout: Layout, directory: Path, arguments: List[Str]) -> Result[Unit, Error] {
  let ran = xp.exec(["openssl"] + arguments, layout.env, directory, limit: 60s)?
  let words = arguments.join(separator: " ")
  xp.expect(ran.code == 0, f"openssl {words} exited {ran.code}: {ran.err}")?
  Ok()
}

# The launcher of this layout sees a CPU older than x86-64-v3 and takes the portable lock; sync then downloads through the system curl.
proc on_old_cpu(layout: Layout) -> Result[Layout, Error] {
  fp"{layout.checkout}/bootstrap/xsh-runtime-portable.lock".write(layout.runtime_row)?
  let cpuinfo = fp"{layout.root}/cpuinfo"
  cpuinfo.write("flags\t\t: fpu sse2 ssse3 sse4_1\n")?
  script(fp"{layout.bin}/curl", f"#!/bin/sh\nexec '{process.which("curl")?}' \"$@\"\n")?
  Ok({...layout, env: layout.env.set("SYNC_CPUINFO", cpuinfo.display())})
}

proc old_cpu_sync(c: xp.Case) -> Result[Unit, Error] {
  let uname = system.uname()?
  if triple_for(uname.sysname, uname.machine) != "x86_64-unknown-linux-musl" {
    print "note: only x86-64 Linux has a runtime for an older CPU; case skipped"
    return Ok()
  }
  let layout = on_old_cpu(setup(c)?)?
  xp.same("list", sync_at(c, layout, ["list"], 0)?.out, "codex\nopencode\nish\nzzz\n")?
  let refused = sync_at(c, layout, ["tools", "rg", "bun"], 1)?
  xp.has("tools refusal", refused.err, "this CPU is older than x86-64-v3: Alpine packages provide rg (ripgrep); this CPU is older than x86-64-v3, which these are built for or run on: bun")?
  for arguments in [["bridge", "--json"], ["plan", "--json"]] {
    let report = json.decode(sync_at(c, layout, arguments, 0)?.out)?.require(Map[Any])?
    let tasks = report.get("tasks")?.require(List[Map[Str]])?
    let states = [f"{task.get("name")?} {task.get("state")?}" for task in tasks]
    let planned = if arguments[0] == "plan" { ["links current", "tool:codex apply", "tool:opencode apply", "tool:ish apply", "tool:zzz apply"] } else { [] }
    xp.same_json(arguments[0], states, planned + ["tools:alpine skipped", "tools:v3 skipped"])?
    xp.has("Alpine's part", tasks[tasks.len() - 2].get("detail")?, "fd (fd), rg (ripgrep), git (git), python3 (python3), uv (uv), gh (github-cli)")?
    xp.has("the rest", tasks[tasks.len() - 1].get("detail")?, "claude")?
  }
  Ok()
}

proc setup_https(c: xp.Case, layout: Layout) -> Result[Https, Error] {
  let directory = fp"{c.root}/tls"
  directory.mkdir()?
  fp"{directory}/ca.cnf".write("[req]\ndistinguished_name = dn\nx509_extensions = ca\nprompt = no\n[dn]\nCN = usr test CA\n[ca]\nbasicConstraints = critical,CA:TRUE\nkeyUsage = critical,keyCertSign,cRLSign\nsubjectKeyIdentifier = hash\n")?
  fp"{directory}/leaf.ext".write("subjectAltName=IP:127.0.0.1,DNS:localhost\nbasicConstraints=critical,CA:FALSE\nkeyUsage=critical,digitalSignature\nextendedKeyUsage=serverAuth\nauthorityKeyIdentifier=keyid\n")?
  let key = ["genpkey", "-algorithm", "EC", "-pkeyopt", "ec_paramgen_curve:P-256", "-pkeyopt", "ec_param_enc:named_curve"]
  run_openssl(layout, directory, key + ["-out", "ca.key"])?
  run_openssl(layout, directory, key + ["-out", "leaf.key"])?
  run_openssl(layout, directory, ["req", "-new", "-x509", "-sha256", "-config", "ca.cnf", "-key", "ca.key", "-out", "ca.pem", "-days", "2"])?
  run_openssl(layout, directory, ["req", "-new", "-sha256", "-key", "leaf.key", "-out", "leaf.csr", "-subj", "/CN=127.0.0.1"])?
  run_openssl(layout, directory, ["x509", "-req", "-sha256", "-in", "leaf.csr", "-CA", "ca.pem", "-CAkey", "ca.key", "-set_serial", "2", "-days", "2", "-extfile", "leaf.ext", "-out", "leaf.pem"])?
  let ca = fp"{directory}/ca.pem"
  let leaf = fp"{directory}/leaf.pem"
  let key_file = fp"{directory}/leaf.key"
  var https_env = layout.env.remove("SYNC_XSH_OFFLINE_URLS")
  https_env = https_env.set("SSL_CERT_FILE", ca.display())
  let https_layout = {...layout, env: https_env}
  let port_file = fp"{c.root}/server.port"
  let marker = fp"{c.root}/server.stalled"
  let server_out = fp"{c.root}/server.out"
  let server_err = fp"{c.root}/server.err"
  let known = xp.runtime()?
  let helper = fp"{https_layout.checkout}/tools/sync/xsh_acquire_server.xsh"
  let bytes_env = env_bytes(https_env)?
  let plan = process.command_argv(
    known.exe,
    [known.exe, helper.display(), port_file.display(), leaf.display(), key_file.display(), https_layout.served.display(), marker.display()],
    cwd: xp.repository()?,
    env: bytes_env,
    env_clear: true,
    stdin: b"",
    stdout: server_out,
    stderr: server_err,
  )
  let server = spawn plan?
  var port = 0
  let deadline = time.monotonic()? + 30000000000
  while port == 0 {
    if xp.has_file(port_file) {
      match port_file.read_text()?.trim().parse_int() {
        Ok(found) => { if found > 0 { port = found } }
        Err(_) => {}
      }
    }
    if port == 0 {
      let finished = process.wait_timeout([server], 0ms)?
      if finished != null {
        let err = server_err.read_text()?
        return Err(failure(f"the HTTPS fixture server exited before listening: {err}"))
      }
      if time.monotonic()? > deadline {
        let _ = server.cancel(signal: "KILL", kill_after: 0ms)
        let err = server_err.read_text()?
        return Err(failure(f"the HTTPS fixture server did not listen in 30 s: {err}"))
      }
      time.sleep(20ms)?
    }
  }
  let origin = f"https://127.0.0.1:{port}"
  Ok(Https(layout: https_layout, origin: origin, server: server, marker: marker))
}

proc pin_path(layout: Layout, origin: Str, path: Str) -> Result[Layout, Error] {
  let lock = library_lock(layout.wheel, layout.modules, url: f"{origin}{path}")?
  pin(layout, layout.runtime_row, lock)
}

proc start_stalled(c: xp.Case, https: Https, label: Str) -> Result[Launch, Error] {
  if xp.has_entry(https.marker) {
    let _ = https.marker.unlink()
  }
  let started = start_process(c, https.layout, label, https.layout.env)?
  let deadline = time.monotonic()? + 120000000000
  while !xp.has_entry(https.marker) {
    let finished = process.wait_timeout([started.handle], 0ms)?
    if finished != null {
      let _ = process.kill_group(started.handle.pid, "KILL")
      let out = started.out.read_text()?
      let err = started.err.read_text()?
      return Err(failure(f"acquisition never requested the stalled wheel: {out}{err}"))
    }
    if time.monotonic()? > deadline {
      let _ = process.kill_group(started.handle.pid, "KILL")
      let out = started.out.read_text()?
      let err = started.err.read_text()?
      return Err(failure(f"acquisition never requested the stalled wheel: {out}{err}"))
    }
    time.sleep(20ms)?
  }
  xp.same_int("stages during stalled fetch", stages(https.layout)?.len(), 1)?
  Ok(started)
}

proc https_redirects_followed(c: xp.Case, old_cpu: Bool = false) -> Result[Unit, Error] {
  guard openssl_available()? else {
    print "note: openssl creates the loopback server's test CA; HTTPS case skipped"
    return Ok()
  }
  let https = setup_https(c, if old_cpu { on_old_cpu(setup(c)?)? } else { setup(c)? })?
  defer { https.server.cancel(kill_after: 1s) }
  let layout = pin_path(https.layout, https.origin, "/absolute")?
  let _ = sync_at(c, layout, ["list"], 0)?
  assert_library(layout)?
  Ok()
}

proc https_bad_responses(c: xp.Case, old_cpu: Bool = false) -> Result[Unit, Error] {
  guard openssl_available()? else {
    print "note: openssl creates the loopback server's test CA; HTTPS case skipped"
    return Ok()
  }
  let https = setup_https(c, if old_cpu { on_old_cpu(setup(c)?)? } else { setup(c)? })?
  defer { https.server.cancel(kill_after: 1s) }
  let cases = [
    {path: "/missing", reason: "HTTP status 404"},
    {path: "/oversized", reason: f"exceeds {https.layout.wheel.len()} bytes"},
    {path: "/downgrade", reason: "to a non-HTTPS location: http://127.0.0.1:"},
  ]
  for entry in cases {
    let layout = pin_path(https.layout, https.origin, entry.path)?
    let ran = sync_at(c, layout, ["list"], 1)?
    xp.has(entry.path, ran.err, entry.reason)?
    assert_refused(layout, ran, "buildlib XSH library acquisition failed")?
  }
  Ok()
}

proc https_interrupted_library_fetch(c: xp.Case, old_cpu: Bool = false) -> Result[Unit, Error] {
  guard openssl_available()? else {
    print "note: openssl creates the loopback server's test CA; HTTPS case skipped"
    return Ok()
  }
  let https = setup_https(c, if old_cpu { on_old_cpu(setup(c)?)? } else { setup(c)? })?
  defer { https.server.cancel(kill_after: 1s) }
  let pinned = pin_path(https.layout, https.origin, "/stalled")?
  for group in [false, true] {
    for signal_name in SIGNALS {
      let group_name = if group { "group" } else { "launcher" }
      let name = f"{signal_name}-{group_name}"
      let layout = use_cache(pinned, name)
      let current = {...https, layout: layout}
      let started = start_stalled(c, current, name)?
      let children = descendants(started.handle.pid)?
      xp.expect(children.len() > 0, "the stalled library fetch had no child processes")?
      let signalled = signal_launch(started, signal_name, group)?
      xp.same_int(f"{name} exit", signalled.code, died_by(signal_name)?)?
      xp.has(f"{name} stderr", signalled.err, f"interrupted by {signal_name}; no library was published")?
      assert_gone(c, children)?
      xp.expect(xp.kind_at(library_of(layout)) == "", f"{name}: the library was published")?
      xp.same_json(f"{name} stages", stages(layout)?, [])?
    }
  }
  let killed_layout = use_cache(pinned, "killed")
  let killed_https = {...https, layout: killed_layout}
  let killed = start_stalled(c, killed_https, "killed")?
  let killed_children = descendants(killed.handle.pid)?
  let _ = process.kill_group(killed.handle.pid, "KILL")?
  let killed_done = process.wait_timeout([killed.handle], 30s)?
  xp.expect(killed_done != null, "the killed launcher did not exit")?
  assert_gone(c, killed_children)?
  xp.same_int("stages after kill", stages(killed_layout)?.len(), 1)?
  let recovered = pin_path(killed_layout, https.origin, "/wheel")?
  let _ = sync_at(c, recovered, ["list"], 0)?
  let got = published(recovered)?
  same_bytes_map("recovered library", got, recovered.modules)?
  xp.same_int("stages after recovery", stages(recovered)?.len(), 1)?
  Ok()
}

proc https_stalled_idle_bound(c: xp.Case, old_cpu: Bool = false) -> Result[Unit, Error] {
  guard openssl_available()? else {
    print "note: openssl creates the loopback server's test CA; HTTPS case skipped"
    return Ok()
  }
  let https = setup_https(c, if old_cpu { on_old_cpu(setup(c)?)? } else { setup(c)? })?
  defer { https.server.cancel(kill_after: 1s) }
  let layout = pin_path(https.layout, https.origin, "/stalled")?
  let started = time.monotonic()?
  let ran = sync_at(c, layout, ["list"], 1)?
  let elapsed = time.monotonic()? - started
  xp.expect(elapsed < 90000000000, f"the stalled body took {elapsed} ns, over the 90 s bound")?
  assert_refused(layout, ran, "buildlib XSH library acquisition failed")?
  Ok()
}

proc transports_agree(c: xp.Case) -> Result[Unit, Error] {
  guard openssl_available()? else {
    print "note: openssl creates the loopback server's test CA; HTTPS case skipped"
    return Ok()
  }
  if system.uname()?.sysname != "Linux" {
    print "note: sync ties the system curl to its own life with a Linux call; case skipped"
    return Ok()
  }
  let https = setup_https(c, setup(c)?)?
  defer { https.server.cancel(kill_after: 1s) }
  let calls = https.layout.calls
  script(fp"{https.layout.bin}/curl", f"#!/bin/sh\nprintf '%s\\n' \"$*\" >> '{calls}'\nexec '{process.which("curl")?}' \"$@\"\n")?
  let limit = f"{https.layout.wheel.len()}"
  var answers: List[List[Str]] = []
  for tier in ["", "portable"] {
    let directory = fp"{c.root}/net-{tier}"
    directory.mkdir()?
    let ran = xp.run_script(fp"{xp.source()?}/test_net_driver.xsh", [https.origin, limit, directory.display()], https.layout.env.set("SYNC_CPU", tier), directory)?
    xp.expect(ran.code == 0, f"transport '{tier}' exited {ran.code}: {ran.err}")?
    answers = answers.push(ran.out.lines())
    xp.expect(xp.has_entry(calls) == (tier == "portable"), f"transport '{tier}' used the wrong client")?
  }
  for index in range(answers[0].len()) { xp.same("answer", answers[1][index], answers[0][index])? }
  xp.same_int("answers", answers[1].len(), answers[0].len())?
  for line in ["get /echo sent: Bearer \"quoted\\secret|usr-sync|-", "get /cross sent: -|usr-sync|-", "download /cross sent: -|usr-sync|-", "get /loop: Redirect", "download /unsized left: no file 0"] {
    xp.expect(line in answers[1], f"no answer {line}")?
  }
  let arguments = calls.read_text()?
  xp.expect("secret" not in arguments and "://" not in arguments, "a credential or URL reached curl's arguments")
}

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "PinnedXshAcquisitionTests.test_cold_fetch_then_warm_offline_launch_match_the_local_runtime" => cold_fetch_warm_launch(c)
    "PinnedXshAcquisitionTests.test_the_launchers_supply_the_system_path_to_the_runtime" => launchers_supply_path(c)
    "PinnedXshAcquisitionTests.test_the_install_mode_comes_from_the_host_root_not_the_real_host" => install_mode_from_host_root(c)
    "PinnedXshAcquisitionTests.test_preseeded_library_needs_no_fetch" => preseeded_library_needs_no_fetch(c)
    "PinnedXshAcquisitionTests.test_an_archive_library_lock_acquires_top_level_modules_and_warms" => archive_lock_acquires_and_warms(c)
    "PinnedXshAcquisitionTests.test_an_archive_with_a_wrong_digest_or_module_is_refused" => archive_wrong_digest_or_module(c)
    "PinnedXshAcquisitionTests.test_an_archive_missing_a_locked_module_is_refused_before_publishing" => archive_missing_module(c)
    "PinnedXshAcquisitionTests.test_wrong_size_wrong_digest_and_truncated_wheels_are_refused" => wrong_size_digest_truncated(c)
    "PinnedXshAcquisitionTests.test_a_module_digest_the_wheel_does_not_match_is_refused_before_publishing" => module_digest_mismatch(c)
    "PinnedXshAcquisitionTests.test_symlinked_and_corrupted_cache_entries_are_refused" => symlinked_and_corrupted_cache(c)
    "PinnedXshAcquisitionTests.test_a_lock_change_selects_a_new_library_and_leaves_the_old_one" => lock_change_selects_new_library(c)
    "PinnedXshAcquisitionTests.test_members_escaping_the_destination_are_refused" => escaping_members(c)
    "PinnedXshAcquisitionTests.test_unlisted_or_missing_modules_are_never_published" => unlisted_or_missing_modules(c)
    "PinnedXshAcquisitionTests.test_malformed_library_locks_are_refused_alike_by_the_launcher_and_the_acquisition_entry" => malformed_locks(c)
    "PinnedXshAcquisitionTests.test_published_modules_are_private_whatever_the_wheel_or_umask_says" => published_private(c)
    "PinnedXshAcquisitionTests.test_caches_other_users_could_write_are_refused" => foreign_writable_caches(c)
    "PinnedXshAcquisitionTests.test_an_interrupted_runtime_fetch_stops_curl_and_publishes_nothing" => interrupted_runtime_fetch(c)
    "PinnedXshAcquisitionTests.test_concurrent_first_launches_share_one_published_library" => concurrent_first_launches(c)
    "PinnedXshAcquisitionTests.test_retired_selector_and_incomplete_overrides_fail_before_any_fetch" => retired_selector_and_incomplete_overrides(c)
    "PinnedXshAcquisitionTests.test_unpinned_or_unsupported_hosts_fail_closed" => unpinned_or_unsupported_hosts(c)
    "PinnedXshAcquisitionTests.test_selected_path_executes_no_python" => selected_path_executes_no_python(c)
    "HttpsLibraryFetchTests.test_absolute_and_relative_https_redirects_are_followed" => https_redirects_followed(c)
    "HttpsLibraryFetchTests.test_https_fetch_refuses_bad_statuses_bodies_and_redirects" => https_bad_responses(c)
    "HttpsLibraryFetchTests.test_an_interrupted_library_fetch_stops_the_fetch_and_publishes_nothing" => https_interrupted_library_fetch(c)
    "HttpsLibraryFetchTests.test_a_stalled_body_fails_within_the_idle_bound" => https_stalled_idle_bound(c)
    "HttpsLibraryFetchTests.test_the_system_curl_answers_like_the_runtime_client" => transports_agree(c)
    "OldCpuTests.test_sync_leaves_out_what_the_cpu_cannot_run_and_says_why" => old_cpu_sync(c)
    "OldCpuTests.test_absolute_and_relative_https_redirects_are_followed" => https_redirects_followed(c, old_cpu: true)
    "OldCpuTests.test_https_fetch_refuses_bad_statuses_bodies_and_redirects" => https_bad_responses(c, old_cpu: true)
    "OldCpuTests.test_an_interrupted_library_fetch_stops_the_fetch_and_publishes_nothing" => https_interrupted_library_fetch(c, old_cpu: true)
    "OldCpuTests.test_a_stalled_body_fails_within_the_idle_bound" => https_stalled_idle_bound(c, old_cpu: true)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, [], dispatch, args)
