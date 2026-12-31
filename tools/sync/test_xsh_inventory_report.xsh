use sync_inventory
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
fp"{alternate}/fd".symlink(to: fp"{managed}/fd")?
let package = fp"{home}/package"
fp"{package}/bin".mkdir(parents: true)?
fp"{package}/codex-path".mkdir()?
fp"{package}/bin/codex".write("fixture", mode: 0o755)?
fp"{package}/codex-path/rg".write("fixture", mode: 0o755)?
fp"{managed}/codex".symlink(to: fp"{package}/bin/codex")?
let rows = sync_inventory.observations(["fd", "rg", "gh"], home, f"{alternate}:{alternate}")?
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
fp"{package}/codex-path/rg".remove()?
fp"{alternate}/rg".hardlink(at: fp"{managed}/rg")?
let linked = sync_inventory.observations(["rg"], home, alternate.display())?
xp.same_int("a hard link shares its provider", linked[0].providers.len(), 1)?
xp.expect(linked[0].local_bin and !linked[0].alternate, "prefer local provenance")?
fp"{managed}/rg".remove()?
let missing = sync_inventory.observations(["rg"], home, "")?
xp.expect(!missing[0].bundled, "unverified bundle")?
xp.expect(!missing[0].alternate, "no alternate")?
let root = xp.repository()?
let found = xp.environment(home, home: home, search: [alternate])?
let argv = [root.display(), f"{root}/tools/sync/tools.lock.json", "x86_64-unknown-linux-musl", "list", "--inventory"]
let script = fp"{root}/tools/sync/sync.xsh"
let first = xp.run_script(script, argv, found, root)?
let second = xp.run_script(script, argv, found, root)?
xp.same_int("report exit", first.code, 0)?
xp.same("report reproducible", first.out, second.out)?
let report = json.decode(first.out)?.require(Map[Any])?
let profiles = report.get("profiles")?.require(List[sync_inventory.ProfileInventory])?
xp.same_int("desktop profile assumptions", profiles.len(), 10)?
for profile in profiles {
  xp.expect("fd" in profile.tools and "rg" in profile.tools and "gh" in profile.tools, "desktop selection omits a target utility")?
}
type Receipt = {source: Str, bytes: Int, sha256: Str}
type Observation = {name: Str, local_bin: Bool, alternate: Bool, bundled: Bool, providers: List[Receipt]}
let results = report.get("observations")?.require(List[Observation])?
let rg = [row for row in results if row.name == "rg"]
xp.same_int("rg observation count", rg.len(), 1)?
xp.expect(!rg[0].local_bin and rg[0].alternate and !rg[0].bundled, "report must distinguish providers")?
xp.same("wire source", rg[0].providers[0].source, "alternate")?
print "inventory observations passed"
