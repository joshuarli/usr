##! The XSH Antigravity, Muse, fx, agent-desktop and Ghostty Custom installers over served mirrors and releases, offline, replayed against fixtures recorded from Python sync.

use sync_json_text
use xsh_prepared as xp
use xsh_tools_rig as rig

const MODULE = "test_xsh_tools_harness_b"
const OWNER = "XshAppToolsTests."
const SOURCE_FILE = "sync_app_tools.xsh"
const MIRROR = "https://mirror.17166969.xyz/current"
const MUSE_VERSION = "1.5.0-R11039.1"
const DESKTOP = "https://api.github.com/repos/vercel-labs/agent-desktop/releases/tags"
const MINIMAL = ["sh", "dirname", "cat", "mkdir", "mv", "rm", "ls", "env", "cksum", "printf", "uname", "date", "sleep", "tr", "head", "sed", "chmod"]
const FILE_TYPES = "#!/bin/sh\ncase \"\x24(head -c 5 \"\x242\")\" in MACHO) echo 'Mach-O 64-bit executable arm64' ;; ELFEL) echo 'ELF 64-bit LSB executable' ;; *) echo 'POSIX shell script text executable' ;; esac\n"

proc normalize(text: Str) -> Result[Str, Error] {
  let staged = regex.compile("(\\.local/bin/)\\.([\\w-]+)\\.\\w{6,}(?:\\.tmp)?")?
  let apps = regex.compile("(Applications/\\.view(?:-previous)?)\\.\\w{6,}")?
  let named = regex.compile("(\\.(?:agent-desktop-activate|ghostty-custom-previous|ghostty-custom|agent-desktop))\\.[A-Za-z0-9_]{4,}")?
  let settings = regex.compile("\\.settings\\.json\\.\\d+")?
  let first = staged.replace(text, with: r"${1}." + r"${2}" + ".<stage>")
  let second = apps.replace(first, with: r"${1}" + ".<stage>")
  let third = named.replace(second, with: r"${1}" + ".<stage>")
  Ok(settings.replace(third, with: ".settings.json.<pid>"))
}

proc platforms() -> List[rig.Platform] {
  [.Darwin, .Linux]
}

proc commands_log(c: xp.Case) -> Path {
  fp"{c.root}/commands.log"
}

proc flags_dir(c: xp.Case) -> Path {
  fp"{c.root}/flags"
}

proc flag(c: xp.Case, name: Str) -> Result[Unit, Error] {
  fp"{flags_dir(c)}/{name}".write("")
}

proc start(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c)?
  let _ = fs.copy_file(fp"{xp.source()?}/fx-settings.json", fp"{c.root}/tools/sync/fx-settings.json")?
  flags_dir(c).mkdir(parents: true)?
  let log = commands_log(c)
  let signing = fp"{c.root}/signing-status"
  rig.script(c, "bin/sw_vers", "#!/bin/sh\nprintf '%s\\n' \"\x24SYNC_TEST_MAC_VERSION\"\n")?
  rig.script(c, "bin/xattr", "#!/bin/sh\nprintf 'xattr %s\\n' \"\x24*\" >> '" + log.display() + "'\nprintf 'xattr: No such xattr: com.apple.quarantine\\n' >&2\nexit 1\n")?
  rig.script(c, "bin/codesign", "#!/bin/sh\nprintf 'codesign %s\\n' \"\x24*\" >> '" + log.display() + "'\ncksum \"\x243\" >> '" + log.display() + "'\n[ ! -f '" + signing.display() + "' ] || exit \"\x24(cat '" + signing.display() + "')\"\n")?
  rig.setenv(c, "SYNC_VERBOSE", "1")?
  rig.setenv(c, "SYNC_JOBS", "1")?
  rig.setenv(c, "SYNC_TEST_MAC_VERSION", "27.2.1")?
  rig.setenv(c, "SYNC_TEST_LOG", log.display())?
  rig.use_platform(c, .Darwin)
}

proc begin(c: xp.Case) -> Result[Unit, Error] {
  rig.begin(c)?
  for entry in fs.children(flags_dir(c))? { entry.path.remove()? }
  Ok()
}

proc observe(c: xp.Case, ran: xp.Run) -> Result[rig.Seen, Error] {
  rig.observe(c, ran, normalize, ["sh: "])
}

proc step_unchecked(c: xp.Case, tools: List[Str], status: Int) -> Result[rig.Seen, Error] {
  observe(c, rig.tools_run(c, tools, status)?)
}

proc step_with(c: xp.Case, fixture: xp.Fixture, tools: List[Str], status: Int) -> Result[rig.Seen, Error] {
  let seen = step_unchecked(c, tools, status)?
  xp.check(fixture, rig.recorded(seen, false))?
  Ok(seen)
}

proc step(c: xp.Case, tools: List[Str], status: Int) -> Result[rig.Seen, Error] {
  step_with(c, c.fixture, tools, status)
}

proc same(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  xp.same_json(label, got, want)
}

proc pin(c: xp.Case, artifact: Str, pinned: Str) -> Result[Unit, Error] {
  let name = if artifact == "antigravity-install" { "ANTIGRAVITY_SCRIPT" } else { "MUSE_SCRIPT" }
  let source = fp"{c.root}/tools/sync/{SOURCE_FILE}"
  let pattern = regex.compile("(const " + name + " = \")[0-9a-f]{64}(\")")?
  source.write(pattern.replace(source.read_text()?, with: r"${1}" + pinned + r"${2}"))
}

proc mirror(c: xp.Case, artifact: Str, script: Str = "", members: List[rig.Member]? = null, pinned: Str = "") -> Result[Unit, Error] {
  let body = rig.packed(c, members ?? [rig.text_file("install.sh", script, 0o644)])?
  rig.put(c, f"{MIRROR}/{artifact}.tar.xz", body)?
  pin(c, artifact, if pinned != "" { pinned } else { rig.digest(body) })
}

proc home_check(c: xp.Case) -> Str {
  "\"\x24([ \"\x24HOME\" = '" + c.root.display() + "/home' ] && echo real || echo private)\""
}

proc antigravity_script(c: xp.Case) -> Str {
  let flags = flags_dir(c)
  let log = commands_log(c)
  [
    "#!/bin/sh",
    f"[ ! -f '{flags}/installer-fails' ] || exit 3",
    "printf 'agy-install home=%s args=%s\\n' " + home_check(c) + " \"\x24*\" >> '" + log.display() + "'",
    f"[ ! -f '{flags}/installer-skips' ] || exit 0",
    "mkdir -p \"\x242\"",
    "cat > \"\x242/agy\" <<'AGY'",
    "#!/bin/sh",
    "printf 'agy %s\\n' \"\x24*\" >> '" + log.display() + "'",
    f"[ ! -f '{flags}/setup-fails' ] || exit 4",
    "AGY",
    "chmod 755 \"\x242/agy\"",
  ].join(separator: "\n") + "\n"
}

proc muse_script(c: xp.Case) -> Str {
  let flags = flags_dir(c)
  let log = commands_log(c)
  [
    "#!/bin/sh",
    f"[ ! -f '{flags}/installer-fails' ] || exit 3",
    "printf 'muse-install dir=%s modify=%s home=%s\\n' \"\x24MUSE_INSTALL_DIR\" \"\x24MUSE_NO_MODIFY_PATH\" " + home_check(c) + " >> '" + log.display() + "'",
    f"[ ! -f '{flags}/installer-skips' ] || exit 0",
    "mkdir -p \"\x24MUSE_INSTALL_DIR\"",
    "printf '#!/bin/sh\\necho muse\\n' > \"\x24MUSE_INSTALL_DIR/muse\"",
    "chmod 755 \"\x24MUSE_INSTALL_DIR/muse\"",
    "printf '#!/bin/sh\\necho muse-bin\\n' > \"\x24MUSE_INSTALL_DIR/muse-bin-" + MUSE_VERSION + "\"",
    "chmod 755 \"\x24MUSE_INSTALL_DIR/muse-bin-" + MUSE_VERSION + "\"",
    "printf '" + MUSE_VERSION + "\\n' > \"\x24MUSE_INSTALL_DIR/.muse-version\"",
    "printf '{\"version\": \"" + MUSE_VERSION + "\"}\\n' > \"\x24MUSE_INSTALL_DIR/.muse-release-info.json\"",
  ].join(separator: "\n") + "\n"
}

proc antigravity_default(c: xp.Case) -> Result[Unit, Error] {
  mirror(c, "antigravity-install", antigravity_script(c))
}

proc muse_default(c: xp.Case) -> Result[Unit, Error] {
  mirror(c, "muse-install", muse_script(c))
}

proc owned_of(seen: rig.Seen) -> Result[List[Str], Error] {
  rig.owned(seen.home)
}

proc has_line(lines: List[Str], wanted: Str) -> Bool {
  wanted in lines
}

proc antigravity_installs_keeps_and_refuses(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  begin(c)?
  let bin = f"{c.root}/home/.local/bin"
  antigravity_default(c)?
  let first = step(c, ["agy"], 0)?
  antigravity_default(c)?
  let second = step(c, ["agy"], 0)?
  same("applied", rig.states(first)?, ["applied"])?
  xp.same("installing", first.stderr[0], "↓ Installing Antigravity CLI ...")?
  xp.expect(has_line(first.stderr, f"✓ Installed Antigravity CLI ({bin}/agy)"), "the install was not reported")?
  same("commands", first.commands, [f"agy-install home=private args=--dir {bin}", f"agy install --dir {bin} --skip-aliases --skip-path"])?
  same("repeat", second.stderr, ["· agy is installed"])?
  same("repeat commands", second.commands, [])?
  xp.same_json("repeat home", second.home, first.home)?
  xp.expect(has_line(owned_of(first)?, f"F\t{bin}/agy"), "the launcher is not owned")?
  xp.same_int("mode", rig.mode_of(first.home.get(".local/bin/agy")?), 0o755)?
  begin(c)?
  antigravity_default(c)?
  let alias = step(c, ["antigravity"], 0)?
  xp.same_json("alias home", alias.home, first.home)
}

enum AgyFault { AgyUnavailable, AgyAbsent, AgyChecksum, AgyMember, AgyInstaller, AgySilent, AgySetup }
type AgyRefusal = {name: Str, fault: AgyFault, fragment: Str}

proc damage_antigravity(c: xp.Case, fault: AgyFault) -> Result[Unit, Error] {
  let good = antigravity_script(c)
  if fault == .AgyUnavailable { rig.refuse(c, f"{MIRROR}/antigravity-install.tar.xz", 404)? }
  if fault == .AgyChecksum { mirror(c, "antigravity-install", good, pinned: ZEROS)? }
  if fault == .AgyMember { mirror(c, "antigravity-install", members: [rig.text_file("other.sh", "x", 0o644)])? }
  if fault == .AgyInstaller { mirror(c, "antigravity-install", good)?; flag(c, "installer-fails")? }
  if fault == .AgySilent { mirror(c, "antigravity-install", good)?; flag(c, "installer-skips")? }
  if fault == .AgySetup { mirror(c, "antigravity-install", good)?; flag(c, "setup-fails")? }
  Ok()
}

const ZEROS = "0000000000000000000000000000000000000000000000000000000000000000"

proc antigravity_refusals(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let mirrored = "the mirror installer is unavailable"
  let rows = [
    AgyRefusal(name: "unavailable", fault: .AgyUnavailable, fragment: mirrored),
    AgyRefusal(name: "absent", fault: .AgyAbsent, fragment: mirrored),
    AgyRefusal(name: "checksum", fault: .AgyChecksum, fragment: "the mirror installer checksum mismatch"),
    AgyRefusal(name: "member", fault: .AgyMember, fragment: "the mirror installer archive is missing install.sh"),
    AgyRefusal(name: "installer", fault: .AgyInstaller, fragment: "official installer failed"),
    AgyRefusal(name: "silent", fault: .AgySilent, fragment: f"official installer did not install {c.root}/home/.local/bin/agy"),
    AgyRefusal(name: "setup", fault: .AgySetup, fragment: "official setup failed"),
  ]
  for row in rows {
    begin(c)?
    damage_antigravity(c, row.fault)?
    let seen = step(c, ["agy"], 1)?
    rig.expect_failure(seen, [row.fragment])?
    xp.expect(".local/state/dl/agy" not in seen.home, f"{row.name}: a record was written")?
  }
  begin(c)?
  damage_antigravity(c, .AgySetup)?
  let kept = step(c, ["agy"], 1)?
  xp.expect(kept.home.get(".local/bin/agy")?.starts_with("file "), "the launcher was not kept")
}

proc without_bash(c: xp.Case) -> Result[Unit, Error] {
  let tools = fp"{c.root}/minimal-bin"
  tools.mkdir(parents: true)?
  for name in MINIMAL {
    for directory in ["/bin", "/usr/bin"] {
      if xp.has_entry(fp"{directory}/{name}") and !xp.has_entry(fp"{tools}/{name}") { fp"{tools}/{name}".symlink(to: fp"{directory}/{name}")? }
    }
  }
  fp"{tools}/uname".remove()?
  fp"{tools}/uname".symlink(to: fp"{c.root}/bin/uname")?
  rig.setenv(c, "PATH", tools.display())
}

proc missing_bash(c: xp.Case, fixture: xp.Fixture) -> Result[rig.Seen, Error] {
  without_bash(c)?
  begin(c)?
  antigravity_default(c)?
  step_with(c, fixture, ["agy"], 1)
}

proc a_missing_bash_fails(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let seen = missing_bash(c, c.fixture)?
  rig.expect_failure(seen, ["FileNotFoundError: [Errno 2] No such file or directory: 'bash'"])
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let name = OWNER + "test_a_missing_bash_fails_like_python"
  let recorded = json.read(fp"{xp.fixtures()?}/{MODULE}/{name}.json")?.require(List[Any])?
  let first = recorded[0].require(Map[Any])?
  let home = first.get("home")?.require(Map[Any])?
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  let documents = [first, first.set("home", home.set("extra", "unexpected entry"))]
  for index in range(documents.len()) {
    fp"{directory}/{name}.json".write(json.encode([documents[index]])?)?
    let fixture = xp.open_fixture(MODULE, name, c.root, fp"{c.scratch}/corrupted-observed-{index}", directory)?
    let outcome = missing_bash(c, fixture)
    if index == 0 { let _ = outcome? } else { refused_at_first(outcome)? }
  }
  Ok()
}

proc refused_at_first(outcome: Result[rig.Seen, Error]) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => xp.fail("a corrupted recording replayed")
    Err(failure) => xp.has("the failure names the observation", failure.message, "observation 1 of")
  }
}

proc muse_installs_keeps_and_replaces_a_legacy_binary(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.script(c, "bin/file", FILE_TYPES)?
  let launcher = ".local/bin/muse"
  let record = ".local/state/dl/muse"
  begin(c)?
  muse_default(c)?
  let first = step(c, ["muse"], 0)?
  muse_default(c)?
  let second = step(c, ["muse"], 0)?
  rig.write_bytes(c, launcher, bytes.from_text("MACHO legacy"))?
  rig.write(c, record, "old-record\n", 0o644)?
  muse_default(c)?
  let third = step(c, ["muse"], 0)?
  rig.write_bytes(c, launcher, bytes.from_text("ELFEL legacy"))?
  rig.write(c, record, "old-record\n", 0o644)?
  muse_default(c)?
  let fourth = step(c, ["muse"], 0)?
  rig.write(c, launcher, "#!/bin/sh\necho kept\n")?
  rig.write(c, record, "old-record\n", 0o644)?
  muse_default(c)?
  let fifth = step(c, ["muse"], 0)?
  same("applied", rig.states(first)?, ["applied"])?
  same("commands", first.commands, [f"muse-install dir={c.root}/home/.local/bin modify=1 home=real"])?
  xp.expect(has_line(first.stderr, f"✓ Installed Muse Code launcher ({c.root}/home/.local/bin/muse)"), "the install was not reported")?
  let owned_first = owned_of(first)?
  for item in [f"{c.root}/home/.local/bin/muse-bin-{MUSE_VERSION}", f"{c.root}/home/.local/bin/.muse-version",
               f"{c.root}/home/.local/bin/.muse-release-info.json"] {
    xp.expect(has_line(owned_first, f"F\t{item}"), f"the install does not own {item}")?
  }
  same("repeat", second.stderr, ["· muse is installed"])?
  same("legacy commands", third.commands, first.commands)?
  xp.expect(record not in third.home, "the legacy record stayed")?
  same("elf commands", fourth.commands, first.commands)?
  xp.expect(record not in fourth.home, "the elf record stayed")?
  same("kept commands", fifth.commands, [])?
  xp.expect(fifth.home.get(record)?.starts_with("file "), "the record of a script launcher was removed")?
  xp.same("kept launcher", rig.content_of(fifth.home.get(launcher)?), "#!/bin/sh\necho kept\n")
}

proc muse_without_the_file_tool_keeps_a_recorded_launcher_with_a_warning(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  without_bash(c)?
  begin(c)?
  rig.write(c, ".local/bin/muse", "#!/bin/sh\n")?
  rig.write(c, ".local/state/dl/muse", "old\n", 0o644)?
  muse_default(c)?
  let seen = step(c, ["muse"], 0)?
  xp.expect(has_line(seen.stderr, "! Warning: file is required to identify the existing Muse launcher; keeping it"), "the warning is missing")?
  xp.expect(has_line(seen.stderr, "· muse is installed"), "the install line is missing")
}

enum MuseFault { MuseUnavailable, MuseInstaller, MuseSilent, MuseChecksum }
type MuseRefusal = {name: Str, fault: MuseFault, fragment: Str}

proc muse_refusals(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let rows = [
    MuseRefusal(name: "unavailable", fault: .MuseUnavailable, fragment: "the mirror installer is unavailable"),
    MuseRefusal(name: "installer", fault: .MuseInstaller, fragment: "official installer failed"),
    MuseRefusal(name: "silent", fault: .MuseSilent, fragment: f"official installer did not install {c.root}/home/.local/bin/muse"),
    MuseRefusal(name: "checksum", fault: .MuseChecksum, fragment: "the mirror installer checksum mismatch"),
  ]
  for row in rows {
    begin(c)?
    if row.fault == .MuseInstaller { muse_default(c)?; flag(c, "installer-fails")? }
    if row.fault == .MuseSilent { muse_default(c)?; flag(c, "installer-skips")? }
    if row.fault == .MuseChecksum { mirror(c, "muse-install", muse_script(c), pinned: "1111111111111111111111111111111111111111111111111111111111111111")? }
    let seen = step(c, ["muse"], 1)?
    rig.expect_failure(seen, [row.fragment])?
    xp.expect(".local/bin/muse" not in seen.home, f"{row.name}: a launcher was installed")?
  }
  Ok()
}

proc muse_claims_payload_and_sidecars_for_uninstall(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let bin = f"{c.root}/home/.local/bin"
  let payload = f"{bin}/muse-bin-{MUSE_VERSION}"
  let version = f"{bin}/.muse-version"
  let info = f"{bin}/.muse-release-info.json"
  let stamp = f"{bin}/.muse-update-checked-at"
  begin(c)?
  muse_default(c)?
  let installed = step(c, ["muse"], 0)?
  let owned = owned_of(installed)?
  for item in [f"{bin}/muse", payload, version, info] {
    xp.expect(has_line(owned, f"F\t{item}"), f"the install does not own {item}")?
  }
  xp.expect(!has_line(owned, f"F\t{stamp}"), "the runtime update stamp is claimed")?
  rig.write(c, ".local/bin/mine", "foreign\n", 0o644)?
  fp"{stamp}".write("1700000000\n")?
  let _ = rig.sync(c, ["uninstall"])?
  let after = rig.listing(c, normalize)?
  for item in [".local/bin/muse", f".local/bin/muse-bin-{MUSE_VERSION}", ".local/bin/.muse-version", ".local/bin/.muse-release-info.json"] {
    xp.expect(item not in after, f"uninstall left {item}")?
  }
  xp.expect(".local/bin/mine" in after, "uninstall removed a foreign file")?
  xp.expect(".local/bin/.muse-update-checked-at" in after, "uninstall removed a runtime-created stamp")?
  xp.expect(".local/state/sync/dl-owned" not in after, "uninstall left the ownership record")?
  xp.expect(".local/state/sync/dl-owned.lock" in after, "uninstall removed the writer lease")?
  xp.check(c.fixture, after)
}

const GZ_DESKTOP_131: List[Int] = [
  31, 139, 8, 0, 0, 0, 0, 0, 0, 255, 237, 212, 207, 107, 194, 48, 20, 7, 112, 207,
  253, 43, 222, 226, 70, 81, 86, 173, 90, 28, 40, 120, 25, 99, 151, 177, 29, 244, 50, 16,
  36, 171, 81, 75, 107, 90, 154, 56, 6, 226, 255, 190, 180, 117, 248, 3, 113, 194, 166, 219,
  225, 251, 185, 36, 125, 73, 251, 94, 233, 75, 249, 84, 72, 237, 140, 133, 10, 117, 156, 148,
  206, 195, 53, 218, 158, 151, 143, 198, 254, 232, 222, 109, 214, 138, 120, 195, 245, 188, 102, 137,
  220, 51, 213, 179, 99, 161, 52, 79, 77, 250, 75, 228, 250, 135, 202, 87, 245, 183, 64, 214,
  213, 204, 74, 210, 64, 234, 9, 217, 124, 187, 35, 232, 70, 13, 165, 77, 236, 186, 202, 168,
  215, 51, 99, 255, 245, 249, 126, 52, 120, 232, 15, 70, 79, 47, 143, 204, 242, 185, 18, 197,
  106, 32, 45, 251, 93, 164, 42, 136, 165, 93, 161, 175, 135, 21, 183, 219, 75, 22, 135, 172,
  67, 58, 93, 136, 91, 98, 99, 174, 185, 185, 90, 178, 245, 126, 51, 103, 141, 90, 171, 214,
  96, 102, 209, 124, 141, 169, 208, 89, 136, 243, 212, 159, 181, 189, 44, 24, 171, 44, 48, 231,
  190, 153, 172, 86, 118, 183, 107, 217, 42, 12, 162, 72, 145, 217, 75, 235, 90, 79, 78, 155,
  223, 154, 103, 216, 126, 213, 44, 143, 31, 75, 109, 66, 217, 154, 227, 56, 67, 41, 249, 92,
  116, 104, 103, 219, 80, 230, 43, 7, 202, 72, 34, 174, 39, 113, 58, 255, 97, 29, 78, 241,
  154, 167, 85, 83, 108, 222, 173, 169, 90, 33, 241, 17, 104, 106, 154, 185, 80, 220, 183, 142,
  125, 255, 3, 79, 115, 102, 34, 74, 68, 250, 123, 61, 246, 221, 249, 119, 189, 214, 222, 249,
  111, 153, 159, 2, 206, 255, 37, 108, 206, 127, 153, 18, 238, 135, 166, 31, 198, 84, 52, 128,
  149, 119, 145, 123, 180, 125, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 224, 143, 125, 2, 89, 77, 56, 181, 0, 40, 0, 0
]
const GZ_DESKTOP_132: List[Int] = [
  31, 139, 8, 0, 0, 0, 0, 0, 0, 255, 237, 212, 207, 107, 194, 48, 20, 7, 112, 207,
  253, 43, 222, 226, 70, 81, 86, 173, 90, 28, 40, 120, 25, 99, 151, 177, 29, 244, 50, 16,
  36, 171, 81, 75, 107, 90, 154, 56, 6, 226, 255, 190, 180, 117, 248, 3, 113, 194, 166, 219,
  225, 251, 185, 36, 125, 73, 251, 94, 233, 75, 249, 84, 72, 237, 140, 133, 10, 117, 156, 148,
  206, 195, 53, 218, 158, 151, 143, 198, 254, 232, 222, 109, 214, 138, 120, 195, 245, 188, 102, 137,
  220, 51, 213, 179, 99, 161, 52, 79, 77, 250, 75, 228, 250, 135, 202, 87, 245, 183, 64, 214,
  213, 204, 74, 210, 64, 234, 9, 217, 124, 187, 35, 232, 70, 13, 165, 77, 236, 186, 202, 168,
  215, 51, 99, 255, 245, 249, 126, 52, 120, 232, 15, 70, 79, 47, 143, 204, 242, 185, 18, 197,
  106, 32, 45, 251, 93, 164, 42, 136, 165, 93, 161, 175, 135, 21, 183, 219, 75, 22, 135, 172,
  67, 58, 93, 136, 91, 98, 99, 174, 185, 185, 90, 178, 245, 126, 51, 103, 141, 90, 171, 214,
  100, 102, 209, 124, 141, 169, 208, 89, 136, 243, 212, 159, 181, 189, 44, 24, 171, 44, 48, 231,
  190, 153, 172, 86, 118, 183, 107, 217, 42, 12, 162, 72, 145, 217, 75, 235, 90, 79, 78, 155,
  223, 154, 103, 216, 126, 213, 44, 143, 31, 75, 109, 66, 217, 154, 227, 56, 67, 41, 249, 92,
  116, 104, 103, 219, 80, 230, 43, 7, 202, 72, 34, 174, 39, 113, 58, 255, 97, 29, 78, 241,
  154, 167, 85, 83, 108, 222, 173, 169, 90, 33, 241, 17, 104, 106, 154, 185, 80, 220, 183, 142,
  125, 255, 3, 79, 115, 102, 34, 74, 68, 250, 123, 61, 246, 221, 249, 119, 189, 214, 222, 249,
  111, 153, 159, 2, 206, 255, 37, 108, 206, 127, 153, 18, 238, 135, 166, 31, 198, 84, 52, 128,
  149, 119, 145, 123, 180, 125, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 224, 143, 125, 2, 36, 209, 160, 118, 0, 40, 0, 0
]
const GZ_DESKTOP_1100: List[Int] = [
  31, 139, 8, 0, 0, 0, 0, 0, 0, 255, 237, 212, 65, 79, 194, 48, 20, 7, 112, 206,
  251, 20, 181, 104, 22, 136, 195, 34, 19, 19, 72, 184, 24, 227, 197, 232, 1, 46, 38, 36,
  164, 142, 2, 203, 70, 183, 180, 197, 152, 16, 190, 187, 221, 134, 202, 12, 65, 18, 5, 61,
  252, 127, 151, 118, 109, 183, 247, 150, 189, 55, 62, 21, 210, 120, 99, 161, 35, 147, 164, 149,
  195, 96, 86, 219, 247, 243, 209, 250, 58, 178, 107, 255, 234, 99, 158, 175, 55, 153, 239, 183,
  42, 132, 29, 40, 159, 146, 133, 54, 92, 217, 240, 199, 136, 245, 15, 85, 79, 46, 158, 67,
  121, 161, 103, 78, 170, 66, 105, 38, 196, 229, 155, 21, 65, 206, 244, 80, 186, 132, 158, 214,
  41, 233, 245, 236, 216, 127, 122, 184, 25, 13, 110, 251, 131, 209, 253, 227, 29, 117, 2, 174,
  69, 177, 27, 74, 199, 125, 17, 74, 135, 137, 116, 107, 228, 253, 97, 197, 237, 238, 146, 38,
  17, 237, 16, 163, 22, 226, 156, 208, 49, 55, 220, 94, 45, 233, 250, 188, 157, 211, 102, 163,
  201, 26, 140, 218, 93, 251, 57, 166, 194, 100, 107, 156, 171, 96, 214, 246, 179, 197, 68, 103,
  11, 115, 30, 216, 201, 106, 229, 118, 187, 142, 171, 163, 48, 142, 53, 177, 103, 201, 58, 217,
  189, 227, 230, 183, 230, 17, 54, 223, 53, 139, 19, 36, 210, 216, 165, 108, 207, 243, 188, 161,
  148, 124, 46, 58, 164, 116, 108, 40, 243, 157, 45, 105, 164, 49, 55, 147, 68, 205, 127, 152,
  135, 87, 188, 230, 126, 217, 20, 135, 203, 57, 213, 107, 68, 188, 134, 134, 92, 218, 185, 208,
  60, 112, 118, 124, 255, 45, 15, 243, 102, 34, 78, 133, 250, 189, 26, 251, 174, 255, 153, 109,
  246, 114, 255, 183, 236, 79, 1, 253, 127, 12, 159, 253, 95, 37, 41, 15, 34, 91, 15, 99,
  82, 20, 128, 147, 23, 17, 219, 85, 61, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
  0, 0, 0, 0, 0, 240, 215, 222, 0, 33, 14, 163, 204, 0, 40, 0, 0
]

proc gzip_pins() -> Map[List[Int]] {
  var pins: Map[List[Int]] = {}
  pins = pins.set("f50848b202612e99f2cc4e28005365cb3d0603266ea2d80342586a39fbbadd10", GZ_DESKTOP_131)
  pins = pins.set("3f020331e488c8ac9f67772493bd81282c941516ef3b5b1669b6460a1e01ae22", GZ_DESKTOP_132)
  pins = pins.set("9bf44ccdba52c44a69f3f24c7fb78104487485479803398e36c421d58f690bd1", GZ_DESKTOP_1100)
  pins
}

proc gzipped(c: xp.Case, members: List[rig.Member]) -> Result[Bytes, Error] {
  let whole = rig.tar(members)?
  let pins = gzip_pins()
  let key = rig.digest(whole)
  if key in pins { return bytes.from_ints(pins.get(key)?) }
  rig.compressed(c, whole, "gzip", 9)
}

const FX_FEED = "https://github.com/laputa-systems/fx/releases.atom"
const FX_BASE = "https://github.com/laputa-systems/fx/releases/download"

proc current_tag(c: xp.Case) -> Result[Str, Error] {
  let place = fp"{c.root}/fx-tag"
  if xp.has_file(place) { Ok(place.read_text()?) } else { Ok("release-1") }
}

pure fx_triple(platform: rig.Platform) -> Str {
  if platform == .Darwin { "aarch64-apple-darwin" } else { "x86_64-unknown-linux-musl" }
}

proc fx_asset(c: xp.Case) -> Result[Str, Error] {
  Ok(f"fx-0.0.21-{fx_triple(rig.platform_of(c)?)}.tar.xz")
}

proc fx_stem(c: xp.Case) -> Result[Str, Error] {
  let asset = fx_asset(c)?
  Ok(asset[0..asset.count_chars() - 7])
}

proc fx_program(tag: Str) -> Str {
  f"#!/bin/sh\nprintf '%s\\n' 'fx {tag}'\n"
}

proc fx_members(c: xp.Case, tag: Str) -> Result[List[rig.Member], Error] {
  let stem = fx_stem(c)?
  Ok([rig.text_file(f"{stem}/LICENSE", "license\n", 0o644),
      rig.text_file(f"{stem}/THIRD_PARTY_NOTICES.md", "notices\n", 0o644),
      rig.text_file(f"{stem}/bin/fx", fx_program(tag), 0o644)])
}

proc fx_pack(c: xp.Case, tag: Str) -> Result[Bytes, Error] {
  rig.packed(c, fx_members(c, tag)?, .Xz)
}

enum FxSums { SumsOk, SumsBare, SumsShort, SumsNonHex, SumsEmpty, SumsUpper, SumsWrong, SumsMissing }

proc fx_release(c: xp.Case, tag: Str = "", sums: FxSums = .SumsOk, members: List[rig.Member]? = null, body: Bytes? = null, feed: Bool = true,
                extra: Map[Any] = {}) -> Result[Str, Error] {
  let chosen = if tag != "" { tag } else { current_tag(c)? }
  let asset = fx_asset(c)?
  let base = f"{FX_BASE}/{chosen}"
  if feed { rig.feed(c, "laputa-systems/fx", [[chosen, "2026-01-02T00:00:00Z"]])? }
  let picked = if let given = members { given } else { fx_members(c, chosen)? }
  let packed = if let given = body { given } else { rig.packed(c, picked, .Xz)? }
  var served = extra
  if "etag" not in served { served = served.set("etag", "\"fx\"") }
  rig.put(c, f"{base}/{asset}", packed, served)?
  rig.unserve(c, f"{base}/SHA256SUMS")?
  let digest = rig.digest(packed)
  if sums == .SumsOk { rig.put_text(c, f"{base}/SHA256SUMS", f"{digest}  {asset}\n")? }
  if sums == .SumsBare { rig.put_text(c, f"{base}/SHA256SUMS", digest)? }
  if sums == .SumsShort { rig.put_text(c, f"{base}/SHA256SUMS", f"abc  {asset}\n")? }
  if sums == .SumsNonHex { rig.put_text(c, f"{base}/SHA256SUMS", "zzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzzz  " + asset + "\n")? }
  if sums == .SumsEmpty { rig.put_text(c, f"{base}/SHA256SUMS", "\n")? }
  if sums == .SumsUpper { rig.put_text(c, f"{base}/SHA256SUMS", f"{digest.upper()}  {asset}\n")? }
  if sums == .SumsWrong { rig.put_text(c, f"{base}/SHA256SUMS", f"1111111111111111111111111111111111111111111111111111111111111111  {asset}\n")? }
  Ok(asset)
}

proc fx_default(c: xp.Case) -> Result[Unit, Error] {
  let _ = fx_release(c)?
  Ok()
}

proc settings_path(c: xp.Case) -> Path {
  rig.home(c, ".fx/settings.json")
}

type Entry = {key: Str, text: Str}

proc spaces(count: Int) -> Str {
  var found = ""
  for _ in range(count) { found += " " }
  found
}

proc render(entries: List[Entry], depth: Int) -> Result[Str, Error] {
  var lines: List[Str] = []
  for entry in entries { lines = lines.push(spaces(2 * depth + 2) + json.encode(entry.key)? + ": " + entry.text) }
  Ok("{\n" + lines.join(separator: ",\n") + "\n" + spaces(2 * depth) + "}")
}

proc with_entry(entries: List[Entry], key: Str, text: Str) -> List[Entry] {
  if [entry for entry in entries if entry.key == key].len() > 0 {
    [if entry.key == key { Entry(key: key, text: text) } else { entry } for entry in entries]
  } else {
    entries + [Entry(key: key, text: text)]
  }
}

proc top_level_keys(text: Str) -> List[Str] {
  [line.split("\"")[1] for line in text.split("\n") if line.starts_with("  \"")]
}

const EDITED = "{\"provider\": \"other\", \"models\": {\"gateway\": \"mine\", \"extra\": \"kept\"}, \"custom\": {\"deep\": [1, 2.5, \"\\u00e9\"]}, \"auto_upgrade\": true}"

proc expected_settings(tracked_text: Str) -> Result[Str, Error] {
  let edited = sync_json_text.tokens(EDITED)?
  let tracked = sync_json_text.tokens(tracked_text)?
  var out = edited
  for member in sync_json_text.members(tracked, 0) {
    let value = tracked[member.value..member.end]
    let existing = sync_json_text.lookup(out, 0, member.key)
    let nested = if let at = existing { out[at].kind == "{" and tracked[member.value].kind == "{" } else { false }
    if nested {
      let at = existing ?? 0
      for inner in sync_json_text.members(tracked, member.value) {
        out = sync_json_text.set_member(out, at, inner.key, tracked[inner.value..inner.end])
      }
    } else {
      out = sync_json_text.set_member(out, 0, member.key, value)
    }
  }
  Ok(sync_json_text.render(out, true)? + "\n")
}

proc compact_of(text: Str) -> Str {
  var out = ""
  var in_string = false
  var escaped = false
  for char in text.split("") {
    if in_string {
      out += char
      if escaped {
        escaped = false
      } else if char == "\\" {
        escaped = true
      } else if char == "\"" {
        in_string = false
      }
    } else if char == "\"" {
      in_string = true
      out += char
    } else if char != " " and char != "\n" and char != "\r" and char != "\t" {
      out += char
    }
  }
  out
}

proc spaced_of(tracked_text: Str) -> Result[Str, Error] {
  let flat = sync_json_text.render_flat(sync_json_text.tokens(tracked_text)?, true)?
  var out = ""
  var in_string = false
  var escaped = false
  for char in flat.split("") {
    if in_string {
      out += char
      if escaped {
        escaped = false
      } else if char == "\\" {
        escaped = true
      } else if char == "\"" {
        in_string = false
      }
    } else if char == "\"" {
      in_string = true
      out += char
    } else if char == "," or char == ":" {
      out += char + " "
    } else {
      out += char
    }
  }
  out
}

proc tracked_text(c: xp.Case) -> Result[Str, Error] {
  Ok(fp"{xp.source()?}/fx-settings.json".read_text()?)
}

proc fx_installs_and_merges(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let tracked = tracked_text(c)?
  for platform in platforms() {
    rig.use_platform(c, platform)?
    let label = json.encode(platform)?
    let target = fx_triple(platform)
    let launcher = f"{c.root}/home/.local/bin/fx"
    begin(c)?
    fx_default(c)?
    let first = step(c, ["fx"], 0)?
    fx_default(c)?
    let second = step(c, ["fx"], 0)?
    let _ = fx_release(c, "release-2")?
    let third = step(c, ["fx"], 0)?
    settings_path(c).write(EDITED, 0o644)?
    let fourth = step(c, ["fx"], 0)?
    let fifth = step(c, ["fx"], 0)?
    same(label, rig.states(first)?, ["applied"])?
    xp.same(label, first.stderr[0], f"↓ Downloading fx release-1 ({target}) ...")?
    xp.expect(has_line(first.stderr, f"✓ Wrote {settings_path(c)}"), "the settings write was not reported")?
    let home = first.home
    xp.same(label, home.get(".fx")?, "dir 700")?
    xp.same_int(label, rig.mode_of(home.get(".fx/settings.json")?), 0o600)?
    xp.same_int(label, rig.mode_of(home.get(".local/bin/fx")?), 0o711)?
    xp.expect(home.get(".local/state/dl/fx")?.starts_with("file "), "the record is not a file")?
    xp.expect(has_line(owned_of(first)?, f"F\t{launcher}"), "the launcher is not owned")?
    same(label, second.stderr, ["· fx is current (release-1)"])?
    xp.same_json(label, second.home, first.home)?
    xp.same(label, third.stderr[third.stderr.len() - 1], f"✓ Installed {launcher} (release-2)")?
    xp.lacks(label, third.stderr.join(separator: "\n"), "Wrote")?
    same(label, fourth.stderr, ["· fx is current (release-2)", f"✓ Wrote {settings_path(c)}"])?
    same(label, fifth.stderr, ["· fx is current (release-2)"])?
    xp.same_json(label, fifth.home, fourth.home)?
    let merged = fourth.home.get(".fx/settings.json")?
    xp.same_int(label, rig.mode_of(merged), 0o600)?
    xp.same(label, rig.content_of(merged), expected_settings(tracked)?)?
    xp.expect((first.commands.len() > 0) == (platform == .Darwin), f"{label}: the signing commands are wrong")?
  }
  Ok()
}

proc fx_folder_keeps_the_set_group_id_bit(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Linux)?
  rig.reset_home(c)?
  let home = fp"{c.root}/home"
  rig.change_mode(c, "2755", home)?
  let probe = fp"{home}/probe"
  probe.mkdir()?
  xp.expect(fs.stat(probe)?.mode.bit_and(0o2000) != 0, "this filesystem does not pass a set-group-ID bit to new directories")?
  begin(c)?
  rig.change_mode(c, "2755", home)?
  fx_default(c)?
  let _ = step_unchecked(c, ["fx"], 0)?
  let folder = rig.oct_text(fs.stat(fp"{home}/.fx")?.mode.bit_and(4095))
  xp.check(c.fixture, folder)?
  xp.same("folder", folder, rig.oct_text(0o2700))
}

enum SettingsKind { SettingsText, SettingsLink, SettingsOpen }

proc prepare_settings(c: xp.Case, kind: SettingsKind, text: Str) -> Result[Unit, Error] {
  fx_default(c)?
  let folder = rig.home(c, ".fx")
  folder.mkdir(parents: true)?
  if kind == .SettingsOpen { rig.change_mode(c, "755", folder)? }
  if kind == .SettingsLink {
    fp"{c.root}/elsewhere.json".write("{\"kept\": true}", 0o644)?
    settings_path(c).symlink(to: fp"{c.root}/elsewhere.json")?
  }
  if kind == .SettingsText { settings_path(c).write(text, 0o644)? }
  Ok()
}

type SettingsRow = {name: Str, text: Str}

proc fx_settings_edge_cases(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Linux)?
  let tracked = tracked_text(c)?
  let rows = [
    SettingsRow(name: "invalid", text: "{not json"),
    SettingsRow(name: "blank", text: "  "),
    SettingsRow(name: "empty", text: ""),
    SettingsRow(name: "compact", text: compact_of(tracked)),
    SettingsRow(name: "same-values", text: spaced_of(tracked)?),
    SettingsRow(name: "unicode", text: "{\"zz\": \"é\\ud83d\\ude00\", \"n\": 1.50, \"big\": 123456789012345678901234567890, \"e\": 1E5, \"nested\": {\"a\": []}, \"t\": {}}"),
    SettingsRow(name: "duplicate", text: "{\"provider\": \"a\", \"x\": 1, \"provider\": \"b\"}"),
    SettingsRow(name: "object-models-string", text: "{\"models\": \"text\"}"),
    SettingsRow(name: "string-provider-object", text: "{\"provider\": {\"a\": 1}}"),
    SettingsRow(name: "retired-defaults", text: "{\"provider\": \"gateway\", \"models\": {\"gateway\": \"meta/muse-spark-1.3-contributor\", \"custom\": \"kept\"}, \"review_model\": \"meta/muse-spark-1.3-contributor\", \"custom_keep\": true}"),
  ]
  for row in rows {
    begin(c)?
    prepare_settings(c, .SettingsText, row.text)?
    let seen = step(c, ["fx"], 0)?
    if row.name == "invalid" {
      xp.expect(has_line(seen.stderr, f"! Warning: {settings_path(c)} is not valid JSON; fx settings left unchanged"), "the invalid JSON warning is missing")?
    }
    if row.name == "retired-defaults" {
      let after = settings_path(c).read_text()?
      xp.expect("muse-spark" not in after and "\"gateway\"" not in after, "the retired Gateway and Contributor defaults survived")?
      xp.expect("\"custom\": \"kept\"" in after and "\"custom_keep\": true" in after, "unrelated user settings were not preserved")?
    }
  }
  for row in [SettingsRow(name: "list", text: "[1]"), SettingsRow(name: "null", text: "null"), SettingsRow(name: "number", text: "7")] {
    begin(c)?
    prepare_settings(c, .SettingsText, row.text)?
    let seen = step_unchecked(c, ["fx"], 1)?
    xp.check(c.fixture, rig.recorded(seen, false).set("report", null))?
    same(row.name, rig.states(seen)?, ["failed"])?
    xp.same(row.name, settings_path(c).read_text()?, row.text)?
  }
  begin(c)?
  prepare_settings(c, .SettingsLink, "")?
  let linked = step(c, ["fx"], 0)?
  xp.expect(linked.home.get(".fx/settings.json")?.starts_with("file "), "the settings link was not replaced")?
  xp.same("elsewhere", fp"{c.root}/elsewhere.json".read_text()?, "{\"kept\": true}")?
  begin(c)?
  prepare_settings(c, .SettingsOpen, "")?
  let opened = step(c, ["fx"], 0)?
  xp.same_int("mode", rig.mode_of(opened.home.get(".fx/settings.json")?), 0o600)
}

proc fx_settings_failures(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Linux)?
  begin(c)?
  fx_default(c)?
  rig.home(c, "").mkdir(parents: true)?
  rig.home(c, ".fx").write("not a folder", 0o644)?
  let first = step(c, ["fx"], 1)?
  rig.expect_failure(first, ["FileExistsError: [Errno 17] File exists: "])?
  xp.expect(first.home.get(".local/bin/fx")?.starts_with("file "), "the binary was not kept")?
  begin(c)?
  fx_default(c)?
  settings_path(c).mkdir(parents: true)?
  let second = step(c, ["fx"], 1)?
  rig.expect_failure(second, ["IsADirectoryError: [Errno 21] Is a directory: "])?
  xp.expect(".fx/.settings.json.<pid>" in second.home, "no staged settings file was left")
}

enum FxFault { FxNoRelease, FxNoChecksum, FxShort, FxNonHex, FxEmptySum, FxWrong, FxUpper, FxDownload, FxNoMember, FxTwoMembers, FxNotArchive, FxEmptyMember }
type FxRefusal = {name: Str, fault: FxFault, fragment: Str, kept: Bool}

proc damage_fx(c: xp.Case, fault: FxFault) -> Result[Unit, Error] {
  if fault == .FxNoRelease { rig.unserve(c, FX_FEED)? }
  if fault == .FxNoChecksum { let _ = fx_release(c, sums: .SumsMissing)? }
  if fault == .FxShort { let _ = fx_release(c, sums: .SumsShort)? }
  if fault == .FxNonHex { let _ = fx_release(c, sums: .SumsNonHex)? }
  if fault == .FxEmptySum { let _ = fx_release(c, sums: .SumsEmpty)? }
  if fault == .FxWrong { let _ = fx_release(c, sums: .SumsWrong)? }
  if fault == .FxUpper { let _ = fx_release(c, sums: .SumsUpper)? }
  if fault == .FxDownload {
    let extra: Map[Any] = {}
    let given = extra.set("status_unranged", 500)
    let _ = fx_release(c, extra: given)?
  }
  if fault == .FxNoMember { let _ = fx_release(c, members: [rig.text_file("other", "x", 0o644)])? }
  if fault == .FxTwoMembers {
    let member = f"{fx_stem(c)?}/bin/fx"
    let _ = fx_release(c, members: [rig.text_file(member, "one", 0o644), rig.sym(member, "other", 0o644)])?
  }
  if fault == .FxNotArchive { let _ = fx_release(c, body: bytes.from_text("plain"))? }
  if fault == .FxEmptyMember {
    let member = f"{fx_stem(c)?}/bin/fx"
    let _ = fx_release(c, members: [rig.text_file(member, "", 0o644)])?
  }
  Ok()
}

proc broken_fx(c: xp.Case, fault: FxFault) -> Result[Unit, Error] {
  fx_default(c)?
  damage_fx(c, fault)
}

proc fx_binary_refusals_and_kept_installs(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  for platform in platforms() {
    rig.use_platform(c, platform)?
    let label = json.encode(platform)?
    let asset = fx_asset(c)?
    let rows = [
      FxRefusal(name: "no release", fault: .FxNoRelease, fragment: "no release found", kept: true),
      FxRefusal(name: "no checksum", fault: .FxNoChecksum, fragment: "SHA256SUMS download failed", kept: true),
      FxRefusal(name: "short checksum", fault: .FxShort, fragment: f"{asset} checksum is invalid", kept: true),
      FxRefusal(name: "non-hex checksum", fault: .FxNonHex, fragment: f"{asset} checksum is invalid", kept: true),
      FxRefusal(name: "empty checksum", fault: .FxEmptySum, fragment: f"{asset} checksum is invalid", kept: true),
      FxRefusal(name: "wrong checksum", fault: .FxWrong, fragment: f"{asset} checksum mismatch", kept: false),
      FxRefusal(name: "upper checksum", fault: .FxUpper, fragment: f"{asset} checksum mismatch", kept: false),
      FxRefusal(name: "download", fault: .FxDownload, fragment: f"{asset} download failed", kept: false),
      FxRefusal(name: "no member", fault: .FxNoMember, fragment: f"{asset} does not contain exactly one fx binary", kept: false),
      FxRefusal(name: "two members", fault: .FxTwoMembers, fragment: "does not contain exactly one fx binary", kept: false),
      FxRefusal(name: "not an archive", fault: .FxNotArchive, fragment: f"{asset} does not contain exactly one fx binary", kept: false),
      FxRefusal(name: "empty member", fault: .FxEmptyMember, fragment: f"{asset} could not extract fx", kept: false),
    ]
    for row in rows {
      let where = f"{label} {row.name}"
      begin(c)?
      broken_fx(c, row.fault)?
      let refused = step(c, ["fx"], 1)?
      rig.expect_failure(refused, [row.fragment])?
      xp.expect(".local/bin/fx" not in refused.home, f"{where}: a binary was installed")?
      xp.expect(".fx/settings.json" not in refused.home, f"{where}: settings were written")?
      begin(c)?
      fx_default(c)?
      let installed = step(c, ["fx"], 0)?
      fp"{c.root}/fx-tag".write("release-2")?
      broken_fx(c, row.fault)?
      fp"{c.root}/fx-tag".write("release-1")?
      let upgraded = step(c, ["fx"], if row.kept { 0 } else { 1 })?
      if row.kept {
        xp.has(where, upgraded.stderr.join(separator: "\n"), "! Warning: keeping installed fx (")?
      } else {
        rig.expect_failure(upgraded, [row.fragment])?
      }
      xp.same(where, upgraded.home.get(".local/bin/fx")?, installed.home.get(".local/bin/fx")?)?
    }
  }
  Ok()
}

proc fx_ownership_and_signing_failures(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Darwin)?
  begin(c)?
  fx_default(c)?
  fp"{c.root}/signing-status".write("9")?
  let signed = step(c, ["fx"], 1)?
  rig.expect_failure(signed, [f"{fx_asset(c)?} signature verification failed"])?
  xp.expect(".local/bin/fx" not in signed.home, "a binary was installed")?
  xp.expect([name for name in signed.home.keys() if name.starts_with(".local/bin/.fx")].len() == 0, "a staged binary was left behind")?
  rig.use_platform(c, .Linux)?
  let fragment = f"{c.root}/home/.local/bin/fx already exists outside dl management"
  let layouts: List[FxLayout] = [.FxForeign, .FxLinked, .FxDirectory]
  for layout in layouts {
    begin(c)?
    fx_default(c)?
    if layout == .FxForeign { rig.write(c, ".local/bin/fx", "user's fx")? }
    if layout == .FxLinked {
      fp"{c.root}/elsewhere".write("#!/bin/sh\n", 0o755)?
      rig.link(c, ".local/bin/fx", f"{c.root}/elsewhere")?
      rig.write(c, ".local/state/dl/fx", "old\n", 0o644)?
    }
    if layout == .FxDirectory {
      rig.mkdir(c, ".local/bin/fx")?
      rig.write(c, ".local/state/dl/fx", "old\n", 0o644)?
    }
    let seen = step(c, ["fx"], 1)?
    rig.expect_failure(seen, [fragment])?
    let claimed = if ".local/state/sync/dl-owned" in seen.home { rig.owned(seen.home)? } else { [] }
    xp.expect([line for line in claimed if line.ends_with("/fx")].len() == 0, "the ownership record claimed fx")?
  }
  Ok()
}

enum FxLayout { FxForeign, FxLinked, FxDirectory }

const GHOSTTY_BASE = "https://github.com/joshuarli/ghostty/releases/download"
const GHOSTTY_ASSET = "Ghostty-Custom-aarch64-apple-darwin.dmg"
const BUNDLE_ID = "com.joshuarli.ghostty-custom"
const GHOSTTY_FEED = "https://github.com/joshuarli/ghostty/releases.atom"

proc ghostty_setup(c: xp.Case) -> Result[Unit, Error] {
  rig.use_platform(c, .Darwin)?
  rig.setenv(c, "GHOSTTY_APPLICATIONS_DIR", f"{c.root}/home/Applications")?
  let log = commands_log(c).display()
  let flags = flags_dir(c)
  rig.script(c, "bin/hdiutil", [
    "#!/bin/sh",
    "printf 'hdiutil %s\\n' \"\x241\" >> " + log,
    "[ \"\x241\" = attach ] || exit 0",
    "mnt=\"\x244\"; image=\"\x245\"",
    "grep -q '^invalid' \"\x24image\" && exit 1",
    "app=\"\x24mnt/Ghostty Custom.app\"",
    "mkdir -p \"\x24app/Contents/MacOS\" \"\x24app/Contents/Resources\"",
    "sed -n 's/^bundle=//p' \"\x24image\" > \"\x24app/Contents/Info.plist\"",
    "sed -n 's/^payload=//p' \"\x24image\" > \"\x24app/Contents/Resources/payload\"",
    "if grep -q '^exec=yes' \"\x24image\"; then",
    "  printf '#!/bin/sh\\n# %s\\n' \"\x24(sed -n 's/^payload=//p' \"\x24image\")\" > \"\x24app/Contents/MacOS/ghostty\"",
    "  chmod 755 \"\x24app/Contents/MacOS/ghostty\"",
    "fi",
  ].join(separator: "\n") + "\n")?
  rig.script(c, "bin/ditto", f"#!/bin/sh\nprintf 'ditto\\n' >> {log}\n[ ! -f '{flags}/ditto-fails' ] || exit 5\ncp -R \"\x241\" \"\x242\"\n")?
  rig.script(c, "bin/plutil", f"#!/bin/sh\nprintf 'plutil %s\\n' \"\x242\" >> {log}\n[ ! -f '{flags}/plutil-fails' ] || exit 1\ncat \"\x246\"\n")
}

proc listed(name: Str, digest: Str) -> Map[Str] {
  let empty: Map[Str] = {}
  empty.set(name, digest)
}

enum GhosttySums { GhosttyOk, GhosttyWrong, GhosttyUnlisted, GhosttyNone }

proc ghostty_release(c: xp.Case, tag: Str = "release-1", etag: Str = "\"one\"", bundle: Str = BUNDLE_ID, executable: Bool = true, payload: Str = "v1",
                     body: Bytes? = null, sums: GhosttySums = .GhosttyOk, feed: Bool = true, status_unranged: Int = 0) -> Result[Unit, Error] {
  let base = f"{GHOSTTY_BASE}/{tag}"
  if feed { rig.feed(c, "joshuarli/ghostty", [[tag, "2026-01-02T00:00:00Z"]])? }
  let image = body ?? bytes.from_text(f"bundle={bundle}\nexec={if executable { "yes" } else { "no" }}\npayload={payload}\n")
  var extra: Map[Any] = {etag: etag}
  if status_unranged != 0 { extra = extra.set("status_unranged", status_unranged) }
  rig.put(c, f"{base}/{GHOSTTY_ASSET}", image, extra)?
  rig.unserve(c, f"{base}/SHA256SUMS")?
  if sums == .GhosttyOk { rig.sums(c, base, listed(GHOSTTY_ASSET, rig.digest(image)))? }
  if sums == .GhosttyWrong { rig.sums(c, base, listed(GHOSTTY_ASSET, "1111111111111111111111111111111111111111111111111111111111111111"))? }
  if sums == .GhosttyUnlisted { rig.sums(c, base, listed("other.dmg", rig.digest(image)))? }
  Ok()
}

proc ghostty_default(c: xp.Case) -> Result[Unit, Error] {
  ghostty_release(c)
}

proc ghostty_custom_installs_repeats_and_replaces(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  ghostty_setup(c)?
  begin(c)?
  let apps = f"{c.root}/home/Applications"
  ghostty_default(c)?
  let first = step(c, ["ghostty"], 0)?
  ghostty_default(c)?
  let second = step(c, ["ghostty"], 0)?
  ghostty_release(c, "release-2", etag: "\"two\"", payload: "v2")?
  let third = step(c, ["ghostty"], 0)?
  rig.home(c, ".local/bin/ghostty-custom").remove()?
  let fourth = step(c, ["ghostty"], 0)?
  let fifth = step(c, ["ghostty"], 0)?
  rig.change_mode(c, "644", rig.home(c, "Applications/Ghostty Custom.app/Contents/MacOS/ghostty"))?
  let sixth = step(c, ["ghostty"], 0)?
  same("applied", rig.states(first)?, ["applied"])?
  same("first", first.stderr, [f"↓ Downloading {GHOSTTY_ASSET} (release-1) ...", f"✓ Installed {apps}/Ghostty Custom.app (release-1)"])?
  same("commands", first.commands, ["hdiutil attach", "ditto", "hdiutil detach", "plutil CFBundleIdentifier"])?
  let home = first.home
  xp.same("launcher", home.get(".local/bin/ghostty-custom")?, f"link {apps}/Ghostty Custom.app/Contents/MacOS/ghostty")?
  xp.same("record", rig.content_of(home.get(".local/state/dl/ghostty-custom")?), "\"one\"\n")?
  xp.expect(home.get("Applications/Ghostty Custom.app/Contents/Resources/payload")?.starts_with("file "), "the payload is not a file")?
  xp.expect(has_line(owned_of(first)?, f"E\t{apps}"), "the applications directory is not owned")?
  xp.expect(has_line(owned_of(first)?, f"D\t{apps}/Ghostty Custom.app"), "the application is not owned")?
  same("repeat", second.stderr, ["· ghostty-custom is current (release-1)"])?
  same("repeat commands", second.commands, [])?
  xp.same_json("repeat home", second.home, home)?
  xp.same("replaced", rig.content_of(third.home.get("Applications/Ghostty Custom.app/Contents/Resources/payload")?), "v2\n")?
  xp.expect([name for name in third.home.keys() if name.starts_with("Applications/.")].len() == 0, "a staged application was left behind")?
  xp.has("relinked", fourth.stderr[fourth.stderr.len() - 1], "✓ Installed")?
  xp.same("relinked launcher", fourth.home.get(".local/bin/ghostty-custom")?, home.get(".local/bin/ghostty-custom")?)?
  same("current", fifth.stderr, ["· ghostty-custom is current (release-2)"])?
  xp.same("repaired", sixth.stderr[sixth.stderr.len() - 1], f"✓ Installed {apps}/Ghostty Custom.app (release-2)")?
  xp.same_int("mode", rig.mode_of(sixth.home.get("Applications/Ghostty Custom.app/Contents/MacOS/ghostty")?), 0o755)
}

enum GhosttyFault { GhNoPrerelease, GhNoAsset, GhDownload, GhNoSums, GhUnlisted, GhMismatch, GhBadImage, GhDitto, GhNoExecutable, GhBundle, GhPlutil }
type GhosttyRefusal = {name: Str, fault: GhosttyFault, fragment: Str, unchecked: Bool}

proc damage_ghostty(c: xp.Case, fault: GhosttyFault) -> Result[Unit, Error] {
  let two = "\"two\""
  if fault == .GhNoPrerelease { rig.unserve(c, GHOSTTY_FEED)? }
  if fault == .GhNoAsset { rig.refuse(c, f"{GHOSTTY_BASE}/release-1/{GHOSTTY_ASSET}", 404)? }
  if fault == .GhDownload { ghostty_release(c, etag: two, status_unranged: 500)? }
  if fault == .GhNoSums { ghostty_release(c, etag: two, sums: .GhosttyNone)? }
  if fault == .GhUnlisted { ghostty_release(c, etag: two, sums: .GhosttyUnlisted)? }
  if fault == .GhMismatch { ghostty_release(c, etag: two, sums: .GhosttyWrong)? }
  if fault == .GhBadImage { ghostty_release(c, etag: two, body: bytes.from_text("invalid image"))? }
  if fault == .GhDitto { ghostty_release(c, etag: two)?; flag(c, "ditto-fails")? }
  if fault == .GhNoExecutable { ghostty_release(c, etag: two, executable: false)? }
  if fault == .GhBundle { ghostty_release(c, etag: two, bundle: "com.example.other")? }
  if fault == .GhPlutil { ghostty_release(c, etag: two)?; flag(c, "plutil-fails")? }
  Ok()
}

proc ghostty_custom_refusals(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  ghostty_setup(c)?
  let asset = GHOSTTY_ASSET
  let rows = [
    GhosttyRefusal(name: "no prerelease", fault: .GhNoPrerelease, fragment: "no prerelease found", unchecked: true),
    GhosttyRefusal(name: "no asset", fault: .GhNoAsset, fragment: f"{asset} is not available in release-1", unchecked: true),
    GhosttyRefusal(name: "download", fault: .GhDownload, fragment: "download failed", unchecked: false),
    GhosttyRefusal(name: "no sums", fault: .GhNoSums, fragment: "SHA256SUMS download failed", unchecked: false),
    GhosttyRefusal(name: "unlisted", fault: .GhUnlisted, fragment: f"{GHOSTTY_ASSET} is not available for darwin/aarch64 in the newest 1 release(s): release-1", unchecked: true),
    GhosttyRefusal(name: "mismatch", fault: .GhMismatch, fragment: "checksum mismatch", unchecked: false),
    GhosttyRefusal(name: "bad image", fault: .GhBadImage, fragment: "release image is invalid", unchecked: false),
    GhosttyRefusal(name: "ditto", fault: .GhDitto, fragment: "release archive is invalid", unchecked: false),
    GhosttyRefusal(name: "no executable", fault: .GhNoExecutable, fragment: "release archive is invalid", unchecked: false),
    GhosttyRefusal(name: "bundle", fault: .GhBundle, fragment: f"bundle id com.example.other does not match {BUNDLE_ID}", unchecked: false),
    GhosttyRefusal(name: "plutil", fault: .GhPlutil, fragment: f"bundle id unknown does not match {BUNDLE_ID}", unchecked: false),
  ]
  for row in rows {
    begin(c)?
    ghostty_default(c)?
    damage_ghostty(c, row.fault)?
    let refused = step(c, ["ghostty"], 1)?
    rig.expect_failure(refused, [row.fragment])?
    xp.expect(".local/bin/ghostty-custom" not in refused.home, f"{row.name}: a launcher was installed")?
    xp.expect("Applications/Ghostty Custom.app" not in refused.home, f"{row.name}: an application was installed")?
    begin(c)?
    ghostty_default(c)?
    let installed = step(c, ["ghostty"], 0)?
    ghostty_default(c)?
    damage_ghostty(c, row.fault)?
    let upgraded = step(c, ["ghostty"], if row.unchecked { 0 } else { 1 })?
    if row.unchecked {
      xp.has(row.name, upgraded.stderr.join(separator: "\n"), "! Warning: keeping installed ghostty-custom (")?
    } else {
      rig.expect_failure(upgraded, [row.fragment])?
    }
    let payload = "Applications/Ghostty Custom.app/Contents/Resources/payload"
    xp.same(row.name, upgraded.home.get(payload)?, installed.home.get(payload)?)?
  }
  Ok()
}

enum GhosttyLayout { UnmanagedApp, LinkedApp, ForeignLauncher, ForeignLink }

proc ghostty_custom_unmanaged_application_and_launcher(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  ghostty_setup(c)?
  let apps = rig.home(c, "Applications")
  let app = f"{apps}/Ghostty Custom.app"
  let launcher = f"{c.root}/home/.local/bin/ghostty-custom"
  let elsewhere = fp"{c.root}/elsewhere"
  let layouts: List[GhosttyLayout] = [.UnmanagedApp, .LinkedApp, .ForeignLauncher, .ForeignLink]
  for layout in layouts {
    begin(c)?
    ghostty_default(c)?
    if layout == .UnmanagedApp { fp"{app}/Contents".mkdir(parents: true)? }
    if layout == .LinkedApp {
      apps.mkdir(parents: true)?
      elsewhere.mkdir(parents: true)?
      fp"{app}".symlink(to: elsewhere)?
    }
    if layout == .ForeignLauncher {
      fp"{launcher}".parent().mkdir(parents: true)?
      fp"{launcher}".write("user's launcher", 0o644)?
    }
    if layout == .ForeignLink {
      fp"{launcher}".parent().mkdir(parents: true)?
      fp"{launcher}".symlink(to: elsewhere)?
    }
    let seen = step(c, ["ghostty"], 1)?
    let subject = if layout == .UnmanagedApp or layout == .LinkedApp { app } else { launcher }
    rig.expect_failure(seen, [f"existing {subject} is not managed by dl"])?
    same("commands", seen.commands, [])?
  }
  Ok()
}

proc ghostty_custom_platform_refusal_and_redirected_skip(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  ghostty_setup(c)?
  rig.use_platform(c, .Linux)?
  begin(c)?
  let refused = step(c, ["ghostty-custom"], 1)?
  rig.expect_failure(refused, ["macOS only"])?
  rig.use_platform(c, .Darwin)?
  let apps = fp"{c.root}/home/Applications"
  begin(c)?
  let ran = rig.sync(c, ["tools", "ghostty"], 1)?
  let host = system.uname()?.nodename.split(".")[0]
  let stdout = ran.out.replace(f"sync tools  {host}\n", with: "sync tools  <host>\n")
  var errors: List[Str] = []
  for line in rig.lines_of(ran.err) {
    if !line.starts_with("sh: ") and !line.starts_with("bash: ") { errors = errors.push(normalize(line)?) }
  }
  xp.check(c.fixture, {stdout: stdout, stderr: errors})?
  xp.has("skip", ran.err, "Skipping ghostty-custom: no prerelease found")?
  xp.lacks("skip", ran.err, "does not support")?
  let owned = fp"{c.root}/home/.local/state/sync/dl-owned"
  let claimed = if xp.has_file(owned) { [line for line in rig.lines_of(owned.read_text()?) if !line.starts_with("E\t")] } else { [] }
  same("claimed", claimed, [])?
  xp.expect(!xp.has_entry(apps) or (fs.children(apps)? |> collect()).len() == 0, "the applications directory was written")
}

const DESKTOP_ASSET = "agent-desktop-v1.3.1-aarch64-apple-darwin.tar.gz"
const SHA_A = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const SHA_B = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const SHA_ONES = "1111111111111111111111111111111111111111111111111111111111111111"
const SHA_UPPER = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
const REASON = "no stable macOS release with a usable SHA-256 digest"
const HELPER_BODY = "#!/bin/sh\n# packaged helper\nexit 0\n"
const PLAIN_HELPER = "#!/bin/sh\nexit 0\n"

proc skill_json(ok: Str, skill: Str, content: Str) -> Str {
  "{\"ok\": " + ok + ", \"data\": {\"skill\": \"" + skill + "\", \"content\": \"" + content + "\"}}"
}

proc desktop_payload(version: Str = "1.3.1", bad_skill: Bool = false, target: Str = "aarch64", os_name: Str = "macos", skill: Str = "", content: Str = "") -> Str {
  let ok = if bad_skill { "false" } else { "true" }
  let versioned = "{\"ok\": true, \"data\": {\"version\": \"" + version + "\", \"target\": \"" + target + "\", \"os\": \"" + os_name + "\"}}"
  let desktop = skill_json(ok, if skill != "" { skill } else { "agent-desktop" }, if content != "" { content } else { "---\\nname: agent-desktop\\n---\\n" })
  let platform = skill_json(ok, if skill != "" { skill } else { "agent-desktop-macos" }, if content != "" { content } else { "---\\nname: agent-desktop-macos\\n---\\n" })
  let cases = [
    "'version') printf '%s\\n' '" + versioned + "';;",
    "'skills get desktop') printf '%s\\n' '" + desktop + "';;",
    "'skills get platform') printf '%s\\n' '" + platform + "';;",
  ].join(separator: "\n")
  "#!/bin/sh\nprintf 'agent-desktop %s\\n' \"\x24*\" >> \"\x24SYNC_TEST_LOG\"\ncase \"\x24*\" in\n" + cases + "\n*) exit 2;;\nesac\n"
}

proc bundle_of(program: Str, helper: Str = HELPER_BODY) -> List[rig.Member] {
  [rig.text_file("agent-desktop", program, 0o644), rig.text_file("agent-desktop-macos-helper", helper, 0o644)]
}

proc release_text(assets: Str) -> Str {
  "{\"tag_name\": \"v1.3.1\", \"assets\": " + assets + "}"
}

proc named_asset(digest: Str) -> Str {
  "{\"name\": \"" + DESKTOP_ASSET + "\", \"digest\": " + digest + "}"
}

proc desktop_release(c: xp.Case, version: Str = "1.3.1", binary_version: Str = "", members: List[rig.Member]? = null, body: Bytes? = null, listed: Str = "",
                     metadata: Str = "", raw: Bytes? = null, algorithm: Str = "sha256", bad_skill: Bool = false, target: Str = "aarch64", os_name: Str = "macos",
                     skill: Str = "", content: Str = "") -> Result[Str, Error] {
  let asset = f"agent-desktop-v{version}-aarch64-apple-darwin.tar.gz"
  let program = desktop_payload(if binary_version != "" { binary_version } else { version }, bad_skill, target, os_name, skill, content)
  let packed = if let given = body { given } else { gzipped(c, members ?? bundle_of(program))? }
  let digest = if listed != "" { listed } else { rig.digest(packed) }
  let document = if metadata != "" { metadata } else { "{\"tag_name\": \"v" + version + "\", \"assets\": [{\"name\": \"" + asset + "\", \"digest\": \"" + algorithm + ":" + digest + "\"}]}" }
  if let given = raw { rig.put(c, f"{DESKTOP}/v{version}", given)? } else { rig.put_text(c, f"{DESKTOP}/v{version}", document)? }
  rig.feed(c, "vercel-labs/agent-desktop", [["v" + version, "2026-01-01T00:00:00Z"], ["v0.0.1", "2026-01-02T00:00:00Z"], ["v99.0.0-rc.1", "2026-01-03T00:00:00Z"]])?
  let url = f"https://github.com/vercel-labs/agent-desktop/releases/download/v{version}/{asset}"
  rig.put(c, url, packed)?
  Ok(url)
}

proc desktop_default(c: xp.Case) -> Result[Unit, Error] {
  let _ = desktop_release(c)?
  Ok()
}

proc desktop_version(c: xp.Case, version: Str) -> Result[Unit, Error] {
  let _ = desktop_release(c, version)?
  Ok()
}

proc agent_desktop_retains_two_releases(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  begin(c)?
  desktop_default(c)?
  let first = step_unchecked(c, ["agent-desktop"], 0)?
  desktop_version(c, "1.3.2")?
  let second = step_unchecked(c, ["agent-desktop"], 0)?
  desktop_version(c, "1.3.3")?
  let third = step_unchecked(c, ["agent-desktop"], 0)?
  xp.same_json("states", rig.states(first)? + rig.states(second)? + rig.states(third)?, ["applied", "applied", "applied"])?
  let releases = regex.compile("^\\.local/share/agent-desktop-native/releases/v[\\d.]+-\\w+\x24")?
  xp.same_int("releases", [name for name in third.home.keys() if releases.matches(name)].len(), 2)?
  xp.expect([name for name in third.home.keys() if releases.matches(name) and "v1.3.1-" in name].len() == 0, "the oldest agent-desktop release was not pruned")
}

proc agent_desktop_installs_repeats_and_upgrades(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  begin(c)?
  let data = f"{c.root}/home/.local/share"
  desktop_default(c)?
  let first = step(c, ["agent-desktop"], 0)?
  desktop_default(c)?
  let second = step(c, ["agent-desktop"], 0)?
  desktop_version(c, "1.3.2")?
  let third = step(c, ["agent-desktop"], 0)?
  desktop_version(c, "1.3.2")?
  let fourth = step(c, ["agent-desktop"], 0)?
  same("applied", rig.states(first)?, ["applied"])?
  let launcher = f"{c.root}/home/.local/bin/agent-desktop"
  xp.same("download", first.stderr[0], "↓ Downloading agent-desktop v1.3.1 (" + DESKTOP_ASSET + ") ...")?
  xp.expect("✓ Installed agent-desktop v1.3.1 with macOS helper" in first.stderr, "the install was not reported")?
  xp.expect("! Warning: grant Accessibility and Screen Recording to the launching app in System Settings: run agent-desktop permissions --guide" in first.stderr, "the permission warning is missing")?
  same("commands", first.commands, ["agent-desktop version", "agent-desktop skills get desktop", "agent-desktop skills get platform"])?
  let packed = gzipped(c, bundle_of(desktop_payload()))?
  let record = "v1.3.1:" + rig.digest(packed)
  let home = first.home
  let release_dir = f"{data}/agent-desktop-native/releases/v1.3.1-" + record.split(":")[1][0..12]
  xp.same("launcher", home.get(".local/bin/agent-desktop")?, f"link {data}/agent-desktop-native/current/bin/agent-desktop")?
  xp.same("current", home.get(".local/share/agent-desktop-native/current")?, f"link {release_dir}")?
  xp.same("record", rig.content_of(home.get(".local/state/dl/agent-desktop")?), record + "\n")?
  xp.same(".local/share", home.get(".local/share")?, "dir 755")?
  xp.same(".local/share/agent-desktop-native", home.get(".local/share/agent-desktop-native")?, "dir 700")?
  xp.same(".local/share/agent-desktop-native/releases", home.get(".local/share/agent-desktop-native/releases")?, "dir 700")?
  let claimed = owned_of(first)?
  for claim in [f"D\t{release_dir}", f"F\t{launcher}", f"F\t{data}/agent-desktop-native/current", f"E\t{data}/agent-desktop-native", f"E\t{data}/agent-desktop-native/releases"] {
    xp.expect(has_line(claimed, claim), f"{claim} is not owned")?
  }
  same("current again", second.stderr, ["· agent-desktop is current (v1.3.1, with macOS helper)"])?
  same("quiet", [line for line in second.stderr if line.starts_with("!")], [])?
  xp.same_json("unchanged", second.home, home)?
  xp.expect("✓ Installed agent-desktop v1.3.2 with macOS helper" in third.stderr, "the upgrade was not reported")?
  let releases = regex.compile("^\\.local/share/agent-desktop-native/releases/v[\\d.]+-\\w+\x24")?
  xp.same_int("releases", [name for name in third.home.keys() if releases.matches(name)].len(), 2)?
  same("upgraded current", fourth.stderr, ["· agent-desktop is current (v1.3.2, with macOS helper)"])
}

enum DdDiscovery { DdUnserved, DdNotJson, DdList, DdNoTag, DdBareTag, DdShortTag, DdNumericTag, DdNoAssets, DdAssetsObject, DdOtherAsset, DdUnnamedFirst,
                   DdScalarFirst, DdNoDigest, DdNullDigest, DdNumericDigest, DdAlgorithm, DdShortDigest, DdUpperDigest, DdNoColon }

proc discovery_names() -> List[DdDiscovery] {
  [.DdUnserved, .DdNotJson, .DdList, .DdNoTag, .DdBareTag, .DdShortTag, .DdNumericTag, .DdNoAssets, .DdAssetsObject, .DdOtherAsset, .DdUnnamedFirst,
   .DdScalarFirst, .DdNoDigest, .DdNullDigest, .DdNumericDigest, .DdAlgorithm, .DdShortDigest, .DdUpperDigest, .DdNoColon]
}

proc serve_discovery(c: xp.Case, fault: DdDiscovery) -> Result[Unit, Error] {
  let digest = "\"sha256:" + SHA_A + "\""
  if fault == .DdUnserved { rig.unserve(c, "https://github.com/vercel-labs/agent-desktop/releases.atom")? }
  if fault == .DdNotJson { let _ = desktop_release(c, raw: bytes.from_text("{broken"))? }
  if fault == .DdList { let _ = desktop_release(c, raw: bytes.from_text("[]"))? }
  if fault == .DdNoTag { let _ = desktop_release(c, metadata: "{\"assets\": []}")? }
  if fault == .DdBareTag { let _ = desktop_release(c, metadata: "{\"tag_name\": \"1.3.1\", \"assets\": []}")? }
  if fault == .DdShortTag { let _ = desktop_release(c, metadata: "{\"tag_name\": \"v1.3\", \"assets\": []}")? }
  if fault == .DdNumericTag { let _ = desktop_release(c, metadata: "{\"tag_name\": 131, \"assets\": []}")? }
  if fault == .DdNoAssets { let _ = desktop_release(c, metadata: "{\"tag_name\": \"v1.3.1\"}")? }
  if fault == .DdAssetsObject { let _ = desktop_release(c, metadata: release_text("{\"name\": \"" + DESKTOP_ASSET + "\"}"))? }
  if fault == .DdOtherAsset { let _ = desktop_release(c, metadata: release_text("[{\"name\": \"other\", \"digest\": " + digest + "}]"))? }
  if fault == .DdUnnamedFirst { let _ = desktop_release(c, metadata: release_text("[{\"digest\": \"x\"}, " + named_asset(digest) + "]"))? }
  if fault == .DdScalarFirst { let _ = desktop_release(c, metadata: release_text("[\"x\", " + named_asset(digest) + "]"))? }
  if fault == .DdNoDigest { let _ = desktop_release(c, metadata: release_text("[{\"name\": \"" + DESKTOP_ASSET + "\"}]"))? }
  if fault == .DdNullDigest { let _ = desktop_release(c, metadata: release_text("[" + named_asset("null") + "]"))? }
  if fault == .DdNumericDigest { let _ = desktop_release(c, metadata: release_text("[" + named_asset("7") + "]"))? }
  if fault == .DdAlgorithm { let _ = desktop_release(c, algorithm: "sha512")? }
  if fault == .DdShortDigest { let _ = desktop_release(c, listed: "abc")? }
  if fault == .DdUpperDigest { let _ = desktop_release(c, listed: SHA_UPPER)? }
  if fault == .DdNoColon { let _ = desktop_release(c, metadata: release_text("[" + named_asset("\"" + SHA_A + "\"") + "]"))? }
  Ok()
}

proc agent_desktop_release_discovery_refusals(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let warning = f"! Warning: keeping installed agent-desktop ({REASON}; will retry next run)"
  var number = 0
  for fault in discovery_names() {
    number += 1
    let label = f"discovery {number}"
    begin(c)?
    serve_discovery(c, fault)?
    let refused = step(c, ["agent-desktop"], 1)?
    rig.expect_failure(refused, [REASON])?
    xp.expect(".local/share/agent-desktop-native" not in refused.home, f"{label}: a release was installed")?
    begin(c)?
    desktop_default(c)?
    let first = step(c, ["agent-desktop"], 0)?
    serve_discovery(c, fault)?
    let kept = step(c, ["agent-desktop"], 0)?
    xp.expect(has_line(kept.stderr, warning), f"{label}: the keeping warning is missing")?
    xp.same(label, kept.home.get(".local/bin/agent-desktop")?, first.home.get(".local/bin/agent-desktop")?)?
  }
  for version in ["1.3.0", "0.9.9", "1.2.9"] {
    begin(c)?
    desktop_version(c, version)?
    let refused = step(c, ["agent-desktop"], 1)?
    rig.expect_failure(refused, [f"latest release v{version} is older than the required v1.3.1"])?
  }
  begin(c)?
  desktop_version(c, "1.10.0")?
  let newer = step(c, ["agent-desktop"], 0)?
  desktop_version(c, "2.0")?
  let then = step(c, ["agent-desktop"], 0)?
  same("newer", rig.states(newer)?, ["applied"])?
  xp.expect(has_line(then.stderr, warning), "the keeping warning is missing")
}

enum DdBundle { DdDownload, DdChecksum, DdNotArchive, DdNoHelper, DdExtraMember, DdDottedNames, DdSymlinkedHelper, DdHardlinkedHelper, DdVersion, DdSystem, DdTarget,
                DdBrokenSkill, DdWrongSkill, DdUnnamedSkill, DdSilentCli }
type DdRefusal = {name: Str, fault: DdBundle, fragment: Str}

proc serve_bundle(c: xp.Case, fault: DdBundle) -> Result[Unit, Error] {
  let program = desktop_payload()
  if fault == .DdDownload {
    let url = desktop_release(c)?
    let extra: Map[Any] = {}
    rig.put(c, url, gzipped(c, [])?, extra.set("status_unranged", 500))?
  }
  if fault == .DdChecksum { let _ = desktop_release(c, listed: SHA_ONES)? }
  if fault == .DdNotArchive { let _ = desktop_release(c, body: bytes.from_text("plain"))? }
  if fault == .DdNoHelper { let _ = desktop_release(c, members: [rig.text_file("agent-desktop", program, 0o644)])? }
  if fault == .DdExtraMember { let _ = desktop_release(c, members: bundle_of(program, HELPER_BODY) + [rig.text_file("other", "x", 0o644)])? }
  if fault == .DdDottedNames {
    let _ = desktop_release(c, members: [rig.text_file("./agent-desktop", program, 0o644), rig.text_file("./agent-desktop-macos-helper", PLAIN_HELPER, 0o644)])?
  }
  if fault == .DdSymlinkedHelper { let _ = desktop_release(c, members: [rig.text_file("agent-desktop", program, 0o644), rig.sym("agent-desktop-macos-helper", "agent-desktop", 0o644)])? }
  if fault == .DdHardlinkedHelper { let _ = desktop_release(c, members: [rig.text_file("agent-desktop", program, 0o644), rig.hard("agent-desktop-macos-helper", "agent-desktop", 0o644)])? }
  if fault == .DdVersion { let _ = desktop_release(c, binary_version: "1.3.0")? }
  if fault == .DdSystem { let _ = desktop_release(c, os_name: "linux")? }
  if fault == .DdTarget { let _ = desktop_release(c, target: "x86_64")? }
  if fault == .DdBrokenSkill { let _ = desktop_release(c, bad_skill: true)? }
  if fault == .DdWrongSkill { let _ = desktop_release(c, skill: "other")? }
  if fault == .DdUnnamedSkill { let _ = desktop_release(c, content: "no name here")? }
  if fault == .DdSilentCli { let _ = desktop_release(c, members: bundle_of(PLAIN_HELPER, PLAIN_HELPER))? }
  Ok()
}

proc agent_desktop_archive_and_bundle_refusals(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let contents = DESKTOP_ASSET + " must contain the CLI and a regular macOS helper"
  let reported = DESKTOP_ASSET + " does not report version 1.3.1 for macos/aarch64"
  let skill = "v1.3.1 does not load its built-in desktop skill"
  let rows = [
    DdRefusal(name: "download", fault: .DdDownload, fragment: DESKTOP_ASSET + " download failed"),
    DdRefusal(name: "checksum", fault: .DdChecksum, fragment: DESKTOP_ASSET + " checksum mismatch"),
    DdRefusal(name: "not an archive", fault: .DdNotArchive, fragment: contents),
    DdRefusal(name: "no helper", fault: .DdNoHelper, fragment: contents),
    DdRefusal(name: "extra member", fault: .DdExtraMember, fragment: contents),
    DdRefusal(name: "dotted names", fault: .DdDottedNames, fragment: contents),
    DdRefusal(name: "symlinked helper", fault: .DdSymlinkedHelper, fragment: contents),
    DdRefusal(name: "hardlinked helper", fault: .DdHardlinkedHelper, fragment: contents),
    DdRefusal(name: "version", fault: .DdVersion, fragment: reported),
    DdRefusal(name: "system", fault: .DdSystem, fragment: reported),
    DdRefusal(name: "target", fault: .DdTarget, fragment: reported),
    DdRefusal(name: "broken skill", fault: .DdBrokenSkill, fragment: skill),
    DdRefusal(name: "wrong skill", fault: .DdWrongSkill, fragment: skill),
    DdRefusal(name: "unnamed skill", fault: .DdUnnamedSkill, fragment: skill),
    DdRefusal(name: "silent cli", fault: .DdSilentCli, fragment: reported),
  ]
  for row in rows {
    begin(c)?
    serve_bundle(c, row.fault)?
    let seen = step(c, ["agent-desktop"], 1)?
    rig.expect_failure(seen, [row.fragment])?
    xp.expect(".local/bin/agent-desktop" not in seen.home, f"{row.name}: the launcher was installed")?
    xp.expect(".local/share/agent-desktop-native" not in seen.home, f"{row.name}: a release was installed")?
    xp.expect([name for name in seen.home.keys() if "/." in name and "agent-desktop" in name].len() == 0, f"{row.name}: a staged file was left behind")?
  }
  Ok()
}

enum DdLayout { LayForeign, LayNoRecord, LayElsewhere, LayStateLink, LayStateDirectory, LayRootFile, LayRootNoRecord, LayRootLink, LayCurrentDirectory, LayReleasesFile,
                LayReleasesLink, LayOpenParent }
type DdExisting = {name: Str, layout: DdLayout, fragment: Str}

proc seeded(c: xp.Case, record: Bool) -> Result[Unit, Error] {
  desktop_default(c)?
  rig.mkdir(c, ".local/bin")?
  rig.mkdir(c, ".local/state/dl")?
  if record { rig.write(c, ".local/state/dl/agent-desktop", "v1.0.0:" + SHA_B + "\n", 0o644)? }
  Ok()
}

proc prepare_layout(c: xp.Case, layout: DdLayout) -> Result[Unit, Error] {
  let data = rig.home(c, ".local/share/agent-desktop-native")
  let launcher = ".local/bin/agent-desktop"
  let state = ".local/state/dl/agent-desktop"
  let elsewhere = f"{c.root}/elsewhere"
  let seeded_record = layout == .LayElsewhere or layout == .LayRootLink or layout == .LayCurrentDirectory or layout == .LayReleasesFile or layout == .LayReleasesLink or layout == .LayOpenParent
  seeded(c, seeded_record)?
  if layout == .LayForeign { rig.write(c, launcher, "user's tool", 0o644)? }
  if layout == .LayNoRecord { rig.link(c, launcher, f"{data}/current/bin/agent-desktop")? }
  if layout == .LayElsewhere { rig.link(c, launcher, elsewhere)? }
  if layout == .LayStateLink { rig.link(c, state, elsewhere)? }
  if layout == .LayStateDirectory { rig.mkdir(c, state)? }
  if layout == .LayRootFile { rig.write(c, ".local/share/agent-desktop-native", "x", 0o644)? }
  if layout == .LayRootNoRecord { rig.mkdir(c, ".local/share/agent-desktop-native")? }
  if layout == .LayRootLink { rig.link(c, ".local/share/agent-desktop-native", c.root.display())? }
  if layout == .LayCurrentDirectory { rig.mkdir(c, ".local/share/agent-desktop-native/current")? }
  if layout == .LayReleasesFile { rig.write(c, ".local/share/agent-desktop-native/releases", "x", 0o644)? }
  if layout == .LayReleasesLink { rig.link(c, ".local/share/agent-desktop-native/releases", c.root.display())? }
  if layout == .LayOpenParent {
    rig.mkdir(c, ".local/share")?
    rig.change_mode(c, "775", rig.home(c, ".local/share"))?
  }
  Ok()
}

type DdPlatform = {linux: Bool, version: Str, fragment: Str}

proc desktop_platform(c: xp.Case, row: DdPlatform) -> Result[Unit, Error] {
  if row.linux { rig.use_platform(c, .Linux)? } else { rig.use_platform(c, .Darwin)? }
  rig.setenv(c, "SYNC_TEST_MAC_VERSION", row.version)?
  desktop_default(c)
}

proc agent_desktop_existing_installs_and_platforms(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let data = f"{c.root}/home/.local/share/agent-desktop-native"
  let launcher = f"{c.root}/home/.local/bin/agent-desktop"
  let state = f"{c.root}/home/.local/state/dl/agent-desktop"
  let outside = f"{launcher} already exists outside dl management"
  let rows = [
    DdExisting(name: "foreign launcher", layout: .LayForeign, fragment: outside),
    DdExisting(name: "launcher without record", layout: .LayNoRecord, fragment: outside),
    DdExisting(name: "launcher elsewhere", layout: .LayElsewhere, fragment: outside),
    DdExisting(name: "state symlink", layout: .LayStateLink, fragment: f"{state} is not a regular install record"),
    DdExisting(name: "state directory", layout: .LayStateDirectory, fragment: f"{state} is not a regular install record"),
    DdExisting(name: "root file", layout: .LayRootFile, fragment: f"{data} already exists outside dl management"),
    DdExisting(name: "root without record", layout: .LayRootNoRecord, fragment: f"{data} already exists outside dl management"),
    DdExisting(name: "root symlink", layout: .LayRootLink, fragment: f"{data} already exists outside dl management"),
    DdExisting(name: "current directory", layout: .LayCurrentDirectory, fragment: f"{data}/current is not a managed link"),
    DdExisting(name: "releases file", layout: .LayReleasesFile, fragment: f"{data}/releases is not a directory"),
    DdExisting(name: "releases symlink", layout: .LayReleasesLink, fragment: f"{data}/releases is not a directory"),
    DdExisting(name: "group-writable parent", layout: .LayOpenParent,
               fragment: f"{c.root}/home/.local/share must be root/user-owned and not group/world-writable (except sticky directories)"),
  ]
  for row in rows {
    begin(c)?
    prepare_layout(c, row.layout)?
    let seen = step(c, ["agent-desktop"], 1)?
    rig.expect_failure(seen, [row.fragment])?
    same(row.name, seen.commands, [])?
  }
  let packed = gzipped(c, bundle_of(desktop_payload()))?
  begin(c)?
  seeded(c, true)?
  rig.mkdir(c, f".local/share/agent-desktop-native/releases/v1.3.1-" + rig.digest(packed)[0..12])?
  let occupied = step(c, ["agent-desktop"], 1)?
  rig.expect_failure(occupied, ["already exists but is not a complete current install; move it aside and rerun 'sh sync tools agent-desktop'"])?
  same("occupied", occupied.commands, [])?
  let refusals = [
    DdPlatform(linux: true, version: "", fragment: "desktop installation supports macOS 27+ arm64, not linux/x86_64"),
    DdPlatform(linux: false, version: "26.9", fragment: "macOS 27 or newer is required"),
    DdPlatform(linux: false, version: "", fragment: "macOS 27 or newer is required"),
    DdPlatform(linux: false, version: "14.0", fragment: "macOS 27 or newer is required"),
  ]
  for row in refusals {
    begin(c)?
    desktop_platform(c, row)?
    let seen = step(c, ["agent-desktop"], 1)?
    rig.expect_failure(seen, [row.fragment])?
    same("platform", seen.commands, [])?
  }
  for version in ["27", "27.0", "28.1", "100.0.1"] {
    begin(c)?
    desktop_platform(c, DdPlatform(linux: false, version: version, fragment: ""))?
    let seen = step(c, ["agent-desktop"], 0)?
    same(version, rig.states(seen)?, ["applied"])?
  }
  Ok()
}

enum DdDamage { DmGroupWritableHelper, DmReadOnlyHelper, DmUnexecutableHelper, DmHardlinkedHelper, DmSymlinkedHelper, DmUnexecutableCli, DmOpenDirectory, DmMissingHelper }

proc damages() -> List[DdDamage] {
  [.DmGroupWritableHelper, .DmReadOnlyHelper, .DmUnexecutableHelper, .DmHardlinkedHelper, .DmSymlinkedHelper, .DmUnexecutableCli, .DmOpenDirectory, .DmMissingHelper]
}

proc first_release(c: xp.Case) -> Result[Path, Error] {
  let names = [entry.path.display() for entry in fs.children(rig.home(c, ".local/share/agent-desktop-native/releases"))?] |> sort() |> collect()
  Ok(Path(names[0]))
}

proc damage_bundle(c: xp.Case, damage: DdDamage) -> Result[Unit, Error] {
  let release = first_release(c)?
  let helper = fp"{release}/bin/agent-desktop-macos-helper"
  if damage == .DmGroupWritableHelper { rig.change_mode(c, "775", helper)? }
  if damage == .DmReadOnlyHelper { rig.change_mode(c, "444", helper)? }
  if damage == .DmUnexecutableHelper { rig.change_mode(c, "644", helper)? }
  if damage == .DmHardlinkedHelper { helper.hardlink(at: rig.home(c, "hard"))? }
  if damage == .DmSymlinkedHelper {
    let moved = fp"{release}/bin/other"
    helper.rename(to: moved, overwrite: false)?
    helper.symlink(to: moved)?
  }
  if damage == .DmUnexecutableCli { rig.change_mode(c, "644", fp"{release}/bin/agent-desktop")? }
  if damage == .DmOpenDirectory { rig.change_mode(c, "775", rig.home(c, ".local/share/agent-desktop-native/releases"))? }
  if damage == .DmMissingHelper { helper.remove()? }
  Ok()
}

proc agent_desktop_untrustworthy_bundles_are_reported(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  var number = 0
  for damage in damages() {
    number += 1
    let label = f"damage {number}"
    begin(c)?
    desktop_default(c)?
    let _ = step(c, ["agent-desktop"], 0)?
    damage_bundle(c, damage)?
    rig.unserve(c, f"{DESKTOP}/v1.3.1")?
    let kept = step(c, ["agent-desktop"], 1)?
    begin(c)?
    desktop_default(c)?
    let _ = step(c, ["agent-desktop"], 0)?
    damage_bundle(c, damage)?
    let retried = step(c, ["agent-desktop"], 1)?
    same(label, rig.states(retried)?, ["failed"])?
    xp.has(label, rig.details(retried)?[0] + "\n" + retried.stderr.join(separator: "\n"), "is not a complete current install")?
    same(label, rig.states(kept)?, ["failed"])?
    xp.expect(rig.details(kept)?[0] != "installed", f"{label}: the damaged bundle was reported as installed")?
  }
  Ok()
}

proc agent_desktop_activation_failure_restores_everything(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  begin(c)?
  let bin_dir = rig.home(c, ".local/bin")
  desktop_default(c)?
  bin_dir.mkdir(parents: true)?
  rig.change_mode(c, "555", bin_dir)?
  defer { let _ = rig.change_mode(c, "755", bin_dir) }
  let seen = step(c, ["agent-desktop"], 1)?
  rig.expect_failure(seen, ["install agent-desktop skipped: activation failed; previous install restored: [Errno 13] Permission denied: "])?
  xp.expect(".local/share/agent-desktop-native" not in seen.home, "a release was left behind")?
  xp.expect(".local/bin/agent-desktop" not in seen.home, "the launcher was left behind")?
  xp.expect(!xp.has_entry(rig.home(c, ".local/share/agent-desktop-native")), "the release directory exists")
}

proc the_pinned_mirror_digests_match(c: xp.Case) -> Result[Unit, Error] {
  let source = fp"{xp.source()?}/{SOURCE_FILE}".read_text()?
  var pinned: Map[Any] = {}
  for name in ["antigravity-install", "muse-install"] {
    let constant = if name == "antigravity-install" { "ANTIGRAVITY_SCRIPT" } else { "MUSE_SCRIPT" }
    let found = regex.compile("const " + constant + " = \"([0-9a-f]{64})\"")?.captures(source)
    xp.expect(found.len() > 1, f"{name}: no pinned digest")?
    pinned = pinned.set(name, found[1])
  }
  xp.check(c.fixture, pinned)
}

const RECORDED = [
  "test_antigravity_installs_keeps_and_refuses_like_python",
  "test_antigravity_refusals_match_python",
  "test_a_missing_bash_fails_like_python",
  "test_muse_installs_keeps_and_replaces_a_legacy_binary_like_python",
  "test_muse_without_the_file_tool_keeps_a_recorded_launcher_with_a_warning",
  "test_muse_refusals_match_python",
  "test_muse_claims_payload_and_sidecars_for_uninstall",
  "test_fx_installs_repeats_and_merges_its_settings_like_python",
  "test_fx_folder_keeps_the_set_group_id_bit_its_home_passes_down_like_python",
  "test_fx_settings_edge_cases_match_python",
  "test_fx_settings_failures_match_python",
  "test_fx_binary_refusals_and_kept_installs_match_python",
  "test_fx_ownership_and_signing_failures_match_python",
  "test_ghostty_custom_installs_repeats_and_replaces_like_python",
  "test_ghostty_custom_refusals_match_python",
  "test_ghostty_custom_unmanaged_application_and_launcher_match_python",
  "test_ghostty_custom_platform_refusal_and_redirected_skip",
  "test_agent_desktop_installs_repeats_and_upgrades_like_python",
  "test_agent_desktop_release_discovery_refusals_match_python",
  "test_agent_desktop_archive_and_bundle_refusals_match_python",
  "test_agent_desktop_existing_installs_and_platforms_match_python",
  "test_agent_desktop_untrustworthy_bundles_are_reported_like_python",
  "test_agent_desktop_activation_failure_restores_everything_like_python",
  "test_the_pinned_mirror_digests_match_python",
]

const LINUX_ONLY = "test_fx_folder_keeps_the_set_group_id_bit_its_home_passes_down_like_python"

proc antigravity_musl_refusals(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Linux)?
  let host = fp"{c.root}/host-root"
  fp"{host}/etc".mkdir(parents: true)?
  fp"{host}/etc/alpine-release".write("3.24.0\n")?
  rig.setenv(c, "SYNC_HOST_ROOT", host.display())?
  let endpoint = "https://antigravity-cli-auto-updater-974169037036.us-central1.run.app/manifests/linux_amd64_musl.json"
  let url = "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.1-5833254750781440/linux-x64-musl/cli_linux_x64_musl.tar.gz"
  let packed = gzipped(c, [rig.text_file("antigravity", "#!/bin/sh\nexit 0\n")])?
  begin(c)?
  let unavailable = step_unchecked(c, ["agy"], 1)?
  rig.expect_failure(unavailable, ["official musl manifest is unavailable"])?
  begin(c)?
  rig.put_text(c, endpoint, json.encode({url: url.replace("-musl", with: ""), sha512: packed.sha512().hex()})?)?
  let wrong = step_unchecked(c, ["agy"], 1)?
  rig.expect_failure(wrong, ["manifest does not identify an official musl archive"])?
  begin(c)?
  rig.put_text(c, endpoint, json.encode({url: url, sha512: bytes.from_text("different").sha512().hex()})?)?
  rig.put(c, url, packed)?
  let corrupt = step_unchecked(c, ["agy"], 1)?
  rig.expect_failure(corrupt, ["musl archive checksum mismatch"])?
  begin(c)?
  rig.put_text(c, endpoint, json.encode({url: url, sha512: packed.sha512().hex()})?)?
  rig.put(c, url, packed)?
  let script = step_unchecked(c, ["agy"], 1)?
  rig.expect_failure(script, ["musl CLI is not ELF"])?
  xp.expect(".local/bin/agy" not in script.home, "a rejected musl payload was installed")
}

const UNRECORDED = [
  "test_app_bundles_install_from_tar_xz_archives",
  "test_app_bundle_pin_requires_the_app_archive_asset",
  "test_app_bundle_installs_through_symlinked_tmpdir",
  "test_antigravity_musl_refusals",
  "test_agent_desktop_retains_two_releases",
  "test_pins_ignore_newer_releases",
  "test_a_newer_release_without_this_platform_is_skipped_and_a_pin_stays_strict",
]

proc recorded_cases() -> Result[List[Str], Error] {
  let on_linux = system.uname()?.sysname == "Linux"
  Ok([OWNER + name for name in RECORDED if on_linux or name != LINUX_ONLY])
}

proc pin_tool(c: xp.Case, tool: Str, repository: Str, tag: Str, asset: Str, sha256: Str) -> Result[Unit, Error] {
  let location = fp"{c.root}/build.pin.json"
  var document: Map[Any] = {schema: 1, tools: {}}
  if xp.has_file(location) { document = json.read(location)?.require(Map[Any])? }
  var tools = document.get("tools")?.require(Map[Any])?
  var assets: Map[Any] = {}
  assets = assets.set("aarch64-apple-darwin", {name: asset, sha256: sha256})
  tools = tools.set(tool, {repository: repository, tag: tag, assets: assets})
  json.write(location, document.set("tools", tools))?
  Ok()
}

proc pins_ignore_newer_releases(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  begin(c)?
  let fx_asset = fx_release(c, "release-1")?
  let fx_packed = fx_pack(c, "release-1")?
  pin_tool(c, "fx", "laputa-systems/fx", "release-1", fx_asset, rig.digest(fx_packed))?
  let _ = fx_release(c, "release-2")?
  let fx_seen = step_unchecked(c, ["fx"], 0)?
  xp.expect(rig.content_of(fx_seen.home.get(".local/state/dl/fx")?).starts_with("release-1:"), "a newer fx release was installed over the pin")?

  begin(c)?
  ghostty_setup(c)?
  ghostty_release(c, "release-1")?
  let ghostty_image = bytes.from_text(f"bundle={BUNDLE_ID}\nexec=yes\npayload=v1\n")
  pin_tool(c, "ghostty-custom", "joshuarli/ghostty", "release-1", GHOSTTY_ASSET, rig.digest(ghostty_image))?
  ghostty_release(c, "release-2", payload: "v2")?
  let _ = step_unchecked(c, ["ghostty"], 0)?
  xp.expect(fp"{c.root}/home/Applications/Ghostty Custom.app/Contents/Resources/payload".read_text()?.starts_with("v1"), "a newer ghostty-custom release was installed over the pin")?

  begin(c)?
  let _ = desktop_release(c)?
  let desktop_packed = gzipped(c, bundle_of(desktop_payload("1.3.1", false, "aarch64", "macos", "", "")))?
  let desktop_digest = rig.digest(desktop_packed)
  pin_tool(c, "agent-desktop", "vercel-labs/agent-desktop", "v1.3.1", DESKTOP_ASSET, desktop_digest)?
  rig.put_text(c, "https://api.github.com/repos/vercel-labs/agent-desktop/releases/tags/v1.3.1", release_text("[" + named_asset("\"sha256:" + desktop_digest + "\"") + "]"))?
  desktop_version(c, "1.3.2")?
  let desktop_seen = step_unchecked(c, ["agent-desktop"], 0)?
  xp.expect("Downloading agent-desktop v1.3.1" in desktop_seen.stderr.join(separator: "\n"), "a newer agent-desktop release was installed over the pin")?
  Ok()
}

# The newest fx release is still waiting for this platform's archive, so an unpinned sync takes the older complete release; a pin to a release without the asset stays refused and names what that release lists.
proc a_newer_release_without_this_platform_is_skipped_and_a_pin_stays_strict(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  begin(c)?
  let asset = fx_release(c, "release-1")?
  let packed = fx_pack(c, "release-1")?
  let _ = fx_release(c, "release-2")?
  rig.feed(c, "laputa-systems/fx", [["release-2", "2026-01-03T00:00:00Z"], ["release-1", "2026-01-02T00:00:00Z"]])?
  rig.unserve(c, f"{FX_BASE}/release-2/{asset}")?
  rig.sums(c, f"{FX_BASE}/release-2", listed("fx-0.0.21-x86_64-unknown-linux-musl.tar.xz", ZEROS))?
  rig.put(c, f"{FX_BASE}/release-1/{asset}", packed, {etag: "\"one\""})?
  let fell_back = step_unchecked(c, ["fx"], 0)?
  xp.has("skip line", fell_back.stderr.join(separator: "\n"), f"! fx: newest release release-2 has no {asset} for darwin/aarch64 (not in its SHA256SUMS); using release-1")?
  xp.expect(rig.content_of(fell_back.home.get(".local/state/dl/fx")?).starts_with("release-1:"), "the incomplete newest release was not skipped")?

  begin(c)?
  let _ = fx_release(c, "release-1")?
  let _ = fx_release(c, "release-2")?
  rig.feed(c, "laputa-systems/fx", [["release-2", "2026-01-03T00:00:00Z"], ["release-1", "2026-01-02T00:00:00Z"]])?
  rig.unserve(c, f"{FX_BASE}/release-1/{asset}")?
  rig.sums(c, f"{FX_BASE}/release-1", listed("other.tar.xz", ZEROS))?
  pin_tool(c, "fx", "laputa-systems/fx", "release-1", asset, rig.digest(packed))?
  let pinned = step_unchecked(c, ["fx"], 1)?
  xp.has("pin", pinned.stderr.join(separator: "\n"), f"{asset} download failed; pinned release release-1: its SHA256SUMS lists other.tar.xz")?
  xp.expect(".local/bin/fx" not in pinned.home, "a release other than the pinned one was installed")
}

proc app_bundle_release(c: xp.Case, tool: Str, repository: Str, bundle: Str, binary: Str, asset: Str, tag: Str, etag: Str,
                        bundle_id: Str, body: Str, extra: List[rig.Member] = []) -> Result[Unit, Error] {
  rig.feed(c, repository, [[tag, "2026-01-02T00:00:00Z"]])?
  let base = f"https://github.com/{repository}/releases/download/{tag}"
  let packed = rig.packed(c, [
    rig.dir(f"{bundle}/Contents"),
    rig.dir(f"{bundle}/Contents/MacOS"),
    rig.dir(f"{bundle}/Contents/Resources"),
    rig.text_file(f"{bundle}/Contents/MacOS/{binary}", f"#!/bin/sh\necho {binary} {body}\n", 0o755),
    rig.text_file(f"{bundle}/Contents/Info.plist", f"<key>CFBundleIdentifier</key><string>{bundle_id}</string>", 0o644),
  ] + extra)?
  rig.put(c, f"{base}/{asset}", packed, {etag: etag})?
  rig.sums(c, base, listed(asset, rig.digest(packed)))?
  Ok(())
}

proc app_bundle_setup(c: xp.Case) -> Result[Unit, Error> {
  rig.script(c, "bin/plutil", "#!/bin/sh\nprintf 'plutil %s\\n' \"\x242\" >> '" + commands_log(c).display() + "'\n[ ! -f '" + flags_dir(c).display() + "/plutil-fails' ] || exit 1\nsed -n 's:.*<string>\\([^<]*\\)</string>.*:\\1:p' \"\x246\" | head -n 1\n")?
  rig.script(c, "bin/xattr", "#!/bin/sh\nprintf 'xattr %s\\n' \"\x24*\" >> '" + commands_log(c).display() + "'\nprintf 'xattr: No such xattr: com.apple.quarantine\\n' >&2\nexit 1\n")?
  Ok(())
}

proc app_bundle_installs_repeats_upgrades_and_refuses(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  app_bundle_setup(c)?
  rig.setenv(c, "SYNC_APPLICATIONS_DIR", f"{c.root}/home/Applications")?
  begin(c)?
  let apps = f"{c.root}/home/Applications"
  app_bundle_release(c, "view", "joshuarli/view", "View.app", "view", "View.app.tar.xz", "release-1", "\"one\"", "com.view", "v1")?
  let first = step_unchecked(c, ["view"], 0)?
  app_bundle_release(c, "view", "joshuarli/view", "View.app", "view", "View.app.tar.xz", "release-1", "\"one\"", "com.view", "v1")?
  let repeat = step_unchecked(c, ["view"], 0)?
  app_bundle_release(c, "xtty", "laputa-systems/xtty", "XTTY.app", "xtty", "XTTY-aarch64-apple-darwin.tar.xz", "release-1", "\"one\"", "com.laputa-systems.xtty", "v1")?
  let xtty_first = step_unchecked(c, ["xtty"], 0)?
  app_bundle_release(c, "view", "joshuarli/view", "View.app", "view", "View.app.tar.xz", "release-2", "\"two\"", "com.view", "v2")?
  rig.feed(c, "joshuarli/view", [["release-2", "2026-01-03T00:00:00Z"], ["release-1", "2026-01-02T00:00:00Z"]])?
  let upgraded = step_unchecked(c, ["view"], 0)?
  same("states", rig.states(first)?, ["applied"])?
  xp.same("launcher", first.home.get(".local/bin/view")?, f"link {apps}/View.app/Contents/MacOS/view")?
  xp.same("record", rig.content_of(first.home.get(".local/state/dl/view")?), "\"one\"\n")?
  xp.expect([each for each in first.commands if each.starts_with("xattr -dr com.apple.quarantine")].len() == 1, "the staged bundle was not de-quarantined")?
  same("repeat", repeat.stderr, ["· view is current (release-1)"])?
  xp.same_json("repeat home", repeat.home, first.home)?
  same("xtty states", rig.states(xtty_first)?, ["applied"])?
  xp.same("xtty launcher", xtty_first.home.get(".local/bin/xtty")?, f"link {apps}/XTTY.app/Contents/MacOS/xtty")?
  xp.has("upgraded payload", upgraded.home.get("Applications/View.app/Contents/MacOS/view")?, "v2")?
  # A corrupt archive is rejected before anything lands.
  begin(c)?
  let bad = rig.packed(c, [rig.text_file("View.app/Contents/Info.plist", "<key>CFBundleIdentifier</key><string>com.view</string>", 0o644)])?
  rig.put(c, "https://github.com/joshuarli/view/releases/download/release-1/View.app.tar.xz", bad, {etag: "\"bad\""})?
  rig.feed(c, "joshuarli/view", [["release-1", "2026-01-02T00:00:00Z"]])?
  rig.sums(c, "https://github.com/joshuarli/view/releases/download/release-1", listed("View.app.tar.xz", rig.digest(bad)))?
  let refused = step_unchecked(c, ["view"], 1)?
  rig.expect_failure(refused, ["release archive is invalid"])?
  xp.expect("Applications/View.app" not in refused.home, "a bundle without an executable was installed")
  # A wrong bundle id is rejected.
  begin(c)?
  app_bundle_release(c, "view", "joshuarli/view", "View.app", "view", "View.app.tar.xz", "release-1", "\"one\"", "com.example.other", "v1")?
  let wrong = step_unchecked(c, ["view"], 1)?
  rig.expect_failure(wrong, ["bundle id com.example.other does not match com.view"])?
  xp.expect("Applications/View.app" not in wrong.home, "a bundle with the wrong id was installed")
  # An unmanaged bundle is refused untouched.
  begin(c)?
  app_bundle_release(c, "view", "joshuarli/view", "View.app", "view", "View.app.tar.xz", "release-1", "\"one\"", "com.view", "v1")?
  fp"{apps}/View.app/Contents".mkdir(parents: true)?
  let unmanaged = step_unchecked(c, ["view"], 1)?
  rig.expect_failure(unmanaged, [f"existing {apps}/View.app is not managed by dl"])?
  same("unmanaged commands", unmanaged.commands, [])
  Ok(())
}

# The app archive asset is the only form the installer accepts: a pin stays on its bundled release
# when a newer release ships the bare executable, and a release without View.app.tar.xz is named.
proc app_bundle_pin_requires_the_app_archive_asset(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  app_bundle_setup(c)?
  rig.setenv(c, "SYNC_APPLICATIONS_DIR", f"{c.root}/home/Applications")?
  let apps = f"{c.root}/home/Applications"
  let downloads = "https://github.com/joshuarli/view/releases/download"
  let bundled = rig.packed(c, [
    rig.dir("View.app/Contents"),
    rig.dir("View.app/Contents/MacOS"),
    rig.text_file("View.app/Contents/MacOS/view", "#!/bin/sh\necho view v1\n", 0o755),
    rig.text_file("View.app/Contents/Info.plist", "<key>CFBundleIdentifier</key><string>com.view</string>", 0o644),
  ])?
  let bare = rig.packed(c, [rig.text_file("view-aarch64-apple-darwin", "#!/bin/sh\necho view\n", 0o755)])?
  begin(c)?
  rig.put(c, f"{downloads}/release-1/View.app.tar.xz", bundled, {etag: "\"one\""})?
  rig.sums(c, f"{downloads}/release-1", listed("View.app.tar.xz", rig.digest(bundled)))?
  rig.put(c, f"{downloads}/release-2/view-aarch64-apple-darwin.tar.xz", bare, {etag: "\"two\""})?
  rig.sums(c, f"{downloads}/release-2", listed("view-aarch64-apple-darwin.tar.xz", rig.digest(bare)))?
  rig.feed(c, "joshuarli/view", [["release-2", "2026-01-03T00:00:00Z"], ["release-1", "2026-01-02T00:00:00Z"]])?
  pin_tool(c, "view", "joshuarli/view", "release-1", "View.app.tar.xz", rig.digest(bundled))?
  let pinned = step_unchecked(c, ["view"], 0)?
  xp.same("pinned launcher", pinned.home.get(".local/bin/view")?, f"link {apps}/View.app/Contents/MacOS/view")?
  xp.same("pinned record", rig.content_of(pinned.home.get(".local/state/dl/view")?), "\"one\"\n")?
  begin(c)?
  pin_tool(c, "view", "joshuarli/view", "release-2", "view-aarch64-apple-darwin.tar.xz", rig.digest(bare))?
  let wrong = step_unchecked(c, ["view"], 1)?
  rig.expect_failure(wrong, ["pinned view release release-2 lists view-aarch64-apple-darwin.tar.xz, not View.app.tar.xz"])?
  xp.expect("Applications/View.app" not in wrong.home, "a pin naming the bare executable installed an application")
  begin(c)?
  pin_tool(c, "view", "joshuarli/view", "release-2", "View.app.tar.xz", rig.digest(bundled))?
  rig.sums(c, f"{downloads}/release-2", listed("view-aarch64-apple-darwin.tar.xz", rig.digest(bare)))?
  rig.feed(c, "joshuarli/view", [["release-2", "2026-01-03T00:00:00Z"]])?
  let unlisted = step_unchecked(c, ["view"], 1)?
  rig.expect_failure(unlisted, ["View.app.tar.xz is not available in release-2; pinned release release-2: its SHA256SUMS lists view-aarch64-apple-darwin.tar.xz"])?
  Ok(())
}

# A symlinked TMPDIR (macOS sets /tmp -> private/tmp) must still install: the
# sync launcher resolves TMPDIR before exec'ing XSH, whose tempdir identity
# check rejects a parent reached through a symlink.
proc app_bundle_installs_through_symlinked_tmpdir(c: xp.Case) -> Result[Unit, Error> {
  start(c)?
  app_bundle_setup(c)?
  rig.setenv(c, "SYNC_APPLICATIONS_DIR", f"{c.root}/home/Applications")?
  fp"{c.root}/real-tmp".mkdir(parents: true)?
  fp"{c.root}/tmp-link".symlink(to: fp"{c.root}/real-tmp")?
  rig.setenv(c, "TMPDIR", f"{c.root}/tmp-link")?
  begin(c)?
  app_bundle_release(c, "view", "joshuarli/view", "View.app", "view", "View.app.tar.xz", "release-1", "\"one\"", "com.view", "v1")?
  let installed = step_unchecked(c, ["view"], 0)?
  same("states", rig.states(installed)?, ["applied"])?
  xp.same("launcher", installed.home.get(".local/bin/view")?, f"link {c.root}/home/Applications/View.app/Contents/MacOS/view")?
  Ok(())
}
proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name[OWNER.byte_len()..c.name.byte_len()] {
    "test_antigravity_musl_refusals" => antigravity_musl_refusals(c)
    "test_antigravity_installs_keeps_and_refuses_like_python" => antigravity_installs_keeps_and_refuses(c)
    "test_antigravity_refusals_match_python" => antigravity_refusals(c)
    "test_a_missing_bash_fails_like_python" => a_missing_bash_fails(c)
    "test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    "test_muse_installs_keeps_and_replaces_a_legacy_binary_like_python" => muse_installs_keeps_and_replaces_a_legacy_binary(c)
    "test_muse_without_the_file_tool_keeps_a_recorded_launcher_with_a_warning" => muse_without_the_file_tool_keeps_a_recorded_launcher_with_a_warning(c)
    "test_muse_refusals_match_python" => muse_refusals(c)
    "test_muse_claims_payload_and_sidecars_for_uninstall" => muse_claims_payload_and_sidecars_for_uninstall(c)
    "test_fx_installs_repeats_and_merges_its_settings_like_python" => fx_installs_and_merges(c)
    "test_fx_folder_keeps_the_set_group_id_bit_its_home_passes_down_like_python" => fx_folder_keeps_the_set_group_id_bit(c)
    "test_fx_settings_edge_cases_match_python" => fx_settings_edge_cases(c)
    "test_fx_settings_failures_match_python" => fx_settings_failures(c)
    "test_fx_binary_refusals_and_kept_installs_match_python" => fx_binary_refusals_and_kept_installs(c)
    "test_fx_ownership_and_signing_failures_match_python" => fx_ownership_and_signing_failures(c)
    "test_ghostty_custom_installs_repeats_and_replaces_like_python" => ghostty_custom_installs_repeats_and_replaces(c)
    "test_ghostty_custom_refusals_match_python" => ghostty_custom_refusals(c)
    "test_ghostty_custom_unmanaged_application_and_launcher_match_python" => ghostty_custom_unmanaged_application_and_launcher(c)
    "test_ghostty_custom_platform_refusal_and_redirected_skip" => ghostty_custom_platform_refusal_and_redirected_skip(c)
    "test_agent_desktop_retains_two_releases" => agent_desktop_retains_two_releases(c)
    "test_pins_ignore_newer_releases" => pins_ignore_newer_releases(c)
    "test_a_newer_release_without_this_platform_is_skipped_and_a_pin_stays_strict" => a_newer_release_without_this_platform_is_skipped_and_a_pin_stays_strict(c)
    "test_agent_desktop_installs_repeats_and_upgrades_like_python" => agent_desktop_installs_repeats_and_upgrades(c)
    "test_agent_desktop_release_discovery_refusals_match_python" => agent_desktop_release_discovery_refusals(c)
    "test_agent_desktop_archive_and_bundle_refusals_match_python" => agent_desktop_archive_and_bundle_refusals(c)
    "test_agent_desktop_existing_installs_and_platforms_match_python" => agent_desktop_existing_installs_and_platforms(c)
    "test_agent_desktop_untrustworthy_bundles_are_reported_like_python" => agent_desktop_untrustworthy_bundles_are_reported(c)
    "test_agent_desktop_activation_failure_restores_everything_like_python" => agent_desktop_activation_failure_restores_everything(c)
    "test_the_pinned_mirror_digests_match_python" => the_pinned_mirror_digests_match(c)
    "test_app_bundles_install_from_tar_xz_archives" => app_bundle_installs_repeats_upgrades_and_refuses(c)
    "test_app_bundle_pin_requires_the_app_archive_asset" => app_bundle_pin_requires_the_app_archive_asset(c)
    "test_app_bundle_installs_through_symlinked_tmpdir" => app_bundle_installs_through_symlinked_tmpdir(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, recorded_cases()?, [OWNER + name for name in UNRECORDED] + [OWNER + "test_a_corrupted_fixture_fails_the_replay"], dispatch, args)
