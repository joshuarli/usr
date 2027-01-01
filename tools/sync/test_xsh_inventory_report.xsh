use sync_inventory
use sync_ownership
use xsh_prepared as xp

let temp = fs.tempdir()?
defer { temp.close()? }
let home = temp.host_path()?
let managed = fp"{home}/.local/bin"
let alternate = fp"{home}/other"
managed.mkdir(parents: true)?
alternate.mkdir()?
fp"{managed}/fd".write("fixture", mode: 0o755)?
fp"{alternate}/rg".write("fixture", mode: 0o755)?
fp"{alternate}/tree".write("fixture", mode: 0o755)?
fp"{alternate}/fd".symlink(to: fp"{managed}/fd")?
let package = fp"{home}/package"
fp"{package}/bin".mkdir(parents: true)?
fp"{package}/codex-path".mkdir()?
fp"{package}/bin/codex".write("fixture", mode: 0o755)?
fp"{package}/codex-path/rg".write("fixture", mode: 0o755)?
fp"{managed}/codex".symlink(to: fp"{package}/bin/codex")?
let record = fp"{home}/.local/state/sync/dl-owned"
let rows = sync_inventory.observations(["fd", "rg", "gh"], home, f"{alternate}:{alternate}", record)?
xp.expect(rows[0].local_bin, "local fd")?
xp.expect(!rows[0].alternate, "a symlink to the managed fd is not another provider")?
xp.expect(!rows[1].local_bin, "missing rg launcher")?
xp.expect(rows[1].alternate, "alternate rg")?
xp.expect(rows[1].bundled, "bundled rg")?
xp.expect(!rows[2].alternate, "missing gh")?
xp.same_int("managed fd has a single receipt", rows[0].providers.len(), 1)?
xp.same_int("launcher target bytes", rows[0].providers[0].bytes, 7)?
xp.same("launcher target sha256", rows[0].providers[0].sha256, hash.sha256(b"fixture").hex())?
xp.same_int("duplicate PATH entries collapse and distinct copies remain", rows[1].providers.len(), 2)?
xp.expect(rows[1].providers[0].source == .Bundled and rows[1].providers[1].source == .Alternate, "provider sources")?
xp.expect(rows[2].providers.is_empty(), "no receipt for missing program")?
xp.expect(rows[0].providers[0].elf_linkage == null, "a non-ELF file has no ELF evidence")?
let sample = fp"{alternate}/sample"
sample.symlink(to: p"/bin/sh")?
let shell = sync_inventory.observations(["sample"], home, alternate.display(), record)?
let executable = elf.inspect(p"/bin/sh")?
xp.expect(sync_inventory.is_elf("new-kind") is Err(_), "unknown inspection vocabulary must fail")?
if sync_inventory.is_elf(executable.type)? {
  if let info = shell[0].providers[0].elf_linkage {
    xp.same("machine", info.machine, executable.machine)?
    xp.expect(info.interpreter == (executable.interpreter != ""), "ELF interpreter status")?
    xp.same_int("all dynamic dependencies accounted for", info.needed.len() + info.path_dependencies, executable.needed.len())?
  } else {
    xp.fail("missing ELF receipt")?
  }
}
fp"{package}/codex-path/rg".remove()?
fp"{alternate}/rg".hardlink(at: fp"{managed}/rg")?
let linked = sync_inventory.observations(["rg"], home, alternate.display(), record)?
xp.same_int("a hard link shares its provider", linked[0].providers.len(), 1)?
xp.expect(linked[0].local_bin and !linked[0].alternate, "prefer local provenance")?
fp"{managed}/rg".remove()?
let missing = sync_inventory.observations(["rg"], home, "", record)?
xp.expect(!missing[0].bundled, "unverified bundle")?
xp.expect(!missing[0].alternate, "no alternate")?
let fd = fp"{managed}/fd"
let codex = fp"{managed}/codex"
sync_ownership.merge(record, [sync_ownership.Owned(kind: "F", path: fd), sync_ownership.Owned(kind: "F", path: codex)], [])?
let claims = sync_ownership.load(record)?
xp.expect(sync_inventory.launcher_proof(record, claims, fd)? == sync_inventory.FileMatch, "record and fingerprint agree")?
xp.expect(sync_inventory.launcher_proof(record, claims, codex)? == sync_inventory.LinkMatch, "link claim does not verify payload")?
fd.write("changed", mode: 0o755)?
xp.expect(sync_inventory.launcher_proof(record, claims, fd)? == sync_inventory.Drift, "same-size change invalidates proof")?
fd.write("fixture", mode: 0o755)?
xp.expect(sync_inventory.launcher_proof(record, {}, fd)? == sync_inventory.Unproven, "legacy ownership line is insufficient")?
xp.expect(sync_inventory.launcher_proof(fp"{home}/missing", claims, fd)? == sync_inventory.Drift, "manifest alone is insufficient")?
let root = xp.repository()?
let found = xp.environment(home, home: home, search: [alternate])?
let argv = [root.display(), f"{root}/tools/sync/tools.lock.json", "x86_64-unknown-linux-musl", "list", "--inventory"]
let script = fp"{root}/tools/sync/sync.xsh"
let first = xp.run_script(script, argv, found, root)?
let second = xp.run_script(script, argv, found, root)?
xp.same_int("report exit", first.code, 0)?
xp.same("report reproducible", first.out, second.out)?
let report = json.decode(first.out)?.require(Map[Any])?
type AliasRow = {name: Str, line: Int, bare_word: Str?}
let aliases = report.get("ish_aliases")?.require(List[AliasRow])?
let config = fp"{root}/dotfiles/base/.config/ish/config.ish".read_text()?.lines()
for pair in [["fd", "fd"], ["fdh", "fd"], ["rg", "rg"], ["rgh", "rg"], ["du", "duf"]] {
  let matches = [item for item in aliases if item.name == pair[0]]
  xp.same_int("one declaration per shared alias", matches.len(), 1)?
  xp.expect(matches[0].bare_word == pair[1] and config[matches[0].line - 1].words()[1] == pair[0], "alias source and word")?
}
let base = fp"{home}/dotfiles/base/.config"
fp"{base}/ish".mkdir(parents: true)?
fp"{base}/xshi".mkdir()?
let ish = fp"{base}/ish/config.ish"
let xshi = fp"{base}/xshi/config.ish"
ish.write("# alias old tool\n  alias a\tnew-tool --flag\nalias b ../outside\nalias c cd $(pwd)\nalias d $PROGRAM\nalias e echo secret\n")?
xshi.symlink(to: p"../ish/config.ish")?
let declared = sync_inventory.ish_aliases(home)?
let words: List[Str?] = ["new-tool", null, "cd", null, "echo"]
xp.same_json("bare words include builtins", [item.bare_word for item in declared], words)?
xp.same_json("declaration lines", [item.line for item in declared], [2, 3, 4, 5, 6])?
ish.write("alias incomplete\n")?
xp.expect(sync_inventory.ish_aliases(home) is Err(_), "reject incomplete aliases")?
ish.remove()?
let outside = fp"{home}/other-config"
outside.write("alias valid tool\n")?
ish.symlink(to: outside)?
xp.expect(sync_inventory.ish_aliases(home) is Err(_), "never follow a substituted alias source")?
ish.remove()?
ish.write("alias valid tool\n")?
xshi.remove()?
xshi.symlink(to: p"../other/config.ish")?
xp.expect(sync_inventory.ish_aliases(home) is Err(_), "notice a split in shell declarations")?
let manifests = report.get("package_manifests")?.require(Map[List[Str]])?
let portable = manifests.get("host/alpine/packages-portable.txt")?
xp.expect("fd" in portable and "ripgrep" in portable and "github-cli" in portable, "portable package roots")?
xp.expect("git" in manifests.get("host/macos/Brewfile")?, "Homebrew formula")?
let alpine = fp"{home}/host/alpine"
alpine.mkdir(parents: true)?
fp"{alpine}/packages.txt".write("# ignored\n curl # dependency\n\n")?
fp"{alpine}/packages-example.txt".write("rg\n")?
fp"{home}/host/macos".mkdir(parents: true)?
let brew = fp"{home}/host/macos/Brewfile"
brew.write("brew \"tool@2\" # literal\n")?
let layers = sync_inventory.package_manifests(home)?
xp.same_json("base packages", layers.get("host/alpine/packages.txt")?, ["curl"])?
xp.same_json("added layer", layers.get("host/alpine/packages-example.txt")?, ["rg"])?
xp.same_json("versioned formula", layers.get("host/macos/Brewfile")?, ["tool@2"])?
brew.write("brew ENV.fetch('PROGRAM')\n")?
xp.expect(sync_inventory.package_manifests(home) is Err(_), "never evaluate dynamic Brewfile entries")?
brew.write("brew \"tool\"\n")?
fp"{alpine}/packages-directory.txt".mkdir()?
xp.expect(sync_inventory.package_manifests(home) is Err(_), "reject non-file package inputs")?
let profiles = report.get("profiles")?.require(List[sync_inventory.ProfileInventory])?
xp.same_int("desktop profile assumptions", profiles.len(), 10)?
for profile in profiles {
  xp.expect("fd" in profile.tools and "rg" in profile.tools and "gh" in profile.tools, "desktop selection omits a target utility")?
}
type Receipt = {source: Str, bytes: Int, sha256: Str, launcher_proof: Str}
type Observation = {name: Str, local_bin: Bool, alternate: Bool, bundled: Bool, providers: List[Receipt]}
let results = report.get("observations")?.require(List[Observation])?
let observed_names = [row.name for row in results]
type Locked = {tool: Str, programs: List[Str], release: Any}
let locked = report.get("locked_tools")?.require(List[Locked])?
let pins = json.read(fp"{root}/tools/sync/tools.lock.json")?.require(Map[Any])?.get("tools")?.require(Map[Any])?
xp.same_json("locked tool set", [row.tool for row in locked], pins.keys() |> sort)?
for row in locked {
  xp.same_json(row.tool, row.release, pins.get(row.tool)?)?
  for program in row.programs {
    xp.expect(program in observed_names, f"missing locked program {program}")?
  }
}
xp.same_json("programs use executable names", [row.programs for row in locked if row.tool == "cpython"], [["python3"]])?
xp.expect(!report.get("lock_override")?.require(Bool)?, "default lock")?
let invalid = fp"{home}/invalid.lock"
invalid.write("{}")?
let custom = xp.run_script(script, argv, found.set("USR_BUILDLIB_LOCK", invalid.display()), root)?
xp.same_int("override does not replace repository declarations", custom.code, 0)?
let changed = json.decode(custom.out)?.require(Map[Any])?
xp.expect(changed.get("lock_override")?.require(Bool)?, "flag the override")?
xp.same_json("repository lock unchanged", changed.get("locked_tools")?, report.get("locked_tools")?)?
let broken = xp.run_script(script, [root.display(), invalid.display()] + argv[2..], found, root)?
xp.expect(broken.code != 0 and broken.out == "", "invalid repository lock must not yield a partial inventory")?
let launchers = report.get("dotfile_launchers")?.require(List[sync_inventory.DotfileLauncher])?
for item in aliases {
  if let word = item.bare_word { xp.expect(word in observed_names, f"missing alias candidate {word}")? }
}
for launcher in launchers {
  xp.expect(launcher.name in observed_names, f"missing dotfile launcher {launcher.name}")?
}
let ecount = [item for item in launchers if item.name == "ecount"]
xp.same_json("both platform layers inherit ecount", [item.platform for item in ecount], ["darwin", "linux"])?
xp.same("source digest", ecount[0].sha256, hash.sha256(fp"{root}/dotfiles/base/.local/bin/ecount")?.hex())?
xp.same_json("Linux launcher", [item.platform for item in launchers if item.name == "cpu-slot"], ["linux"])?
xp.same_json("macOS launcher", [item.platform for item in launchers if item.name == "freeport"], ["darwin"])?
xp.expect("codex_campaign_closeout.xsh" not in observed_names, "non-executable helper is not a command")?
xp.expect(observed_names == (observed_names.to_set().to_list() |> sort), "observation names must be unique and sorted")?
for profile in profiles {
  for executable in profile.executables {
    for name in executable.names { xp.expect(name in observed_names, f"missing profile launcher {name}")? }
  }
}
let tree = [row for row in results if row.name == "tree"]
xp.expect(tree.len() == 1 and tree[0].alternate and !tree[0].local_bin, "observe an unmanaged candidate separately")?
let rg = [row for row in results if row.name == "rg"]
xp.same_int("rg observation count", rg.len(), 1)?
xp.expect(!rg[0].local_bin and rg[0].alternate and !rg[0].bundled, "report must distinguish providers")?
xp.same("wire source", rg[0].providers[0].source, "alternate")?
xp.same("alternate provider proof", rg[0].providers[0].launcher_proof, "unproven")?
let local = [row for row in results if row.name == "fd"]
xp.same("managed file proof", local[0].providers[0].launcher_proof, "file_match")?
print "inventory observations passed"
