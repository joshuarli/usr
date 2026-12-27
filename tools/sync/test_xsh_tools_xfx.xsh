##! The pinned XFX installer on disposable homes: pin validation, archive verification, install, repeat, plan and doctor, auth probe, rollback and uninstall over served fixture archives, plus an installed closure running with FX/Pi/Codex denied and native Claude Code coordination intact, offline. XFX_REAL_ARTIFACT adds the case that installs the real pinned archive and runs it with FX/Pi/Codex denied and the native Claude Code binary.

use sync_auth
use sync_locked
use sync_links
use sync_tools
use sync_xfx
use xsh_prepared as xp
use xsh_tools_rig as rig

const MODULE = "test_xsh_tools_xfx"
const TARGETS = ["darwin-arm64", "linux-arm64", "linux-x64"]
const TAG = "release-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const OTHER = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const LAUNCHER = r"""#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec "$here/bin/xsh" "$here/src/main.xsh" -- "$@"
"""
const CASES = [
  "pin-validation-and-target-mapping",
  "install-repeat-plan-doctor-auth-uninstall",
  "pin-revert-and-switch-off",
  "mismatches-and-foreign-launcher",
  "auth-probe",
  "quoted-launcher-path",
  "absent-launcher-and-foreign-state", "installed-closure-denies-fx-pi-codex",
]

proc host_triple() -> Result[Str, Error] {
  let host = system.uname()?
  let machine = if host.machine == "arm64" { "aarch64" } else { host.machine }
  Ok(if host.sysname == "Darwin" { f"{machine}-apple-darwin" } else { f"{machine}-unknown-linux-musl" })
}

proc host_target() -> Result[Str, Error] {
  match host_triple()? {
    "aarch64-apple-darwin" => Ok("darwin-arm64")
    "x86_64-unknown-linux-musl" => Ok("linux-x64")
    else => Ok("linux-arm64")
  }
}

proc site_for(home: Path) -> Result[sync_locked.Site, Error] {
  let site = sync_locked.site(home, fp"{home}/tools.lock", host_triple()?, fp"{home}/.local/state/sync/dl-owned")?
  site.ownership.parent().mkdir(parents: true)?
  Ok(site)
}

pure pin_doc(size: Int, sha256: Str, tag: Str = TAG) -> Map[Any] {
  var assets: Map[Any] = {}
  for target in TARGETS {
    assets = assets.set(target, {name: f"xfx-{target}.tar.xz", size: size, sha256: sha256})
  }
  {schema: 1, repository: "laputa-systems/xfx", tag: tag, assets: assets}
}

proc write_pin(repo: Path, size: Int, sha256: Str, tag: Str = TAG) -> Result[Unit, Error] {
  let directory = fp"{repo}/tools/sync"
  directory.mkdir(parents: true)?
  fp"{directory}/xfx.pin.json".write(json.encode(pin_doc(size, sha256, tag))? + "\n")?
  Ok(())
}

proc archive_bytes(c: xp.Case, version: Str = "0.0.21", marker: Str = "ok", xsh_program: Str = "") -> Result[Bytes, Error] {
  let xsh = if xsh_program == "" { f"#!/bin/sh\nprintf '{version}\\n'\n" } else { xsh_program }
  let members = [
    rig.file("bin/xsh", bytes.from_text(xsh), 0o755),
    rig.file("src/main.xsh", bytes.from_text(f"# {marker}\n"), 0o644),
    rig.file("modules/mcp.xsh", bytes.from_text("# module\n"), 0o644),
    rig.file("xsht-config.ini", bytes.from_text("module_path = src\n  modules\n"), 0o644),
    rig.file("xfx", bytes.from_text(LAUNCHER), 0o755),
  ]
  rig.packed(c, members)
}

proc serve(repo: Path, target: Str, archive: Bytes, tag: Str = TAG) -> Result[Path, Error] {
  let asset = f"xfx-{target}.tar.xz"
  let path = fp"{repo}/served/{asset}"
  path.parent().mkdir(parents: true)?
  path.write(archive)?
  let url = f"https://github.com/laputa-systems/xfx/releases/download/{tag}/{asset}"
  let map = fp"{repo}/offline.json"
  var served: Map[Any] = {}
  served = served.set(url, {path: path.display()})
  map.write(json.encode(served)?)?
  Ok(map)
}

proc apply_xfx(site: sync_locked.Site, repo: Path, map: Path) -> Result[Unit, Error] {
  env ({SYNC_XSH_OFFLINE_URLS: map.display()}) { sync_tools.apply(site, repo, site.ownership, "xfx") }?
}

proc state_of(site: sync_locked.Site) -> Str {
  sync_locked.state_text(site, "xfx")
}

proc task_named(ran: xp.Run, name: Str) -> Result[Map[Any], Error] {
  let found = json.decode(ran.out.trim())?.require(Map[Any])?
  for task in found.get("tasks")?.require(List[Any])? {
    let entry = task.require(Map[Any])?
    if (entry.get("name")?.require(Str) ?? "") == name { return Ok(entry) }
  }
  Err(xp.TestError.Failed(f"no task {name} in {ran.out}"))
}

proc check_mutation(location: Path, text: Str, needle: Str) -> Result[Unit, Error] {
  location.write(text)?
  xp.has(needle, sync_xfx.read_pin(location)?.problem, needle)
}

proc pin_validation_and_target_mapping(c: xp.Case) -> Result[Unit, Error] {
  let root = c.root
  let location = fp"{root}/pin.json"
  let absent = sync_xfx.read_pin(location)?
  xp.expect(absent.pin == null and absent.problem == "", "an absent pin file was rejected")?
  let digest = rig.digest_text("fixture")
  write_pin(root, 10, digest)?
  let loaded = sync_xfx.read_pin(fp"{root}/tools/sync/xfx.pin.json")?
  xp.same("pin problem", loaded.problem, "")?
  guard let good = loaded.pin else { return Err(xp.TestError.Failed("a well-formed pin did not read")) }
  xp.same("repository", good.repository, "laputa-systems/xfx")?
  xp.same("tag", good.tag, TAG)?
  xp.same_json("targets", good.assets.keys() |> sort, TARGETS)?
  check_mutation(location, json.encode(pin_doc(10, digest, tag: "xfx-release-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))?, "tag must be")?
  check_mutation(location, json.encode(pin_doc(10, digest, tag: "release-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"))?, "tag must be")?
  check_mutation(location, json.encode(pin_doc(10, digest).set("repository", "joshuarli/xfx"))?, "repository must be laputa-systems/xfx")?
  check_mutation(location, json.encode(pin_doc(10, digest).set("schema", 2))?, "unsupported schema")?
  check_mutation(location, json.encode(pin_doc(10, digest).set("version", "0.0.21"))?, "the pin needs exactly")?
  var fewer: Map[Any] = {}
  for target in TARGETS[1..TARGETS.len()] {
    fewer = fewer.set(target, {name: f"xfx-{target}.tar.xz", size: 10, sha256: digest})
  }
  check_mutation(location, json.encode(pin_doc(10, digest).set("assets", fewer))?, "exactly darwin-arm64, linux-arm64 and linux-x64")?
  var named_assets: Map[Any] = {}
  for target in TARGETS {
    let name = if target == "darwin-arm64" { "darwin.tar.xz" } else { f"xfx-{target}.tar.xz" }
    named_assets = named_assets.set(target, {name: name, size: 10, sha256: digest})
  }
  check_mutation(location, json.encode(pin_doc(10, digest).set("assets", named_assets))?, "darwin-arm64: name must be xfx-darwin-arm64.tar.xz")?
  write_pin(root, 0, digest)?
  xp.has("zero size", sync_xfx.read_pin(fp"{root}/tools/sync/xfx.pin.json")?.problem, "size must be a positive integer")?
  check_mutation(location, json.encode(pin_doc(10, digest).set("assets", {}))?, "assets must be a non-empty object")?
  location.write("{")?
  xp.has("not json", sync_xfx.read_pin(location)?.problem, "is not JSON")?

  write_pin(root, 10, digest)?
  let base = site_for(fp"{root}/home")?
  for pair in [["aarch64-apple-darwin", "darwin-arm64"], ["aarch64-unknown-linux-musl", "linux-arm64"], ["x86_64-unknown-linux-musl", "linux-x64"]] {
    let site = sync_locked.site(fp"{root}/home", fp"{root}/tools.lock", pair[0], base.ownership)?
    let observed = sync_xfx.observe(site, root)?
    xp.same(f"{pair[1]} missing detail", observed.detail, "missing xfx")?
    xp.same(f"{pair[1]} missing state", observed.state, "missing")?
  }
  let unsupported = sync_locked.site(fp"{root}/home", fp"{root}/tools.lock", "riscv64-unknown-linux-musl", base.ownership)?
  let unsupported_observed = sync_xfx.observe(unsupported, root)?
  xp.same("unsupported triple detail", unsupported_observed.detail, "the xfx pin has no asset for riscv64-unknown-linux-musl")?
  xp.same("unsupported keeps", unsupported_observed.state, "missing")?
  let real = sync_xfx.read_pin(fp"{xp.source()?}/xfx.pin.json")?
  xp.same("committed pin problem", real.problem, "")?
  guard let committed = real.pin else { return Err(xp.TestError.Failed("the committed xfx pin did not read")) }
  xp.same("committed repository", committed.repository, "laputa-systems/xfx")?
  xp.expect(regex.compile("^release-[0-9a-f]{40}$")?.matches(committed.tag), f"committed tag: {committed.tag}")?
  xp.same_json("committed targets", committed.assets.keys() |> sort, TARGETS)?
  for target in TARGETS {
    let asset = committed.assets.get(target)?
    xp.same("committed name", asset.name, f"xfx-{target}.tar.xz")?
    xp.expect(asset.size > 1000000, f"{target} size: {asset.size}")?
  }
  Ok()
}

proc install_repeat_plan_doctor_auth_uninstall(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  rig.clear_urls(c)?
  rig.setenv(c, "SYNC_JOBS", "1")?
  let target = host_target()?
  let archive = archive_bytes(c, "0.0.21", "A")?
  let digest = rig.digest(archive)
  write_pin(c.root, archive.len(), digest)?
  let asset = f"xfx-{target}.tar.xz"
  let url = f"https://github.com/laputa-systems/xfx/releases/download/{TAG}/{asset}"
  rig.put(c, url, archive)?
  let home = fp"{c.root}/home"
  let launcher = fp"{home}/.local/bin/xfx"
  let state = fp"{home}/.local/state/dl/xfx"
  let payload = fp"{home}/.local/share/buildlib/cache/xfx/{digest}"

  let first = rig.sync(c, ["tools", "xfx", "--json"], 0)?
  let installed = task_named(first, "tool:xfx")?
  xp.same("install state", installed.get("state")?.require(Str)?, "applied")?
  xp.same("install detail", installed.get("detail")?.require(Str)?, "xfx 0.0.21 is current")?
  xp.same("launcher text", launcher.read_text()?, f"#!/bin/sh\nexec '{payload}/xfx' \"$@\"\n")?
  xp.same_int("launcher mode", fs.stat(launcher)?.mode.bit_and(0o777), 0o755)?
  xp.same("state record", state.read_text()?.trim(), digest)?
  for file in ["xfx", "bin/xsh", "src/main.xsh", "modules/mcp.xsh", "xsht-config.ini"] {
    xp.expect(xp.has_file(fp"{payload}/{file}"), f"installed payload lacks {file}")?
  }
  let owned_path = fp"{home}/.local/state/sync/dl-owned"
  let owned = owned_path.read_text()?
  xp.has("owned payload", owned, f"D\t{payload}")?
  xp.has("owned launcher", owned, f"F\t{launcher}")?
  xp.has("owned state", owned, f"F\t{state}")?
  xp.expect(xp.has_file(fp"{home}/.local/state/sync/dl-owned.verified.json"), "no proof manifest")?
  let version = xp.exec([launcher.display(), "--version"], {PATH: "/usr/bin:/bin:/usr/sbin:/sbin"}, c.root)?
  xp.same("launcher version", version.out, "0.0.21\n")?
  xp.same_int("launcher version status", version.code, 0)?

  rig.clear_urls(c)?
  let before_launcher = launcher.read_text()?
  let before_state = state.read_text()?
  let repeat = rig.sync(c, ["tools", "xfx", "--json"], 0)?
  let again = task_named(repeat, "tool:xfx")?
  xp.same("repeat state", again.get("state")?.require(Str)?, "current")?
  xp.same("repeat detail", again.get("detail")?.require(Str)?, "xfx 0.0.21 is current")?
  xp.same("repeat launcher", launcher.read_text()?, before_launcher)?
  xp.same("repeat record", state.read_text()?, before_state)?

  let plan = rig.sync(c, ["plan"], 0)?
  xp.has("plan xfx line", plan.out, "tool:xfx")?
  xp.has("plan version", plan.out, "xfx 0.0.21 is current")?
  let plan_json = rig.sync(c, ["plan", "--json"], 0)?
  let planned = task_named(plan_json, "tool:xfx")?
  xp.same("plan json state", planned.get("state")?.require(Str)?, "check")?
  xp.same("plan json detail", planned.get("detail")?.require(Str)?, "xfx 0.0.21 is current")?

  let probe_before = rig.digest(launcher.read_bytes()?)?
  let doctor = xp.exec(["/bin/sh", f"{c.root}/sync", "doctor", "--json"], rig.environment(c)?, c.root)?
  xp.expect(doctor.code in [0, 1], f"doctor status {doctor.code}: {doctor.err}")?
  let lines = rig.lines_of(doctor.out)
  let report = json.decode(lines[lines.len() - 1])?.require(Map[Any])?
  var doctor_task: Map[Any]? = null
  for task in report.get("tasks")?.require(List[Any])? {
    let entry = task.require(Map[Any])?
    if (entry.get("name")?.require(Str) ?? "") == "tool:xfx" { doctor_task = entry }
  }
  guard let found = doctor_task else { return Err(xp.TestError.Failed(f"doctor has no tool:xfx task: {doctor.out}")) }
  xp.same("doctor state", found.get("state")?.require(Str)?, "check")?
  xp.same("doctor detail", found.get("detail")?.require(Str)?, "xfx 0.0.21 is current")?
  xp.same("doctor read-only launcher", rig.digest(launcher.read_bytes()?)?, probe_before)?
  xp.same("doctor read-only record", state.read_text()?, before_state)?

  let switches = sync_links.read_switches(c.root)?
  let probes = sync_auth.login_lines(home, switches)?
  let xfx_lines = [line for line in probes if line.name == "auth:xfx"]
  xp.same_int("auth probe count", xfx_lines.len(), 1)?
  xp.same("auth probe state", xfx_lines[0].state, "login")?
  xp.same("auth probe detail", xfx_lines[0].detail, "could not check — xfx status --json")?
  let empty_home = fp"{c.root}/empty-home"
  empty_home.mkdir(parents: true)?
  xp.same_int("absent xfx is skipped", [line for line in sync_auth.login_lines(empty_home, switches)? if line.name == "auth:xfx"].len(), 0)?

  rig.write(c, ".local/bin/keep-me", "#!/bin/sh\nexit 0\n")?
  rig.write(c, ".local/state/dl/notes", "keep\n", 0o644)?
  let foreign = fp"{home}/.local/share/buildlib/cache/xfx/{rig.digest_text("foreign")}/stray"
  foreign.parent().mkdir(parents: true)?
  foreign.write("keep\n")?
  let uninstall = rig.sync(c, ["uninstall"], 0)?
  xp.expect(!xp.has_entry(launcher), "uninstall kept the owned launcher")?
  xp.expect(!xp.has_entry(state), "uninstall kept the owned state record")?
  xp.expect(!xp.has_entry(payload), "uninstall kept the owned payload")?
  xp.expect(xp.has_file(fp"{home}/.local/bin/keep-me"), "uninstall removed a foreign launcher")?
  xp.expect(xp.has_file(fp"{home}/.local/state/dl/notes"), "uninstall removed a foreign state file")?
  xp.expect(xp.has_file(foreign), "uninstall removed a foreign cache file")?
  xp.expect(!xp.has_entry(owned_path), "uninstall kept the ownership record")?
  let _ = uninstall
  Ok()
}

proc pin_revert_and_switch_off(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  rig.clear_urls(c)?
  rig.setenv(c, "SYNC_JOBS", "1")?
  let target = host_target()?
  let asset = f"xfx-{target}.tar.xz"
  let archive_a = archive_bytes(c, "0.0.21", "A")?
  let archive_b = archive_bytes(c, "0.0.21", "B")?
  let digest_a = rig.digest(archive_a)
  let digest_b = rig.digest(archive_b)
  xp.expect(digest_a != digest_b, "fixture archives did not differ")?
  let home = fp"{c.root}/home"
  let launcher = fp"{home}/.local/bin/xfx"
  let state = fp"{home}/.local/state/dl/xfx"
  let payload_a = fp"{home}/.local/share/buildlib/cache/xfx/{digest_a}"
  let payload_b = fp"{home}/.local/share/buildlib/cache/xfx/{digest_b}"

  write_pin(c.root, archive_a.len(), digest_a)?
  rig.put(c, f"https://github.com/laputa-systems/xfx/releases/download/{TAG}/{asset}", archive_a)?
  let first = rig.sync(c, ["tools", "xfx", "--json"], 0)?
  xp.same("A applied", task_named(first, "tool:xfx")?.get("state")?.require(Str)?, "applied")?
  xp.same("A record", state.read_text()?.trim(), digest_a)?

  write_pin(c.root, archive_b.len(), digest_b)?
  rig.put(c, f"https://github.com/laputa-systems/xfx/releases/download/{TAG}/{asset}", archive_b)?
  let second = rig.sync(c, ["tools", "xfx", "--json"], 0)?
  xp.same("B applied", task_named(second, "tool:xfx")?.get("state")?.require(Str)?, "applied")?
  xp.same("B record", state.read_text()?.trim(), digest_b)?
  xp.same("B launcher", launcher.read_text()?, f"#!/bin/sh\nexec '{payload_b}/xfx' \"$@\"\n")?

  rig.clear_urls(c)?
  write_pin(c.root, archive_a.len(), digest_a)?
  let rollback = rig.sync(c, ["tools", "xfx", "--json"], 0)?
  xp.same("rollback applied", task_named(rollback, "tool:xfx")?.get("state")?.require(Str)?, "applied")?
  xp.same("rollback record", state.read_text()?.trim(), digest_a)?
  xp.same("rollback launcher", launcher.read_text()?, f"#!/bin/sh\nexec '{payload_a}/xfx' \"$@\"\n")?
  xp.expect(xp.has_file(fp"{payload_a}/src/main.xsh"), "the rolled-back payload is missing")?
  xp.expect(xp.has_file(fp"{payload_b}/src/main.xsh"), "the previous payload was deleted")?

  rig.switch(c, {xfx: false})?
  let refused = rig.sync(c, ["tools", "xfx"], 1)?
  xp.has("switch off refusal", refused.err, "disabled in harnesses.json: xfx")?
  xp.same("switch off keeps launcher", launcher.read_text()?, f"#!/bin/sh\nexec '{payload_a}/xfx' \"$@\"\n")?

  rig.setenv(c, "XFX_PIN", f"{c.root}/absent.pin.json")?
  rig.switch(c, {xfx: true})?
  let retired = rig.sync(c, ["tools", "xfx", "--json"], 0)?
  xp.same("retire applied", task_named(retired, "tool:xfx")?.get("state")?.require(Str)?, "applied")?
  xp.expect(!xp.has_entry(launcher), "retire kept the launcher")?
  xp.expect(!xp.has_entry(state), "retire kept the state record")?
  xp.expect(!xp.has_entry(payload_a), "retire kept payload A")?
  xp.expect(!xp.has_entry(payload_b), "retire kept payload B")?
  let owned = fp"{home}/.local/state/sync/dl-owned"
  let remaining = if xp.has_file(owned) { rig.lines_of(owned.read_text()?) } else { [] }
  let kept_claims = [line for line in remaining if (line.starts_with("F\t") or line.starts_with("D\t")) and ("xfx" in line)]
  xp.same_json("retire kept xfx owned paths", kept_claims, [])?
  Ok()
}

proc apply_failure(site: sync_locked.Site, repo: Path, map: Path, label: Str, needle: Str) -> Result[Unit, Error] {
  match apply_xfx(site, repo, map) {
    Ok(_) => Err(xp.TestError.Failed(f"{label}: accepted"))
    Err(failure) => xp.has(label, failure.message.replace("RuntimeError: install xfx skipped: ", with: ""), needle)
  }
}

proc mismatches_and_foreign_launcher(c: xp.Case) -> Result[Unit, Error] {
  let root = c.root
  let target = host_target()?
  let archive = archive_bytes(c, "0.0.21", "ok")?
  let digest = rig.digest(archive)
  let repo = fp"{root}/repo"
  let home = fp"{root}/home"
  home.mkdir(parents: true)?
  let site = site_for(home)?
  let map = serve(repo, target, archive)?

  write_pin(repo, archive.len(), OTHER)?
  apply_failure(site, repo, map, "digest mismatch", "pinned")?
  xp.expect(!xp.has_entry(fp"{site.dest}/xfx"), "a digest mismatch installed a launcher")?

  write_pin(repo, archive.len() + 10, digest)?
  match apply_xfx(site, repo, map) {
    Ok(_) => Err(xp.TestError.Failed("a size mismatch was accepted"))?
    Err(failure) => xp.has("size mismatch", failure.message, "served")?
  }
  xp.expect(!xp.has_entry(fp"{site.dest}/xfx"), "a size mismatch installed a launcher")?

  let missing_modules = rig.packed(c, [
    rig.file("bin/xsh", bytes.from_text("#!/bin/sh\nprintf '0.0.21\\n'\n"), 0o755),
    rig.file("src/main.xsh", bytes.from_text("# x\n"), 0o644),
    rig.file("xsht-config.ini", bytes.from_text("module_path = src\n"), 0o644),
    rig.file("xfx", bytes.from_text(LAUNCHER), 0o755),
  ])?
  let missing_map = serve(repo, target, missing_modules)?
  write_pin(repo, missing_modules.len(), rig.digest(missing_modules))?
  apply_failure(site, repo, missing_map, "missing modules", "missing modules")?

  let extra_member = rig.packed(c, [
    rig.file("bin/xsh", bytes.from_text("#!/bin/sh\nprintf '0.0.21\\n'\n"), 0o755),
    rig.file("src/main.xsh", bytes.from_text("# x\n"), 0o644),
    rig.file("modules/mcp.xsh", bytes.from_text("# m\n"), 0o644),
    rig.file("xsht-config.ini", bytes.from_text("module_path = src\n"), 0o644),
    rig.file("xfx", bytes.from_text(LAUNCHER), 0o755),
    rig.file("extra", bytes.from_text("x"), 0o644),
  ])?
  let extra_map = serve(repo, target, extra_member)?
  write_pin(repo, extra_member.len(), rig.digest(extra_member))?
  apply_failure(site, repo, extra_map, "extra entry", "unexpected entry extra")?

  let link_member = rig.packed(c, [
    rig.file("bin/xsh", bytes.from_text("#!/bin/sh\nprintf '0.0.21\\n'\n"), 0o755),
    rig.file("src/main.xsh", bytes.from_text("# x\n"), 0o644),
    rig.file("modules/mcp.xsh", bytes.from_text("# m\n"), 0o644),
    rig.file("xsht-config.ini", bytes.from_text("module_path = src\n"), 0o644),
    rig.file("xfx", bytes.from_text(LAUNCHER), 0o755),
    rig.sym("src/link.xsh", "main.xsh", 0o644),
  ])?
  let link_map = serve(repo, target, link_member)?
  write_pin(repo, link_member.len(), rig.digest(link_member))?
  apply_failure(site, repo, link_map, "symlink member", "could not be extracted")?

  let bad_smoke = archive_bytes(c, "0.0.22", "ok")?
  let smoke_map = serve(repo, target, bad_smoke)?
  write_pin(repo, bad_smoke.len(), rig.digest(bad_smoke))?
  apply_failure(site, repo, smoke_map, "smoke mismatch", "printed 0.0.22, pinned 0.0.21")?

  let good_map = serve(repo, target, archive)?
  write_pin(repo, archive.len(), digest)?
  apply_xfx(site, repo, good_map)?
  let good_text = fp"{site.dest}/xfx".read_text()?
  let good_state = state_of(site)?
  xp.same("baseline state", good_state, digest)?
  let kept_map = serve(repo, target, bad_smoke)?
  write_pin(repo, bad_smoke.len(), rig.digest(bad_smoke))?
  apply_xfx(site, repo, kept_map)?
  xp.same("kept launcher after smoke failure", fp"{site.dest}/xfx".read_text()?, good_text)?
  xp.same("kept state after smoke failure", state_of(site), good_state)?
  let digest_map = serve(repo, target, archive)?
  write_pin(repo, archive.len(), OTHER)?
  apply_xfx(site, repo, digest_map)?
  xp.same("kept launcher after digest failure", fp"{site.dest}/xfx".read_text()?, good_text)?
  xp.same("kept state after digest failure", state_of(site), good_state)?

  let foreign_home = fp"{root}/foreign-home"
  fp"{foreign_home}/.local/bin".mkdir(parents: true)?
  let foreign_launcher = fp"{foreign_home}/.local/bin/xfx"
  foreign_launcher.write("#!/bin/sh\necho foreign\n")?
  let foreign_site = site_for(foreign_home)?
  write_pin(repo, archive.len(), digest)?
  let probe = sync_tools.probe(foreign_site, repo, "xfx")?
  xp.expect(probe.conflict, "a foreign launcher does not conflict")?
  xp.has("foreign probe detail", probe.detail, "not a sync-managed xfx launcher")?
  apply_failure(foreign_site, repo, good_map, "foreign launcher", "is not a sync-managed xfx launcher")?
  xp.same("foreign launcher preserved", foreign_launcher.read_text()?, "#!/bin/sh\necho foreign\n")?
  Ok()
}

proc absent_launcher_and_foreign_state(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  rig.clear_urls(c)?
  let repo = c.root
  let target = host_target()?
  let archive = archive_bytes(c, "0.0.21", "F")?
  let digest = rig.digest(archive)
  write_pin(repo, archive.len(), digest)?
  let map = serve(repo, target, archive)?
  let home = fp"{repo}/home"
  let site = site_for(home)?
  apply_xfx(site, repo, map)?
  let launcher = fp"{site.dest}/xfx"
  let state = fp"{site.state}/xfx"
  let payload = fp"{site.cache}/xfx/{digest}"
  let owned = fp"{home}/.local/state/sync/dl-owned"
  let manifest = fp"{home}/.local/state/sync/dl-owned.verified.json"
  xp.expect(xp.has_dir(payload), "payload missing after install")?
  launcher.remove()?
  state.write("foreign\n")?
  env ({XFX_PIN: f"{repo}/absent.pin.json"}) { apply_xfx(site, repo, map) }?
  xp.expect(!xp.has_entry(payload), "owned payload survived retirement with an absent launcher and foreign state")?
  xp.same("foreign state kept", state.read_text()?, "foreign\n")?
  let manifest_doc = json.read(manifest)?.require(Map[Any])?
  let entries = manifest_doc.get("entries")?.require(Map[Any])? ?? {}
  let stale = [key for {key} in entries if (key == launcher.display() or key == payload.display())]
  xp.same_json("manifest still lists removed xfx proofs", stale, [])?
  let remaining = if xp.has_file(owned) { rig.lines_of(owned.read_text()?) } else { [] }
  let claims = [line for line in remaining if (f"\t{launcher.display()}" == line or f"\t{payload.display()}" == line)]
  xp.same_json("owned claims still list removed xfx paths", claims, [])?
  Ok()
}

proc quoted_launcher_path(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  rig.clear_urls(c)?
  let repo = c.root
  let target = host_target()?
  let archive = archive_bytes(c, "0.0.21", "Q")?
  let digest = rig.digest(archive)
  write_pin(repo, archive.len(), digest)?
  let map = serve(repo, target, archive)?
  let home = fp"{repo}/quo'te-home"
  fp"{home}/.local/bin".mkdir(parents: true)?
  let site = site_for(home)?
  apply_xfx(site, repo, map)?
  let launcher = fp"{site.dest}/xfx"
  let payload = fp"{site.cache}/xfx/{digest}"
  let expected = "#!/bin/sh\nexec '" + f"{payload}/xfx".replace("'", with: "'\"'\"'") + "' \"$@\"\n"
  xp.same("quoted launcher", launcher.read_text()?, expected)?
  let observed = sync_xfx.observe(site, repo)?
  xp.same("quoted launcher observed", observed.state, "current")?
  let repeated = apply_xfx(site, repo, map)?
  xp.expect(!xp.has_entry(launcher) == false, "repeat removed the quoted launcher")?
  xp.same("quoted launcher repeat", launcher.read_text()?, expected)?
  env ({XFX_PIN: f"{repo}/absent.pin.json"}) { apply_xfx(site, repo, map) }?
  xp.expect(!xp.has_entry(launcher), "quoted launcher was not retired")?
  xp.expect(!xp.has_entry(payload), "quoted payload was not retired")?
  Ok()
}

proc xfx_probe(home: Path, switches: Map[Bool]) -> Result[List[Str], Error] {
  let lines = sync_auth.login_lines(home, switches)?
  let found = [line for line in lines if line.name == "auth:xfx"]
  xp.same_int("xfx probe count", found.len(), 1)?
  Ok([found[0].state, found[0].detail])
}

proc write_xfx(binary: Path, log: Path, status: Str, subscription: Str = "") -> Result[Unit, Error] {
  var cases = "  'status --json') printf '%s\\n' '" + status + "'; exit 0 ;;\n"
  if subscription != "" {
    cases = cases + "  'subscription status --json') printf '%s\\n' '" + subscription + "'; exit 0 ;;\n"
  }
  let script = "#!/bin/sh\nprintf '%s\\n' \"$*\" >> '" + log.display() + "'\ncase \"$*\" in\n" + cases + "  *) exit 3 ;;\nesac\n"
  binary.write(script, 0o755)
}

proc auth_probe(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  rig.clear_urls(c)?
  let home = fp"{c.root}/home"
  fp"{home}/.local/bin".mkdir(parents: true)?
  let binary = fp"{home}/.local/bin/xfx"
  let log = fp"{c.root}/xfx-args.log"
  let all = json.read(fp"{xp.repository()?}/harnesses.json")?.require(Map[Any])?
  var switches: Map[Bool] = {}
  for name in all.keys() { switches = switches.set(name, true) }

  let configured = "{\"version\":\"0.0.21\",\"home\":\"/secret/home/.fx\",\"present\":true,\"valid\":true,\"provider\":\"opencode-go\",\"route\":\"go\",\"auth\":\"none\",\"connection_ok\":true,\"account\":\"secret@example.invalid\",\"token\":\"tok-canary\"}"
  write_xfx(binary, log, configured)?
  log.write("")?
  let ready = xfx_probe(home, switches)?
  xp.same_json("configured profile", ready, ["current", "configured — valid XFX profile"])?
  xp.same_json("configured reads status only", rig.lines_of(log.read_text()?), ["status --json"])?
  for needle in ["secret", "token", "canary", "@"] {
    xp.lacks(f"configured profile hides {needle}", ready[1], needle)?
  }

  let missing = "{\"version\":\"0.0.21\",\"present\":false,\"valid\":false,\"provider\":\"\",\"connection_ok\":false}"
  write_xfx(binary, log, missing)?
  xp.same_json("missing settings", xfx_probe(home, switches)?, ["login", "not configured — configure providers in ~/.fx/settings.json"])?

  let broken = "{\"version\":\"0.0.21\",\"present\":true,\"valid\":false,\"provider\":\"opencode-go\",\"connection_ok\":false}"
  write_xfx(binary, log, broken)?
  xp.same_json("connection failure", xfx_probe(home, switches)?, ["login", "configuration invalid — xfx status reports connection_ok false; run xfx doctor"])?

  let invalid = "{\"version\":\"0.0.21\",\"present\":true,\"valid\":false,\"provider\":\"opencode-go\",\"connection_ok\":true}"
  write_xfx(binary, log, invalid)?
  xp.same_json("invalid profile", xfx_probe(home, switches)?, ["login", "configuration invalid — run xfx doctor"])?

  let subscription_profile = "{\"version\":\"0.0.21\",\"present\":true,\"valid\":true,\"provider\":\"subscription\",\"route\":\"responses\",\"auth\":\"broker\",\"connection_ok\":true}"
  let subscription_ready = "{\"configured\":true,\"host_id\":\"host-canary\",\"account\":{\"subject\":\"sub-canary\",\"email\":\"acct-secret@example.invalid\",\"client_id\":\"cid-canary\",\"issuer\":\"https://auth.openai.com\"},\"scopes\":[\"chatgpt.tokens.use.direct\"],\"plan_usage\":true,\"expires_at\":123,\"expired\":false,\"access_token\":\"token-canary\"}"
  write_xfx(binary, log, subscription_profile, subscription_ready)?
  log.write("")?
  let signed_in = xfx_probe(home, switches)?
  xp.same_json("subscription configured", signed_in, ["current", "signed in — subscription configured"])?
  xp.same_json("subscription reads status and subscription status", rig.lines_of(log.read_text()?), ["status --json", "subscription status --json"])?
  for needle in ["sub-canary", "acct-secret", "token", "plan", "host-canary", "@"] {
    xp.lacks(f"subscription configured hides {needle}", signed_in[1], needle)?
  }

  let subscription_absent = "{\"configured\":false,\"host_id\":null,\"account\":null,\"plan_usage\":false}"
  write_xfx(binary, log, subscription_profile, subscription_absent)?
  xp.same_json("subscription not configured", xfx_probe(home, switches)?, ["login", "not signed in — xfx subscription login"])?

  let subscription_denied = "#!/bin/sh\ncase \"$*\" in\n  'status --json') printf '%s\\n' '" + subscription_profile + "' ;;\n  *) printf '%s\\n' '{\"configured\":true,\"account\":{\"email\":\"acct-secret@example.invalid\"},\"token\":\"token-canary\"}'; exit 1 ;;\nesac\n"
  binary.write(subscription_denied, 0o755)?
  let denied = xfx_probe(home, switches)?
  xp.same_json("subscription status failure", denied, ["login", "could not check — xfx subscription status --json"])?
  xp.lacks("subscription failure hides account data", denied[1], "acct-secret")?

  let subscription_unexpected = "#!/bin/sh\ncase \"$*\" in\n  'status --json') printf '%s\\n' '" + subscription_profile + "' ;;\n  *) printf '%s\\n' '{\"account\":{\"email\":\"acct-secret@example.invalid\"},\"plan_usage\":true}' ;;\nesac\n"
  binary.write(subscription_unexpected, 0o755)?
  let unexpected = xfx_probe(home, switches)?
  xp.same_json("subscription unexpected json", unexpected, ["login", "could not check — xfx subscription status --json"])?
  xp.lacks("subscription unexpected hides account data", unexpected[1], "acct-secret")?

  binary.write("#!/bin/sh\nprintf '0.0.21\\naccount=secret@example.invalid\\n'\n", 0o755)?
  let garbage = xfx_probe(home, switches)?
  xp.same_json("unexpected status output", garbage, ["login", "could not check — xfx status --json"])?
  xp.lacks("unexpected status hides stdout", garbage[1], "secret")?

  binary.write("#!/bin/sh\nprintf '%s\\n' '" + configured + "'\nexit 1\n", 0o755)?
  xp.same_json("failing status exit", xfx_probe(home, switches)?, ["login", "could not check — xfx status --json"])?

  binary.write("#!/bin/sh\nprintf '%s\\n' '{\"provider\":\"opencode-go\"}'\n", 0o755)?
  xp.same_json("status missing fields", xfx_probe(home, switches)?, ["login", "could not check — xfx status --json"])?

  write_xfx(binary, log, configured)?
  xp.same_int("switch off skips", [line for line in sync_auth.login_lines(home, switches.set("xfx", false))? if line.name == "auth:xfx"].len(), 0)?
  binary.remove()?
  xp.same_int("absent binary skips", [line for line in sync_auth.login_lines(home, switches)? if line.name == "auth:xfx"].len(), 0)?

  let payload = fp"{home}/.local/share/buildlib/cache/xfx/{rig.digest_text("probe")}/xfx"
  payload.parent().mkdir(parents: true)?
  payload.write("#!/bin/sh\ncase \"$*\" in\n  --version) printf '0.0.21\\n' ;;\n  *) printf 'not json secret-token\\n'; exit 4 ;;\nesac\n", 0o755)?
  binary.write(f"#!/bin/sh\nexec '{payload}' \"$@\"\n", 0o755)?
  let planned = rig.sync(c, ["plan", "--json"], 0)?
  let auth_task = task_named(planned, "auth:xfx")?
  xp.same("plan auth state", auth_task.get("state")?.require(Str)?, "login")?
  xp.same("plan auth detail", auth_task.get("detail")?.require(Str)?, "could not check — xfx status --json")?
  xp.expect(!("secret-token" in planned.out), "plan output leaked the probe stdout")?
  Ok()
}

const CLOSURE_XSH = r"""#!/bin/sh
set -eu
entry=${1-}
case "$entry" in
  */src/main.xsh) ;;
  *) printf 'closure fixture: unexpected entry %s\n' "$entry" >&2; exit 2 ;;
esac
shift
[ "${1-}" = "--" ] && shift
case "${1-}" in
  --version) printf '%s\n' '0.0.21' ;;
  status) printf '{"product":"xfx","version":"0.0.21","ok":true}\n' ;;
  observe) printf '{"schema":"session.observe/v1","sessions":[]}\n' ;;
  *) printf 'closure fixture: unsupported command %s\n' "${1-}" >&2; exit 2 ;;
esac
"""
const DENY_STUB = r"""#!/bin/sh
printf 'DENY_NAME %s\n' "$*" >> 'DENY_LOG'
exit 127
"""
const FAKE_CLAUDE = r"""#!/bin/sh
set -eu
printf '%s\n' "${1-}" >> 'CLAUDE_LOG'
printf '2.1.337 (Claude Code)\n'
"""

proc installed_closure_denies_fx_pi_codex(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  rig.clear_urls(c)?
  rig.setenv(c, "SYNC_JOBS", "1")?
  let repo = xp.repository()?
  let target = host_target()?
  let archive = archive_bytes(c, xsh_program: CLOSURE_XSH)?
  let digest = rig.digest(archive)
  let home = fp"{c.root}/home"
  let site = site_for(home)?
  let launcher = fp"{site.dest}/xfx"
  let state = fp"{site.state}/xfx"
  let payload = fp"{site.cache}/xfx/{digest}"
  let claude_settings = fp"{home}/.claude/settings.json"
  claude_settings.parent().mkdir(parents: true)?
  (fp"{repo}/dotfiles/base/.claude/settings.json").copy(to: claude_settings)?
  let settings_text = claude_settings.read_text()?
  for name in ["fx", "pi", "codex"] {
    xp.lacks(f"claude settings reference {name}", settings_text, f".local/bin/{name}")?
  }
  let claude_json = fp"{home}/.claude.json"
  let claude_mcp: Map[Any] = {"agent-mail": {type: "stdio", command: "agent-mail", args: ["mcp"]}}
  claude_json.write(json.encode({mcpServers: claude_mcp})? + "\n")?
  let settings_before = claude_settings.read_bytes()?.sha256().hex()
  let json_before = claude_json.read_text()?
  write_pin(c.root, archive.len(), digest)?
  let map = serve(c.root, target, archive)?
  apply_xfx(site, c.root, map)?
  xp.expect(xp.has_dir(payload), "payload missing after install")?
  xp.same("installed digest record", state.read_text()?.trim(), digest)?
  xp.same("installed launcher", launcher.read_text()?, f"#!/bin/sh\nexec '{payload}/xfx' \"$@\"\n")?
  let observed = sync_xfx.observe(site, c.root)?
  xp.same("observe state", observed.state, "current")?
  xp.same("observe detail", observed.detail, "xfx 0.0.21 is current")?
  xp.same("observe record", observed.record, digest)?

  let closure = fp"{c.root}/closure"
  let deny = fp"{closure}/deny-bin"
  let tools_bin = fp"{closure}/tools-bin"
  let deny_log = fp"{closure}/denied.log"
  let claude_log = fp"{closure}/claude.log"
  for name in ["fx", "pi", "codex"] {
    rig.script(c, f"closure/deny-bin/{name}", DENY_STUB.replace("DENY_NAME", with: name).replace("DENY_LOG", with: deny_log.display()))?
  }
  rig.script(c, "closure/tools-bin/claude", FAKE_CLAUDE.replace("CLAUDE_LOG", with: claude_log.display()))?
  let run_tmp = fp"{closure}/tmp"
  run_tmp.mkdir(parents: true)?
  let denied_path = f"{deny}:{tools_bin}:/usr/bin:/bin"
  let clean = ["/usr/bin/env", "-i", f"HOME={home.display()}", f"TMPDIR={run_tmp.display()}", f"PATH={denied_path}"]

  let version = xp.exec(clean + [launcher.display(), "--version"], {}, c.root)?
  xp.same("closure version", version.out, "0.0.21\n")?
  xp.same_int("closure version status: " + version.err, version.code, 0)?
  let status = xp.exec(clean + [launcher.display(), "status", "--json"], {}, c.root)?
  xp.same_int("closure status status: " + status.err, status.code, 0)?
  xp.same("closure status", status.out, "{\"product\":\"xfx\",\"version\":\"0.0.21\",\"ok\":true}\n")?
  let observed_run = xp.exec(clean + [launcher.display(), "observe", "--json"], {}, c.root)?
  xp.same_int("closure observe status: " + observed_run.err, observed_run.code, 0)?
  xp.same("closure observe", observed_run.out.trim(), "{\"schema\":\"session.observe/v1\",\"sessions\":[]}")?
  let absent = xp.exec(["/usr/bin/env", "-i", f"HOME={home.display()}", f"TMPDIR={run_tmp.display()}", "PATH=/usr/bin:/bin", launcher.display(), "--version"], {}, c.root)?
  xp.same("closure version with fx/pi/codex absent", absent.out, "0.0.21\n")?
  xp.same_int("closure version absent status: " + absent.err, absent.code, 0)?
  let denied = if xp.has_file(deny_log) { deny_log.read_text()? } else { "" }
  xp.same("denied fx/pi/codex invocations", denied, "")?

  let claude = xp.exec(clean + [f"{tools_bin}/claude", "--version"], {}, c.root)?
  xp.same_int("native claude status: " + claude.err, claude.code, 0)?
  xp.same("native claude version", claude.out, "2.1.337 (Claude Code)\n")?
  xp.expect(xp.has_file(claude_log) and "--version" in claude_log.read_text()?, "the native claude command did not run")?
  let runtime = xp.runtime()?
  let event = json.encode({tool_name: "Agent", tool_input: {model: "opus", prompt: "x"}, cwd: repo.display()})?
  let guard_words = ["/usr/bin/env", "-i", f"HOME={home.display()}", f"TMPDIR={run_tmp.display()}", f"PATH={denied_path}",
                     f"XSH_MODULE_PATH={runtime.library}:{repo}/tools/subagent-bridge/src:{repo}/tools/policy"]
  let guarded = xp.exec(guard_words + [runtime.exe, f"{repo}/tools/subagent-bridge/src/native_guard.xsh"], {}, repo, input: event)?
  xp.same_int("native claude agent guard status: " + guarded.err, guarded.code, 0)?
  xp.same("native claude agent guard output", guarded.out, "")?
  xp.same("altered claude settings", claude_settings.read_bytes()?.sha256().hex(), settings_before)?
  xp.same("altered claude.json", claude_json.read_text()?, json_before)?

  env ({XFX_PIN: f"{c.root}/absent.pin.json"}) { apply_xfx(site, c.root, map) }?
  xp.expect(!xp.has_entry(launcher), "uninstall kept the launcher")?
  xp.expect(!xp.has_entry(payload), "uninstall kept the payload")?
  xp.same("uninstall altered claude settings", claude_settings.read_bytes()?.sha256().hex(), settings_before)?
  xp.same("uninstall altered claude.json", claude_json.read_text()?, json_before)?
  let final_denied = if xp.has_file(deny_log) { deny_log.read_text()? } else { "" }
  xp.same("denied invocations after uninstall", final_denied, "")?
  Ok()
}

const REAL_CASE = "real-installed-closure-denies-fx-pi-codex"

proc host_claude() -> Result[Path, Error] {
  let home = env.get("HOME") ?? ""
  let inherited = env.get("PATH") ?? "/usr/bin:/bin"
  let search = if home != "" { f"{home}/.local/bin:{inherited}" } else { inherited }
  let ran = match process.capture(process.command_argv("/usr/bin/env", ["/usr/bin/env", f"PATH={search}", "/bin/sh", "-c", "command -v claude"], stdin: b"", timeout: 10s)) {
    Ok(found) => found
    Err(failure) => { return Err(xp.TestError.Failed(f"cannot look up claude on PATH: {failure.message}")) }
  }
  let found = ran.stdout.decode_lossy().trim()
  if !ran.status.ok or found == "" {
    return Err(xp.TestError.Failed(f"no claude on PATH; set CLAUDE_REAL_BINARY to the real Claude Code binary: {ran.stderr.decode_lossy().trim()}"))
  }
  Ok(fp"{found}")
}

proc real_claude_binary() -> Result[Path, Error] {
  let given = env.get_or("CLAUDE_REAL_BINARY", "") ?? ""
  let candidate = if given != "" { fp"{given}" } else { host_claude()? }
  let resolved = match candidate.resolve() {
    Ok(found) => found
    Err(failure) => { return Err(xp.TestError.Failed(f"cannot resolve the real claude binary {candidate.display()}: {failure.message}")) }
  }
  xp.expect(xp.has_file(resolved), f"the real claude binary is not a regular file: {resolved.display()}")?
  Ok(resolved)
}

proc real_closure_archive(repo: Path, target: Str) -> Result[Bytes, Error] {
  let given = env.get_or("XFX_REAL_ARTIFACT", "") ?? ""
  xp.expect(given != "", "XFX_REAL_ARTIFACT is not set")?
  let archive_path = fp"{given}"
  xp.expect(xp.has_file(archive_path), f"XFX_REAL_ARTIFACT is not a file: {given}")?
  let archive = archive_path.read_bytes()?
  let digest = rig.digest(archive)
  let read = sync_xfx.read_pin(fp"{repo}/tools/sync/xfx.pin.json")?
  xp.same("committed xfx pin problem", read.problem, "")?
  guard let pin = read.pin else { return Err(xp.TestError.Failed("the committed xfx pin did not read")) }
  let asset = pin.assets.get(target)?
  xp.same_int(f"real {target} archive size", archive.len(), asset.size)?
  xp.same(f"real {target} archive sha256", digest, asset.sha256)?
  Ok(archive)
}

proc real_installed_closure_denies_fx_pi_codex(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  rig.clear_urls(c)?
  rig.setenv(c, "SYNC_JOBS", "1")?
  let repo = xp.repository()?
  let target = host_target()?
  let archive = real_closure_archive(repo, target)?
  let digest = rig.digest(archive)
  let committed = sync_xfx.read_pin(fp"{repo}/tools/sync/xfx.pin.json")?
  guard let committed_pin = committed.pin else { return Err(xp.TestError.Failed("the committed xfx pin did not read")) }
  let root_pin = fp"{c.root}/tools/sync/xfx.pin.json"
  root_pin.write(fp"{repo}/tools/sync/xfx.pin.json".read_text()?)?
  let copied = sync_xfx.read_pin(root_pin)?
  xp.same("copied xfx pin problem", copied.problem, "")?
  guard let pin = copied.pin else { return Err(xp.TestError.Failed("the copied xfx pin did not read")) }
  xp.same("copied xfx pin tag", pin.tag, committed_pin.tag)?
  let pinned = pin.assets.get(target)?
  xp.same_int("copied xfx pin size", pinned.size, archive.len())?
  xp.same("copied xfx pin sha256", pinned.sha256, digest)?
  let map = serve(c.root, target, archive, tag: committed_pin.tag)?

  let home = fp"{c.root}/home"
  let site = site_for(home)?
  let launcher = fp"{site.dest}/xfx"
  let state = fp"{site.state}/xfx"
  let payload = fp"{site.cache}/xfx/{digest}"
  let claude_settings = fp"{home}/.claude/settings.json"
  claude_settings.parent().mkdir(parents: true)?
  (fp"{repo}/dotfiles/base/.claude/settings.json").copy(to: claude_settings)?
  let settings_text = claude_settings.read_text()?
  for name in ["fx", "pi", "codex"] {
    xp.lacks(f"claude settings reference {name}", settings_text, f".local/bin/{name}")?
  }
  let settings_before = claude_settings.read_bytes()?.sha256().hex()
  let claude_json = fp"{home}/.claude.json"
  let claude_mcp: Map[Any] = {"agent-mail": {type: "stdio", command: "agent-mail", args: ["mcp"]}}
  claude_json.write(json.encode({mcpServers: claude_mcp})? + "\n")?

  let closure = fp"{c.root}/closure"
  let deny = fp"{closure}/deny-bin"
  let tools_bin = fp"{closure}/tools-bin"
  let deny_log = fp"{closure}/denied.log"
  for name in ["fx", "pi", "codex"] {
    rig.script(c, f"closure/deny-bin/{name}", DENY_STUB.replace("DENY_NAME", with: name).replace("DENY_LOG", with: deny_log.display()))?
  }
  let real_claude = real_claude_binary()?
  tools_bin.mkdir(parents: true)?
  fp"{tools_bin}/claude".symlink(to: real_claude)?
  let run_tmp = fp"{closure}/tmp"
  run_tmp.mkdir(parents: true)?
  let denied_path = f"{deny}:{tools_bin}:/usr/bin:/bin"
  let clean = ["/usr/bin/env", "-i", f"HOME={home.display()}", f"TMPDIR={run_tmp.display()}", f"PATH={denied_path}"]
  let absent = ["/usr/bin/env", "-i", f"HOME={home.display()}", f"TMPDIR={run_tmp.display()}", "PATH=/usr/bin:/bin"]

  let warm_version = xp.exec(clean + [f"{tools_bin}/claude", "--version"], {}, c.root)?
  xp.same_int("real claude version status: " + warm_version.err, warm_version.code, 0)?
  xp.expect(regex.compile("^[0-9]+\\.[0-9]+\\.[0-9]+ \\(Claude Code\\)\n$")?.matches(warm_version.out), f"real claude version: {json.encode(warm_version.out)?}")?
  let warm_list = xp.exec(clean + [f"{tools_bin}/claude", "mcp", "list"], {}, c.root)?
  xp.same_int("real claude mcp list status: " + warm_list.err, warm_list.code, 0)?
  xp.has("real claude mcp list registration", warm_list.out, "agent-mail: agent-mail mcp")?
  let warm_get = xp.exec(clean + [f"{tools_bin}/claude", "mcp", "get", "agent-mail"], {}, c.root)?
  xp.same_int("real claude mcp get status: " + warm_get.err, warm_get.code, 0)?
  xp.has("real claude mcp get command", warm_get.out, "Command: agent-mail")?
  xp.has("real claude mcp get args", warm_get.out, "Args: mcp")?
  xp.same("claude settings after warmup", claude_settings.read_bytes()?.sha256().hex(), settings_before)?
  let warm_doc = json.decode(claude_json.read_text()?)?.require(Map[Any])?
  xp.same_json("agent-mail registration after warmup", warm_doc.get("mcpServers")?.require(Map[Any])?, claude_mcp)?
  let json_before = claude_json.read_text()?
  let warm_denied = if xp.has_file(deny_log) { deny_log.read_text()? } else { "" }
  xp.same("denied fx/pi/codex invocations during claude warmup", warm_denied, "")?

  apply_xfx(site, c.root, map)?
  xp.expect(xp.has_dir(payload), "payload missing after real install")?
  xp.same("real installed digest record", state.read_text()?.trim(), digest)?
  xp.same("real installed launcher", launcher.read_text()?, f"#!/bin/sh\nexec '{payload}/xfx' \"$@\"\n")?
  for file in ["xfx", "bin/xsh", "src/main.xsh", "modules/mcp.xsh", "xsht-config.ini"] {
    xp.expect(xp.has_file(fp"{payload}/{file}"), f"real installed payload lacks {file}")?
  }
  let observed_state = sync_xfx.observe(site, c.root)?
  xp.same("real observe state", observed_state.state, "current")?
  xp.same("real observe detail", observed_state.detail, "xfx 0.0.21 is current")?
  xp.same("real observe record", observed_state.record, digest)?
  xp.same("claude settings after install", claude_settings.read_bytes()?.sha256().hex(), settings_before)?
  xp.same("claude.json after install", claude_json.read_text()?, json_before)?

  let version = xp.exec(clean + [launcher.display(), "--version"], {}, c.root)?
  xp.same("real closure version", version.out, "0.0.21\n")?
  xp.same_int("real closure version status: " + version.err, version.code, 0)?
  let status = xp.exec(clean + [launcher.display(), "status", "--json"], {}, c.root)?
  xp.same_int("real closure status status: " + status.err, status.code, 0)?
  let status_doc = json.decode(status.out)?.require(Map[Any])?
  xp.same("real closure status version", status_doc.get("version")?.require(Str)?, "0.0.21")?
  xp.expect(status_doc.get("present")?.require(Bool)? == false, "real closure status present")?
  let session_dir = fp"{home}/.fx/sessions/v2/closure-fixture"
  session_dir.mkdir(parents: true)?
  fp"{session_dir}/log.jsonl".write("{\"v\":1,\"seq\":1,\"ts\":1,\"kind\":\"session_created\",\"id\":\"closure-fixture\",\"workspace\":\".\",\"role\":\"root\",\"provider\":\"omlx\",\"model\":\"fixture\"}\n", 0o600)?
  let observed_run = xp.exec(clean + [launcher.display(), "observe", "--json"], {}, c.root)?
  xp.same_int("real closure observe status: " + observed_run.err, observed_run.code, 0)?
  let observe_doc = json.decode(observed_run.out)?.require(Map[Any])?
  xp.same("real closure observe schema", observe_doc.get("schema")?.require(Str)?, "session.observe/v1")?
  let session_doc = observe_doc.get("session")?.require(Map[Any])?
  xp.same("real closure observe session", session_doc.get("id")?.require(Str)?, "closure-fixture")?
  let producer = session_doc.get("producer")?.require(Map[Any])?
  xp.same("real closure observe harness", producer.get("harness")?.require(Str)?, "xfx")?
  xp.same("real closure observe version", producer.get("version")?.require(Str)?, "0.0.21")?
  let absent_version = xp.exec(absent + [launcher.display(), "--version"], {}, c.root)?
  xp.same("real closure version with fx/pi/codex absent", absent_version.out, "0.0.21\n")?
  xp.same_int("real closure version absent status: " + absent_version.err, absent_version.code, 0)?
  let denied = if xp.has_file(deny_log) { deny_log.read_text()? } else { "" }
  xp.same("denied fx/pi/codex invocations", denied, "")?

  let claude_version = xp.exec(clean + [f"{tools_bin}/claude", "--version"], {}, c.root)?
  xp.same_int("native claude version status: " + claude_version.err, claude_version.code, 0)?
  xp.expect(regex.compile("^[0-9]+\\.[0-9]+\\.[0-9]+ \\(Claude Code\\)\n$")?.matches(claude_version.out), f"native claude version: {json.encode(claude_version.out)?}")?
  let claude_list = xp.exec(clean + [f"{tools_bin}/claude", "mcp", "list"], {}, c.root)?
  xp.same_int("native claude mcp list status: " + claude_list.err, claude_list.code, 0)?
  xp.has("native claude mcp list registration", claude_list.out, "agent-mail: agent-mail mcp")?
  let claude_get = xp.exec(clean + [f"{tools_bin}/claude", "mcp", "get", "agent-mail"], {}, c.root)?
  xp.same_int("native claude mcp get status: " + claude_get.err, claude_get.code, 0)?
  xp.has("native claude mcp get command", claude_get.out, "Command: agent-mail")?
  xp.has("native claude mcp get args", claude_get.out, "Args: mcp")?
  let runtime = xp.runtime()?
  let event = json.encode({tool_name: "Agent", tool_input: {model: "opus", prompt: "x"}, cwd: repo.display()})?
  let guard_words = ["/usr/bin/env", "-i", f"HOME={home.display()}", f"TMPDIR={run_tmp.display()}", f"PATH={denied_path}",
                     f"XSH_MODULE_PATH={runtime.library}:{repo}/tools/subagent-bridge/src:{repo}/tools/policy"]
  let guarded = xp.exec(guard_words + [runtime.exe, f"{repo}/tools/subagent-bridge/src/native_guard.xsh"], {}, repo, input: event)?
  xp.same_int("native claude agent guard status: " + guarded.err, guarded.code, 0)?
  xp.same("native claude agent guard output", guarded.out, "")?
  xp.same("altered claude settings", claude_settings.read_bytes()?.sha256().hex(), settings_before)?
  xp.same("altered claude.json", claude_json.read_text()?, json_before)?

  env ({XFX_PIN: f"{c.root}/absent.pin.json"}) { apply_xfx(site, c.root, map) }?
  xp.expect(!xp.has_entry(launcher), "real uninstall kept the launcher")?
  xp.expect(!xp.has_entry(payload), "real uninstall kept the payload")?
  xp.expect(!xp.has_entry(state), "real uninstall kept the record")?
  xp.same("uninstall altered claude settings", claude_settings.read_bytes()?.sha256().hex(), settings_before)?
  xp.same("uninstall altered claude.json", claude_json.read_text()?, json_before)?
  let final_denied = if xp.has_file(deny_log) { deny_log.read_text()? } else { "" }
  xp.same("denied invocations after uninstall", final_denied, "")?
  Ok()
}

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "pin-validation-and-target-mapping" => pin_validation_and_target_mapping(c)
    "install-repeat-plan-doctor-auth-uninstall" => install_repeat_plan_doctor_auth_uninstall(c)
    "pin-revert-and-switch-off" => pin_revert_and_switch_off(c)
    "mismatches-and-foreign-launcher" => mismatches_and_foreign_launcher(c)
    "auth-probe" => auth_probe(c)
    "quoted-launcher-path" => quoted_launcher_path(c)
    "absent-launcher-and-foreign-state" => absent_launcher_and_foreign_state(c)
    "installed-closure-denies-fx-pi-codex" => installed_closure_denies_fx_pi_codex(c)
    "real-installed-closure-denies-fx-pi-codex" => real_installed_closure_denies_fx_pi_codex(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

let cases = if (env.get_or("XFX_REAL_ARTIFACT", "") ?? "") != "" or REAL_CASE in args { CASES + [REAL_CASE] } else { CASES }
exit xp.suite(MODULE, cases, [], dispatch, args)
