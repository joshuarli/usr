##! xsh_lock.xsh fills the XSH executor's runtime and library locks from offline release fixtures and refuses assets that cannot be pinned.

use sync_xsh_lock
use xsh_prepared as xp

const MODULE = "test_xsh_lock"
const RUNTIME = "XshLockTests.test_runtime_rows_pin_every_target_from_the_release_sidecars"
const SIDECARS = "XshLockTests.test_runtime_refuses_a_sidecar_that_names_another_asset_or_digest"
const LIBRARY = "XshLockTests.test_library_rows_pin_the_wheel_and_its_untested_modules"
const REFUSED_WHEELS = "XshLockTests.test_library_refuses_a_wheel_without_sync_modules_or_with_a_wrong_record"
const ARCHIVE = "XshLockTests.test_library_rows_pin_the_archive_and_its_untested_modules"
const REFUSED_ARCHIVE = "XshLockTests.test_library_refuses_an_archive_without_sync_modules"
const REDIRECT = "XshLockTests.test_a_redirect_to_plain_http_is_refused_and_the_old_lock_kept"
const TAG = "release-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const LIBRARY_TAG = "release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const LIBRARY_DOWNLOADS = "https://github.com/laputa-systems/buildlib/releases/download"
const TARGETS = ["aarch64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"]
const SUFFIXES = ["aarch64-apple-darwin", "aarch64-linux-musl", "x86_64-linux-musl"]
const DOWNLOADS = "https://github.com/laputa-systems/xsh/releases/download"
const WHEEL = "https://pypi.17166969.xyz/current/wheels/laputa_buildlib-9.0.0-py3-none-any.whl"
const SYNC_MODULES = ["check_graph.xsh", "tool_cache.xsh", "tool_install.xsh"]

pure le(value: Int, width: Int) -> List[Int] {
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

proc zip_of(names: List[Str], bodies: List[Bytes]) -> Result[Bytes, Error] {
  var pieces: List[Bytes] = []
  var central: List[Bytes] = []
  var offset = 0
  for index in range(names.len()) {
    let name = bytes.from_text(names[index])
    let body = bodies[index]
    let crc = hash.crc32(body)
    let fields = le(20, 2) + le(0, 2) + le(0, 2) + le(0, 2) + le(33, 2) + le(crc, 4) + le(body.len(), 4) + le(body.len(), 4) + le(name.len(), 2) + le(0, 2)
    let local = bytes.concat([ints([80, 75, 3, 4] + fields)?, name, body])
    let entry = [80, 75, 1, 2] + le(20, 2) + fields + le(0, 2) + le(0, 2) + le(0, 2) + le(0, 4) + le(offset, 4)
    central = central.push(bytes.concat([ints(entry)?, name]))
    pieces = pieces.push(local)
    offset += local.len()
  }
  let directory = bytes.concat(central)
  let ending = [80, 75, 5, 6] + le(0, 2) + le(0, 2) + le(names.len(), 2) + le(names.len(), 2) + le(directory.len(), 4) + le(offset, 4) + le(0, 2)
  Ok(bytes.concat(pieces + [directory, ints(ending)?]))
}

type Offline = {root: Path, served: Map[Any], count: Int}

proc serve(offline: Offline, url: Str, data: Bytes) -> Result[Offline, Error] {
  let asset = fp"{offline.root}/asset{offline.count}"
  asset.write(data)?
  Ok(Offline(root: offline.root, served: offline.served.set(url, {path: asset.display()}), count: offline.count + 1))
}

proc fresh(c: xp.Case) -> Offline {
  Offline(root: c.root, served: {}, count: 0)
}

proc release(offline: Offline, sidecar: Int) -> Result[Offline, Error] {
  var current = offline
  for index in range(TARGETS.len()) {
    let name = f"xsh-{TAG}-{SUFFIXES[index]}"
    let url = f"{DOWNLOADS}/{TAG}/{name}"
    let asset = bytes.from_text(f"#!xsh {TARGETS[index]}")
    let digest = hash.sha256(asset).hex()
    let text = if sidecar == 1 { f"{digest}  dist/{name}\n" } else if sidecar == 2 { f"{"0000000000000000000000000000000000000000000000000000000000000000"}  {name}\n" } else { f"{digest}  {name}\n" }
    current = serve(current, url, asset)?
    current = serve(current, url + ".sha256", bytes.from_text(text))?
  }
  Ok(current)
}

pure record_digest(data: Bytes) -> Str {
  "sha256=" + hash.sha256(data).base64().replace("+", with: "-").replace("/", with: "_").replace("=", with: "")
}

proc wheel(modules: Map[Bytes], record: Map[Str]? = null) -> Result[Bytes, Error] {
  var names: List[Str] = []
  var bodies: List[Bytes] = []
  for pair in modules {
    names = names.push(f"buildlib/xsh/{pair.key}")
    bodies = bodies.push(pair.value)
  }
  names = names.push("buildlib/__init__.py")
  bodies = bodies.push(bytes.from_text(""))
  var rows = ""
  for index in range(names.len()) {
    if let given = record {
      if names[index] in given { rows += f"{names[index]},{given.get(names[index])?},\n" }
    } else {
      rows += f"{names[index]},{record_digest(bodies[index])},\n"
    }
  }
  zip_of(names + ["laputa_buildlib-9.0.0.dist-info/RECORD"], bodies + [bytes.from_text(rows)])
}

type Ran = {code: Int, err: Str, lock: Path}

proc run_lock(c: xp.Case, offline: Offline, kind: Str, release_name: Str) -> Result[Ran, Error] {
  let mapping = fp"{c.root}/urls.json"
  mapping.write(json.encode(offline.served)?)?
  let lock = fp"{c.root}/{kind}.lock"
  let found = xp.environment(c.root, {SYNC_XSH_OFFLINE_URLS: mapping.display()})?
  let ran = xp.run_script(fp"{xp.source()?}/xsh_lock.xsh", [kind, release_name, "--lock", lock.display()], found, xp.repository()?)?
  Ok(Ran(code: ran.code, err: ran.err, lock: lock))
}

proc refused_with(label: Str, ran: Ran, message: Str) -> Result[Unit, Error] {
  xp.same_int(f"{label} exit", ran.code, 1)?
  xp.has(label, ran.err, message)?
  xp.expect(!xp.has_entry(ran.lock), f"{label} wrote a lock")
}

proc lines_of(location: Path) -> Result[List[Str], Error] {
  Ok([line for line in location.read_text()?.split("\n") if line != ""])
}

proc runtime_rows_pin_every_target(c: xp.Case) -> Result[Unit, Error] {
  let offline = release(fresh(c), 0)?
  let ran = run_lock(c, offline, "runtime", TAG)?
  xp.expect(ran.code == 0, f"runtime lock exited {ran.code}: {ran.err}")?
  var expected: List[Str] = []
  for index in range(TARGETS.len()) {
    let asset = bytes.from_text(f"#!xsh {TARGETS[index]}")
    expected = expected.push(f"{TARGETS[index]} {DOWNLOADS}/{TAG}/xsh-{TAG}-{SUFFIXES[index]} {asset.len()} {hash.sha256(asset).hex()} aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
  }
  xp.same_json("runtime rows", lines_of(ran.lock)?, expected)?
  xp.same_int("lock mode", xp.mode_at(ran.lock)?.bit_and(0o777), 0o644)
}

proc runtime_refuses_a_bad_sidecar(c: xp.Case) -> Result[Unit, Error] {
  for sidecar in [1, 2] {
    let ran = run_lock(c, release(fresh(c), sidecar)?, "runtime", TAG)?
    refused_with(f"sidecar {sidecar}", ran, "does not match its .sha256 sidecar")?
  }
  refused_with("a tag that is not a release", run_lock(c, fresh(c), "runtime", "release-latest")?, "not an XSH release tag: release-latest")
}

proc modules_of(names: List[Str]) -> Map[Bytes] {
  var found: Map[Bytes] = {}
  for name in names { found = found.set(name, bytes.from_text(name.replace(".xsh", with: "") + "-body")) }
  found
}

proc library_rows_pin_the_wheel(c: xp.Case) -> Result[Unit, Error] {
  let modules = modules_of(SYNC_MODULES + ["readiness_test.xsh"])
  let body = wheel(modules)?
  let ran = run_lock(c, serve(fresh(c), WHEEL, body)?, "library", "9.0.0")?
  xp.expect(ran.code == 0, f"library lock exited {ran.code}: {ran.err}")?
  var expected = [f"wheel {WHEEL} {body.len()} {hash.sha256(body).hex()}"]
  for name in SYNC_MODULES { expected = expected.push(f"module {name} {hash.sha256(modules.get(name)?).hex()}") }
  xp.same_json("library rows", lines_of(ran.lock)?, expected)
}

proc library_refuses_a_bad_wheel(c: xp.Case) -> Result[Unit, Error] {
  let lacking = run_lock(c, serve(fresh(c), WHEEL, wheel(modules_of(["check_graph.xsh"]))?)?, "library", "9.0.0")?
  refused_with("a wheel without modules", lacking, "the wheel lacks modules sync imports: tool_cache.xsh tool_install.xsh")?
  let modules = modules_of(SYNC_MODULES)
  var record: Map[Str] = {}
  record = record.set("buildlib/xsh/check_graph.xsh", record_digest(bytes.from_text("other")))
  let tampered = run_lock(c, serve(fresh(c), WHEEL, wheel(modules, record)?)?, "library", "9.0.0")?
  refused_with("a wrong RECORD", tampered, "buildlib/xsh/check_graph.xsh does not match the wheel's RECORD")
}

proc archive_of(names: List[Str]) -> Result[Bytes, Error] {
  var bodies: List[Bytes] = []
  for name in names { bodies = bodies.push(bytes.from_text(name.replace(".xsh", with: "") + "-body")) }
  zip_of(names, bodies)
}

proc library_rows_pin_the_archive(c: xp.Case) -> Result[Unit, Error] {
  let names = SYNC_MODULES + ["readiness.xsh"]
  let body = archive_of(names)?
  let url = f"{LIBRARY_DOWNLOADS}/{LIBRARY_TAG}/buildlib-xsh.zip"
  let ran = run_lock(c, serve(fresh(c), url, body)?, "library", LIBRARY_TAG)?
  xp.expect(ran.code == 0, f"archive lock exited {ran.code}: {ran.err}")?
  var expected = [f"archive {url} {body.len()} {hash.sha256(body).hex()}"]
  for name in names |> sort() |> collect() {
    expected = expected.push(f"module {name} {hash.sha256(bytes.from_text(name.replace(".xsh", with: "") + "-body")).hex()}")
  }
  xp.same_json("archive rows", lines_of(ran.lock)?, expected)
}

proc library_refuses_a_bad_archive(c: xp.Case) -> Result[Unit, Error] {
  let url = f"{LIBRARY_DOWNLOADS}/{LIBRARY_TAG}/buildlib-xsh.zip"
  let lacking = run_lock(c, serve(fresh(c), url, archive_of(["check_graph.xsh"])?)?, "library", LIBRARY_TAG)?
  refused_with("an archive without modules", lacking, "the archive lacks modules sync imports: tool_cache.xsh tool_install.xsh")?
  let tests_only = run_lock(c, serve(fresh(c), url, archive_of(["readiness_test.xsh"])?)?, "library", LIBRARY_TAG)?
  refused_with("a test-only archive", tests_only, "the buildlib XSH archive holds no modules")?
  refused_with("an invalid release tag", run_lock(c, fresh(c), "library", "release-latest")?, "not a release version: release-latest")
}

proc a_redirect_to_plain_http_is_refused(c: xp.Case) -> Result[Unit, Error] {
  let modules = modules_of(SYNC_MODULES)
  var offline = serve(fresh(c), "http://mirror.invalid/wheel.whl", wheel(modules)?)?
  offline = Offline(root: offline.root, served: offline.served.set(WHEEL, {location: "http://mirror.invalid/wheel.whl"}), count: offline.count)
  let lock = fp"{c.root}/library.lock"
  lock.write("previous\n")?
  let ran = run_lock(c, offline, "library", "9.0.0")?
  xp.same_int("redirect exit", ran.code, 1)?
  xp.has("redirect", ran.err, f"{WHEEL} was answered from a non-HTTPS location: http://mirror.invalid/wheel.whl")?
  xp.same("the old lock", lock.read_text()?, "previous\n")?
  let hidden = [entry.name for entry in fs.children(c.root, ordered: true)? if entry.name.starts_with(".")]
  xp.same_json("stray files", hidden, [])?
  match sync_xsh_lock.redirect_target(WHEEL, "http://mirror.invalid/w") {
    Ok(_) => xp.fail("a redirect to plain HTTP was followed")?
    Err(failure) => xp.has("redirect target", failure.message, "to a non-HTTPS location: http://mirror.invalid/w")?
  }
  xp.same("an HTTPS redirect", sync_xsh_lock.redirect_target(WHEEL, "https://mirror.invalid/w")?, "https://mirror.invalid/w")?
  xp.same("a path redirect", sync_xsh_lock.redirect_target(WHEEL, "/other/w")?, "https://pypi.17166969.xyz/other/w")
}

const CASES = [RUNTIME, SIDECARS, LIBRARY, REFUSED_WHEELS, ARCHIVE, REFUSED_ARCHIVE, REDIRECT]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "XshLockTests.test_runtime_rows_pin_every_target_from_the_release_sidecars" => runtime_rows_pin_every_target(c)
    "XshLockTests.test_runtime_refuses_a_sidecar_that_names_another_asset_or_digest" => runtime_refuses_a_bad_sidecar(c)
    "XshLockTests.test_library_rows_pin_the_wheel_and_its_untested_modules" => library_rows_pin_the_wheel(c)
    "XshLockTests.test_library_refuses_a_wheel_without_sync_modules_or_with_a_wrong_record" => library_refuses_a_bad_wheel(c)
    "XshLockTests.test_library_rows_pin_the_archive_and_its_untested_modules" => library_rows_pin_the_archive(c)
    "XshLockTests.test_library_refuses_an_archive_without_sync_modules" => library_refuses_a_bad_archive(c)
    "XshLockTests.test_a_redirect_to_plain_http_is_refused_and_the_old_lock_kept" => a_redirect_to_plain_http_is_refused(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, [], dispatch, args)
