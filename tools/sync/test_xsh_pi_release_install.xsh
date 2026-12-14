##! Staged Pi release acquisition and install against fixture releases served from the offline URL map; the XSH form of tools/pi/test_release_install.py.

use sync_locked
use sync_ownership
use sync_pi
use xsh_prepared as xp
use xsh_tools_kit as kit

const MODULE = "test_xsh_pi_release_install"
const BASE = "https://pi.example.test/release"
const REVISION = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const OTHER_REVISION = "cccccccccccccccccccccccccccccccccccccccc"
const OTHER_SHA = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const OTHER_PROVENANCE = "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
const PACKAGES = [["@earendil-works/pi-coding-agent", "1.10.0"], ["pi-subagents", "0.90.0"], ["pi-muse-subscription", "0.1.0"], ["pi-devin-local", "0.4.2"]]
const TRIPLES: Map[Str] = {"darwin-arm64": "aarch64-apple-darwin", "linux-x64": "x86_64-unknown-linux-musl", "linux-arm64": "aarch64-unknown-linux-musl"}
const CASES = ["test_headless_install_requires_compiled_entries_and_selects_js_launcher", "test_install_refuses_archives_outside_the_release_layout",
               "test_install_noop_without_fetch_and_verified_cache_reuse", "test_metadata_changes_reuse_cached_generation_and_reject_modification",
               "test_missing_asset_retry", "test_truncated_wrong_hash_and_size_preserve_prior_and_retry", "test_foreign_prefix_and_credentials_preserved",
               "test_foreign_symlink_in_release_prefix_is_preserved", "test_legacy_runtime_is_preserved_until_explicit_migration",
               "test_unsafe_paths_and_chained_links", "test_bad_provenance_and_sums", "test_concurrent_installers_admit_one_download",
               "test_interrupted_acquisition_retry", "test_switch_failure_preserves_previous_and_retry_reuses_generation",
               "test_process_crash_after_generation_publication_is_retryable", "test_pin_validation_never_resolves_latest",
               "test_pin_no_longer_carries_companion_archives"]

type Ctx = {root: Path, assets: Path, prefix: Path, cache: Path, urls: Path, empty: Path, key: Str, triple: Str, scripts: Path}

proc context(root: Path) -> Result[Ctx, Error] {
  let key = sync_pi.host_key() ?? ""
  xp.expect(key in TRIPLES, f"no Pi release target for this host: {key}")?
  let assets = fp"{root}/assets"
  assets.mkdir(parents: true)?
  let empty = fp"{root}/empty-urls.json"
  empty.write("{}")?
  Ok(Ctx(root: root, assets: assets, prefix: fp"{root}/home/runtime", cache: fp"{root}/cache", urls: fp"{root}/urls.json", empty: empty,
         key: key, triple: TRIPLES.get(key)?, scripts: fp"{root}/scratch"))
}

proc archive_name(x: Ctx, profile: Str, triple: Str) -> Str {
  f"pi-{profile}-1.5.0-{triple}.tar.xz"
}

proc package_member(name: Str, version: Str) -> kit.Member {
  kit.file(f"node_modules/{name}/package.json", bytes.from_text("{\"version\": \"" + version + "\"}"))
}

proc served(x: Ctx, profile: Str, held: Map[Any] = {}) -> Result[Unit, Error] {
  let bundle = archive_name(x, profile, x.triple)
  var found: Map[Any] = {}
  for name in ["provenance.json", "SHA256SUMS", bundle] {
    found = found.set(f"{BASE}/{name}", if name in held { held.get(name)? } else { kit.from_file(fp"{x.assets}/{name}") })
  }
  json.write(x.urls, found)?
  Ok()
}

proc refuse_archive(x: Ctx, code: Int) -> Result[Unit, Error] {
  var held: Map[Any] = {}
  held = held.set(archive_name(x, "full", x.triple), kit.from_status(code))
  served(x, "full", held)
}

proc publish(x: Ctx, extra: List[kit.Member] = [], version: Str = "one", profile: Str = "full") -> Result[Map[Any], Error] {
  var members: List[kit.Member] = []
  for pair in PACKAGES { members = members.push(package_member(pair[0], pair[1])) }
  members = members.push(kit.file("node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js", bytes.from_text(version)))
  for member in extra { members = members.push(member) }
  let packed = kit.compressed(kit.tar(members)?, "xz", x.scripts)?
  let name = archive_name(x, profile, x.triple)
  fp"{x.assets}/{name}".write(packed)?
  let digest = packed.sha256().hex()
  var entry: Map[Any] = {}
  entry = entry.set("archive", name).set("sha256", digest).set("bytes", packed.len())
  var listed = entry
  listed = listed.set("target", x.triple).set("profile", profile)
  var targets: Map[Any] = {}
  targets = targets.set(x.triple, listed)
  var provenance: Map[Any] = {}
  provenance = provenance.set("schema", 1).set("builder_revision", REVISION).set("version", "1.5.0").set("targets", targets)
  let raw = bytes.from_text(json.encode(provenance)?)
  fp"{x.assets}/provenance.json".write(raw)?
  fp"{x.assets}/SHA256SUMS".write(f"{digest}  {name}\n")?
  served(x, profile)?
  var pin_targets: Map[Any] = {}
  pin_targets = pin_targets.set(x.key, entry)
  var pin: Map[Any] = {}
  pin = pin.set("schema", 1).set("release_url", BASE).set("builder_revision", REVISION).set("profile", profile).set("version", "1.5.0")
  pin = pin.set("provenance_sha256", raw.sha256().hex()).set("targets", pin_targets)
  Ok(pin)
}

proc archive_of(x: Ctx, profile: Str = "full") -> Path {
  fp"{x.assets}/{archive_name(x, profile, x.triple)}"
}

proc pin_file(x: Ctx, pin: Map[Any], name: Str = "pin.json") -> Result[Path, Error] {
  let location = fp"{x.root}/{name}"
  json.write(location, pin)?
  Ok(location)
}

proc loaded(x: Ctx, pin: Map[Any]) -> Result[sync_pi.Pin, Error] {
  Ok(sync_pi.load_pin(pin_file(x, pin, "pin-loaded.json")?)?)
}

proc driver_environment(x: Ctx, urls: Path) -> Result[Map[Str], Error] {
  xp.environment(x.root, variables: {SYNC_XSH_OFFLINE_URLS: urls.display()})
}

proc install(x: Ctx, pin: Map[Any], urls: Path? = null, prefix: Path? = null) -> Result[xp.Run, Error] {
  let location = pin_file(x, pin)?
  let driver = fp"{xp.source()?}/test_xsh_pi_release_driver.xsh"
  let words = [(prefix ?? x.prefix).display(), location.display(), x.key, x.cache.display()]
  xp.run_script(driver, ["install"] + words, driver_environment(x, urls ?? x.urls)?, x.root)
}

proc installed(x: Ctx, pin: Map[Any], urls: Path? = null, prefix: Path? = null) -> Result[Path, Error] {
  let ran = install(x, pin, urls: urls, prefix: prefix)?
  xp.expect(ran.code == 0, f"install exited {ran.code}: {ran.out}{ran.err}")?
  Ok(Path(ran.out.trim()))
}

proc refused(x: Ctx, label: Str, pin: Map[Any], needle: Str, urls: Path? = null) -> Result[Unit, Error] {
  let ran = install(x, pin, urls: urls)?
  xp.expect(ran.code != 0, f"{label}: install succeeded: {ran.out}")?
  xp.has(label, ran.err, needle)?
  xp.lacks(label, ran.err, "Traceback")
}

proc offline_free(x: Ctx, label: Str, pin: Map[Any], needle: Str) -> Result[Unit, Error] {
  let ran = install(x, pin, urls: x.empty)?
  xp.expect(ran.code != 0, f"{label}: install succeeded: {ran.out}")?
  xp.has(label, ran.err, needle)?
  xp.lacks(label, ran.err, "offline fixture")
}

proc selected(x: Ctx, label: Str, pin: Map[Any]) -> Result[Path?, Error] {
  Ok(sync_pi.current(x.prefix, loaded(x, pin)?, x.key)?)
}

proc same_path(label: Str, got: Path?, want: Path) -> Result[Unit, Error] {
  guard let found = got else { return xp.fail(f"{label}: no generation, expected {want}") }
  xp.same(label, found.display(), want.display())
}

proc names_in(location: Path) -> Result[List[Str], Error] {
  Ok([each.name for each in fs.children(location)? |> collect()])
}

proc message_of(outcome: Result[Bool, Error]) -> Str {
  match outcome {
    Ok(_) => ""
    Err(failure) => failure.message
  }
}

proc headless_entries() -> List[kit.Member] {
  let body = bytes.from_text("export default () => {}")
  [kit.file("node_modules/pi-subagents/index.js", body), kit.file("node_modules/pi-muse-subscription/src/index.js", body),
   kit.file("node_modules/pi-devin-local/extensions/index.js", body)]
}

proc headless_install(x: Ctx) -> Result[Unit, Error] {
  let bare = publish(x, profile: "headless-usr")?
  refused(x, "a headless closure without compiled entries", bare, "missing required")?
  let pin = publish(x, headless_entries(), profile: "headless-usr")?
  let generation = installed(x, pin)?
  let launcher = fp"{generation}/bin/pi".read_text()?
  xp.has("the launcher", launcher, "pi-subagents/index.js")?
  xp.lacks("the launcher", launcher, "agent-intercom-pi")?
  xp.lacks("the launcher", launcher, "index.ts")?
  same_path("current", selected(x, "current", pin)?, generation)?
  xp.same("a repeated install", installed(x, pin)?.display(), generation.display())?
  let project = fp"{x.root}/bridge"
  let legacy = fp"{x.root}/legacy"
  xp.expect(sync_pi.link_bridge(project, x.prefix, legacy)?, "link_bridge did not link the bridge")?
  xp.expect(sync_pi.bridge_current(project, x.prefix), "the linked bridge is not current")?
  let receipt = fp"{generation}/{sync_pi.RECEIPT}"
  let data = json.decode(receipt.read_text()?)?.require(Map[Any])?
  var unknown = pin
  unknown = unknown.set("profile", "unknown")
  var only: Map[Any] = {}
  only = only.set("profile", "headless-usr")
  var shaped: Map[Any] = {}
  shaped = shaped.set(x.key, {archive: "x", sha256: "x", bytes: "1"})
  let mangled = pin.set("targets", shaped)
  for invalid in [unknown, only, mangled] {
    receipt.write(json.encode(data.set("pin", invalid))?)?
    xp.expect(!sync_pi.bridge_current(project, x.prefix), "the bridge is current for a receipt with an invalid pin")?
    xp.has("an invalid receipt pin", message_of(sync_pi.link_bridge(project, x.prefix, legacy)), "not installed")?
  }
  Ok()
}

proc layout_refusals(x: Ctx) -> Result[Unit, Error] {
  let body = bytes.from_text("x")
  let more = bytes.from_text("y")
  let cases: List[List[Any]] = [
    ["unsafe Pi release archive member: etc/evil", [kit.file("etc/evil", body)]],
    ["unsafe or chained Pi archive link: node_modules/l2", [kit.file("node_modules/a", body), kit.symlink("node_modules/l1", "a"), kit.symlink("node_modules/l2", "l1")]],
    ["unsafe or chained Pi archive link: node_modules/gone", [kit.symlink("node_modules/gone", "missing")]],
    ["Pi archive traverses a link: node_modules/d/f", [kit.file("node_modules/t", body), kit.symlink("node_modules/d", "t"), kit.file("node_modules/d/f", more)]],
    ["unsafe Pi release archive: archive link escapes the root", [kit.symlink("node_modules/up", "../../outside")]],
  ]
  for each in cases {
    let message = each[0].require(Str)?
    let members = each[1].require(List[kit.Member])?
    refused(x, message, publish(x, members)?, message)?
    xp.expect(names_in(fp"{x.prefix}/releases")?.len() == 0, f"{message}: a release generation was left behind")?
  }
  Ok()
}

proc noop_without_fetch(x: Ctx) -> Result[Unit, Error] {
  let pin = publish(x)?
  let runtime = installed(x, pin)?
  xp.expect(xp.has_file(fp"{runtime}/bin/pi"), "the release has no bin/pi")?
  xp.same("an install with nothing to fetch", installed(x, pin, urls: x.empty)?.display(), runtime.display())?
  let other = installed(x, pin, urls: x.empty, prefix: fp"{x.root}/other")?
  xp.expect(xp.has_file(fp"{other}/bin/pi"), "the verified cache did not serve a second prefix")
}

proc metadata_changes(x: Ctx) -> Result[Unit, Error] {
  let pin = publish(x)?
  let entry = sync_pi.pin_entry(loaded(x, pin)?, x.key)?
  x.cache.mkdir(parents: true)?
  fp"{x.cache}/{entry.sha256}.tar.xz".write(archive_of(x).read_bytes()?)?
  let runtime = installed(x, pin, urls: x.empty)?
  var extra: Map[Any] = {}
  let foreign = if x.key == "linux-arm64" { "linux-x64" } else { "linux-arm64" }
  extra = extra.set("archive", archive_name(x, "full", TRIPLES.get(foreign)?)).set("sha256", OTHER_SHA).set("bytes", 1)
  let targets = pin.get("targets")?.require(Map[Any])?.set(foreign, extra)
  let other = pin.set("targets", targets)
  let metadata = other.set("release_url", "https://example.org/releases").set("builder_revision", OTHER_REVISION).set("provenance_sha256", OTHER_PROVENANCE)
  for changed in [other, metadata] {
    xp.same("a metadata-only change", installed(x, changed, urls: x.empty)?.display(), runtime.display())?
    let recorded = json.decode(fp"{runtime}/{sync_pi.RECEIPT}".read_text()?)?.require(Map[Any])?.get("pin")?
    xp.same_json("the receipt pin", recorded, changed)?
    same_path("the selected generation", selected(x, "selected", changed)?, runtime)?
  }
  fp"{runtime}/bin/pi".write("modified")?
  offline_free(x, "a modified release", pin, "existing Pi release is modified")
}

proc missing_asset(x: Ctx) -> Result[Unit, Error] {
  let pin = publish(x)?
  refuse_archive(x, 404)?
  let ran = install(x, pin)?
  xp.expect(ran.code != 0, "an install without its archive succeeded")?
  xp.has("a missing archive", ran.err, "Not Found")?
  xp.expect(!xp.has_entry(fp"{x.prefix}/current"), "a failed install selected a release")?
  served(x, "full")?
  let _ = installed(x, pin)?
  Ok()
}

proc broken_archives(x: Ctx) -> Result[Unit, Error] {
  let old = publish(x)?
  let previous = installed(x, old)?
  let new = publish(x, version: "two")?
  let bundle = archive_of(x)
  let raw = bundle.read_bytes()?
  let first = bytes.concat([bytes.from_ints([0])?, raw[1..]])
  for broken in [raw[0..30], first, bytes.concat([raw, bytes.from_text("extra")])] {
    bundle.write(broken)?
    let ran = install(x, new)?
    xp.expect(ran.code != 0, "an install of a broken archive succeeded")?
    xp.expect(ran.err.trim() != "", "a broken archive failed without a message")?
    same_path("the previous generation", selected(x, "previous", old)?, previous)?
  }
  bundle.write(raw)?
  let replacement = installed(x, new)?
  xp.expect(replacement.display() != previous.display(), "the new release reused the previous generation")?
  xp.same("returning to the old pin", installed(x, old)?.display(), previous.display())?
  same_path("the old generation", selected(x, "old", old)?, previous)
}

proc foreign_prefix(x: Ctx) -> Result[Unit, Error] {
  let pin = publish(x)?
  x.prefix.mkdir(parents: true)?
  let sentinel = fp"{x.prefix}/credentials.json"
  sentinel.write("private")?
  offline_free(x, "a foreign prefix", pin, "foreign")?
  xp.same("the credentials", sentinel.read_text()?, "private")
}

proc foreign_symlink(x: Ctx) -> Result[Unit, Error] {
  let pin = publish(x)?
  x.prefix.mkdir(parents: true)?
  let sentinel = fp"{x.root}/valuable"
  sentinel.mkdir()?
  fp"{sentinel}/keep".write("keep")?
  fp"{x.prefix}/.usr-pi-releases".touch()?
  sync_locked.link_symlink(fp"{x.prefix}/releases", sentinel.display())?
  offline_free(x, "a foreign releases symlink", pin, "foreign symlink")?
  xp.same("the foreign file", fp"{sentinel}/keep".read_text()?, "keep")
}

proc legacy_runtime(x: Ctx) -> Result[Unit, Error] {
  let pin = publish(x)?
  x.prefix.mkdir(parents: true)?
  fp"{x.prefix}/{sync_pi.LEGACY_STAMP}".write("{\"schema\":1}")?
  offline_free(x, "a legacy runtime", pin, "foreign")?
  xp.expect(xp.has_entry(fp"{x.prefix}/{sync_pi.LEGACY_STAMP}"), "the legacy runtime stamp was removed")
}

proc unsafe_paths(x: Ctx) -> Result[Unit, Error] {
  let bad = bytes.from_text("bad")
  let cases: List[List[kit.Member]] = [
    [kit.file("../escape", bad)],
    [kit.file("/absolute", bad)],
    [kit.symlink("node_modules/a", "../../escape")],
    [kit.symlink("node_modules/a", "b"), kit.symlink("node_modules/b", "c"), kit.file("node_modules/c", bad)],
    [kit.symlink("node_modules/a", "b"), kit.file("node_modules/a/child", bad), kit.file("node_modules/b", bad)],
  ]
  for members in cases {
    let ran = install(x, publish(x, members)?)?
    xp.expect(ran.code != 0, "an install of an unsafe archive succeeded")?
    xp.expect("unsafe" in ran.err or "link" in ran.err, f"an unsafe archive was refused without saying why: {ran.err}")?
    xp.expect(!xp.has_entry(fp"{x.prefix}/current"), "an unsafe archive was selected")?
  }
  xp.expect(!xp.has_entry(fp"{x.root}/escape"), "an archive wrote outside the release")
}

proc bad_metadata(x: Ctx) -> Result[Unit, Error] {
  for name in ["provenance.json", "SHA256SUMS"] {
    let pin = publish(x)?
    fp"{x.assets}/{name}".write("invalid")?
    let ran = install(x, pin)?
    xp.expect(ran.code != 0, f"an install with invalid {name} succeeded")?
    xp.expect(ran.err.trim() != "", f"invalid {name} failed without a message")?
    xp.expect(!xp.has_entry(fp"{x.prefix}/current"), f"invalid {name} was selected")?
  }
  Ok()
}

proc driver_words(x: Ctx, pin: Path) -> List[Str] {
  [(xp.runtime() ?? xp.Runtime(exe: "", library: "")).exe, fp"{xp.source() ?? p"."}/test_xsh_pi_release_driver.xsh".display(), "--", "install", x.prefix.display(), pin.display(), x.key, x.cache.display()]
}

proc concurrent_installers(x: Ctx) -> Result[Unit, Error] {
  let pin = publish(x)?
  let location = pin_file(x, pin)?
  let environment = driver_environment(x, x.urls)?.set("XSH_MODULE_PATH", xp.module_path()?)
  xp.verify(environment, x.root)?
  let words = ["/usr/bin/env", "-i"] + xp.assignments_for(environment) + driver_words(x, location)
  fp"{x.root}/logs".mkdir()?
  let first = spawn process.command_argv("/usr/bin/env", words, cwd: x.root, stdin: p"/dev/null", stdout: fp"{x.root}/logs/0.out", stderr: fp"{x.root}/logs/0.err")?
  let second = spawn process.command_argv("/usr/bin/env", words, cwd: x.root, stdin: p"/dev/null", stdout: fp"{x.root}/logs/1.out", stderr: fp"{x.root}/logs/1.err")?
  var index = 0
  for child in [first, second] {
    let done = process.wait_timeout([child], 120s)?
    guard let finished = done else { return xp.fail(f"installer {index} did not finish") }
    let err = fp"{x.root}/logs/{index}.err".read_text()?
    xp.expect(finished.status.exit_code()? == 0, f"installer {index} failed: {err}")?
    index += 1
  }
  let one = fp"{x.root}/logs/0.out".read_text()?
  let two = fp"{x.root}/logs/1.out".read_text()?
  xp.same("both installers' generation", one, two)?
  xp.expect(one.trim() != "", "the installers printed no generation")?
  let entry = sync_pi.pin_entry(loaded(x, pin)?, x.key)?
  xp.same_json("the cache holds one archive and nothing staged", names_in(x.cache)?, [f"{entry.sha256}.tar.xz"])
}

proc interrupted_acquisition(x: Ctx) -> Result[Unit, Error] {
  let pin = publish(x)?
  refuse_archive(x, 500)?
  let ran = install(x, pin)?
  xp.expect(ran.code != 0, "an interrupted download succeeded")?
  xp.expect(ran.err.trim() != "", "an interrupted download failed without a message")?
  xp.same_json("the cache after an interrupted download", names_in(x.cache)?, [])?
  served(x, "full")?
  let _ = installed(x, pin)?
  Ok()
}

proc switch_failure(x: Ctx) -> Result[Unit, Error] {
  let old = publish(x)?
  let previous = installed(x, old)?
  let new = publish(x, version: "two")?
  if applet.current_euid() == 0 {
    eprint "SKIPPED test_switch_failure_preserves_previous_and_retry_reuses_generation: a prefix mode does not deny root"
    return Ok()
  }
  sync_ownership.set_directory_mode(x.prefix, 0o555)?
  defer { let _ = sync_ownership.set_directory_mode(x.prefix, 0o755) }
  let ran = install(x, new)?
  xp.expect(ran.code != 0, "an install that could not select its release succeeded")?
  sync_ownership.set_directory_mode(x.prefix, 0o755)?
  same_path("the previous generation", selected(x, "previous", old)?, previous)?
  let retried = installed(x, new, urls: x.empty)?
  xp.expect(retried.display() != previous.display(), "the retry did not select the new release")?
  same_path("the new generation", selected(x, "new", new)?, retried)
}

proc crash_after_publication(x: Ctx) -> Result[Unit, Error] {
  let old = publish(x)?
  let previous = installed(x, old)?
  let new = publish(x, version: "two")?
  let fresh = installed(x, new)?
  sync_locked.link_symlink(fp"{x.prefix}/current", "releases/" + sync_pi.pin_entry(loaded(x, old)?, x.key)?.sha256)?
  same_path("the previous generation", selected(x, "previous", old)?, previous)?
  xp.expect(selected(x, "unselected", new)? == null, "the published generation is selected before its install finished")?
  xp.same("the retried install", installed(x, new, urls: x.empty)?.display(), fresh.display())?
  same_path("the new generation", selected(x, "new", new)?, fresh)
}

proc pin_validation(x: Ctx) -> Result[Unit, Error] {
  let pin = publish(x)?
  let pins = [pin.set("builder_revision", ""), pin.set("profile", "unknown"), pin.set("version", "latest"), pin.set("provenance_sha256", ""),
              pin.set("release_url", "http://example.com/latest")]
  for invalid in pins { offline_free(x, "an invalid pin", invalid, "pin")? }
  Ok()
}

proc companions(x: Ctx) -> Result[Unit, Error] {
  let source = fp"{xp.repository()?}/tools/pi/runtime.pin.json"
  let pin = json.decode(source.read_text()?)?.require(Map[Any])?
  xp.expect("companions" not in pin, "the Pi pin still carries companion archives")?
  let copy = fp"{x.root}/pin-with-companions.json"
  json.write(copy, pin.set("companions", null))?
  let loaded_pin = sync_pi.load_pin(copy)?
  xp.same("the loaded version", loaded_pin.version, pin.get("version")?.require(Str)?)
}

proc dispatch(name: Str, x: Ctx) -> Result[Unit, Error] {
  match name {
    "test_headless_install_requires_compiled_entries_and_selects_js_launcher" => headless_install(x)
    "test_install_refuses_archives_outside_the_release_layout" => layout_refusals(x)
    "test_install_noop_without_fetch_and_verified_cache_reuse" => noop_without_fetch(x)
    "test_metadata_changes_reuse_cached_generation_and_reject_modification" => metadata_changes(x)
    "test_missing_asset_retry" => missing_asset(x)
    "test_truncated_wrong_hash_and_size_preserve_prior_and_retry" => broken_archives(x)
    "test_foreign_prefix_and_credentials_preserved" => foreign_prefix(x)
    "test_foreign_symlink_in_release_prefix_is_preserved" => foreign_symlink(x)
    "test_legacy_runtime_is_preserved_until_explicit_migration" => legacy_runtime(x)
    "test_unsafe_paths_and_chained_links" => unsafe_paths(x)
    "test_bad_provenance_and_sums" => bad_metadata(x)
    "test_concurrent_installers_admit_one_download" => concurrent_installers(x)
    "test_interrupted_acquisition_retry" => interrupted_acquisition(x)
    "test_switch_failure_preserves_previous_and_retry_reuses_generation" => switch_failure(x)
    "test_process_crash_after_generation_publication_is_retryable" => crash_after_publication(x)
    "test_pin_validation_never_resolves_latest" => pin_validation(x)
    "test_pin_no_longer_carries_companion_archives" => companions(x)
    else => xp.fail(f"unknown case: {name}")
  }
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  let base = scratch.host_path()?.resolve()?
  let root = fp"{base}/root"
  root.mkdir(parents: true)?
  dispatch(name, context(root)?)
}

proc suite(selected: List[Str]) -> Int {
  var failures = 0
  var ran = 0
  for wanted in selected {
    if wanted not in CASES {
      eprint f"FAIL {wanted}: no such case in {MODULE}"
      failures += 1
    }
  }
  for name in CASES {
    continue when selected.len() > 0 and name not in selected
    ran += 1
    if !xp.report(name, run_case(name)) { failures += 1 }
  }
  let cache = xp.prepared_cache() ?? ""
  if cache != "" { let _ = run.capture --text rm -rf $cache }
  return 1 when failures > 0
  print f"{ran} cases passed"
  0
}

exit suite(args)
