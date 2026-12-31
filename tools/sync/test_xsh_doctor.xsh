##! sync doctor through the XSH executor, checked against recordings on a disposable home, with Python unavailable to the XSH run.

use sync_capabilities
use sync_inventory
use sync_locked
use sync_ownership
use xsh_prepared as xp
use xsh_tools_rig as rig

const MODULE = "test_xsh_doctor"
const BRIDGE_TABLE = "[mcp_servers.subagent-bridge]\ncommand = 'x'\n"
const MAIL_TABLE = "[mcp_servers.agent-mail]\ncommand = 'agent-mail'\n"
const NOISE = r"^sh: .*/\.config/sh/config\.sh not readable, continuing without shared environment$"
const OPENCODE_TARGETS: Map[Str] = {"aarch64-apple-darwin": "darwin-arm64", "x86_64-unknown-linux-musl": "linux-x64", "aarch64-unknown-linux-musl": "linux-arm64"}

const FAKE_SYNC = r"""#!/bin/sh
case ${1:-} in
    plan) [ -z "${FAKE_PLAN:-}" ] || { cat "$FAKE_PLAN"; exit "${FAKE_PLAN_STATUS:-0}"; } ;;
    list) [ -z "${FAKE_LIST_STATUS:-}" ] || { echo "list refused" >&2; exit "$FAKE_LIST_STATUS"; } ;;
    launchers) [ -z "${FAKE_LAUNCHERS:-}" ] || { cat "$FAKE_LAUNCHERS"; echo "launchers complained" >&2; exit "${FAKE_LAUNCHERS_STATUS:-0}"; } ;;
esac
exec sh "$(dirname -- "$0")/sync.real" "$@"
"""
const PYTHON_STUB = "#!/bin/sh\necho python-attempted >&2\nexit 99\n"
const STUB = "#!/bin/sh\nexit 0\n"
const MUSL_LDD = "#!/bin/sh\necho 'musl libc (x86_64)' >&2\nexit 1\n"
const VALIDATOR = r"""#!/bin/sh
[ "$1" = "@CONFIG@" ] || exit 9
echo "$1: checked"
exit "${FAKE_UNBOUND:-0}"
"""

const HEALTHY = "XshDoctorTests.test_a_healthy_home_passes_with_a_silent_quiet_run"
const CORRUPTED = "XshDoctorTests.test_a_corrupted_fixture_fails_the_replay"
const DEFAULT_HOME = "XshDoctorTests.test_a_default_home_reports_missing_launchers_and_bridge_state"
const LINK_PLAN = "XshDoctorTests.test_link_plan_passing_and_conflicting"
const PLAN_COUNTS = "XshDoctorTests.test_link_plan_line_counts_and_failed_plan_text"
const OWNED = "XshDoctorTests.test_owned_paths_missing_and_present"
const BLOCKERS = "XshDoctorTests.test_uninstall_blockers_are_counted_and_listed"
const DRIFTED = "XshDoctorTests.test_a_drifted_path_alone_does_not_offer_the_plain_prove"
const INTENTS = "XshDoctorTests.test_unproven_install_intents_are_listed_apart_and_never_offered_to_prove"
const VERSIONS = "XshDoctorTests.test_doctor_reports_recorded_harness_versions_without_a_release_lookup"
const LAUNCHERS = "XshDoctorTests.test_default_tool_launchers_missing_partial_and_complete"
const GLUON = "XshDoctorTests.test_desktop_gluon_launchers_match_the_activated_commands"
const UNREADABLE = "XshDoctorTests.test_unreadable_tool_list_and_launchers"
const SWITCHES = "XshDoctorTests.test_bridge_switches_with_and_without_launchers"
const REGISTERED = "XshDoctorTests.test_registered_bridge_is_configured_and_a_disabled_one_is_stale"
const CORE = "XshDoctorTests.test_core_follows_the_pi_switch"
const TABLES = "XshDoctorTests.test_codex_configuration_tables"
const CODEX_LAUNCHER = "XshDoctorTests.test_codex_bridge_needs_its_launcher"
const GROK = "XshDoctorTests.test_grok_isolation_reads_the_configured_values"
const RIVER = "XshDoctorTests.test_river_settings_and_daemon_shell_are_checked"
const MAIL = "XshDoctorTests.test_mail_registered_and_unregistered"
const OPENCODE = "XshDoctorTests.test_opencode_bridge_registered_and_absent"
const CAPABILITIES = "XshDoctorTests.test_capability_warnings_and_unreadable_inventories"
const INSTRUCTIONS = "XshDoctorTests.test_agent_instructions_and_skills_present_and_absent"
const SYMLINKED = "XshDoctorTests.test_symlinked_configuration_skills_and_owned_directories_are_followed"
const HOMEBREW = "XshDoctorTests.test_homebrew_and_the_posix_shell_selection"
const ALPINE = "XshDoctorTests.test_alpine_dns_reads_the_host_root_not_the_real_etc"
const CORRUPT_CACHE = "XshDoctorTests.test_a_corrupted_cached_tool_payload_is_reported_repaired_and_current"
const DOCKER_CONTEXT = "XshDoctorTests.test_docker_context_divergence_is_reported"
const GITHUB_LOGIN = "XshDoctorTests.test_a_broken_github_login_is_listed_as_signed_out"

type Seen = {stdout: List[Str], stderr: List[Str], passed: Bool, quiet_stderr: List[Str]?}

proc darwin() -> Result[Bool, Error] {
  Ok(system.uname()?.sysname == "Darwin")
}

proc host_triple() -> Result[Str, Error] {
  let host = system.uname()?
  let machine = if host.machine == "arm64" { "aarch64" } else { host.machine }
  Ok(if host.sysname == "Darwin" { f"{machine}-apple-darwin" } else { f"{machine}-unknown-linux-musl" })
}

proc environment(c: xp.Case) -> Result[Map[Str], Error] {
  let found = rig.environment(c)?
  Ok(found.set("PATH", f"{c.root}/python-stub:" + found.get("PATH")?))
}

proc put(c: xp.Case, relative: Str, text: Str) -> Result[Path, Error] {
  let target = fp"{c.root}/{relative}"
  target.parent().mkdir(parents: true)?
  target.write(text, 0o644)?
  Ok(target)
}

proc git(c: xp.Case, arguments: List[Str]) -> Result[Unit, Error] {
  let ran = xp.exec(["/usr/bin/git"] + arguments, environment(c)?, c.root)?
  xp.expect(ran.code == 0, f"git {arguments.join(separator: " ")}: {ran.err}")
}

proc switch(c: xp.Case, changes: Map[Bool]) -> Result[Unit, Error] {
  rig.switch(c, changes)
}

proc harness_names(c: xp.Case) -> Result[List[Str], Error] {
  Ok([name for name in json.read(fp"{c.root}/harnesses.json")?.require(Map[Any])?.keys() if name != sync_capabilities.ROUTE_ORDER])
}

proc only(c: xp.Case, changes: Map[Bool]) -> Result[Unit, Error] {
  var found: Map[Bool] = {}
  for name in harness_names(c)? { found = found.set(name, true) }
  found = found.set("subagent-bridge", false).set("grok", false)
  for pair in changes { found = found.set(pair.key, pair.value) }
  rig.switch(c, found)
}

proc start(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  fp"{c.root}/sync".rename(to: fp"{c.root}/sync.real")?
  rig.script(c, "sync", FAKE_SYNC)?
  rig.script(c, "python-stub/python3", PYTHON_STUB)?
  if !darwin()? { rig.script(c, "bin/ldd", MUSL_LDD)? }
  git(c, ["init", "-q", c.root.display()])?
  switch(c, {"subagent-bridge": false, grok: false})
}

proc setenv(c: xp.Case, name: Str, value: Str) -> Result[Unit, Error] {
  rig.setenv(c, name, value)
}

proc stub(c: xp.Case, names: List[Str]) -> Result[Unit, Error] {
  fp"{c.root}/home/.local/bin".mkdir(parents: true)?
  for name in names { rig.script(c, f"home/.local/bin/{name}", STUB)? }
  if "omp" in names { record_omp(c)? }
  Ok()
}

## Records the omp stub as sync's own: the plan refuses to replace an omp launcher sync did not record.
proc record_omp(c: xp.Case) -> Result[Unit, Error] {
  let record = fp"{c.root}/home/.local/state/sync/dl-owned"
  record.parent().mkdir(parents: true)?
  sync_ownership.merge(record, [sync_locked.owned("F", fp"{c.root}/home/.local/bin/omp")], [])
}

proc words(text: Str) -> List[Str] {
  var found: List[Str] = []
  for word in text.replace("\n", with: " ").replace("\t", with: " ").split(" ") {
    if word != "" { found = found.push(word) }
  }
  found
}

proc sync_run(c: xp.Case, arguments: List[Str], status: Int = 0) -> Result[xp.Run, Error] {
  let ran = xp.exec(["/bin/sh", f"{c.root}/sync"] + arguments, environment(c)?, c.root)?
  xp.expect(ran.code == status, f"expected status {status}, got {ran.code}: {ran.out}{ran.err}")?
  xp.lacks("python was attempted", ran.err, "python-attempted")?
  Ok(ran)
}

proc launchers(c: xp.Case) -> Result[List[Str], Error] {
  let tools = words(sync_run(c, ["list"])?.out)
  let listing = sync_run(c, ["launchers"] + tools)?.out
  var names: List[Str] = []
  for line in rig.lines_of(listing) {
    let parts = words(line)
    if parts.len() > 1 { names = names + parts[1..parts.len()] }
  }
  Ok(names)
}

proc install_claude_core(c: xp.Case) -> Result[Unit, Error] {
  let found = environment(c)?.set("BRIDGE_ROOT", c.root.display())
  let ran = xp.run_script(fp"{xp.source()?}/test_bridges_driver.xsh", ["claude", "install", "--core"], found, c.root)?
  xp.expect(ran.code == 0, f"claude install --core: {ran.out}{ran.err}")
}

proc healthy(c: xp.Case) -> Result[Unit, Error] {
  switch(c, {"subagent-bridge": false, codex: false, claude: false, opencode: false, pi: false})?
  rig.script(c, "bin/brew", "#!/bin/sh\nexit 0\n")?
  rig.script(c, "bin/readlink", "#!/bin/sh\n[ \"$1\" != /private/var/select/sh ] || { echo /bin/dash; exit 0; }\nexec /usr/bin/readlink \"$@\"\n")?
  stub(c, launchers(c)?)
}

proc policy(c: xp.Case, marks: Map[Str] = {}) -> Result[Unit, Error] {
  var names: List[Str] = []
  for name in harness_names(c)? { if name not in sync_capabilities.FEATURE_SWITCHES { names = names.push(name) } }
  var capabilities: List[Any] = []
  let kinds: List[Str] = ["resume", "fork"]
  for kind in kinds {
    var status: Map[Any] = {}
    var evidence: Map[Any] = {}
    for name in names {
      let value = if kind == "resume" and name in marks { marks.get(name)? } else { "manual" }
      status = status.set(name, value)
      if value == "verified" { evidence = evidence.set(name, "check") }
    }
    capabilities = capabilities.push({id: kind, label: kind, status: status, evidence: evidence})
  }
  let _ = put(c, "tools/policy/policy.generated.json", json.encode({capabilities: capabilities})?)?
  Ok()
}

proc normalized(text: Str) -> Result[List[Str], Error] {
  let noise = regex.compile(NOISE)?
  let heading = "sync plan  " + system.uname()?.nodename.split(".")[0]
  var found: List[Str] = []
  for line in rig.lines_of(text) {
    continue when noise.matches(line)
    found = found.push(if line == heading { "sync plan  <HOST>" } else { line })
  }
  Ok(found)
}

proc doctor(c: xp.Case, flags: List[Str] = []) -> Result[xp.Run, Error] {
  let ran = xp.exec(["/bin/sh", f"{c.root}/sync", "doctor"] + flags, environment(c)?, c.root)?
  xp.lacks("python was attempted", ran.out + ran.err, "python-attempted")?
  Ok(ran)
}

proc observe(c: xp.Case, quiet: Bool) -> Result[Seen, Error] {
  let ran = doctor(c)?
  let shown = normalized(ran.out)?
  var at = -1
  for index in range(shown.len()) { if at < 0 and shown[index] == "links:" { at = index } }
  xp.expect(at >= 0, f"links: is not in {ran.out}")?
  let lines = shown[at..shown.len()]
  var passed = false
  for line in lines { if line == "ok: doctor passed" { passed = true } }
  if !passed { xp.same_int("status", ran.code, 1)? }
  var quiet_errors: List[Str]? = null
  if quiet {
    let json_run = doctor(c, ["--json"])?
    xp.lacks("quiet stdout", json_run.out, "links:")?
    quiet_errors = normalized(json_run.err)?
  }
  Ok(Seen(stdout: lines, stderr: normalized(ran.err)?, passed: passed, quiet_stderr: quiet_errors))
}

proc recorded(seen: Seen) -> Any {
  let quiet: Any = if let found = seen.quiet_stderr { found } else { null }
  {stdout: seen.stdout, stderr: seen.stderr, passed: seen.passed, quiet_stderr: quiet}
}

proc lined(lines: List[Str]) -> Str {
  var found = ""
  for line in lines { found += line + "\n" }
  found
}

proc compare(c: xp.Case, quiet: Bool = false) -> Result[xp.Run, Error] {
  let seen = observe(c, quiet)?
  xp.check(c.fixture, recorded(seen))?
  Ok(xp.Run(code: if seen.passed { 0 } else { 1 }, out: lined(seen.stdout), err: lined(seen.stderr)))
}

proc says(label: Str, ran: xp.Run, needle: Str) -> Result[Unit, Error] {
  xp.has(label, ran.out, needle)
}

proc a_healthy_home_passes_with_a_silent_quiet_run(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  healthy(c)?
  let ran = compare(c, true)?
  xp.same_int("status", ran.code, 0)?
  says("passed", ran, "ok: doctor passed")
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  healthy(c)?
  let seen = recorded(observe(c, true)?)
  let source = xp.reference(MODULE, HEALTHY, fp"{xp.fixtures()?}/{MODULE}", env.get(xp.OVERLAY) ?? "", false)?
  let text = source.read_text()?
  let marker = "\"quiet_stderr\": []"
  let at = text.find(marker) ?? -1
  xp.expect(at >= 0, f"{source} holds no empty quiet_stderr")?
  let corrupted = text[0..at] + "\"quiet_stderr\": [\"unexpected diagnostic\"]" + text[at + marker.byte_len()..text.byte_len()]
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  fp"{directory}/{CORRUPTED}.json".write(text)?
  let first = xp.open_fixture(MODULE, CORRUPTED, c.root, fp"{c.scratch}/corrupted-observed-0", directory)?
  xp.check(first, seen)?
  fp"{directory}/{CORRUPTED}.json".write(corrupted)?
  let second = xp.open_fixture(MODULE, CORRUPTED, c.root, fp"{c.scratch}/corrupted-observed-1", directory)?
  xp.refused("corrupted recording", xp.check(second, seen))
}

proc a_default_home_reports_missing_launchers_and_bridge_state(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let ran = compare(c, true)?
  says("problem", ran, "problem: ")?
  xp.expect(regex.compile(r"doctor: \d+ issue\(s\)")?.matches(ran.err), f"issue count: {ran.err}")
}

proc link_plan_passing_and_conflicting(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let _ = put(c, "dotfiles/base/.bashrc", "bash")?
  git(c, ["-C", c.root.display(), "add", "dotfiles"])?
  healthy(c)?
  let mine = put(c, "home/.bashrc", "mine")?
  says("conflict", compare(c)?, "problem: sync plan failed (1)")?
  mine.remove()?
  let _ = sync_run(c, ["links"])?
  let ran = compare(c, true)?
  says("links match", ran, "ok: all declared layer links match")?
  xp.same_int("status", ran.code, 0)
}

proc link_plan_line_counts_and_failed_plan_text(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  healthy(c)?
  let plans: List[List[Str]] = [
    ["links", "LINK: a -> b\nLINK: c -> d\n  LINK: indented\nPRUNE: e\n", "0"],
    ["conflict", "CONFLICT: x\nLINK: a -> b\n", "1"],
    ["failure", "boom\nsecond line\n", "3"],
    ["silent failure", "", "2"],
    ["conflict only", "CONFLICT: x\n", "1"],
    ["prune failing", "PRUNE: e\n", "4"],
    ["clean", "nothing\n", "0"],
  ]
  for plan in plans {
    let file = put(c, "fake-plan", plan[1])?
    setenv(c, "FAKE_PLAN", file.display())?
    setenv(c, "FAKE_PLAN_STATUS", plan[2])?
    let ran = compare(c)?
    let matched = ran.out.find("ok: all declared layer links match") != null
    xp.expect(matched == (plan[0] == "clean"), f"{plan[0]}: {ran.out}")?
  }
  Ok()
}

proc owned_paths_missing_and_present(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let home = f"{c.root}/home"
  let present = put(c, "home/present file", "x")?
  let directory = fp"{home}/dir"
  directory.mkdir(parents: true)?
  let runnable = put(c, "home/runnable", "#!/bin/sh\n")?
  rig.change_mode(c, "755", runnable)?
  let plain = put(c, "home/plain", "x")?
  rig.change_mode(c, "644", plain)?
  fp"{home}/dangling".symlink(to: fp"{home}/nowhere")?
  let records = [f"F\t{present}", f"F\t{home}/absent", f"F\t{home}/dangling", f"D\t{directory}", f"D\t{present}", f"D\t{home}/absent-dir",
                 f"K\t{runnable}", f"K\t{plain}", f"K\t{home}/absent-tool", f"S\t{home}/x", f"E\t{home}/y", f"Z\t{home}/z", f"F\t\t{home}/doubled", "F", "",
                 f"\tF\t{home}/leading\t", f"F\t{home}/with\ttab", "F\t", f"F\t{home}/unterminated"]
  let owned = fp"{home}/.local/state/sync/dl-owned"
  let terminations: List[Bool] = [true, false]
  for terminated in terminations {
    let _ = put(c, "home/.local/state/sync/dl-owned", records.join(separator: "\n") + (if terminated { "\n" } else { "" }))?
    let ran = compare(c, true)?
    says("problem", ran, "problem: ")?
    let named = ran.out.find("unterminated") != null
    xp.expect(named == terminated, f"unterminated, terminated {terminated}: {ran.out}")?
  }
  owned.write(f"F\t{present}\nD\t{directory}\n")?
  says("present", compare(c)?, "ok: recorded files and installations exist")?
  owned.remove()?
  says("fresh", compare(c)?, "ok: no ownership record (fresh installation)")?
  let custom = put(c, "custom-owned", f"F\t{home}/custom-absent\n")?
  setenv(c, "DL_OWNED_FILE", custom.display())?
  says("custom", compare(c)?, "custom-absent")
}

proc proof_entry(kind: Str, fingerprint: Str) -> Map[Any] {
  {kind: kind, fingerprint: fingerprint}
}

proc uninstall_blockers_are_counted_and_listed(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  healthy(c)?
  let steady = put(c, "home/steady", "x")?
  let changed = put(c, "home/changed", "x")?
  let bare = put(c, "home/bare", "x")?
  let tree = fp"{c.root}/home/tree"
  tree.mkdir(parents: true)?
  fp"{tree}/member".write("x")?
  let _ = put(c, "home/.local/state/sync/dl-owned", f"F\t{steady}\nF\t{changed}\nF\t{bare}\nD\t{tree}\n")?
  var proofs: Map[Any] = {}
  for item in [steady, changed] { proofs = proofs.set(item.display(), proof_entry("F", xp.fingerprint(item, .File)? ?? "")) }
  let _ = put(c, "home/.local/state/sync/dl-owned.verified.json", json.encode({schema: 1, entries: proofs})?)?
  changed.write("modified after its proof")?
  let out = doctor(c)?.out
  xp.has("counts", out, "warn: uninstall would refuse 3 recorded paths (1 drifted, 2 unverified)")?
  xp.has("drifted", out, f"drifted: {changed}")?
  xp.has("bare", out, f"unverified: {bare}")?
  xp.has("tree", out, f"unverified: {tree}")?
  xp.lacks("steady drifted", out, f"drifted: {steady}")?
  xp.lacks("steady unverified", out, f"unverified: {steady}")?
  xp.has("prove", out, "sh sync prove records the missing proofs for the 2 unverified paths")?
  xp.has("prove drifted", out, "sh sync prove --drifted would also accept the 1 drifted paths listed above as sync's own whatever changed in them, and uninstall would then delete them")?
  let _ = sync_run(c, ["prove", "--drifted"])?
  xp.has("proved", doctor(c)?.out, "ok: uninstall would remove every recorded path (0 drifted, 0 unverified)")
}

proc a_drifted_path_alone_does_not_offer_the_plain_prove(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  healthy(c)?
  let changed = put(c, "home/changed", "x")?
  let _ = put(c, "home/.local/state/sync/dl-owned", f"F\t{changed}\n")?
  var proof: Map[Any] = {}
  proof = proof.set(changed.display(), proof_entry("F", xp.fingerprint(changed, .File)? ?? ""))
  let _ = put(c, "home/.local/state/sync/dl-owned.verified.json", json.encode({schema: 1, entries: proof})?)?
  changed.write("modified after its proof")?
  let out = doctor(c)?.out
  xp.has("drifted", out, f"drifted: {changed}")?
  xp.lacks("plain prove", out, "sh sync prove records the missing proofs")?
  xp.has("prove drifted", out, "sh sync prove --drifted would also accept the 1 drifted paths")
}

proc unproven_install_intents_are_listed_apart_and_never_offered_to_prove(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  healthy(c)?
  let launched = put(c, "home/launched", "x")?
  let _ = put(c, "home/.local/state/sync/dl-owned", f"F\t{launched}\n")?
  var proof: Map[Any] = {}
  proof = proof.set(launched.display(), proof_entry("F", ""))
  let _ = put(c, "home/.local/state/sync/dl-owned.verified.json", json.encode({schema: 1, entries: proof})?)?
  let out = doctor(c)?.out
  xp.has("intents", out, "warn: uninstall would leave 1 unproven install intents in place (0 drifted, 0 unverified)")?
  xp.has("intent", out, f"intent: {launched}")?
  xp.has("finish", out, "run sh sync tools to finish the interrupted install")?
  xp.lacks("prove", out, "sh sync prove")?
  xp.lacks("refuse", out, "uninstall would refuse")
}

proc doctor_reports_recorded_harness_versions_without_a_release_lookup(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  setenv(c, "DL_PROFILE", "desktop")?
  stub(c, ["codex", "opencode"])?
  let triple = host_triple()?
  let opencode = OPENCODE_TARGETS.get(triple)?
  rig.write(c, ".local/state/dl/codex", f"codex-9.1.0-{triple}\n", 0o644)?
  rig.write(c, ".local/state/dl/opencode", f"opencode-9.1.0-{opencode}\n", 0o644)?
  let release = fp"{c.root}/tools/sync/sync_release.xsh"
  let source = release.read_text()?
  let lookup = "export proc fetch_text(url: Str) -> Str {"
  let seen = fp"{c.root}/release-lookup"
  guard let at = source.find(lookup) else {
    xp.fail("sync_release.xsh has no fetch_text")?
    return Ok()
  }
  let end = at + lookup.byte_len()
  release.write(source[0..end] + "\n  let _ = Path(" + json.encode(seen.display())? + ").write(url)" + source[end..source.byte_len()])?
  let ran = doctor(c, ["--json"])?
  xp.expect(ran.code == 1, f"expected status 1, got {ran.code}: {ran.out}{ran.err}")?
  var details: Map[Str] = {}
  for task in json.decode(ran.out)?.require(Map[Any])?.get("tasks")?.require(List[Any])? {
    let fields = task.require(Map[Any])?
    details = details.set(fields.get("name")?.require(Str)?, fields.get("detail")?.require(Str)?)
  }
  for tool in ["codex", "opencode"] { xp.same(f"tool {tool}", details.get(f"tool:{tool}")?, "installed 9.1.0")? }
  let looked = if xp.has_entry(seen) { seen.read_text()? } else { "" }
  xp.expect(looked == "", f"the release lookup ran: {looked}")
}

proc default_tool_launchers_missing_partial_and_complete(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let names = launchers(c)?
  xp.expect(names.len() > 0, "sync names no launchers")?
  says("missing", compare(c)?, f"~/.local/bin/{names[0]})")?
  stub(c, names[0..names.len() / 2])?
  let _ = compare(c)?
  stub(c, names)?
  says("complete", compare(c)?, "ok: default tool launchers exist")
}

proc desktop_gluon_launchers_match_the_activated_commands(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  setenv(c, "DL_PROFILE", "desktop")?
  let site = sync_locked.Site(home: fp"{c.root}/home", dest: fp"{c.root}/home/.local/bin", state: fp"{c.root}/home/.local/state/dl",
                              cache: fp"{c.root}/home/.local/share/buildlib/cache", data: fp"{c.root}/home/.local/share",
                              lock: fp"{c.root}/tools.lock.json", ownership: fp"{c.root}/home/.local/state/sync/dl-owned",
                              triple: host_triple()?, platform: if darwin()? { "darwin" } else { "linux" }, verbose: false, color: false,
                              progress_stderr: false)
  let activated = sync_locked.activation(site, "gluon")?
  let declared = sync_inventory.executables("gluon")
  xp.same_json("activated launchers", if let found = activated { found.launchers } else { [] }, declared)?
  let listing = words(sync_run(c, ["launchers", "gluon"])?.out)
  xp.expect(listing.len() > 1 and listing[0] == "gluon", f"launchers line: {listing.join(separator: " ")}")?
  xp.same_json("launchers line", listing[1..listing.len()], declared)?
  let seen = observe(c, true)?
  let stdout = lined(seen.stdout)
  var missing: List[Str] = []
  for line in seen.stdout { if line.starts_with("missing: gluon ") { missing = missing.push(line) } }
  xp.check(c.fixture, {declared: declared, listing: listing, missing: missing})?
  for launcher in declared { xp.has(f"missing {launcher}", stdout, f"missing: gluon (~/.local/bin/{launcher})")? }
  xp.lacks("bare gluon", stdout, "missing: gluon (~/.local/bin/gluon)")
}

proc launcher_reply(c: xp.Case, text: Str, status: Int) -> Result[Unit, Error] {
  let file = put(c, "fake-launchers", text)?
  setenv(c, "FAKE_LAUNCHERS", file.display())?
  setenv(c, "FAKE_LAUNCHERS_STATUS", f"{status}")?
  let ran = compare(c)?
  let named = ran.out.find("could not read sync tool launchers") != null
  let failed = status != 0
  xp.expect(named == failed, f"launcher status {status}: {ran.out}")?
  xp.has("complaint", ran.err, "launchers complained")
}

proc unreadable_tool_list_and_launchers(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  healthy(c)?
  setenv(c, "FAKE_LIST_STATUS", "5")?
  let ran = compare(c)?
  says("list", ran, "problem: could not read sync default tools")?
  says("refused", ran, "list refused")?
  setenv(c, "FAKE_LIST_STATUS", "")?
  launcher_reply(c, "nodejs node npm\ncmd\n  spaced   one  two  \n\n", 1)?
  launcher_reply(c, "tool a\nunterminated b", 0)?
  launcher_reply(c, "", 1)
}

proc bridge_case(c: xp.Case, switches: Map[Bool], names: List[Str], present: List[Str], absent: List[Str]) -> Result[Unit, Error] {
  rig.reset_home(c)?
  only(c, switches)?
  stub(c, names)?
  let ran = compare(c)?
  for text in present { says("present", ran, text)? }
  for text in absent { xp.lacks("absent", ran.out, text)? }
  Ok()
}

proc bridge_switches_with_and_without_launchers(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let stubs = ["claude", "pi", "opencode"]
  let claude = "MCP bridge configuration is stale"
  let pi = "Pi MCP bridge configuration is stale"
  let opencode = "OpenCode MCP bridge"
  bridge_case(c, {"subagent-bridge": false}, [], ["ok: Claude bridge is disabled and unregistered", "ok: Pi bridge is disabled and unregistered", "ok: OpenCode bridge is not registered"], [])?
  bridge_case(c, {"subagent-bridge": false, pi: false}, [], ["ok: Pi bridge is disabled and unregistered"], [])?
  bridge_case(c, {"subagent-bridge": true}, [], [], ["Claude", "Pi bridge", "OpenCode"])?
  bridge_case(c, {"subagent-bridge": true}, stubs, ["problem: Claude " + claude, pi, "ok: OpenCode bridge is not registered"], [])?
  bridge_case(c, {"subagent-bridge": true, pi: false}, stubs, ["problem: Claude " + claude], ["Pi bridge", "Pi MCP"])?
  bridge_case(c, {"subagent-bridge": true, claude: false, opencode: false}, stubs, [pi], ["Claude", opencode])?
  bridge_case(c, {"subagent-bridge": true}, ["pi"], [pi], ["Claude", "OpenCode"])
}

proc registered_bridge_is_configured_and_a_disabled_one_is_stale(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  only(c, {"subagent-bridge": true, pi: false})?
  stub(c, ["claude"])?
  rig.script(c, "bin/node", "#!/bin/sh\nexit 0\n")?
  install_claude_core(c)?
  says("configured", compare(c, true)?, "ok: Claude bridge is configured")?
  switch(c, {"subagent-bridge": false})?
  let ran = compare(c)?
  says("stale", ran, "problem: Claude MCP bridge configuration is stale")?
  says("registration", ran, "disabled subagent-bridge MCP registration or ownership record is still present")
}

proc core_follows_the_pi_switch(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  switch(c, {"subagent-bridge": true, pi: true, codex: false})?
  stub(c, ["claude", "pi"])?
  says("dependency", compare(c)?, "Pi SDK worker dependency is not installed")?
  switch(c, {pi: false})?
  let ran = compare(c)?
  xp.lacks("dependency", ran.out, "Pi SDK worker dependency is not installed")?
  says("registration", ran, "registration is missing, unowned, or outdated")
}

proc codex_configuration_tables(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let tables: List[List[Str]] = [["none", ""], ["bridge", BRIDGE_TABLE], ["mail", MAIL_TABLE], ["both", BRIDGE_TABLE + MAIL_TABLE],
                                 ["wildcard", "[mcp_serversXsubagent-bridge]\n[mcp_servers_agent-mail]\n"],
                                 ["indented", "  [mcp_servers.subagent-bridge]\n [mcp_servers.agent-mail]\n"],
                                 ["no trailing newline", "[mcp_servers.agent-mail]"], ["other", "[mcp_servers.subagent-bridge-two]\n"]]
  let bridges: List[Bool] = [true, false]
  for bridge in bridges {
    for table in tables {
      switch(c, {"subagent-bridge": bridge, codex: true})?
      let _ = put(c, "home/.codex/config.toml", table[1])?
      says(f"codex {table[0]}", compare(c)?, "Codex")?
    }
  }
  switch(c, {codex: false})?
  xp.lacks("codex off", compare(c)?.out, "Codex")?
  switch(c, {codex: true})?
  fp"{c.root}/home/.codex/config.toml".remove()?
  xp.lacks("no config", compare(c)?.out, "Codex")
}

proc register_xfx_mail(c: xp.Case) -> Result[Unit, Error] {
  let _ = put(c, "home/.fx/profiles/interactive/mcp.json", """{"mcp":{"agent-mail":{"command":"agent-mail","args":["mcp"]}}}""")?
  Ok(())
}

proc codex_bridge_needs_its_launcher(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  register_xfx_mail(c)?
  only(c, {"subagent-bridge": true, claude: false, opencode: false, pi: false})?
  let _ = put(c, "home/.codex/config.toml", BRIDGE_TABLE + MAIL_TABLE)?
  let absent = compare(c)?
  xp.same_int("status", absent.code, 1)?
  says("missing launcher", absent, "problem: Codex MCP bridge launcher subagent-bridge is missing or not executable (~/.local/bin/subagent-bridge)")?
  xp.lacks("configured", absent.out, "ok: Codex bridge is configured")?
  stub(c, ["subagent-bridge"])?
  let present = compare(c)?
  says("configured", present, "ok: Codex bridge is configured")?
  xp.lacks("launcher", present.out, "Codex MCP bridge launcher")
}

proc portable_codex_skips_bridge(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  only(c, {"subagent-bridge": true, codex: true, opencode: false})?
  let _ = put(c, "home/.codex/config.toml", BRIDGE_TABLE + MAIL_TABLE)?
  setenv(c, "SYNC_CPU", "portable")?
  let portable = doctor(c)?
  xp.lacks("portable bridge", portable.out, "Codex MCP bridge launcher")?
  says("portable instructions", portable, "canonical agent instructions are available or not declared")?
  stub(c, ["opencode"])?
  xp.lacks("disabled", doctor(c)?.out, "OpenCode bridge is not registered")?
  switch(c, {opencode: true})?
  says("portable OpenCode", doctor(c)?, "OpenCode bridge is not registered")?
  let _ = put(c, "home/.config/opencode/opencode.json", "{\"mcp\":{\"servers\":{\"subagent-bridge\":{\"type\":\"local\",\"command\":[\"subagent-bridge\",\"mcp\"]}}}}")?
  says("stale portable bridge", doctor(c)?, "problem: OpenCode MCP bridge is registered")
}

proc grok_isolation_reads_the_configured_values(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  switch(c, {grok: true})?
  let tracked = fp"{xp.repository()?}/dotfiles/base/.grok/config.toml".read_text()?
  let _ = put(c, "home/.grok/config.toml", tracked)?
  says("tracked", doctor(c)?, "ok: Grok compatibility cells are off")?
  for changed in [tracked.replace("hooks = false", with: "hooks = true"), tracked.replace("auto_update = false", with: "auto_update = true"), "# auto_update = false\n"] {
    let _ = put(c, "home/.grok/config.toml", changed)?
    says("changed", doctor(c)?, "problem: Grok compatibility cells")?
  }
  switch(c, {grok: false})?
  xp.lacks("grok off", doctor(c)?.out, "Grok")
}

proc river_settings_and_daemon_shell_are_checked(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  xp.lacks("no River", doctor(c)?.out, "River Pilot")?
  let settings = "home/.config/river-pilot/config.toml"
  let agent = "home/Library/LaunchAgents/ai.river.pilot.daemon.plist"
  let pinned = "defaultModel = \"river/deepseek-ai/DeepSeek-V4.1-Flash-1214\"\ndefaultEffort = \"max\"\nupdateChannel = \"main\"\n\n[review]\nmodel = \"river/deepseek-ai/DeepSeek-V4.1-Flash-1214\"\n\n[worktrees]\nlocation = \"managed\"\n\n[models.\"river/deepseek-ai/DeepSeek-V4.1-Flash-1214\"]\ncontextWindows = [1000000, 200000]\n"
  let narrow = "<key>EnvironmentVariables</key>\n<dict>\n\t<key>PATH</key>\n\t<string>/bin</string>\n"
  let environment = narrow.replace("/bin", with: f"/bin:{c.root}/home/.local/bin")
  let shell = "\t<key>SHELL</key>\n\t<string>/bin/zsh</string>\n</dict>\n"
  let _ = put(c, settings, pinned)?
  let _ = put(c, agent, environment + shell)?
  let matching = doctor(c)?
  says("matching", matching, "ok: River Pilot model, effort and worktree settings match")?
  says("shell", matching, "ok: River Pilot daemon runs commands through zsh")?
  says("tools directory", matching, "ok: River Pilot daemon PATH has ~/.local/bin")?
  let _ = put(c, agent, narrow + shell)?
  let unreachable = doctor(c)?
  says("no tools directory", unreachable, f"problem: River Pilot daemon PATH lacks {c.root}/home/.local/bin, so its search tool cannot find rg; run: plutil -replace EnvironmentVariables.PATH -string \"/bin:{c.root}/home/.local/bin\"")?
  says("shell without tools directory", unreachable, "ok: River Pilot daemon runs commands through zsh")?
  let _ = put(c, settings, pinned.replace("1000000, 200000", with: "200000, 1000000"))?
  says("window order", doctor(c)?, "problem: River Pilot config.toml differs in models.river/deepseek-ai/DeepSeek-V4.1-Flash-1214.contextWindows; run:")?
  let _ = put(c, settings, pinned.replace("\"max\"", with: "\"xhigh\"").replace("[review]", with: "[other]"))?
  let _ = put(c, agent, environment + "</dict>\n")?
  let drifted = doctor(c)?
  says("drifted", drifted, "problem: River Pilot config.toml differs in defaultEffort, review.model; run:")?
  says("no shell", drifted, "problem: River Pilot daemon has no SHELL=/bin/zsh")?
  let _ = put(c, settings, "not toml [")?
  says("unreadable", doctor(c)?, "problem: River Pilot config.toml differs in defaultEffort, defaultModel, models.river/deepseek-ai/DeepSeek-V4.1-Flash-1214.contextWindows, review.model, worktrees.location")
}

proc mail_registered_and_unregistered(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  switch(c, {pi: false, codex: false, claude: true})?
  says("unregistered", compare(c)?, "problem: agent-mail is unregistered or the old Intercom installation remains")?
  let _ = sync_run(c, ["bridge"])?
  says("registered", compare(c)?, "ok: agent-mail is registered and Intercom is retired")?
  let _ = put(c, "home/.local/share/agent-intercom-claude/x", "old")?
  let _ = compare(c)?
  switch(c, {claude: false, codex: false, opencode: false, pi: false})?
  xp.lacks("agent-mail", compare(c)?.out, "agent-mail")
}

proc opencode_bridge_registered_and_absent(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  register_xfx_mail(c)?
  switch(c, {"subagent-bridge": true, pi: false, claude: false, codex: false})?
  stub(c, ["opencode"])?
  says("not registered", compare(c)?, "ok: OpenCode bridge is not registered")?
  let config = "{\"mcp\": {\"servers\": {\"subagent-bridge\": {\"type\": \"local\", \"command\": [\"subagent-bridge\", \"mcp\"]}}}}"
  let _ = put(c, "home/.config/opencode/opencode.json", config)?
  says("registered", compare(c, true)?, "problem: OpenCode MCP bridge is registered")?
  let _ = put(c, "home/.config/opencode/opencode.json", "{broken")?
  says("broken", compare(c)?, "problem: OpenCode MCP bridge is registered")?
  fp"{c.root}/home/.local/bin/opencode".remove()?
  xp.lacks("no launcher", compare(c)?.out, "OpenCode")?
  switch(c, {"subagent-bridge": false})?
  says("stale", compare(c)?, "OpenCode MCP bridge is registered")
}

proc capability_warnings_and_unreadable_inventories(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  healthy(c)?
  switch(c, {claude: true, codex: true})?
  stub(c, launchers(c)?)?
  policy(c)?
  says("verified", compare(c)?, "ok: enabled harness lifecycle capabilities are verified or documented")?
  policy(c, {claude: "unverified", codex: "unverified", pi: "unverified"})?
  let ran = compare(c, true)?
  says("claude", ran, "warn: claude: unverified resume")?
  says("codex", ran, "warn: codex: unverified resume")?
  xp.lacks("pi", ran.out, "warn: pi:")?
  let policies: List[List[Str]] = [["no inventory", "{}"], ["not a list", "{\"capabilities\": {}}"], ["bad entry", "{\"capabilities\": [1]}"],
                                   ["uncovered", "{\"capabilities\": [{\"id\": \"a\", \"label\": \"b\", \"status\": {\"claude\": \"manual\"}}]}"]]
  for item in policies {
    let _ = put(c, "tools/policy/policy.generated.json", item[1])?
    let found = compare(c)?
    says(item[0], found, "warn: capability inventory could not be read")?
    says(item[0], found, "capabilities: ")?
    var capable = ""
    for line in rig.lines_of(found.out) { if line.find("capab") != null { capable += line } }
    xp.lacks(item[0], capable, "problem: ")?
  }
  let _ = put(c, "tools/policy/policy.generated.json", "{}")?
  fp"{c.root}/tools/policy/policy.generated.json".remove()?
  xp.lacks("no module", compare(c)?.out, "capabilit")
}

proc agent_instructions_and_skills_present_and_absent(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  healthy(c)?
  let source = put(c, "dotfiles/base/.agents/instructions/AGENTS.md", "rules")?
  let _ = put(c, "dotfiles/base/.agents/skills/skill/SKILL.md", "skill")?
  git(c, ["-C", c.root.display(), "add", "dotfiles"])?
  let first = compare(c, true)?
  says("instructions", first, "problem: canonical agent instructions are unavailable at ~/.agents/instructions/AGENTS.md")?
  says("skills", first, "problem: shared agent skills are unavailable at ~/.agents/skills")?
  let _ = sync_run(c, ["links"])?
  let linked = compare(c, true)?
  xp.same_int("status", linked.code, 0)?
  says("available", linked, "ok: canonical agent instructions are available or not declared")?
  rig.change_mode(c, "0", source)?
  says("unreadable", compare(c)?, "problem: canonical agent instructions are unavailable")?
  rig.change_mode(c, "644", source)?
  fp"{c.root}/home/.agents/skills".remove()?
  says("skills gone", compare(c)?, "problem: shared agent skills are unavailable")?
  fp"{c.root}/dotfiles/base/.agents/instructions".rename(to: fp"{c.root}/dotfiles/base/.agents/moved")?
  says("moved", compare(c)?, "ok: canonical agent instructions are available or not declared")
}

proc symlinked_configuration_skills_and_owned_directories_are_followed(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  register_xfx_mail(c)?
  healthy(c)?
  switch(c, {codex: true})?
  let _ = put(c, "dotfiles/base/.agents/skills/skill/SKILL.md", "skill")?
  fp"{c.root}/home/.agents".mkdir(parents: true)?
  fp"{c.root}/home/.agents/skills".symlink(to: fp"{c.root}/dotfiles/base/.agents/skills")?
  fp"{c.root}/home/.codex".mkdir(parents: true)?
  fp"{c.root}/home/.codex/config.toml".symlink(to: put(c, "codex-config.toml", MAIL_TABLE)?)?
  let linked = fp"{c.root}/home/linked-dir"
  linked.symlink(to: fp"{c.root}/dotfiles")?
  let recorded = fp"{c.root}/home/.local/state/sync/dl-owned".read_text()?
  let _ = put(c, "home/.local/state/sync/dl-owned", recorded + f"D\t{linked}\n")?
  let ran = compare(c)?
  says("skills", ran, "ok: shared agent skills are available or not declared")?
  says("codex", ran, "ok: Codex agent-mail MCP server is configured")?
  says("owned", ran, "ok: recorded files and installations exist")
}

proc homebrew_and_the_posix_shell_selection(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  healthy(c)?
  let mac = darwin()?
  rig.script(c, "bin/brew", "#!/bin/sh\necho \"bundle check: $*\"\necho 'missing: wget' >&2\nexit 1\n")?
  let ran = compare(c, true)?
  if mac {
    says("brewfile", ran, "problem: Brewfile packages missing or check failed")?
    says("wget", ran, "missing: wget")?
  }
  rig.script(c, "bin/brew", "#!/bin/sh\n[ \"$HOMEBREW_NO_AUTO_UPDATE$HOMEBREW_NO_ANALYTICS\" = 11 ] || exit 7\n[ \"$1 $2\" = \"bundle check\" ] || exit 8\nexit 0\n")?
  let _ = compare(c)?
  fp"{c.root}/bin/brew".remove()?
  let _ = compare(c)?
  rig.script(c, "bin/readlink", "#!/bin/sh\necho /bin/bash\n")?
  let shell = compare(c)?
  if mac { says("posix sh", shell, "problem: /bin/sh runs /bin/bash, not dash; run: sh host/macos/setup-macos posix-sh")? }
  rig.script(c, "bin/readlink", "#!/bin/sh\nexit 1\n")?
  let _ = compare(c)?
  Ok()
}

proc alpine_dns_reads_the_host_root_not_the_real_etc(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  healthy(c)?
  xp.lacks("alpine", compare(c, true)?.out, "Alpine DNS:")?
  let _ = put(c, "host-root/etc/os-release", "ID=alpine\n")?
  xp.lacks("optional DNS", compare(c, true)?.out, "Alpine DNS:")?
  fp"{c.root}/host-root/etc/unbound".mkdir()?
  says("missing", compare(c, true)?, "problem: Unbound configuration or validator is missing")?
  let config = put(c, "host-root/etc/unbound/unbound.conf", "server:\n")?
  let validator = put(c, "host-root/usr/sbin/unbound-checkconf", VALIDATOR.replace("@CONFIG@", with: config.display()))?
  rig.change_mode(c, "755", validator)?
  says("parses", compare(c, true)?, "ok: Unbound configuration parses")?
  setenv(c, "FAKE_UNBOUND", "1")?
  let failed = compare(c, true)?
  says("fails", failed, "problem: Unbound configuration fails validation")?
  says("output", failed, f"{config}: checked")
}

proc a_corrupted_cached_tool_payload_is_reported_repaired_and_current(c: xp.Case) -> Result[Unit, Error] {
  let parsed = sync_locked.parse_tool_check_line("fd failed /cache/fd: sha256 mismatch")?
  xp.same("check tool", parsed.tool, "fd")?
  xp.expect(parsed.status == .Failed, "the failed status was not parsed")?
  match sync_locked.parse_tool_check_line("unexpected output") {
    Err(_) => {}
    Ok(_) => xp.fail("the check adapter accepted unrecognized text")?
  }
  start(c)?
  let triple = host_triple()?
  let name = f"fd-{triple}.tar.xz"
  let expected = "#!/bin/sh\nprintf '%s\\n' 'fd test'\n"
  let archive = rig.packed(c, [rig.file(f"fd-{triple}", bytes.from_text(expected), 0o755)], .Xz)?
  let digest = hash.sha256(archive).hex()
  let lock = fp"{c.root}/tools.lock.json"
  let document = json.read(lock)?.require(Map[Any])?
  let tools = document.get("tools")?.require(Map[Any])?
  let fd = tools.get("fd")?.require(Map[Any])?
  var assets: Map[Any] = {}
  assets = assets.set(triple, {name: name, size: archive.len(), sha256: digest})
  json.write(lock, document.set("tools", tools.set("fd", fd.set("assets", assets))))?
  let url = f"https://github.com/laputa-systems/fd/releases/download/release-test/{name}"
  rig.put(c, url, archive)?
  let cache = fp"{c.root}/home/.local/share/buildlib/cache/fd"
  if xp.has_entry(cache) { cache.remove()? }
  let installed = sync_run(c, ["tools", "fd", "--json"])?
  let payload = fp"{cache}/{digest}/fd"
  xp.expect(xp.has_file(payload), f"fd payload missing at {payload}: {installed.out}{installed.err}")?
  xp.expect(xp.has_file(fp"{cache}/{digest}/.buildlib-manifest"), "the install wrote no manifest")?
  switch(c, {"subagent-bridge": false, codex: false, claude: false, opencode: false, pi: false})?
  rig.script(c, "bin/brew", "#!/bin/sh\nexit 0\n")?
  rig.script(c, "bin/readlink", "#!/bin/sh\n[ \"$1\" != /private/var/select/sh ] || { echo /bin/dash; exit 0; }\nexec /usr/bin/readlink \"$@\"\n")?
  let names = launchers(c)?
  stub(c, [name for name in names if name != "fd"])?
  let healthy_doctor = doctor(c)?
  xp.has("verified", healthy_doctor.out, "ok: cached tool payloads verify")?
  xp.lacks("healthy report", healthy_doctor.out, "cached tool payload failed verification")?
  let mode = fs.stat(payload)?.mode.bit_and(0o777)
  payload.write(bytes.from_text("corrupted"), mode)?
  let broken = doctor(c)?
  xp.has("corrupt report", broken.out, "problem: cached tool payload failed verification: fd:")?
  xp.has("repair advice", broken.out, "sh sync prove repairs cached tool payloads that fail verification")?
  let repaired = sync_run(c, ["prove"])?
  xp.has("repaired", repaired.out, f"repaired: fd {cache}/{digest}")?
  xp.same("restored payload", payload.read_text()?, expected)?
  let fixed = doctor(c)?
  xp.has("verified again", fixed.out, "ok: cached tool payloads verify")?
  xp.lacks("fixed report", fixed.out, "cached tool payload failed verification")?
  let current = sync_run(c, ["tools", "fd", "--json"])?
  xp.has("current detail", current.out, f"\"detail\":\"fd {digest[0..12]} is current\"")?
  Ok()
}

proc docker_context_divergence_is_reported(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  healthy(c)?
  let baseline = doctor(c)?
  xp.has("baseline passed", baseline.out, "ok: doctor passed")?
  xp.lacks("baseline quiet", baseline.out, "currentContext")?
  let config = put(c, "home/.docker/config.json", "{\"currentContext\": \"colima\"}\n")?
  let divergent = doctor(c)?
  xp.has("divergent passed", divergent.out, "ok: doctor passed")?
  xp.same_int("divergent status", divergent.code, baseline.code)?
  let endpoint = if darwin()? { f"{c.root}/home/.local/share/ctrs/run/docker.sock" } else { "/run/ctrs/docker.sock" }
  xp.has("context warning", divergent.out,
         "warn: ~/.docker/config.json sets currentContext \"colima\": the docker launcher targets ctrs for CLI calls while Docker SDK consumers resolve that context; export DOCKER_HOST=unix://")?
  xp.has("workaround endpoint", divergent.out, f"export DOCKER_HOST=unix://{endpoint} to pin both to ctrs")?
  let quiet_files: List[List[Str]] = [
    ["no context", "{\"auths\": {}}\n"],
    ["empty context", "{\"currentContext\": \"\"}\n"],
    ["non-string context", "{\"currentContext\": 1}\n"],
    ["null context", "{\"currentContext\": null}\n"],
    ["non-object config", "[]\n"],
    ["malformed config", "{broken\n"],
  ]
  for item in quiet_files {
    let _ = put(c, "home/.docker/config.json", item[1])?
    let ran = doctor(c)?
    xp.has(f"{item[0]} passed", ran.out, "ok: doctor passed")?
    xp.same_int(f"{item[0]} status", ran.code, baseline.code)?
    xp.lacks(f"{item[0]} quiet", ran.out, "currentContext")?
  }
  config.remove()?
  let absent = doctor(c)?
  xp.has("absent passed", absent.out, "ok: doctor passed")?
  xp.same_int("absent status", absent.code, baseline.code)?
  xp.lacks("absent quiet", absent.out, "currentContext")
}

proc a_broken_github_login_is_listed_as_signed_out(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  healthy(c)?
  let signed_in = doctor(c)?
  xp.lacks("signed in", signed_in.out, "auth:github")?
  rig.script(c, "home/.local/bin/gh", "#!/bin/sh\n[ \"$*\" != 'auth status --hostname github.com' ] || exit 1\nexit 0\n")?
  let broken = doctor(c)?
  xp.expect(rx"auth:github +not signed in — gh auth login".matches(broken.out), f"signed out: {broken.out}")?
  xp.same_int("advisory", broken.code, signed_in.code)
}

proc cases() -> Result[List[Str], Error] {
  let found = [HEALTHY, DEFAULT_HOME, LINK_PLAN, PLAN_COUNTS, OWNED, BLOCKERS, DRIFTED, INTENTS, VERSIONS, LAUNCHERS, GLUON, UNREADABLE, SWITCHES, REGISTERED, CORE,
               TABLES, CODEX_LAUNCHER, MAIL, OPENCODE, CAPABILITIES, INSTRUCTIONS, SYMLINKED, HOMEBREW, CORRUPT_CACHE, DOCKER_CONTEXT]
  Ok(if darwin()? { found } else { found + [ALPINE] })
}

const REPLAY_CASES = [CORRUPTED, GITHUB_LOGIN, GROK, RIVER, "XshDoctorTests.test_portable_codex_skips_bridge"]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "XshDoctorTests.test_a_healthy_home_passes_with_a_silent_quiet_run" => a_healthy_home_passes_with_a_silent_quiet_run(c)
    "XshDoctorTests.test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    "XshDoctorTests.test_a_default_home_reports_missing_launchers_and_bridge_state" => a_default_home_reports_missing_launchers_and_bridge_state(c)
    "XshDoctorTests.test_link_plan_passing_and_conflicting" => link_plan_passing_and_conflicting(c)
    "XshDoctorTests.test_link_plan_line_counts_and_failed_plan_text" => link_plan_line_counts_and_failed_plan_text(c)
    "XshDoctorTests.test_owned_paths_missing_and_present" => owned_paths_missing_and_present(c)
    "XshDoctorTests.test_uninstall_blockers_are_counted_and_listed" => uninstall_blockers_are_counted_and_listed(c)
    "XshDoctorTests.test_a_drifted_path_alone_does_not_offer_the_plain_prove" => a_drifted_path_alone_does_not_offer_the_plain_prove(c)
    "XshDoctorTests.test_unproven_install_intents_are_listed_apart_and_never_offered_to_prove" => unproven_install_intents_are_listed_apart_and_never_offered_to_prove(c)
    "XshDoctorTests.test_doctor_reports_recorded_harness_versions_without_a_release_lookup" => doctor_reports_recorded_harness_versions_without_a_release_lookup(c)
    "XshDoctorTests.test_default_tool_launchers_missing_partial_and_complete" => default_tool_launchers_missing_partial_and_complete(c)
    "XshDoctorTests.test_desktop_gluon_launchers_match_the_activated_commands" => desktop_gluon_launchers_match_the_activated_commands(c)
    "XshDoctorTests.test_unreadable_tool_list_and_launchers" => unreadable_tool_list_and_launchers(c)
    "XshDoctorTests.test_bridge_switches_with_and_without_launchers" => bridge_switches_with_and_without_launchers(c)
    "XshDoctorTests.test_registered_bridge_is_configured_and_a_disabled_one_is_stale" => registered_bridge_is_configured_and_a_disabled_one_is_stale(c)
    "XshDoctorTests.test_core_follows_the_pi_switch" => core_follows_the_pi_switch(c)
    "XshDoctorTests.test_codex_configuration_tables" => codex_configuration_tables(c)
    "XshDoctorTests.test_codex_bridge_needs_its_launcher" => codex_bridge_needs_its_launcher(c)
    "XshDoctorTests.test_portable_codex_skips_bridge" => portable_codex_skips_bridge(c)
    "XshDoctorTests.test_grok_isolation_reads_the_configured_values" => grok_isolation_reads_the_configured_values(c)
    "XshDoctorTests.test_river_settings_and_daemon_shell_are_checked" => river_settings_and_daemon_shell_are_checked(c)
    "XshDoctorTests.test_mail_registered_and_unregistered" => mail_registered_and_unregistered(c)
    "XshDoctorTests.test_opencode_bridge_registered_and_absent" => opencode_bridge_registered_and_absent(c)
    "XshDoctorTests.test_capability_warnings_and_unreadable_inventories" => capability_warnings_and_unreadable_inventories(c)
    "XshDoctorTests.test_agent_instructions_and_skills_present_and_absent" => agent_instructions_and_skills_present_and_absent(c)
    "XshDoctorTests.test_symlinked_configuration_skills_and_owned_directories_are_followed" => symlinked_configuration_skills_and_owned_directories_are_followed(c)
    "XshDoctorTests.test_homebrew_and_the_posix_shell_selection" => homebrew_and_the_posix_shell_selection(c)
    "XshDoctorTests.test_alpine_dns_reads_the_host_root_not_the_real_etc" => alpine_dns_reads_the_host_root_not_the_real_etc(c)
    "XshDoctorTests.test_a_corrupted_cached_tool_payload_is_reported_repaired_and_current" => a_corrupted_cached_tool_payload_is_reported_repaired_and_current(c)
    "XshDoctorTests.test_docker_context_divergence_is_reported" => docker_context_divergence_is_reported(c)
    "XshDoctorTests.test_a_broken_github_login_is_listed_as_signed_out" => a_broken_github_login_is_listed_as_signed_out(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, cases() ?? [], REPLAY_CASES, dispatch, args)
