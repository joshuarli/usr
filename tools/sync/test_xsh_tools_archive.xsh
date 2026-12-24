##! The archive-bundle tool installers (ssh, oxish, ffmpeg, bctl, ctrs, mold and Player) on disposable homes over served releases, fake gh and fake commands, offline, replayed against fixtures recorded from Python sync.

use xsh_prepared as xp
use xsh_tools_builds as b
use xsh_tools_kit as kit
use xsh_tools_rig as rig

const MODULE = "test_xsh_tools_archive"
const CLASS = "XshArchiveToolsTests"
const SHA = b.SHA
const OTHER = b.OTHER
const SEEDED = [".local/share/buildlib/cache/fd", ".local/share/buildlib/cache/gluon", ".local/share/buildlib/cache/git", ".local/share/buildlib/cache/cpython"]
const SYSTEM_TOOLS = ["sh", "dirname", "cat", "mkdir", "mv", "rm", "ls", "env", "cksum", "printf", "date", "sleep", "tr", "head", "sed"]

type Step = {stdout: List[Str], stderr: List[Str], report: Map[Any], home: Map[List[Any]], commands: List[Str], tree: Map[Str]}
type Plan = {act: Str, arg: Any, status: Int}
proc plan(act: Str, status: Int = 0, arg: Any = null) -> Plan {
  Plan(act: act, arg: arg, status: status)
}

proc home(c: xp.Case, relative: Str) -> Path {
  rig.home(c, relative)
}

proc platform_of(c: xp.Case) -> Result[Str, Error] {
  b.platform_name(c)
}

proc use_platform(c: xp.Case, platform: Str) -> Result[Unit, Error] {
  rig.use_platform(c, if platform == "darwin" { .Darwin } else { .Linux })
}

proc triple(c: xp.Case) -> Result[Str, Error] {
  b.triple(c)
}

proc commands_log(c: xp.Case) -> Path {
  fp"{c.root}/commands.log"
}

proc signing(c: xp.Case) -> Path {
  fp"{c.root}/signing-status"
}

proc tree_of(c: xp.Case, found_rules: rig.Rules) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  let listed = xp.tree(fp"{c.root}/home", c.root, SEEDED)?
  for name in listed.keys() { found = found.set(rig.normalize(name, found_rules), listed.get(name)?) }
  Ok(found)
}

proc observe(c: xp.Case, ran: xp.Run) -> Result[Step, Error] {
  let log = commands_log(c)
  var commands: List[Str] = []
  if xp.kind_at(log) != "" {
    commands = kit.lines_of(log.read_text()?)
    log.unlink()?
  }
  let rows = kit.lines_of(ran.out)
  let known = rig.rules()?
  let report = json.decode(rig.normalize(rows[rows.len() - 1], known))?.require(Map[Any])?
  Ok(Step(stdout: rig.normalized(rows[0..rows.len() - 1], known), stderr: rig.normalized([each for each in kit.lines_of(ran.err) if !each.starts_with("sh: ")], known),
          report: report, home: rig.snapshot(c, known)?, commands: rig.normalized(commands, known), tree: tree_of(c, known)?))
}

proc recorded(step: Step) -> Result[Map[Any], Error] {
  let host = system.uname()?.nodename.split(".")[0]
  xp.same("host", step.report.get("host")?.require(Str)?, host)?
  let kept: Map[Any] = {commands: step.commands, report: step.report.set("host", "$HOST"), stderr: step.stderr, stdout: step.stdout, tree: step.tree}
  let text = json.encode(kept)?.replace(f"gui/{unix.id()?.uid}", with: "gui/$UID")
  Ok(json.decode(text)?.require(Map[Any])?)
}

proc begin(c: xp.Case) -> Result[Unit, Error] {
  rig.begin(c)?
  for flag in ["rpath-fail", "sign-fail"] { fp"{c.root}/{flag}".remove()? }
  Ok()
}

proc trace(c: xp.Case, tools: List[Str], plans: List[Plan]) -> Result[List[Step], Error] {
  begin(c)?
  var found: List[Step] = []
  for item in plans {
    doer(c, item.act, item.arg)?
    found = found.push(observe(c, rig.sync(c, ["tools"] + tools + ["--json"], item.status)?)?)
  }
  Ok(found)
}

proc compare(c: xp.Case, tools: List[Str], plans: List[Plan]) -> Result[List[Step], Error] {
  let found = trace(c, tools, plans)?
  for step in found { xp.check(c.fixture, recorded(step)?)? }
  Ok(found)
}

proc field_of(step: Step, name: Str) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for task in step.report.get("tasks")?.require(List[Any])? { found = found.push(task.require(Map[Any])?.get(name)?.require(Str)?) }
  Ok(found)
}

proc states(step: Step) -> Result[List[Str], Error] {
  field_of(step, "state")
}

proc details(step: Step) -> Result[List[Str], Error] {
  field_of(step, "detail")
}

proc expect_failure(step: Step, fragments: List[Str]) -> Result[Unit, Error] {
  xp.same_json("states", states(step)?, ["failed"])?
  for fragment in fragments { xp.has("detail", details(step)?[0], fragment)? }
  Ok()
}

proc entry_of(step: Step, name: Str) -> Result[List[Any], Error] {
  Ok(step.home.get(name)?)
}

proc absent(step: Step, name: Str) -> Result[Unit, Error] {
  xp.expect(name not in step.home, f"unexpected home entry {name}")
}

proc present(step: Step, name: Str) -> Result[Unit, Error] {
  xp.expect(name in step.home, f"missing home entry {name}")
}

proc progress_lines(step: Step, prefix: Str) -> List[Str] {
  [each for each in step.stderr if each.starts_with(prefix)]
}

proc join_err(step: Step) -> Str {
  step.stderr.join(separator: "\n")
}

proc start(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c)?
  let log = commands_log(c)
  rig.script(c, "bin/xattr", f"#!/bin/sh\nprintf 'xattr %s\\n' \"$*\" >> '{log}'\nprintf 'xattr: No such xattr: com.apple.quarantine\\n' >&2\nexit 1\n")?
  rig.script(c, "bin/codesign", f"#!/bin/sh\nprintf 'codesign %s\\n' \"$*\" >> '{log}'\ncksum \"$3\" >> '{log}'\n[ ! -f '{signing(c)}' ] || exit \"$(cat '{signing(c)}')\"\n")?
  rig.setenv(c, "SYNC_VERBOSE", "1")?
  rig.setenv(c, "SYNC_JOBS", "1")?
  use_platform(c, "darwin")
}

proc minimal_path(c: xp.Case, extra: List[Str]) -> Result[Path, Error] {
  let tools = fp"{c.root}/minimal-bin"
  tools.mkdir()?
  for name in SYSTEM_TOOLS + extra {
    for directory in ["/bin", "/usr/bin"] {
      if xp.followed_kind(fp"{directory}/{name}") != "" and xp.kind_at(fp"{tools}/{name}") == "" and xp.followed_kind(fp"{tools}/{name}") == "" {
        fp"{tools}/{name}".symlink(to: fp"{directory}/{name}")?
      }
    }
  }
  fp"{tools}/uname".symlink(to: fp"{c.root}/bin/uname")?
  Ok(tools)
}

proc ssh_installs_repeats_and_replaces(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    use_platform(c, platform)?
    let data = ".local/share"
    let second = f"release-{OTHER}"
    let steps = compare(c, ["ssh"], [plan("ssh_fresh"), plan("noop"), plan("ssh_newer"), plan("ssh_retagged"), plan("ssh_repaired")])?
    xp.same_json(f"{platform} states", states(steps[0])?, ["applied"])?
    let found = steps[0].home
    let host = triple(c)?
    let release_dir = f"{c.root}/home/{data}/ssh/releases/release-{SHA}-{host}"
    xp.same_json("current", found.get(f"{data}/ssh/current")?, kit.link_of(release_dir))?
    xp.same_json("launcher", found.get(".local/bin/ssh")?, kit.link_of(f"{c.root}/home/{data}/ssh/current/ssh"))?
    xp.same_json("release dir", found.get(f"{data}/ssh/releases/release-{SHA}-{host}")?, kit.dir_of(kit.made(c, 0o700)?))?
    xp.same_json("release ssh", found.get(f"{data}/ssh/releases/release-{SHA}-{host}/ssh")?, kit.file_of(0o755, b.digest(b.program("ssh", "1.2.3"))))?
    xp.same_json("record", found.get(".local/state/dl/ssh")?, rig.record_row("\"one\"\n"))?
    xp.has("installed", steps[0].stderr.join(separator: "\n"), f"✓ Installed {c.root}/home/.local/bin/ssh")?
    xp.has("download", steps[0].stderr.join(separator: "\n"), f"↓ Downloading ssh-1.2.3-{host}.tar.xz ...")?
    xp.same_json("repeat home", steps[1].home, found)?
    xp.has("current", steps[1].stderr.join(separator: "\n"), f"· ssh is current (release-{SHA})")?
    xp.same_json("repeat output", [each for each in steps[1].stderr if each.starts_with("✓") or each.starts_with("↓")], [])?
    xp.same_json("newer current", steps[2].home.get(f"{data}/ssh/current")?, kit.link_of(f"{c.root}/home/{data}/ssh/releases/{second}-{host}"))?
    present(steps[2], f"{data}/ssh/releases/release-{SHA}-{host}")?
    xp.same_json("retagged record", steps[3].home.get(".local/state/dl/ssh")?, rig.record_row("\"three\"\n"))?
    xp.same_json("repaired scp", steps[4].home.get(".local/bin/scp")?, steps[3].home.get(".local/bin/scp")?)?
  }
  Ok()
}

proc oxish_installs_and_reports_the_missing_launcher(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    use_platform(c, platform)?
    let steps = compare(c, ["oxish"], [plan("oxish_fresh", 1), plan("noop", 1)])?
    xp.same_json(f"{platform} states", states(steps[0])?, ["failed"])?
    xp.same_json(f"{platform} details", details(steps[0])?, ["missing oxish"])?
    let found = steps[0].home
    let root = f"{c.root}/home/.local/share/oxish"
    xp.same_json("server", found.get(".local/bin/oxish-server")?, kit.link_of(f"{root}/current/bin/oxish-server"))?
    xp.same_json("session", found.get(".local/bin/oxish-session")?, kit.link_of(f"{root}/current/bin/oxish-session"))?
    xp.same_json("record", found.get(".local/state/dl/oxish-server")?, rig.record_row("\"one\"\n"))?
    xp.has("installed", steps[0].stderr.join(separator: "\n"), f"✓ Installed {c.root}/home/.local/bin/oxish-server")?
    xp.has("current", steps[1].stderr.join(separator: "\n"), f"· oxish is current (release-{SHA})")?
  }
  Ok()
}

proc served_digest(c: xp.Case, tag: Str, asset: Str, repository: Str = b.BUILD) -> Result[Str, Error] {
  let entry = kit.urls_of(c)?.get(f"https://github.com/{repository}/releases/download/{tag}/{asset}")?.require(Map[Any])?
  Ok(b.digest(Path(entry.get("path")?.require(Str)?).read_bytes()?))
}

proc pin_build(c: xp.Case, tool: Str, tag: Str, asset: Str, sha256: Str, repository: Str = b.BUILD) -> Result[Unit, Error] {
  let location = fp"{c.root}/build.pin.json"
  var document: Map[Any] = {schema: 1, tools: {}}
  if xp.has_file(location) { document = json.read(location)?.require(Map[Any])? }
  var tools = document.get("tools")?.require(Map[Any])?
  var assets: Map[Any] = {}
  assets = assets.set(triple(c)?, {name: asset, sha256: sha256})
  tools = tools.set(tool, {repository: repository, tag: tag, assets: assets})
  json.write(location, document.set("tools", tools))?
  Ok()
}

proc pinned_bctl_and_player_releases_are_installed_and_newer_ignored(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    use_platform(c, platform)?
    let host = triple(c)?
    let bctl_steps = trace(c, ["bctl"], [plan("pin_bctl_held"), plan("noop")])?
    xp.same_json("bctl states", states(bctl_steps[0])?, ["applied"])?
    xp.same("bctl held release", entry_of(bctl_steps[0], f".local/share/bctl/releases/release-{SHA}-{host}")?[0].require(Str)?, "dir")?
    absent(bctl_steps[0], f".local/share/bctl/releases/release-{OTHER}-{host}")?
    xp.same_json("bctl current", states(bctl_steps[1])?, ["current"])?
    player_host(c, platform)?
    let player_steps = trace(c, ["player"], [plan("pin_player_held"), plan("noop")])?
    xp.same_json("player states", states(player_steps[0])?, ["applied", "applied"])?
    xp.has("player held", player_steps[1].stderr.join(separator: "\n"), "player is current (v1)")?
    xp.same_json("player current", states(player_steps[1])?, ["current", "current"])?
  }
  Ok()
}

proc pinned_ffmpeg_release_is_installed_and_a_newer_release_is_ignored(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    use_platform(c, platform)?
    let host = triple(c)?
    let steps = trace(c, ["ffmpeg"], [plan("pin_ffmpeg_held"), plan("noop"), plan("pin_ffmpeg_newer")])?
    xp.same_json("states", states(steps[0])?, ["applied"])?
    let current = entry_of(steps[0], ".local/share/ffmpeg/current")?
    xp.same("link", current[0].require(Str)?, "link")?
    xp.has("held", current[1].require(Str)?, f"{b.R1}-{host}-runtime")?
    absent(steps[0], f".local/share/ffmpeg/releases/{b.R2}-{host}-runtime")?
    xp.same_json("current", states(steps[1])?, ["current"])?
    xp.has("newer", entry_of(steps[2], ".local/share/ffmpeg/current")?[1].require(Str)?, f"{b.R2}-{host}-runtime")?
    absent(steps[2], f".local/share/ffmpeg/releases/{b.R1}-{host}-runtime")?
  }
  Ok()
}

proc pinned_build_release_is_installed_and_a_newer_release_is_ignored(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    for product in ["ssh", "oxish"] {
      use_platform(c, platform)?
      let held = f"release-{SHA}"
      let newer = f"release-{OTHER}"
      let host = triple(c)?
      let status = if product == "oxish" { 1 } else { 0 }
      let steps = trace(c, [product], [plan("pin_build_held", status, product), plan("noop", status), plan("pin_build_newer", status, product)])?
      let base = f"{c.root}/home/.local/share/{product}"
      let record = ".local/state/dl/" + (if product == "ssh" { "ssh" } else { "oxish-server" })
      xp.same_json("held", entry_of(steps[0], f".local/share/{product}/current")?, kit.link_of(f"{base}/releases/{held}-{host}"))?
      absent(steps[0], f".local/share/{product}/releases/{newer}-{host}")?
      xp.same_json("record", entry_of(steps[0], record)?, rig.record_row("\"one\"\n"))?
      xp.lacks("newer output", steps[0].stderr.join(separator: ""), "1.3.0")?
      xp.same_json("repeat home", steps[1].home, steps[0].home)?
      xp.has("current", steps[1].stderr.join(separator: "\n"), f"{product} is current ({held})")?
      xp.same_json("newer", entry_of(steps[2], f".local/share/{product}/current")?, kit.link_of(f"{base}/releases/{newer}-{host}"))?
      xp.same_json("newer record", entry_of(steps[2], record)?, rig.record_row("\"two\"\n"))?
    }
  }
  Ok()
}

proc old_build_releases_are_pruned_to_the_current_and_one_previous(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    for product in ["ssh", "oxish"] {
      use_platform(c, platform)?
      let host = triple(c)?
      let status = if product == "oxish" { 1 } else { 0 }
      let steps = trace(c, [product], [plan("install_build", status, [product, "0"]), plan("install_build", status, [product, "1"]), plan("install_build", status, [product, "2"])])?
      let releases = regex.compile(f"^\\.local/share/{product}/releases/[^/]+$")?
      let wanted: List[List[Str]] = [[b.R1], [b.R1, b.R2], [b.R2, b.R3]]
      for index in range(3) {
        var found: List[Str] = []
        for name in steps[index].home.keys() {
          if releases.matches(name) { found = found.push(name.split("/")[4]) }
        }
        let listed = found |> sort() |> collect()
        let expected = [f"{tag}-{host}" for tag in wanted[index]] |> sort() |> collect()
        xp.same_json(f"{platform} {product} releases {index}", listed, expected)?
      }
      xp.same_json("current", entry_of(steps[2], f".local/share/{product}/current")?, kit.link_of(f"{c.root}/home/.local/share/{product}/releases/{b.R3}-{host}"))?
    }
  }
  Ok()
}

proc a_pinned_build_release_that_differs_from_its_pin_is_refused(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  let held = f"release-{SHA}"
  let asset = f"ssh-1.2.3-{triple(c)?}.tar.xz"
  let rows = [["wrong digest", f"pinned ssh release {held} lists {asset} with sha256"], ["wrong asset", f"pinned ssh release {held} lists {asset} with sha256"],
              ["not json", "build.pin.json is not valid"], ["wrong shape", "build.pin.json is not valid"], ["unknown schema", "build.pin.json is not valid"]]
  for row in rows {
    let step = trace(c, ["ssh"], [plan("pin_refusal", 1, row[0])])?[0]
    expect_failure(step, [row[1]])?
    absent(step, ".local/bin/ssh")?
    absent(step, ".local/state/dl/ssh")?
  }
  Ok()
}

proc a_pinned_build_release_that_is_not_served_keeps_the_installed_release(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  let steps = trace(c, ["ssh"], [plan("pin_installed"), plan("pin_unserved")])?
  xp.has("kept", join_err(steps[1]), "keeping installed ssh (no release found; will retry next run)")?
  xp.same_json("home", steps[1].home, steps[0].home)
}

proc junk() -> List[rig.Member] {
  [rig.file("ssh", b.program("ssh", "x"))]
}

proc plus(members: List[rig.Member], more: List[rig.Member]) -> List[rig.Member] {
  members + more
}

proc bundle_refusals(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    use_platform(c, platform)?
    let asset = f"ssh-1.2.3-{triple(c)?}.tar.xz"
    let rows = [["no feed", "no release found"], ["ambiguous", "no release found"],
                ["manifest missing", f"release-{SHA} ssh-1.2.3-{triple(c)?}.manifest.json is missing or does not match SHA256SUMS"],
                ["manifest not json", "is missing or does not match SHA256SUMS"], ["manifest not an object", "is missing or does not match SHA256SUMS"],
                ["manifest version", f"does not describe {asset}"], ["manifest target", f"does not describe {asset}"], ["manifest product", f"does not describe {asset}"],
                ["manifest revision", f"does not describe {asset}"], ["manifest schema", f"does not describe {asset}"], ["download", f"{asset} download failed"],
                ["unlisted", "no release found"], ["digest", f"{asset} checksum mismatch"], ["escape", f"{asset} contains an invalid path"],
                ["absolute", f"{asset} contains an invalid path"], ["garbage", f"{asset} contains an invalid path"], ["special", f"{asset} could not be extracted"],
                ["link escape", f"{asset} could not be extracted"], ["incomplete", f"{asset} is missing the ssh bundle"], ["not executable", f"{asset} is missing the ssh bundle"]]
    for row in rows {
      let refused = compare(c, ["ssh"], [plan("bundle_refusal", 1, row[0])])?
      expect_failure(refused[0], [row[1]])?
      absent(refused[0], ".local/bin/ssh")?
      absent(refused[0], ".local/state/dl/ssh")?
    }
    let kept = compare(c, ["ssh"], [plan("ssh_fresh"), plan("unserve_feed")])?
    xp.has("kept", join_err(kept[1]), "! Warning: keeping installed ssh (no release found; will retry next run)")?
    xp.same_json("kept home", kept[1].home, kept[0].home)?
    let failed = compare(c, ["ssh"], [plan("ssh_fresh"), plan("ssh_download_fails", 1)])?
    expect_failure(failed[1], [f"{asset} download failed"])?
    xp.same_json("failed home", failed[1].home, failed[0].home)?
  }
  Ok()
}

proc layout_paths(c: xp.Case) -> Map[Str] {
  let share = f"{c.root}/home/.local/share/ssh"
  {home: f"{c.root}/home", ssh: share, bin: f"{c.root}/home/.local/bin", release: f"{share}/releases/release-{SHA}-{triple(c) ?? ""}", elsewhere: f"{c.root}/elsewhere"}
}

proc file_at(location: Path, text: Str = "x") -> Result[Unit, Error] {
  location.parent().mkdir(parents: true)?
  location.write(text)
}

proc link_at(location: Path, target: Path) -> Result[Unit, Error] {
  location.parent().mkdir(parents: true)?
  location.symlink(to: target)
}

proc bundle_layout_conflicts(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  fp"{c.root}/elsewhere".mkdir(parents: true)?
  let found = layout_paths(c)
  let share = found.get("ssh")?
  let release = found.get("release")?
  let unmanaged = "is not a dl-managed symlink"
  let refused = [["launcher file", unmanaged], ["launcher elsewhere", unmanaged], ["launcher into a foreign release", unmanaged], ["launcher through a missing current", unmanaged],
                 ["launcher through a vanished release", unmanaged], ["stale link through a missing current", unmanaged], ["launcher through an unmanaged command", unmanaged],
                 ["launcher into a dot release", unmanaged], ["releases file", f"{share}/releases is not a directory"], ["releases link", f"{share}/releases is not a directory"],
                 ["current directory", f"{share}/current is not a dl-managed symlink"], ["current file", f"{share}/current is not a dl-managed symlink"],
                 ["release differs", f"{release} already exists"], ["release is a file", f"{release} already exists"], ["release is a link", f"{release} already exists"]]
  for row in refused {
    let result = compare(c, ["ssh"], [plan("layout_seed", 1, row[0])])?
    expect_failure(result[0], [row[1]])?
  }
  for label in ["managed old release", "dangling current", "unrelated state", "release dir exists and is empty of conflicts"] {
    let result = compare(c, ["ssh"], [plan("layout_seed", 0, label)])?
    xp.same_json(label, states(result[0])?, ["applied"])?
  }
  let same_release = compare(c, ["ssh"], [plan("ssh_fresh"), plan("ssh_reinstall")])?
  xp.same_json("reinstall home", same_release[1].home, same_release[0].home)?
  xp.has("reinstalled", same_release[1].stderr.join(separator: "\n"), f"✓ Installed {c.root}/home/.local/bin/ssh")
}

proc bundle_archive_shapes(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    use_platform(c, platform)?
    let failing = ["write through link", "hardlink to nothing", "symlink dotdot component", "absolute symlink"]
    for label in ["nested and modes", "symlink and hardlink", "dot prefix", "later member wins", "link to directory", "write through link", "hardlink to nothing", "symlink dotdot component", "absolute symlink"] {
      let result = compare(c, ["ssh"], [plan("shape", if label in failing { 1 } else { 0 }, label)])?
      let skipped = result[0].stderr.len() > 0 and "Skipping" in result[0].stderr.join(separator: "")
      xp.same_json(label, states(result[0])?, if skipped { ["failed"] } else { ["applied"] })?
    }
    let zipped = compare(c, ["ssh"], [plan("ssh_zip")])?
    xp.same_json("zip states", states(zipped[0])?, ["applied"])?
    xp.has("zip download", zipped[0].stderr.join(separator: "\n"), f"↓ Downloading ssh-1.2.3-{triple(c)?}.zip ...")?
  }
  Ok()
}

proc hex40(index: Int) -> Str {
  b.repeated("0", 39) + f"{index}"
}

proc only_the_five_newest_releases_are_searched(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "darwin")?
  for position in [4, 5] {
    let result = compare(c, ["ssh"], [plan("listed_in", if position == 4 { 0 } else { 1 }, position)])?
    xp.same_json(f"position {position}", states(result[0])?, if position == 4 { ["applied"] } else { ["failed"] })?
  }
  let found = compare(c, ["ssh"], [plan("listed_in", 0, 2)])?
  xp.has("newest", entry_of(found[0], ".local/share/ssh/current")?[1].require(Str)?, f"release-{hex40(2)}")
}

proc mold_installs_its_locked_tar_xz_release(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  let steps = compare(c, ["mold"], [plan("mold_served"), plan("noop")])?
  let body = mold_body(c)?
  let sum = b.digest(body)
  xp.same_json("states", [states(each)? for each in steps], [["applied"], ["current"]])?
  xp.same_json("details", details(steps[1])?, [f"mold {sum[0..12]} is current"])?
  let cache = f"{c.root}/home/.local/share/buildlib/cache/mold/{sum}/bin"
  xp.same_json("mold", entry_of(steps[0], ".local/bin/mold")?, kit.link_of(f"{cache}/mold"))?
  xp.same_json("ld.mold", entry_of(steps[0], ".local/bin/ld.mold")?, kit.link_of("mold"))?
  xp.same_json("repeat home", steps[1].home, steps[0].home)
}

proc mold_claims_missing_cache_parents_for_uninstall(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  let steps = compare(c, ["mold"], [plan("mold_served_empty_cache")])?
  let owned = entry_of(steps[0], ".local/state/sync/dl-owned")?[2].require(List[Str])?
  let cache = f"{c.root}/home/.local/share/buildlib"
  for directory in [cache, f"{cache}/cache", f"{cache}/cache/mold"] {
    xp.expect(f"E\t{directory}" in owned, f"the install does not own {directory}")?
  }
  let _ = rig.sync(c, ["uninstall"])?
  xp.expect(!xp.has_entry(fp"{cache}"), "uninstall left empty buildlib cache parents")?
  Ok()
}

proc mold_on_macos_links_ld64_mold(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "darwin")?
  let steps = trace(c, ["mold"], [plan("mold_served", 0, "3.1.0"), plan("noop")])?
  xp.same_json("states", [states(each)? for each in steps], [["applied"], ["current"]])?
  xp.same_json("ld64.mold", entry_of(steps[0], ".local/bin/ld64.mold")?, kit.link_of("mold"))?
  absent(steps[0], ".local/bin/ld.mold")?
  xp.same_json("repeat home", steps[1].home, steps[0].home)?
  let _ = rig.sync(c, ["uninstall"])?
  for name in ["mold", "ld64.mold"] { xp.expect(!xp.has_entry(fp"{c.root}/home/.local/bin/{name}"), f"uninstall left {name}")? }
  Ok()
}

proc mold_upgrades_and_keeps_the_install_it_cannot_replace(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  let steps = trace(c, ["mold"], [plan("mold_served"), plan("mold_served", 0, "3.1.0"), plan("mold_corrupted", 1, "3.2.0")])?
  xp.same_json("states", [states(each)? for each in steps[0..2]], [["applied"], ["applied"]])?
  let upgraded = entry_of(steps[1], ".local/bin/mold")?
  xp.expect(json.encode(upgraded)? != json.encode(entry_of(steps[0], ".local/bin/mold")?)?, "the upgrade kept the old release")?
  xp.same_json("the kept release", entry_of(steps[2], ".local/bin/mold")?, upgraded)?
  xp.same_json("the kept alias", entry_of(steps[2], ".local/bin/ld.mold")?, kit.link_of("mold"))
}

proc mold_refuses_an_alias_it_does_not_own(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  let steps = trace(c, ["mold"], [plan("mold_foreign_alias", 1)])?
  expect_failure(steps[0], ["ld.mold is not managed by sync"])?
  absent(steps[0], ".local/bin/mold")?
  xp.same("the foreign alias", fp"{c.root}/home/.local/bin/ld.mold".read_text()?, "mine\n")
}

proc mold_top(c: xp.Case, version: Str) -> Result[Str, Error] {
  if triple(c)? == "aarch64-apple-darwin" { return Ok(f"mold-{version}-arm64-macos") }
  Ok(f"mold-{version}-{b.arch(c)?}-linux-musl")
}

proc mold_body(c: xp.Case, version: Str = "3.0.0") -> Result[Bytes, Error] {
  let top = mold_top(c, version)?
  rig.packed(c, [rig.file(f"{top}/bin/mold", b.program("mold", version), 0o755), rig.sym(f"{top}/bin/ld.mold", "mold", 0o755),
                 rig.sym(f"{top}/libexec/mold/ld", "../../bin/mold", 0o755), rig.file(f"{top}/share/doc/mold/LICENSE", b.bytes_of("license\n"), 0o644)], .Xz)
}

proc head_of(row: List[Any], count: Int) -> List[Any] {
  row[0..count]
}

proc bctl_installs_repeats_replaces_and_prunes(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    use_platform(c, platform)?
    let host = triple(c)?
    let data = f"{c.root}/home/.local/share/bctl"
    let second = f"release-{OTHER}"
    let steps = compare(c, ["bctl"], [plan("bctl_fresh"), plan("noop"), plan("bctl_newer"), plan("bctl_forgotten")])?
    let found = steps[0].home
    let top = f"bctl-1.0.0-{host}"
    let release_dir = f"{data}/releases/release-{SHA}-{host}"
    xp.same_json(f"{platform} states", states(steps[0])?, ["applied"])?
    xp.same_json("current", found.get(".local/share/bctl/current")?, kit.link_of(release_dir))?
    xp.same_json("launcher", found.get(".local/bin/bctl")?, kit.link_of(f"{data}/current/bin/bctl"))?
    xp.same_json("record", found.get(".local/state/dl/bctl")?, rig.record_row(f"release-{SHA}/{top}.tar.xz\n"))?
    xp.same_json("bin", head_of(found.get(f".local/share/bctl/releases/release-{SHA}-{host}/bin/bctl")?, 2), rig.file_head(0o755))?
    xp.same_json("note", head_of(found.get(f".local/share/bctl/releases/release-{SHA}-{host}/share/note")?, 2), rig.file_head(0o644))?
    absent(steps[0], ".local/share/bctl/releases/.bctl.stale")?
    absent(steps[0], f".local/share/bctl/releases/release-{b.repeated("c", 40)}-{host}")?
    present(steps[0], ".local/share/bctl/releases/notes")?
    xp.has("installed", steps[0].stderr.join(separator: "\n"), f"✓ Installed {c.root}/home/.local/bin/bctl (release-{SHA})")?
    xp.has("image download", steps[0].stderr.join(separator: "\n"), f"↓ Downloading base-image-{host}.zip ...")?
    xp.expect([each for each in steps[0].commands if each.starts_with("bctl image pull base-image --archive ")].len() > 0, "no image pull")?
    xp.expect("bctl doctor" in steps[0].commands, "no doctor run")?
    xp.same_json("repeat home", steps[1].home, found)?
    xp.has("current", steps[1].stderr.join(separator: "\n"), f"· bctl is current (release-{SHA})")?
    xp.same_json("repeat commands", [each for each in steps[1].commands if each.starts_with("bctl ")], [])?
    xp.same_json("newer", steps[2].home.get(".local/share/bctl/current")?, kit.link_of(f"{data}/releases/{second}-{host}"))?
    absent(steps[2], f".local/share/bctl/releases/release-{SHA}-{host}")?
    xp.has("newer installed", steps[2].stderr.join(separator: "\n"), f"✓ Installed {c.root}/home/.local/bin/bctl ({second})")?
    xp.same_json("forgotten", steps[3].home, steps[2].home)?
  }
  Ok()
}

proc kill_runner(c: xp.Case) -> Result[Unit, Error] {
  let marker = fp"{c.scratch}/runner.pid"
  if xp.has_file(marker) {
    match process.kill(marker.read_text()?.parse_int()?, "KILL") {
      Ok(_) => {}
      Err(_) => {}
    }
    marker.remove()?
  }
  Ok()
}

proc bctl_keeps_a_release_a_running_process_uses(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  let host = triple(c)?
  let data = f"{c.root}/home/.local/share/bctl"
  let busy = f"{data}/releases/release-{b.repeated("d", 40)}-{host}"
  let outcome = compare(c, ["bctl"], [plan("bctl_busy")])
  kill_runner(c)?
  let steps = outcome?
  present(steps[0], f".local/share/bctl/releases/release-{b.repeated("d", 40)}-{host}")?
  absent(steps[0], f".local/share/bctl/releases/release-{b.repeated("e", 40)}-{host}")?
  xp.has("kept", steps[0].stderr.join(separator: "\n"), f"· keeping release-{b.repeated("d", 40)}-{host}: a running bctl process uses it")?
  xp.expect(f"D\t{busy}" in entry_of(steps[0], ".local/state/sync/dl-owned")?[2].require(List[Str])?, "the busy release is not recorded")
}

proc bctl_refusals_and_kept_installs(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  let host = triple(c)?
  let asset = f"bctl-1.0.0-{host}.tar.xz"
  let rows = [["bad digest", f"{asset} checksum mismatch"], ["unlisted", f"{asset} checksum mismatch"], ["no archive", ""], ["two images", ""], ["download", f"{asset} download failed"],
              ["invalid path", f"{asset} contains an invalid path"], ["unextractable", f"{asset} could not be extracted"], ["two tops", f"{asset} is missing the bctl bundle"],
              ["no program", f"{asset} is missing the bctl bundle"], ["not executable", f"{asset} is missing the bctl bundle"], ["top is a file", f"{asset} is missing the bctl bundle"],
              ["top is a link", f"{asset} is missing the bctl bundle"], ["image download", f"{asset} is missing the bctl bundle"], ["image pull", f"{asset} is missing the bctl bundle"],
              ["doctor", f"{asset} is missing the bctl bundle"], ["release gone", ""], ["listing fails", ""]]
  for row in rows {
    let refused = compare(c, ["bctl"], [plan("bctl_refusal", 1, row[0])])?
    xp.same_json(row[0], states(refused[0])?, ["failed"])?
    if row[1] != "" { xp.has(row[0], details(refused[0])?[0], row[1])? }
    absent(refused[0], ".local/bin/bctl")?
  }
  for label in ["release gone", "listing fails", "no archive", "two images"] {
    let kept = compare(c, ["bctl"], [plan("bctl_default"), plan("bctl_refusal", 0, label)])?
    xp.has(label, join_err(kept[1]), "! Warning: keeping installed bctl (")?
    xp.same_json(label, kept[1].home, kept[0].home)?
  }
  xp.has("gone", details(compare(c, ["bctl"], [plan("bctl_refusal", 1, "release gone")])?[0])?[0], "no release found; is gh authenticated?")?
  xp.has("two", details(compare(c, ["bctl"], [plan("bctl_refusal", 1, "two images")])?[0])?[0], "has no")?
  let image = compare(c, ["bctl"], [plan("bctl_refusal", 1, "image pull")])?
  xp.same_json("image failure", [each for each in image[0].stderr if each.starts_with("! bctl image failed")], [f"! bctl image failed for release-{SHA}; keeping the installed release"])
}

proc host_identity(c: xp.Case, system_name: Str, machine: Str) -> Result[Unit, Error] {
  rig.script(c, "bin/uname", f"#!/bin/sh\ncase \"$1\" in -s) echo {system_name} ;; -m) echo {machine} ;; *) exec /usr/bin/uname \"$@\" ;; esac\n")?
  rig.setenv(c, "SYNC_TEST_UNAME", f"{system_name} {machine}")
}

proc bctl_unsupported_hosts_are_refused(c: xp.Case) -> Result[Unit, Error] {
  host_identity(c, "Linux", "aarch64")?
  let refused = compare(c, ["bctl"], [plan("bctl_gh_only", 1)])?
  xp.has("refused", details(refused[0])?[0], "no bctl release for linux/aarch64")
}

proc replay(c: xp.Case, name: Str, document: Any, index: Int, observation: Any) -> Result[Unit, Error] {
  let directory = fp"{c.scratch}/corrupted-{index}"
  directory.mkdir(parents: true)?
  fp"{directory}/{name}.json".write(json.encode([document])?)?
  let fixture = xp.open_fixture(MODULE, name, c.root, fp"{c.scratch}/corrupted-{index}-observed", directory)?
  xp.check(fixture, observation)
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  let source = xp.open_fixture(MODULE, f"{CLASS}.test_bctl_unsupported_hosts_are_refused_like_python", c.root, fp"{c.scratch}/source-observed")?
  let saved = (source.recorded ?? []).require(List[Any])?
  host_identity(c, "Linux", "aarch64")?
  let observation = recorded(trace(c, ["bctl"], [plan("bctl_gh_only", 1)])?[0])?
  let name = f"{CLASS}.test_a_corrupted_fixture_fails_the_replay"
  replay(c, name, saved[0], 0, observation)?
  let changes = kit.corruptions(saved[0])?
  xp.expect(changes.len() > 20, f"only {changes.len()} corruptions")?
  var index = 1
  for change in changes {
    match replay(c, name, change.value, index, observation) {
      Ok(_) => { return xp.fail(f"corrupted recording {change.where}: expected a failure") }
      Err(_) => {}
    }
    index += 1
  }
  Ok()
}

proc bctl_without_gh_is_unchecked(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  let tools = minimal_path(c, ["ps", "cp"])?
  rig.setenv(c, "PATH", tools.display())?
  let refused = compare(c, ["bctl"], [plan("noop", 1)])?
  xp.has("refused", details(refused[0])?[0], "joshuarli/bctl is private and gh is not installed")?
  let kept = compare(c, ["bctl"], [plan("bctl_launcher")])?
  xp.expect("! Warning: keeping installed bctl (joshuarli/bctl is private and gh is not installed; will retry next run)" in kept[0].stderr, "no kept warning")
}

proc ctrs_install_steps(c: xp.Case, platform: Str) -> Result[Unit, Error] {
  use_platform(c, platform)?
  let host = triple(c)?
  let base = f"{c.root}/home"
  let guest = f"{base}/.local/share/ctrs/guest"
  let second = f"release-{OTHER}"
  let steps = compare(c, ["ctrs"], [plan("ctrs_fresh"), plan("noop"), plan("ctrs_newer"), plan("ctrs_damaged"), plan("ctrs_foreign_client"), plan("noop")])?
  let first = steps[0].home
  xp.same_json(f"{platform} states", states(steps[0])?, ["applied"])?
  xp.same_json("client", first.get(".local/bin/ctrs-client")?, kit.link_of("ctrs"))?
  xp.same_json("ctrs", first.get(".local/bin/ctrs")?, kit.file_of(0o755, b.digest(b.program("ctrs", f"release-{SHA}"))))?
  xp.has("installed", steps[0].stderr.join(separator: "\n"), f"✓ Installed {base}/.local/bin/ctrs (release-{SHA})")?
  xp.has("download", steps[0].stderr.join(separator: "\n"), f"↓ Downloading ctrs-{host}.zip ...")?
  xp.expect(first.get(".local/state/dl/ctrs")?[1].require(Str)?.starts_with(f"release-{SHA}:{host}:ctrs-{host}.zip="), "the ctrs record names no archive")?
  if platform == "darwin" {
    for name in ["Image", "initramfs.cpio", "data.img"] { xp.same(name, first.get(f".local/share/ctrs/guest/{name}")?[0].require(Str)?, "file")? }
    xp.has("guest download", steps[0].stderr.join(separator: "\n"), "↓ Downloading ctrs-guest.tar.gz ...")?
    xp.expect([each for each in steps[0].commands if each.starts_with("codesign --verify --strict ")].len() > 0, "no signature check")?
    xp.expect([each for each in steps[0].commands if each.starts_with("codesign -d --entitlements :- ")].len() > 0, "no entitlement check")?
    absent(steps[0], ".local/bin/ctrs-init")?
  } else {
    xp.same_json("init", head_of(first.get(".local/bin/ctrs-init")?, 2), rig.file_head(0o755))?
    xp.same_json("commands", steps[0].commands, [])?
    absent(steps[0], ".local/share/ctrs")?
  }
  xp.same_json("repeat home", steps[1].home, first)?
  xp.has("current", steps[1].stderr.join(separator: "\n"), f"· ctrs is current (release-{SHA})")?
  xp.same_json("repeat output", [each for each in steps[1].stderr if each.starts_with("✓") or each.starts_with("↓")], [])?
  xp.has("newer", steps[2].stderr.join(separator: "\n"), f"✓ Installed {base}/.local/bin/ctrs ({second})")?
  xp.same_json("client", steps[4].home.get(".local/bin/ctrs-client")?, kit.link_of("ctrs"))?
  xp.same_json("settled", steps[5].home, steps[4].home)
}

proc ctrs_installs_repeats_and_replaces(c: xp.Case) -> Result[Unit, Error] {
  ctrs_install_steps(c, "darwin")?
  ctrs_install_steps(c, "linux")
}

proc stale_ctrs_and_launcher_staging_is_reclaimed(c: xp.Case) -> Result[Unit, Error] {
  let steps = compare(c, ["ctrs"], [plan("ctrs_stale_staging")])?
  let step = steps[0]
  xp.same_json("states", states(step)?, ["applied"])?
  xp.has("installed", join_err(step), f"✓ Installed {c.root}/home/.local/bin/ctrs (release-{SHA})")?
  absent(step, ".local/share/ctrs/.tmpAb12Cd")?
  absent(step, ".local/bin/.ctrs.Ab12Cd.tmp")?
  absent(step, ".local/bin/.old-link.Xy12Z9.tmp")?
  present(step, ".local/share/ctrs/notes")?
  present(step, ".local/share/ctrs/.tmpABC")?
  present(step, ".local/share/ctrs/.tmpNotes")?
  present(step, ".local/bin/.foreign.tmp")?
  present(step, ".local/bin/.foreign.123.top")?
  present(step, ".local/bin/.tmpNotes")?
  present(step, ".local/bin/.directory.Stage1.tmp")?
  Ok()
}

proc ctrs_installs_tar_xz(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    use_platform(c, platform)?
    let installed = compare(c, ["ctrs"], [plan("ctrs_tar_xz")])?[0]
    xp.same_json("states", states(installed)?, ["applied"])?
    xp.has("download", installed.stderr.join(separator: "\n"), f"↓ Downloading ctrs-{triple(c)?}.tar.xz ...")?
  }
  Ok()
}

proc ctrs_pin_and_release_refusals(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  let host = triple(c)?
  let binary = f"ctrs-{host}.zip"
  let shape = "the pin needs exactly schema, repo, tag, release_url, targets and guest"
  let asset_rule = f"target {host} binary: each asset needs exactly an archive and a sha256"
  let target_rule = f"target {host} needs a binary and at most an init asset"
  let rows = [["unreadable", "cannot read the ctrs release pin"], ["not json", "cannot read the ctrs release pin"], ["not an object", shape], ["extra key", shape], ["missing key", shape],
              ["schema", "unsupported schema"], ["repo", "repo must be joshuarli/ctrs"], ["tag", "tag must be a release-<commit> prerelease"], ["tag type", "tag must be a release-<commit> prerelease"],
              ["url scheme", "release_url must be an http(s) URL ending in /"], ["url slash", "release_url must be an http(s) URL ending in /"],
              ["targets empty", "targets must be a non-empty object"], ["targets type", "targets must be a non-empty object"], ["target type", target_rule],
              ["target no binary", target_rule], ["target extra", target_rule], ["asset type", asset_rule], ["asset keys", asset_rule],
              ["asset name type", f"target {host} binary: asset name 5 is not a plain release file name"], ["asset name null", f"target {host} binary: asset name None is not a plain release file name"],
              ["asset name slash", f"target {host} binary: asset name 'a/b' is not a plain release file name"], ["asset name dot", f"target {host} binary: asset name '.x' is not a plain release file name"],
              ["asset name empty", f"target {host} binary: asset name '' is not a plain release file name"], ["asset digest", f"target {host} binary: asset {binary} has no SHA256SUMS sha256"],
              ["init asset", f"target {host} init: each asset needs exactly an archive and a sha256"], ["guest asset", "guest: each asset needs exactly an archive and a sha256"],
              ["no host target", f"release-{SHA} publishes no ctrs release for linux/x86_64"], ["no init", f"release-{SHA} pins no {host} engine or agent asset"], ["no sums", "SHA256SUMS"],
              ["unlisted", f"does not list ctrs-{host}.zip with the pinned digest"], ["download", f"{binary} download failed"], ["unserved", f"{binary} download failed"],
              ["served digest", f"{binary} does not match the digest in the ctrs release pin"], ["member", f"{binary} does not contain ctrs-{host}"], ["not a zip", f"{binary} does not contain ctrs-{host}"]]
  for row in rows {
    let refused = compare(c, ["ctrs"], [plan("ctrs_refusal", 1, row[0])])?
    xp.same_json(row[0], states(refused[0])?, ["failed"])?
    xp.has(row[0], details(refused[0])?[0], row[1])?
    absent(refused[0], ".local/bin/ctrs")?
  }
  rig.setenv(c, "USR_CTRS_RELEASE_PIN", "relative.json")?
  let relative = compare(c, ["ctrs"], [plan("ctrs_relative_pin", 1)])?
  xp.has("relative", details(relative[0])?[0], "USR_CTRS_RELEASE_PIN must be an absolute path")?
  rig.unsetenv(c, "USR_CTRS_RELEASE_PIN")?
  let default = compare(c, ["ctrs"], [plan("noop", 1)])?
  xp.has("default", details(default[0])?[0], f"cannot read the ctrs release pin {c.root}/tools/sync/ctrs.pin.json")
}

proc ctrs_darwin_guest_and_signature_refusals(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "darwin")?
  let host = triple(c)?
  let guests: Map[Bytes] = {}
  let holder = guests.set("guest files", rig.packed(c, [rig.file("Image", b.bytes_of("i"), 0o644)], .Gzip)?).set("guest not a tarball", b.bytes_of("plain"))
  let guest_rule = "ctrs-guest.tar.gz does not hold Image, initramfs.cpio, data.img"
  for name in ["guest files", "guest not a tarball"] {
    let directory = fp"{c.root}/{name}"
    directory.mkdir()?
    let archived_guest = fp"{directory}/ctrs-guest.tar.gz"
    archived_guest.write(holder.get(name)?)?
    let probe = xp.exec(["tar", "-xzf", archived_guest.display(), "-C", directory.display(), "Image", "initramfs.cpio", "data.img"], rig.environment(c)?, c.root, limit: 10s)?
    xp.expect(probe.code != 0, "the tar probe succeeded")?
    let diagnostics = kit.lines_of(probe.err)
    xp.expect(diagnostics.len() > 0, "the tar probe printed nothing")?
    let step = trace(c, ["ctrs"], [plan("ctrs_guest", 1, name)])?[0]
    var at = 0
    while at < step.stderr.len() and step.stderr[at] != diagnostics[0] { at += 1 }
    let after = at + diagnostics.len()
    xp.expect(after <= step.stderr.len(), "the tar diagnostics were not shown")?
    xp.same_json("diagnostics", step.stderr[at..after], diagnostics)?
    var shown = recorded(step)?
    shown = shown.set("stderr", step.stderr[0..at] + [f"<tar: {name}>"] + step.stderr[after..step.stderr.len()])
    xp.check(c.fixture, shown)?
    xp.has("details", details(step)?[0], guest_rule)?
    absent(step, ".local/bin/ctrs")?
    absent(step, ".local/state/dl/ctrs")?
  }
  let rows = [["signature", "the release binary's signature does not verify"], ["entitlement", "the release binary lacks the com.apple.security.virtualization entitlement"],
              ["entitlement status", "the release binary lacks the com.apple.security.virtualization entitlement"], ["member", f"ctrs-{host}.zip does not contain ctrs-{host}"]]
  for row in rows {
    let refused = compare(c, ["ctrs"], [plan("ctrs_signing", 1, row[0])])?
    xp.has(row[0], details(refused[0])?[0], row[1])?
    absent(refused[0], ".local/bin/ctrs")?
    absent(refused[0], ".local/state/dl/ctrs")?
  }
  let tools = minimal_path(c, ["tar", "gzip"])?
  rig.setenv(c, "PATH", tools.display())?
  let no_codesign = compare(c, ["ctrs"], [plan("ctrs_release_only", 1)])?
  xp.has("no codesign", details(no_codesign[0])?[0], "codesign is required to verify the signed release binary")?
  fp"{tools}/codesign".symlink(to: fp"{c.root}/bin/codesign")?
  fp"{tools}/tar".unlink()?
  let no_tar = compare(c, ["ctrs"], [plan("ctrs_codesigned", 1)])?
  xp.has("no tar", details(no_tar[0])?[0], guest_rule)
}

proc ctrs_guest_directory_override_and_probe(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "darwin")?
  let elsewhere = fp"{c.root}/guest-elsewhere"
  rig.setenv(c, "CTRS_GUEST_DIR", elsewhere.display())?
  let steps = compare(c, ["ctrs"], [plan("ctrs_fresh"), plan("noop"), plan("ctrs_lose_override_image")])?
  xp.same("image", fp"{elsewhere}/Image".read_text()?, "image")?
  xp.same_json("states", states(steps[0])?, ["applied"])?
  absent(steps[0], ".local/share/ctrs/guest/Image")
}

proc ffmpeg_installs_steps(c: xp.Case, platform: Str) -> Result[Unit, Error] {
  use_platform(c, platform)?
  let host = triple(c)?
  let steps = compare(c, ["ffmpeg"], [plan("ffmpeg_fresh"), plan("noop"), plan("ffmpeg_newer"), plan("ffmpeg_damaged"), plan("ffmpeg_forgotten")])?
  xp.same_json(f"{platform} states", states(steps[0])?, ["applied"])?
  xp.same_json("repeat output", steps[1].stderr, [f"· ffmpeg is current ({b.R1})"])?
  present(steps[0], f".local/share/ffmpeg/releases/{b.R1}-{host}-runtime/bin/ffprobe")?
  xp.same_json("newer states", states(steps[2])?, ["applied"])?
  let names = [entry.name for entry in fs.children(fp"{c.root}/home/.local/share/ffmpeg/releases")? |> collect()]
  xp.same_json("releases", names, [f"{b.R2}-{host}-runtime"])
}

proc ffmpeg_installs_repeats_and_replaces(c: xp.Case) -> Result[Unit, Error] {
  ffmpeg_installs_steps(c, "darwin")?
  ffmpeg_installs_steps(c, "linux")
}

proc ffmpeg_refusal_rows(platform: Str, host: Str) -> List[List[Str]] {
  let asset = f"ffmpeg-runtime-9.0.2-{host}.tar.xz"
  let top = f"ffmpeg-runtime-9.0.2-{host}"
  [["bad digest", f"{asset} checksum mismatch"], ["download", f"{asset} download failed"], ["wrong release manifest", "does not describe"],
   ["producer commit", "producer.commit is 'ffffffffffffffffffffffffffffffffffffffff'"], ["archive name", "release.archive is 'other'"], ["ffmpeg version", "sources.ffmpeg.version is '9.0.1'"],
   ["ffmpeg sources missing", "sources.ffmpeg.version is None"], ["target", "target is 'other'"], ["profile", "profile is 'full'"], ["missing library", "libswscale"],
   ["wrong identity", "libavutil"], ["wrong sha", "libavcodec: sha256 does not match the manifest"], ["changed library", "libavformat: sha256 does not match the manifest"],
   ["missing program", "bin/ffprobe is missing or not a regular file"], ["program fails", "ffmpeg does not run"], ["silent failure", "ffprobe does not run: exit status 4"],
   ["bundled libva", if platform == "darwin" { "libraries must be exactly" } else { "libva" }], ["unsafe link", "not a sibling filename"],
   ["absolute link", "unsafe archive link target: '/etc/passwd'"], ["escaping link", "archive link escapes the root: '../../../../x'"], ["dangling link", f"symlink '{top}/lib/evil' is dangling"],
   ["link cycle", "is cyclic"], ["link outside lib", "is not directly in lib/"], ["hard link", "is neither a file, a directory, nor a symlink"], ["fifo", "unsupported member type"],
   ["traversal", "unsafe archive member path: '../escape'"], ["absolute member", "unsafe archive member path: '/abs/escape'"], ["outside top", f"is outside {top}/"],
   ["duplicate", "duplicate member"], ["below a file", "lies below non-directory"]]
}

proc ffmpeg_runtime_problems_and_refusals(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    use_platform(c, platform)?
    for row in ffmpeg_refusal_rows(platform, triple(c)?) {
      let refused = compare(c, ["ffmpeg"], [plan("ffmpeg_refusal", 1, row[0])])?
      xp.same_json(row[0], states(refused[0])?, ["failed"])?
      xp.has(row[0], details(refused[0])?[0], row[1])?
      absent(refused[0], ".local/bin/ffmpeg")?
    }
  }
  Ok()
}

proc ffmpeg_layout_refusals(host: Str, ffmpeg: Str) -> List[List[Str]] {
  let unmanaged = "is not a dl-managed symlink"
  [["launcher file", unmanaged], ["launcher elsewhere", unmanaged], ["launcher through a missing current", unmanaged], ["releases file", f"{ffmpeg}/releases is not a directory"],
   ["releases link", f"{ffmpeg}/releases is not a directory"], ["current directory", f"{ffmpeg}/current is not a dl-managed symlink"],
   ["current file", f"{ffmpeg}/current is not a dl-managed symlink"], ["release is a file", "is not a release directory"], ["release is a link", "is not a release directory"],
   ["pin names no release", "pins/player does not name a release"]]
}

proc ffmpeg_layout_conflicts_pins_and_pruning(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  let host = triple(c)?
  let ffmpeg = f"{c.root}/home/.local/share/ffmpeg"
  for row in ffmpeg_layout_refusals(host, ffmpeg) {
    let result = compare(c, ["ffmpeg"], [plan("ffmpeg_layout", 1, row[0])])?
    expect_failure(result[0], [row[1]])?
  }
  for label in ["retired and foreign releases", "pins keep their releases", "migrating from a static release", "dangling current", "launchers into a release", "unrelated state"] {
    let result = compare(c, ["ffmpeg"], [plan("ffmpeg_layout", 0, label)])?
    xp.same_json(label, states(result[0])?, ["applied"])?
  }
  let kept = compare(c, ["ffmpeg"], [plan("ffmpeg_layout", 0, "pins keep their releases")])?[0]
  present(kept, f".local/share/ffmpeg/releases/{b.R3}-{host}-runtime/file")?
  present(kept, ".local/share/ffmpeg/releases/kept-dir")?
  absent(kept, f".local/share/ffmpeg/releases/{b.R3}-{host}")?
  absent(kept, f".local/share/ffmpeg/releases/20241231-{host}")?
  absent(kept, ".local/share/ffmpeg/releases/.ffmpeg.stale")
}

proc ffmpeg_without_a_usable_release_keeps_the_install(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    use_platform(c, platform)?
    for label in ["no feed", "empty feed", "no checksums", "unlisted newest"] {
      let steps = compare(c, ["ffmpeg"], [plan("ffmpeg_fresh"), plan("ffmpeg_unusable", 0, label)])?
      xp.same_json(label, steps[1].home, steps[0].home)?
      let fresh = compare(c, ["ffmpeg"], [plan("ffmpeg_unusable", 1, label)])?
      absent(fresh[0], ".local/bin/ffmpeg")?
    }
  }
  Ok()
}

proc ffmpeg_darwin_signatures_are_checked(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "darwin")?
  let steps = compare(c, ["ffmpeg"], [plan("ffmpeg_unsigned", 1)])?
  xp.has("signature", details(steps[0])?[0], "code signature check failed for")?
  let signed = compare(c, ["ffmpeg"], [plan("ffmpeg_fresh")])?
  xp.expect([each for each in signed[0].commands if each.starts_with("codesign --verify --strict")].len() > 0, "no signature check")
}

proc player_vendored_releases_install_repeat_and_fail_cleanly(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    player_host(c, platform)?
    let missing_status = if platform == "linux" { 1 } else { 0 }
    let steps = trace(c, ["player"], [plan("player_vendored_fresh"), plan("player_vendored_noop"), plan("player_vendored_failing_upgrade", 1), plan("player_vendored_upgrade"), plan("player_vendored_noop"), plan("player_vendored_missing_fontconfig", missing_status)])?
    xp.has(f"{platform} fresh installed", steps[0].stderr.join(separator: "\n"), "✓ Installed")?
    xp.has(f"{platform} repeat", steps[1].stderr.join(separator: "\n"), "player is current (v1)")?
    xp.expect(".local/share/ffmpeg/pins/player" not in steps[0].home, f"{platform} fresh created a legacy ffmpeg runtime")?
    xp.same_json(f"{platform} failed upgrade home", steps[2].home, steps[1].home)?
    xp.has(f"{platform} upgraded", steps[3].stderr.join(separator: "\n"), "✓ Installed")?
    xp.has(f"{platform} upgraded repeat", steps[4].stderr.join(separator: "\n"), "player is current (v2)")?
    if platform == "linux" {
      xp.same_json("refused upgrade home", steps[5].home, steps[4].home)?
      let found = details(steps[5])?
      xp.has("missing fontconfig detail", found[found.len() - 1], "does not bundle librust_fontconfig.so")?
    } else {
      xp.expect([each for each in steps[0].commands if each.starts_with("install_name_tool")].len() == 0, "new macOS player should not rewrite its rpath")?
      xp.expect([each for each in steps[0].commands if each.starts_with("codesign --verify")].len() > 0, "new macOS player should verify its signature")?
    }
  }
  Ok()
}

proc player_vendored_replaces_legacy_runtime(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    player_host(c, platform)?
    let steps = trace(c, ["player"], [plan("player_fresh"), plan("player_vendored_upgrade"), plan("player_vendored_noop")])?
    present(steps[0], ".local/share/ffmpeg/pins/player")
    xp.expect(".local/share/ffmpeg/pins/player" not in steps[1].home, f"{platform} legacy player runtime pin was not removed")?
    present(steps[1], ".local/share/ffmpeg/current")
    xp.has(f"{platform} upgraded", steps[1].stderr.join(separator: "\n"), "Installed")?
    xp.has(f"{platform} repeat", steps[2].stderr.join(separator: "\n"), "player is current (v2)")?
  }
  Ok()
}

proc player_vendored_refuses_missing_fontconfig(c: xp.Case) -> Result[Unit, Error] {
  player_host(c, "linux")?
  let steps = trace(c, ["player"], [plan("player_vendored_missing_fontconfig", 1)])?
  let found = details(steps[0])?
  xp.has("detail", found[found.len() - 1], "does not bundle librust_fontconfig.so")?
  let installed = [name for name in steps[0].home.keys() if name.starts_with(".local/share/player/")]
  xp.same_json("no player residue", installed, [])?
  Ok()
}

proc player_installs_steps(c: xp.Case, platform: Str) -> Result[Unit, Error] {
  player_host(c, platform)?
  let steps = compare(c, ["player"], [plan("player_fresh"), plan("noop"), plan("player_newer"), plan("player_retagged"), plan("player_damaged"), plan("player_forgotten", if platform == "darwin" { 1 } else { 0 })])?
  xp.expect(steps[0].stderr[steps[0].stderr.len() - 1].starts_with("✓ Installed"), "the first run did not end with an install")?
  xp.same("repeat", steps[1].stderr[steps[1].stderr.len() - 1], "· player is current (v1)")?
  present(steps[2], ".local/share/ffmpeg/pins/player")
}

proc player_installs_repeats_and_replaces(c: xp.Case) -> Result[Unit, Error] {
  player_installs_steps(c, "darwin")?
  player_installs_steps(c, "linux")
}

proc release_directories_keep_the_set_group_id_bit(c: xp.Case) -> Result[Unit, Error] {
  player_host(c, "linux")?
  kit.setgid_home(c)?
  let steps = compare(c, ["ssh", "bctl", "ffmpeg", "player"], [plan("player_setgid")])?
  let found = steps[0].home
  var released: List[Str] = []
  let names = found.keys() |> sort() |> collect()
  for name in names {
    let row = found.get(name)?
    let listed = name.starts_with(".local/share/ssh/") or name.starts_with(".local/share/bctl/") or name.starts_with(".local/share/ffmpeg/") or name.starts_with(".local/share/player/")
    if listed and row[0].require(Str)? == "dir" { released = released.push(name) }
  }
  xp.expect([name for name in released if name.ends_with("/share/doc")].len() > 0, "no share/doc directory was released")?
  var plain: List[Str] = []
  for name in released {
    if found.get(name)?[1].require(Int)?.bit_and(0o2000) == 0 { plain = plain.push(name) }
  }
  xp.same_json("directories without the set-group-ID bit", plain, [])
}

proc player_refusal_rows(darwin: Bool, name: Str) -> List[List[Str]] {
  let declares = "does not declare its FFmpeg runtime"
  let readme = "README must declare exactly one FFmpeg runtime"
  var rows: List[List[Str]] = [["no declaration", if darwin { declares } else { readme }], ["malformed declaration", declares], ["declaration without a plus", declares],
                               ["declaration without version", declares], ["two pluses", declares], ["dated runtime", "SHA256SUMS is unavailable in 20250101"],
                               ["runtime not published", "runtime archive is not listed in"], ["bad digest", f"{name} checksum mismatch"], ["no checksums", "SHA256SUMS download failed"],
                               ["download", f"{name} download failed"], ["unusable tag", "is not a usable release tag"], ["program fails", "the release does not run: no display"],
                               ["silent program failure", "the release does not run: 4"], ["runtime with a bad library", "libswscale"]]
  let unmanaged = "is not managed by dl"
  let shapes = "must contain exactly one player binary and one README"
  let extra: List[List[Str]] = if darwin {
    [["not an archive", "release archive is invalid"], ["no executable", "release archive is invalid"], ["no plist", "Info.plist is unreadable"], ["unquoted plist", "Info.plist is unreadable"],
     ["runtime not a string", declares], ["nested declaration", declares], ["signature", "signature verification failed"],
     ["resigning", "signing the app with the FFmpeg runtime path failed"], ["rpath", "could not add the FFmpeg runtime to the app's library path"], ["app is a link", unmanaged],
     ["app without a record", unmanaged], ["foreign launcher", unmanaged]]
  } else {
    [["no player", shapes], ["no README", shapes], ["empty player", "could not extract player"], ["two declarations", readme], ["indented declaration", readme],
     ["declaration with a space", readme], ["carriage return", readme], ["launcher is foreign", unmanaged], ["current is a directory", "is not a dl-managed symlink"],
     ["releases is a file", "is not a directory"]]
  }
  rows + extra
}

proc player_refusals_and_kept_installs(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    player_host(c, platform)?
    let darwin = platform == "darwin"
    let name = if darwin { "Player-aarch64-apple-darwin.zip" } else { "player-x86_64-linux-musl.tar.gz" }
    for row in player_refusal_rows(darwin, name) {
      let refused = compare(c, ["player"], [plan("player_refusal", 1, row[0])])?
      xp.expect("failed" in states(refused[0])?, f"{row[0]} did not fail")?
      xp.has(row[0], details(refused[0])?.join(separator: "\n"), row[1])?
    }
  }
  Ok()
}

proc player_kept_installs_failed_upgrades_and_hosts(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    player_host(c, platform)?
    for label in ["no feed", "empty feed", "no archive"] {
      let steps = compare(c, ["player"], [plan("player_fresh"), plan("player_kept", 0, label)])?
      xp.same_json(label, steps[1].home, steps[0].home)?
      xp.has(label, join_err(steps[1]), "! Warning: keeping installed player (")?
      xp.has(label, join_err(steps[1]), "will retry next run")?
    }
    let failed = compare(c, ["player"], [plan("player_fresh"), plan("player_failing_upgrade", 1)])?
    xp.has("failed upgrade", details(failed[1])?[details(failed[1])?.len() - 1], "the release does not run")?
    let host = triple(c)?
    absent(failed[1], f".local/share/ffmpeg/releases/{b.R2}-{host}-runtime")?
    xp.same_json("failed upgrade home", failed[1].home, failed[0].home)?
    xp.same_json("pin kept", entry_of(failed[1], ".local/share/ffmpeg/pins/player")?[2], entry_of(failed[0], ".local/share/ffmpeg/pins/player")?[2])?
    let restored = compare(c, ["player"], [plan("player_pinned_before", 1)])?
    xp.same("pin restored", entry_of(restored[0], ".local/share/ffmpeg/pins/player")?[0].require(Str)?, "file")?
    let _ = compare(c, ["player"], [plan("player_stray_releases")])?
    if platform == "linux" {
      let refused = compare(c, ["player"], [plan("player_gnu", 1)])?
      xp.has("glibc", details(refused[0])?.join(separator: "\n"), "Player is musl-only and this host's userland is glibc")?
    }
  }
  Ok()
}

proc player_installs_from_the_other_archive_formats(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    player_host(c, platform)?
    for extension in ["tar.xz", if platform == "darwin" { "zip" } else { "tar.gz" }] {
      let steps = compare(c, ["player"], [plan("player_format", 0, extension)])?
      xp.same_json(extension, states(steps[0])?, ["applied", "applied"])?
    }
  }
  Ok()
}

proc player_binary_plists_and_layout_conflicts(c: xp.Case) -> Result[Unit, Error] {
  player_host(c, "darwin")?
  let _ = compare(c, ["player"], [plan("player_binary", 0, "plain")])?
  for row in [["integer", "1"], ["other keys", "0"], ["no key", "1"], ["unicode", "1"], ["long", "1"]] {
    let _ = compare(c, ["player"], [plan("player_binary", if row[1] == "0" { 0 } else { 1 }, row[0])])?
  }
  let _ = compare(c, ["player"], [plan("player_managed_launcher")])?
  let steps = compare(c, ["player"], [plan("player_retired_app")])?
  xp.same_json("retired app", states(steps[0])?, ["applied", "applied"])?
  let _ = compare(c, ["player"], [plan("player_app_is_a_file", 1)])?
  Ok()
}

proc player_linux_layout_conflicts(c: xp.Case) -> Result[Unit, Error] {
  player_host(c, "linux")?
  for label in ["legacy launcher", "old releases", "dangling current"] {
    let steps = compare(c, ["player"], [plan("player_linux_layout", 0, label)])?
    xp.same_json(label, states(steps[0])?, ["applied", "applied"])?
  }
  let before = compare(c, ["player"], [plan("player_linux_layout", 0, "old releases")])?[0]
  absent(before, ".local/share/player/releases/old")?
  present(before, ".local/share/player/releases/loose")
}

proc player_has_no_release_for_linux_aarch64(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  rig.script(c, "bin/uname", "#!/bin/sh\ncase \"$1\" in -s) echo Linux ;; -m) echo aarch64 ;; *) exec /usr/bin/uname \"$@\" ;; esac\n")?
  rig.script(c, "bin/ldd", "#!/bin/sh\nprintf 'musl libc (aarch64)\\n' >&2\nexit 1\n")?
  let refused = compare(c, ["player"], [plan("player_aarch64", 1)])?
  xp.has("aarch64", details(refused[0])?.join(separator: "\n"), "no Player release for linux/aarch64")
}

proc player_installs_a_dated_runtime(c: xp.Case) -> Result[Unit, Error] {
  let dated = "20250101"
  for platform in ["darwin", "linux"] {
    player_host(c, platform)?
    let host = triple(c)?
    let asset = f"ffmpeg-9.0.2+{dated}-{host}-runtime.tar.gz"
    let installed = compare(c, ["player"], [plan("player_dated", 0, "installed"), plan("noop")])?
    present(installed[0], f".local/share/ffmpeg/releases/{dated}-{host}-runtime/bin/ffmpeg")?
    xp.same("pin digest", entry_of(installed[0], ".local/share/ffmpeg/pins/player")?[2].require(Str)?, b.digest(b.bytes_of(f"{dated}\n")))?
    for row in [["bad digest", f"{asset} checksum mismatch"], ["unlisted", "runtime archive is not listed in"], ["listed twice", "runtime archive is not listed in"],
                ["other version", "runtime archive is not listed in"], ["no checksums", "SHA256SUMS is unavailable in"], ["download", f"{asset} download failed"]] {
      let refused = compare(c, ["player"], [plan("player_dated", 1, row[0])])?
      xp.has(row[0], details(refused[0])?.join(separator: "\n"), row[1])?
    }
  }
  Ok()
}

proc build_default(c: xp.Case) -> Result[Unit, Error] {
  let _ = b.build(c)?
  Ok()
}

proc doer(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  match name {
    "noop" => Ok()
    "ssh_fresh" => build_default(c)
    "ssh_newer" => {
      let second = f"release-{OTHER}"
      let _ = b.build(c, b.Build(tag: second, version: "1.3.0", etag: "\"two\"", tags: [[second, "2026-02-01T00:00:00Z"], [f"release-{SHA}", "2026-01-02T00:00:00Z"]]))?
      Ok()
    }
    "ssh_retagged" => {
      let second = f"release-{OTHER}"
      let _ = b.build(c, b.Build(tag: second, version: "1.3.0", etag: "\"three\"", tags: [[second, "2026-02-01T00:00:00Z"]]))?
      Ok()
    }
    "ssh_repaired" => home(c, ".local/bin/scp").unlink()
    "oxish_fresh" => {
      let _ = b.build(c, b.Build(product: "oxish"))?
      Ok()
    }
    else => acts(c, name, arg)
  }
}

proc pin_acts(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  let held = f"release-{SHA}"
  let newer = f"release-{OTHER}"
  let host = triple(c)?
  let platform = platform_of(c)?
  match name {
    "pin_ffmpeg_held" => {
      let tags = [[b.R2, "2026-02-01T00:00:00Z"], [b.R1, "2026-01-02T00:00:00Z"]]
      let spec = b.ffmpeg_release(c, b.Ffmpeg(tag: b.R1, tags: tags))?
      let _ = b.ffmpeg_release(c, b.Ffmpeg(tag: b.R2, feed: false, etag: "\"two\""))?
      pin_build(c, "ffmpeg", b.R1, b.asset_of(spec), served_digest(c, b.R1, b.asset_of(spec), b.FFMPEG)?, b.FFMPEG)
    }
    "pin_ffmpeg_newer" => {
      let spec = b.runtime(platform, b.R2, "9.0.2")
      pin_build(c, "ffmpeg", b.R2, b.asset_of(spec), served_digest(c, b.R2, b.asset_of(spec), b.FFMPEG)?, b.FFMPEG)
    }
    "pin_build_held" => {
      let product = kit.str_of(arg)?
      let tags = [[newer, "2026-02-01T00:00:00Z"], [held, "2026-01-02T00:00:00Z"]]
      let _ = b.build(c, b.Build(product: product, tag: held, version: "1.2.3", tags: tags))?
      let _ = b.build(c, b.Build(product: product, tag: newer, version: "1.3.0", etag: "\"two\"", feed: false))?
      let asset = f"{product}-1.2.3-{host}.tar.xz"
      pin_build(c, product, held, asset, served_digest(c, held, asset)?)
    }
    "pin_build_newer" => {
      let product = kit.str_of(arg)?
      let asset = f"{product}-1.3.0-{host}.tar.xz"
      pin_build(c, product, newer, asset, served_digest(c, newer, asset)?)
    }
    "install_build" => {
      let found = kit.strs_of(arg)?
      let index = found[1].parse_int()?
      let tags = [b.R1, b.R2, b.R3]
      var listed: List[List[Str]] = []
      for step in range(index + 1) { listed = listed.push([tags[index - step], f"2026-01-0{index - step + 1}T00:00:00Z"]) }
      let _ = b.build(c, b.Build(product: found[0], tag: tags[index], version: f"1.{index}.0", etag: f"\"{index}\"", tags: listed))?
      Ok()
    }
    "pin_refusal" => {
      let label = kit.str_of(arg)?
      let asset = f"ssh-1.2.3-{host}.tar.xz"
      fp"{c.root}/build.pin.json".remove()?
      let _ = b.build(c, b.Build(tag: held, version: "1.2.3"))?
      let pinned = if label == "wrong digest" { b.ZEROS } else { served_digest(c, held, asset)? }
      let pinned_asset = if label == "wrong asset" { f"ssh-9.9.9-{host}.tar.xz" } else { asset }
      pin_build(c, "ssh", held, pinned_asset, pinned)?
      match label {
        "not json" => fp"{c.root}/build.pin.json".write("{")
        "wrong shape" => fp"{c.root}/build.pin.json".write("{\"schema\": 1, \"tools\": {\"ssh\": []}}")
        "unknown schema" => fp"{c.root}/build.pin.json".write("{\"schema\": 2, \"tools\": {}}")
        else => Ok()
      }
    }
    "pin_installed" => {
      let asset = f"ssh-1.2.3-{host}.tar.xz"
      let _ = b.build(c, b.Build(tag: held, version: "1.2.3"))?
      pin_build(c, "ssh", held, asset, served_digest(c, held, asset)?)
    }
    "pin_unserved" => rig.unserve(c, f"https://github.com/{b.BUILD}/releases/download/{held}/SHA256SUMS")
    else => bundle_acts(c, name, arg)
  }
}

proc named(key: Str, value: Str) -> Map[Str] {
  let found: Map[Str] = {}
  found.set(key, value)
}

proc shape_members(label: Str) -> List[rig.Member] {
  let programs = b.commands_of("ssh", "1")
  match label {
    "nested and modes" => programs + [rig.dir("share/doc/", 0o755), rig.file("share/doc/readme", b.bytes_of("doc"), 0o640), rig.file("lib/tool", b.bytes_of("x"), 0o4755),
                                      rig.dir("dir750/", 0o750), rig.file("dir750/x", b.bytes_of("x"), 0o600)]
    "symlink and hardlink" => programs + [rig.sym("alias", "ssh"), rig.hard("copy", "ssh-keygen")]
    "dot prefix" => [rig.file("./" + each.name, each.data, 0o755) for each in programs]
    "link to directory" => programs + [rig.dir("dir/", 0o755), rig.sym("dirlink", "dir")]
    "write through link" => programs + [rig.sym("dirlink", "."), rig.file("dirlink/x", b.bytes_of("y"), 0o755)]
    "hardlink to nothing" => programs + [rig.hard("copy", "missing")]
    "symlink dotdot component" => programs + [rig.file("a/../b", b.bytes_of("x"), 0o755)]
    "absolute symlink" => programs + [rig.sym("abs", "/etc")]
    else => programs
  }
}

proc change_of(key: Str, value: Any) -> Map[Any] {
  let found: Map[Any] = {}
  found.set(key, value)
}

proc bundle_refusal_build(c: xp.Case, label: Str) -> Result[Unit, Error] {
  let host = triple(c)?
  let programs = [rig.file(each, b.program(each, "x"), 0o755) for each in b.SSH_COMMANDS]
  let unexecutable = [rig.file(each.name, each.data, if each.name == "scp" { 0o644 } else { 0o755 }) for each in programs]
  var options = b.Build()
  match label {
    "no feed" => { options = b.Build(feed: false) }
    "ambiguous" => { options = b.Build(extra_sums: named(f"ssh-1.2.4-{host}.zip", b.ZEROS)) }
    "manifest missing" => { options = b.Build(manifest: "omit") }
    "manifest not json" => { options = b.Build(manifest: "raw", manifest_raw: "{") }
    "manifest not an object" => { options = b.Build(manifest: "raw", manifest_raw: "[1]") }
    "manifest version" => { options = b.Build(manifest_changes: change_of("version", "9")) }
    "manifest target" => { options = b.Build(manifest_changes: change_of("target", "x")) }
    "manifest product" => { options = b.Build(manifest_changes: change_of("product", "oxish")) }
    "manifest revision" => { options = b.Build(manifest_changes: change_of("source_revision", OTHER)) }
    "manifest schema" => { options = b.Build(manifest_changes: change_of("schema_version", 2)) }
    "download" => { options = b.Build(status_unranged: 500) }
    "unlisted" => { options = b.Build(listed: false, extra_sums: named("other", b.ZEROS)) }
    "digest" => { options = b.Build(sums_digest: b.ONES) }
    "escape" => { options = b.Build(members: plus(junk(), [rig.file("../evil", b.bytes_of("x"), 0o755)])) }
    "absolute" => { options = b.Build(members: plus(junk(), [rig.file("/evil", b.bytes_of("x"), 0o755)])) }
    "garbage" => { options = b.Build(body: b.bytes_of("not an archive")) }
    "special" => { options = b.Build(members: plus(junk(), [rig.fifo("pipe")])) }
    "link escape" => { options = b.Build(members: plus(junk(), [rig.sym("bad", "../../x")])) }
    "incomplete" => { options = b.Build(members: junk()) }
    "not executable" => { options = b.Build(members: unexecutable) }
    else => {}
  }
  let _ = b.build(c, options)?
  Ok()
}

proc layout_seed(c: xp.Case, label: Str) -> Result[Unit, Error] {
  let found = layout_paths(c)
  let share = fp"{found.get("ssh")?}"
  let bin = fp"{found.get("bin")?}"
  let release = fp"{found.get("release")?}"
  let elsewhere = fp"{found.get("elsewhere")?}"
  let _ = b.build(c)?
  bin.mkdir(parents: true)?
  match label {
    "launcher file" => file_at(fp"{bin}/ssh")
    "launcher elsewhere" => link_at(fp"{bin}/ssh-add", elsewhere)
    "launcher into a foreign release" => link_at(fp"{bin}/scp", fp"{share}/releases/x/y/scp")
    "launcher through a missing current" => link_at(fp"{bin}/scp", fp"{share}/current/scp")
    "launcher through a vanished release" => {
      old_release(share, bin)?
      fp"{share}/releases/old".rename(to: fp"{share}/releases/gone")
    }
    "stale link through a missing current" => link_at(fp"{bin}/ssh", fp"{share}/current/ssh")
    "launcher through an unmanaged command" => link_at(fp"{bin}/scp", fp"{share}/releases/x/other")
    "launcher into a dot release" => link_at(fp"{bin}/scp", fp"{share}/releases/../scp")
    "releases file" => file_at(fp"{share}/releases")
    "releases link" => link_at(fp"{share}/releases", elsewhere)
    "current directory" => fp"{share}/current".mkdir(parents: true)
    "current file" => file_at(fp"{share}/current")
    "release differs" => file_at(fp"{release}/ssh", "other")
    "release is a file" => file_at(release)
    "release is a link" => link_at(release, elsewhere)
    "managed old release" => old_release(share, bin)
    "dangling current" => link_at(fp"{share}/current", fp"{share}/releases/vanished")
    "unrelated state" => file_at(fp"{found.get("home")?}/.local/state/dl/ssh", "stale")
    else => Ok()
  }
}

proc old_release(share: Path, bin: Path) -> Result[Unit, Error] {
  file_at(fp"{share}/releases/old/ssh", "old")?
  fp"{share}/current".symlink(to: fp"{share}/releases/old")?
  fp"{bin}/ssh".symlink(to: fp"{share}/releases/old/ssh")?
  fp"{bin}/scp".symlink(to: fp"{share}/current/scp")?
  fp"{bin}/sftp".symlink(to: fp"{share}/current/sftp")
}

proc listed_in(c: xp.Case, position: Int) -> Result[Unit, Error] {
  var tags: List[List[Str]] = []
  for index in range(6) { tags = tags.push([f"release-{hex40(index)}", f"2026-01-0{9 - index}T00:00:00Z"]) }
  rig.feed(c, b.BUILD, tags)?
  for index in range(6) {
    if index == position { let _ = b.build(c, b.Build(tag: f"release-{hex40(index)}", feed: false))? }
  }
  Ok()
}

proc bundle_acts(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  match name {
    "unserve_feed" => rig.unserve(c, f"https://github.com/{b.BUILD}/releases.atom")
    "ssh_download_fails" => {
      let _ = b.build(c, b.Build(etag: "\"two\"", status_unranged: 500))?
      Ok()
    }
    "bundle_refusal" => bundle_refusal_build(c, kit.str_of(arg)?)
    "layout_seed" => layout_seed(c, kit.str_of(arg)?)
    "ssh_reinstall" => {
      let bin = home(c, ".local/bin")
      for each in b.SSH_COMMANDS { fp"{bin}/{each}".unlink()? }
      fp"{bin}/../share/ssh/current".unlink()?
      fp"{bin}/../state/dl/ssh".unlink()
    }
    "shape" => {
      let _ = b.build(c, b.Build(members: shape_members(kit.str_of(arg)?)))?
      Ok()
    }
    "ssh_zip" => {
      let _ = b.build(c, b.Build(extension: "zip"))?
      Ok()
    }
    "listed_in" => listed_in(c, arg.require(Int)?)
    "mold_served" => mold_served(c, arg.require(Str) ?? "3.0.0")
    "mold_corrupted" => mold_served(c, arg.require(Str)?, corrupted: true)
    "mold_foreign_alias" => {
      mold_served(c, "3.1.0")?
      let bin = fp"{c.root}/home/.local/bin"
      bin.mkdir(parents: true)?
      fp"{bin}/ld.mold".write("mine\n")
    }
    "mold_served_empty_cache" => {
      fp"{home(c, ".local/share/buildlib")}".remove()?
      mold_served(c, "3.0.0")
    }
    else => bctl_acts(c, name, arg)
  }
}

proc mold_served(c: xp.Case, version: Str, corrupted: Bool = false) -> Result[Unit, Error] {
  let tag = f"mold-musl-{version}-967cac2"
  let top = mold_top(c, version)?
  let body = mold_body(c, version)?
  var document = json.read(fp"{c.root}/tools.lock.json")?.require(Map[Any])?
  var tools = document.get("tools")?.require(Map[Any])?
  var assets: Map[Any] = {}
  var asset: Map[Any] = {}
  asset = asset.set("name", f"{top}.tar.xz")
  asset = asset.set("size", body.len())
  asset = asset.set("sha256", b.digest(body))
  assets = assets.set(triple(c)?, asset)
  var entry: Map[Any] = {}
  entry = entry.set("repository", "joshuarli/mold")
  entry = entry.set("tag", tag)
  entry = entry.set("product", "mold")
  entry = entry.set("version", version)
  entry = entry.set("assets", assets)
  tools = tools.set("mold", entry)
  json.write(fp"{c.root}/tools.lock.json", document.set("tools", tools))?
  rig.put(c, f"https://github.com/joshuarli/mold/releases/download/{tag}/{top}.tar.xz", if corrupted { bytes.from_text("corrupted") } else { body })
}

proc bctl_refusal(c: xp.Case, label: Str) -> Result[Unit, Error] {
  let host = triple(c)?
  let top = f"bctl-1.0.0-{host}"
  let script = b.program("bctl", "x")
  let held = f"release-{SHA}"
  let image = f"base-image-{host}.zip"
  let archive_entry = rig.file(f"{top}/bin/bctl", script, 0o755)
  match label {
    "bad digest" => b.bctl_release(c, b.Bctl(sums_digest: b.ONES))
    "unlisted" => b.bctl_release(c, b.Bctl(sums_lines: named(image, b.ZEROS).set(f"{top}.tar.xz", b.ZEROS), archive: b.bytes_of("")))
    "no archive" => b.bctl_release(c, b.Bctl(sums_lines: named(image, b.ZEROS)))
    "two images" => b.bctl_release(c, b.Bctl(sums_lines: named(f"{top}.tar.xz", b.ZEROS).set(f"a-{host}.zip", b.ZEROS).set(f"b-{host}.zip", b.ZEROS)))
    "download" => {
      b.bctl_release(c)?
      b.gh_serve(c, held, f"{top}.tar.xz", null)
    }
    "invalid path" => b.bctl_release(c, b.Bctl(members: [archive_entry, rig.file("../evil", b.bytes_of("x"), 0o755)]))
    "unextractable" => b.bctl_release(c, b.Bctl(members: [archive_entry, rig.fifo("pipe")]))
    "two tops" => b.bctl_release(c, b.Bctl(members: [archive_entry, rig.file("extra", b.bytes_of("x"), 0o755)]))
    "no program" => b.bctl_release(c, b.Bctl(members: [rig.file(f"{top}/bin/other", script, 0o755)]))
    "not executable" => b.bctl_release(c, b.Bctl(members: [rig.file(f"{top}/bin/bctl", script, 0o644)]))
    "top is a file" => b.bctl_release(c, b.Bctl(members: [rig.file(top, script, 0o755)]))
    "top is a link" => b.bctl_release(c, b.Bctl(members: [rig.sym(top, ".", 0o755)]))
    "image download" => b.bctl_release(c, b.Bctl(serve_image: false))
    "image pull" => b.bctl_release(c, b.Bctl(image_fail: true))
    "doctor" => b.bctl_release(c, b.Bctl(doctor_fail: true))
    "release gone" => b.fake_gh(c, [])
    "listing fails" => b.fake_gh(c, [held], false)
    else => xp.fail(f"unknown refusal {label}")
  }
}

proc bctl_acts(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  let host = triple(c)?
  let data = home(c, ".local/share/bctl")
  match name {
    "bctl_fresh" => {
      b.bctl_release(c)?
      let old = fp"{data}/releases/release-{b.repeated("c", 40)}-{host}"
      fp"{old}/bin".mkdir(parents: true)?
      fp"{data}/releases/.bctl.stale".mkdir(parents: true)?
      fp"{data}/releases/notes".mkdir(parents: true)
    }
    "bctl_newer" => {
      let second = f"release-{OTHER}"
      b.bctl_release(c, b.Bctl(tag: second, version: "2.0.0", tags: [second, f"release-{SHA}"]))
    }
    "bctl_forgotten" => home(c, ".local/state/dl/bctl").unlink()
    "pin_bctl_held" => {
      let held = f"release-{SHA}"
      let newer = f"release-{OTHER}"
      b.bctl_release(c, b.Bctl(tag: held))?
      b.bctl_release(c, b.Bctl(tag: newer, version: "2.0.0", tags: [newer, held]))?
      let asset = f"bctl-1.0.0-{host}.tar.xz"
      pin_build(c, "bctl", held, asset, b.digest(fp"{c.root}/gh-served/{held}/{asset}".read_bytes()?), "joshuarli/bctl")
    }
    "bctl_default" => b.bctl_release(c)
    "bctl_gh_only" => b.fake_gh(c, [f"release-{SHA}"])
    "bctl_refusal" => bctl_refusal(c, kit.str_of(arg)?)
    "bctl_busy" => {
      b.bctl_release(c)?
      let busy = fp"{data}/releases/release-{b.repeated("d", 40)}-{host}"
      fp"{busy}/bin".mkdir(parents: true)?
      fp"{data}/releases/release-{b.repeated("e", 40)}-{host}/bin".mkdir(parents: true)?
      let started = process.spawn(process.command_argv("sh", ["sh", "-c", "sleep 60; true", "sh", f"{busy}/bin/bctl"]))?
      fp"{c.scratch}/runner.pid".write(f"{started.pid}")
    }
    "bctl_launcher" => {
      let launcher = home(c, ".local/bin/bctl")
      launcher.parent().mkdir(parents: true)?
      launcher.write("#!/bin/sh\n", 0o755)
    }
    else => ctrs_acts(c, name, arg)
  }
}

proc ctrs_codesign(c: xp.Case, verify: Int = 0, entitled: Bool = true, entitlement_status: Int = 0) -> Result[Unit, Error] {
  let shown = if entitled { "printf \"<key>com.apple.security.virtualization</key>\\n\"" } else { "printf \"<plist/>\\n\"" }
  rig.script(c, "bin/codesign", f"#!/bin/sh\nprintf 'codesign %s\\n' \"$*\" >> '{commands_log(c)}'\ncase \"$1\" in\n  --verify) exit {verify} ;;\n  -d) {shown}; exit {entitlement_status} ;;\nesac\n")
}

proc ctrs_guest_files(c: xp.Case, form: Str) -> Result[Bytes, Error] {
  let members = [rig.file("Image", b.bytes_of("image"), 0o644), rig.file("initramfs.cpio", b.bytes_of("cpio"), 0o644), rig.file("data.img", b.bytes_of("data"), 0o644)]
  if form == "zip" { return rig.packed(c, members, .Gzip) }
  rig.packed(c, [rig.file(each.name, each.data, 0o755) for each in members], .Xz)
}

type Ctrs = {tag: Str = "release-" + SHA, pin: Str = "{}", sums_digest: Str = "", archives: Map[Bytes] = {}, serve: Bool = true, sums: Bool = true, status: Map[Int] = {},
             guest: Bytes? = null, digests: Map[Str] = {}, raw_pin: Str? = null, form: Str = "zip"}

proc ctrs_asset(name: Str, digest: Str) -> Map[Any] {
  var found: Map[Any] = {}
  found = found.set("archive", name)
  found.set("sha256", digest)
}

proc ctrs_release(c: xp.Case, options: Ctrs = Ctrs()) -> Result[Unit, Error] {
  let host = triple(c)?
  let base = f"https://github.com/joshuarli/ctrs/releases/download/{options.tag}/"
  let guest_form = if options.form == "zip" { "tar.gz" } else { "tar.xz" }
  let binary = f"ctrs-{host}.{options.form}"
  let init = f"ctrs-init-{host}.{options.form}"
  let guest_name = f"ctrs-guest.{guest_form}"
  var bodies: Map[Bytes] = {}
  bodies = bodies.set(binary, b.archived(c, [rig.file(f"ctrs-{host}", b.program("ctrs", options.tag), 0o755)], options.form)?)
  bodies = bodies.set(init, b.archived(c, [rig.file(f"ctrs-init-{host}", b.program("ctrs-init", options.tag), 0o755)], options.form)?)
  bodies = bodies.set(guest_name, options.guest ?? ctrs_guest_files(c, options.form)?)
  for pair in options.archives { bodies = bodies.set(pair.key, pair.value) }
  var listed: Map[Str] = {}
  for pair in bodies { listed = listed.set(pair.key, options.digests.get(pair.key) ?? b.digest(pair.value)) }
  let on_linux = "linux" in host
  var other: Map[Any] = {}
  other = other.set("binary", ctrs_asset("ctrs-aarch64-unknown-linux-musl.zip", b.ZEROS))
  var targets: Map[Any] = {}
  targets = targets.set("aarch64-unknown-linux-musl", other)
  var entry: Map[Any] = {}
  entry = entry.set("binary", ctrs_asset(binary, listed.get(binary)?))
  if on_linux { entry = entry.set("init", ctrs_asset(init, listed.get(init)?)) }
  targets = targets.set(host, entry)
  var document: Map[Any] = {}
  document = document.set("schema", 1).set("repo", "joshuarli/ctrs").set("tag", options.tag).set("release_url", base).set("targets", targets)
  document = document.set("guest", ctrs_asset(guest_name, listed.get(guest_name)?))
  let changes = json.decode(options.pin)?.require(Map[Any])?
  for pair in changes {
    if pair.value == null { document = document.remove(pair.key) } else { document = document.set(pair.key, pair.value) }
  }
  let location = fp"{c.root}/ctrs.pin.json"
  location.write(options.raw_pin ?? json.encode(document)?)?
  rig.setenv(c, "USR_CTRS_RELEASE_PIN", location.display())?
  if options.serve {
    for pair in bodies {
      if pair.key in options.status { rig.refuse(c, f"{base}{pair.key}", options.status.get(pair.key)?)? } else { rig.put(c, f"{base}{pair.key}", pair.value)? }
    }
  }
  if options.sums {
    var text = ""
    for pair in listed { text += (if options.sums_digest != "" { options.sums_digest } else { pair.value }) + "  " + pair.key + "\n" }
    rig.put(c, f"{base}SHA256SUMS", b.bytes_of(text))?
  }
  Ok()
}

proc ctrs_refusal(c: xp.Case, label: Str) -> Result[Unit, Error] {
  let host = triple(c)?
  let binary = f"ctrs-{host}.zip"
  let entry = "{\"archive\": \"" + binary + "\", \"sha256\": \"" + b.ZEROS + "\"}"
  let targets = "\"targets\": {\"" + host + "\": "
  match label {
    "unreadable" => ctrs_release(c, Ctrs(raw_pin: ""))
    "not json" => ctrs_release(c, Ctrs(raw_pin: "{"))
    "not an object" => ctrs_release(c, Ctrs(raw_pin: "[]"))
    "extra key" => ctrs_release(c, Ctrs(pin: "{\"extra\": 1}"))
    "missing key" => ctrs_release(c, Ctrs(pin: "{\"guest\": null}"))
    "schema" => ctrs_release(c, Ctrs(pin: "{\"schema\": 2}"))
    "repo" => ctrs_release(c, Ctrs(pin: "{\"repo\": \"x/y\"}"))
    "tag" => ctrs_release(c, Ctrs(pin: "{\"tag\": \"v1\"}"))
    "tag type" => ctrs_release(c, Ctrs(pin: "{\"tag\": 7}"))
    "url scheme" => ctrs_release(c, Ctrs(pin: "{\"release_url\": \"ftp://x/\"}"))
    "url slash" => ctrs_release(c, Ctrs(pin: "{\"release_url\": \"https://x\"}"))
    "targets empty" => ctrs_release(c, Ctrs(pin: "{\"targets\": {}}"))
    "targets type" => ctrs_release(c, Ctrs(pin: "{\"targets\": []}"))
    "target type" => ctrs_release(c, Ctrs(pin: "{" + targets + "1}}"))
    "target no binary" => ctrs_release(c, Ctrs(pin: "{" + targets + "{\"init\": " + entry + "}}}"))
    "target extra" => ctrs_release(c, Ctrs(pin: "{" + targets + "{\"binary\": " + entry + ", \"x\": 1}}}"))
    "asset type" => ctrs_release(c, Ctrs(pin: "{" + targets + "{\"binary\": 1}}}"))
    "asset keys" => ctrs_release(c, Ctrs(pin: "{" + targets + "{\"binary\": {\"archive\": \"" + binary + "\"}}}}"))
    "asset name type" => ctrs_release(c, Ctrs(pin: "{" + targets + "{\"binary\": {\"archive\": 5, \"sha256\": \"" + b.ZEROS + "\"}}}}"))
    "asset name null" => ctrs_release(c, Ctrs(pin: "{" + targets + "{\"binary\": {\"archive\": null, \"sha256\": \"" + b.ZEROS + "\"}}}}"))
    "asset name slash" => ctrs_release(c, Ctrs(pin: "{" + targets + "{\"binary\": {\"archive\": \"a/b\", \"sha256\": \"" + b.ZEROS + "\"}}}}"))
    "asset name dot" => ctrs_release(c, Ctrs(pin: "{" + targets + "{\"binary\": {\"archive\": \".x\", \"sha256\": \"" + b.ZEROS + "\"}}}}"))
    "asset name empty" => ctrs_release(c, Ctrs(pin: "{" + targets + "{\"binary\": {\"archive\": \"\", \"sha256\": \"" + b.ZEROS + "\"}}}}"))
    "asset digest" => ctrs_release(c, Ctrs(pin: "{" + targets + "{\"binary\": {\"archive\": \"" + binary + "\", \"sha256\": \"ABC\"}}}}"))
    "init asset" => ctrs_release(c, Ctrs(pin: "{" + targets + "{\"binary\": " + entry + ", \"init\": {\"archive\": \"q\"}}}}"))
    "guest asset" => ctrs_release(c, Ctrs(pin: "{\"guest\": {\"archive\": \"ctrs-guest.tar.gz\"}}"))
    "no host target" => ctrs_release(c, Ctrs(pin: "{\"targets\": {\"aarch64-unknown-linux-musl\": {\"binary\": " + entry + "}}}"))
    "no init" => ctrs_release(c, Ctrs(pin: "{" + targets + "{\"binary\": " + entry + "}}}"))
    "no sums" => ctrs_release(c, Ctrs(sums: false))
    "unlisted" => ctrs_release(c, Ctrs(sums_digest: b.ONES))
    "download" => ctrs_release(c, Ctrs(status: named_status(binary, 404)))
    "unserved" => ctrs_release(c, Ctrs(serve: false))
    "served digest" => ctrs_release(c, Ctrs(archives: named_body(binary, b.bytes_of("changed")), digests: named(binary, b.digest(b.bytes_of("pinned")))))
    "member" => ctrs_release(c, Ctrs(archives: named_body(binary, b.archived(c, [rig.file("other", b.bytes_of("x"), 0o755)], "zip")?)))
    "not a zip" => ctrs_release(c, Ctrs(archives: named_body(binary, b.bytes_of("plain"))))
    else => xp.fail(f"unknown refusal {label}")
  }
}

proc named_status(key: Str, value: Int) -> Map[Int] {
  let found: Map[Int] = {}
  found.set(key, value)
}

proc named_body(key: Str, value: Bytes) -> Map[Bytes] {
  let found: Map[Bytes] = {}
  found.set(key, value)
}

proc ctrs_acts(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  let host = triple(c)?
  let second = f"release-{OTHER}"
  let guest = home(c, ".local/share/ctrs/guest")
  match name {
    "ctrs_fresh" => {
      fp"{c.root}/guest-elsewhere".remove()?
      ctrs_codesign(c)?
      ctrs_release(c)
    }
    "ctrs_newer" => ctrs_release(c, Ctrs(tag: second))
    "ctrs_damaged" => {
      if platform_of(c)? == "darwin" { fp"{guest}/Image".unlink() } else { home(c, ".local/bin/ctrs-init").unlink() }
    }
    "ctrs_foreign_client" => {
      home(c, ".local/bin/ctrs-client").unlink()?
      home(c, ".local/bin/ctrs-client").symlink(to: Path("elsewhere"))
    }
    "ctrs_tar_xz" => {
      ctrs_codesign(c)?
      ctrs_release(c, Ctrs(form: "tar.xz"))
    }
    "ctrs_refusal" => ctrs_refusal(c, kit.str_of(arg)?)
    "ctrs_relative_pin" => rig.setenv(c, "USR_CTRS_RELEASE_PIN", "relative.json")
    "ctrs_guest" => {
      ctrs_codesign(c)?
      let label = kit.str_of(arg)?
      let body = if label == "guest files" { rig.packed(c, [rig.file("Image", b.bytes_of("i"), 0o644)], .Gzip)? } else { b.bytes_of("plain") }
      ctrs_release(c, Ctrs(guest: body))
    }
    "ctrs_signing" => {
      match kit.str_of(arg)? {
        "signature" => {
          ctrs_codesign(c, verify: 1)?
          ctrs_release(c)
        }
        "entitlement" => {
          ctrs_codesign(c, entitled: false)?
          ctrs_release(c)
        }
        "entitlement status" => {
          ctrs_codesign(c, entitlement_status: 1)?
          ctrs_release(c)
        }
        else => {
          ctrs_codesign(c)?
          ctrs_release(c, Ctrs(archives: named_body(f"ctrs-{host}.zip", b.archived(c, [rig.file("x", b.bytes_of("x"), 0o755)], "zip")?)))
        }
      }
    }
    "ctrs_release_only" => ctrs_release(c)
    "ctrs_codesigned" => {
      ctrs_codesign(c)?
      ctrs_release(c)
    }
    "ctrs_lose_override_image" => fp"{c.root}/guest-elsewhere/Image".unlink()
    "ctrs_stale_staging" => {
      ctrs_codesign(c)?
      ctrs_release(c)?
      let share = home(c, ".local/share/ctrs")
      let staging = fp"{share}/.tmpAb12Cd"
      fp"{staging}/nested".mkdir(parents: true)?
      let image = fp"{staging}/data.img"
      image.write("")?
      image.truncate(1024 * 1024 * 1024 * 1024)?
      file_at(fp"{staging}/nested/partial", "partial")?
      file_at(fp"{share}/notes", "keep")?
      fp"{share}/.tmpABC".mkdir(parents: true)?
      file_at(fp"{share}/.tmpNotes", "keep")?
      let bin = home(c, ".local/bin")
      file_at(fp"{bin}/.ctrs.Ab12Cd.tmp", "partial")?
      link_at(fp"{bin}/.old-link.Xy12Z9.tmp", fp"{c.root}/partial-target")?
      file_at(fp"{bin}/.foreign.tmp", "keep")?
      file_at(fp"{bin}/.foreign.123.top", "keep")?
      file_at(fp"{bin}/.tmpNotes", "keep")?
      fp"{bin}/.directory.Stage1.tmp".mkdir(parents: true)?
      Ok()
    }
    else => ffmpeg_acts(c, name, arg)
  }
}

proc json_map(text: Str) -> Result[Map[Any], Error] {
  Ok(json.decode(text)?.require(Map[Any])?)
}

proc ffmpeg_extra(name: Str, kind: Str, text: Str) -> List[b.Extra] {
  [b.Extra(name: name, kind: kind, text: text)]
}

proc ffmpeg_refusal(c: xp.Case, label: Str) -> Result[Unit, Error] {
  let platform = platform_of(c)?
  var spec = b.runtime(platform, b.R1, "9.0.2")
  var options = b.Ffmpeg()
  let evil = "lib/evil"
  match label {
    "bad digest" => { options = b.Ffmpeg(sums_digest: b.ONES) }
    "download" => { options = b.Ffmpeg(status: 500) }
    "wrong release manifest" => { spec = {...spec, release_overrides: json_map("{\"source_revision\": \"ffffffffffffffffffffffffffffffffffffffff\"}")?} }
    "producer commit" => { spec = {...spec, overrides: json_map("{\"producer\": {\"commit\": \"ffffffffffffffffffffffffffffffffffffffff\"}}")?} }
    "archive name" => { spec = {...spec, overrides: json_map("{\"release\": {\"archive\": \"other\"}}")?} }
    "ffmpeg version" => { spec = {...spec, overrides: json_map("{\"sources\": {\"ffmpeg\": {\"version\": \"9.0.1\"}}}")?} }
    "ffmpeg sources missing" => { spec = {...spec, overrides: json_map("{\"sources\": {\"ffmpeg\": 3}}")?} }
    "target" => { spec = {...spec, overrides: json_map("{\"target\": \"other\"}")?} }
    "profile" => { spec = {...spec, overrides: json_map("{\"profile\": \"full\"}")?} }
    "missing library" => { spec = {...spec, omit: ["libswscale"]} }
    "wrong identity" => {
      let identity: Map[Str] = {}
      spec = {...spec, identity: identity.set("libavutil", if platform == "linux" { "libavutil.so.99" } else { "@rpath/libavutil.99.dylib" })}
    }
    "wrong sha" => {
      let shas: Map[Str] = {}
      spec = {...spec, manifest_sha: shas.set("libavcodec", b.ZEROS)}
    }
    "changed library" => { spec = {...spec, corrupt: ["libavformat"]} }
    "missing program" => { spec = {...spec, programs: spec.programs.remove("ffprobe")} }
    "program fails" => { spec = {...spec, programs: spec.programs.set("ffmpeg", "#!/bin/sh\necho 'libva.so.2: not found' >&2\nexit 3\n")} }
    "silent failure" => { spec = {...spec, programs: spec.programs.set("ffprobe", "#!/bin/sh\nexit 4\n")} }
    "bundled libva" => { spec = {...spec, bundled: ["libva"]} }
    "unsafe link" => { spec = {...spec, extra: ffmpeg_extra(evil, "link", "../bin/ffmpeg")} }
    "absolute link" => { spec = {...spec, extra: ffmpeg_extra(evil, "link", "/etc/passwd")} }
    "escaping link" => { spec = {...spec, extra: ffmpeg_extra(evil, "link", "../../../../x")} }
    "dangling link" => { spec = {...spec, extra: ffmpeg_extra(evil, "link", "gone")} }
    "link cycle" => { spec = {...spec, extra: ffmpeg_extra("lib/a", "link", "b") + ffmpeg_extra("lib/b", "link", "a")} }
    "link outside lib" => { spec = {...spec, extra: ffmpeg_extra("bin/evil", "link", "ffmpeg")} }
    "hard link" => { spec = {...spec, extra: ffmpeg_extra("lib/hard", "hardlink", "bin/ffmpeg")} }
    "fifo" => { spec = {...spec, extra: ffmpeg_extra("lib/pipe", "fifo", "")} }
    "traversal" => { spec = {...spec, extra: ffmpeg_extra("../escape", "raw", "x")} }
    "absolute member" => { spec = {...spec, extra: ffmpeg_extra("/abs/escape", "raw", "x")} }
    "outside top" => { spec = {...spec, extra: ffmpeg_extra("other/x", "raw", "x")} }
    "duplicate" => { spec = {...spec, extra: ffmpeg_extra("bin/ffmpeg", "file", "again")} }
    "below a file" => { spec = {...spec, extra: ffmpeg_extra("bin/ffmpeg/inner", "file", "x")} }
    else => { xp.fail(f"unknown refusal {label}")? }
  }
  let _ = b.ffmpeg_with(c, spec, options)?
  Ok()
}

proc ffmpeg_retired(c: xp.Case) -> Result[Unit, Error] {
  let host = triple(c)?
  let ffmpeg = fp"{c.root}/home/.local/share/ffmpeg"
  let elsewhere = fp"{c.root}/elsewhere"
  for name in [f"20241231-{host}", f"20250101-r2-{host}", f"{b.R3}-{host}", f"{b.R3}-{host}-runtime", ".ffmpeg.stale"] {
    file_at(fp"{ffmpeg}/releases/{name}/file", name)?
  }
  for name in ["kept-dir", "20241231-other-triple", f"{b.R3}-{host}-runtime-extra"] { fp"{ffmpeg}/releases/{name}".mkdir(parents: true)? }
  file_at(fp"{ffmpeg}/releases/loose-file")?
  fp"{ffmpeg}/releases/20241231-link".symlink(to: elsewhere)
}

proc ffmpeg_layout(c: xp.Case, label: Str) -> Result[Unit, Error] {
  let host = triple(c)?
  let home_dir = fp"{c.root}/home"
  let ffmpeg = fp"{home_dir}/.local/share/ffmpeg"
  let bin_dir = fp"{home_dir}/.local/bin"
  let elsewhere = fp"{c.root}/elsewhere"
  elsewhere.mkdir(parents: true)?
  let _ = b.ffmpeg_release(c)?
  bin_dir.mkdir(parents: true)?
  match label {
    "launcher file" => file_at(fp"{bin_dir}/ffmpeg")
    "launcher elsewhere" => link_at(fp"{bin_dir}/ffprobe", elsewhere)
    "launcher through a missing current" => link_at(fp"{bin_dir}/ffmpeg", fp"{ffmpeg}/current/bin/other")
    "releases file" => file_at(fp"{ffmpeg}/releases")
    "releases link" => link_at(fp"{ffmpeg}/releases", elsewhere)
    "current directory" => fp"{ffmpeg}/current".mkdir(parents: true)
    "current file" => file_at(fp"{ffmpeg}/current")
    "release is a file" => file_at(b.ffmpeg_files(c)?)
    "release is a link" => link_at(b.ffmpeg_files(c)?, elsewhere)
    "pin names no release" => file_at(fp"{ffmpeg}/pins/player", "nonsense\n")
    "retired and foreign releases" => ffmpeg_retired(c)
    "pins keep their releases" => {
      file_at(fp"{ffmpeg}/pins/player", f"{b.R3}\n20250101\n")?
      file_at(fp"{ffmpeg}/pins/empty", "")?
      fp"{ffmpeg}/pins/folder".mkdir()?
      ffmpeg_retired(c)
    }
    "migrating from a static release" => {
      let old = fp"{ffmpeg}/releases/20241231-{host}"
      file_at(fp"{old}/bin/ffmpeg", "old")?
      fp"{ffmpeg}/current".symlink(to: old)?
      fp"{bin_dir}/ffmpeg".symlink(to: fp"{ffmpeg}/current/bin/ffmpeg")?
      fp"{bin_dir}/ffprobe".symlink(to: fp"{ffmpeg}/current/bin/ffprobe")
    }
    "dangling current" => link_at(fp"{ffmpeg}/current", fp"{ffmpeg}/releases/vanished")
    "launchers into a release" => link_at(fp"{bin_dir}/ffmpeg", fp"{ffmpeg}/releases/{b.R2}-{host}-runtime/bin/ffmpeg")
    "unrelated state" => file_at(fp"{home_dir}/.local/state/dl/ffmpeg", "stale")
    else => xp.fail(f"unknown layout {label}")
  }
}

proc ffmpeg_acts(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  match name {
    "ffmpeg_fresh" => {
      let _ = b.ffmpeg_release(c)?
      Ok()
    }
    "ffmpeg_newer" => {
      let _ = b.ffmpeg_release(c, b.Ffmpeg(tag: b.R2, tags: [[b.R2, "2026-02-02T00:00:00Z"], [b.R1, "2026-01-02T00:00:00Z"]]))?
      Ok()
    }
    "ffmpeg_damaged" => {
      let file_name = if platform_of(c)? == "darwin" { "libavcodec.63.1.102.dylib" } else { "libavcodec.so.63.1.102" }
      let library = fp"{b.ffmpeg_files(c, b.R2)?.display()}/lib/{file_name}"
      library.write(bytes.concat([library.read_bytes()?, b.bytes_of("x")]))
    }
    "ffmpeg_forgotten" => {
      fp"{c.root}/home/.local/state/dl/ffmpeg".unlink()?
      fp"{c.root}/home/.local/bin/ffprobe".unlink()
    }
    "ffmpeg_refusal" => ffmpeg_refusal(c, kit.str_of(arg)?)
    "ffmpeg_layout" => ffmpeg_layout(c, kit.str_of(arg)?)
    "ffmpeg_unsigned" => {
      let _ = b.ffmpeg_release(c)?
      signing(c).write("1")
    }
    "ffmpeg_unusable" => {
      match kit.str_of(arg)? {
        "no feed" => rig.unserve(c, f"https://github.com/{b.FFMPEG}/releases.atom")
        "empty feed" => rig.feed(c, b.FFMPEG, [])
        "no checksums" => {
          let _ = b.ffmpeg_release(c, b.Ffmpeg(tag: b.R2, sums: false, tags: [[b.R2, "2026-02-02T00:00:00Z"]]))?
          Ok()
        }
        else => {
          let _ = b.ffmpeg_release(c, b.Ffmpeg(tag: b.R2, listed: false, tags: [[b.R2, "2026-02-02T00:00:00Z"], [b.R1, "2026-01-02T00:00:00Z"]]))?
          Ok()
        }
      }
    }
    else => player_acts(c, name, arg)
  }
}

type Scalar = {numeric: Bool, text: Str = "", number: Int = 0}
type Entry = {key: Str, kind: Str, text: Str = "", number: Int = 0, scalars: List[Scalar] = [], inner: Str = ""}
type Obj = {tag: Str, text: Str = "", number: Int = 0, refs: List[Int] = [], values: List[Int] = []}
type Pool = {objects: List[Obj], table: Map[Int]}
type Interned = {pool: Pool, ref: Int}

proc p_str(key: Str, text: Str) -> Entry {
  Entry(key: key, kind: "str", text: text)
}

proc p_int(key: Str, number: Int) -> Entry {
  Entry(key: key, kind: "int", number: number)
}

proc p_list(key: Str, scalars: List[Scalar]) -> Entry {
  Entry(key: key, kind: "list", scalars: scalars)
}

proc p_dict(key: Str, inner: Str, text: Str) -> Entry {
  Entry(key: key, kind: "dict", inner: inner, text: text)
}

proc s_int(number: Int) -> Scalar {
  Scalar(numeric: true, number: number)
}

proc s_str(text: Str) -> Scalar {
  Scalar(numeric: false, text: text)
}

proc by_key(entries: List[Entry]) -> List[Entry] {
  let keys = [each.key for each in entries] |> sort() |> collect()
  [[each for each in entries if each.key == key][0] for key in keys]
}

proc xml_escape(text: Str) -> Str {
  text.replace("&", with: "&amp;").replace("<", with: "&lt;").replace(">", with: "&gt;")
}

proc xml_scalar(scalar: Scalar, tabs: Str) -> Str {
  if scalar.numeric { f"{tabs}<integer>{scalar.number}</integer>\n" } else { f"{tabs}<string>{xml_escape(scalar.text)}</string>\n" }
}

proc xml_entry(entry: Entry) -> Str {
  var out = f"\t<key>{xml_escape(entry.key)}</key>\n"
  match entry.kind {
    "str" => { out += f"\t<string>{xml_escape(entry.text)}</string>\n" }
    "int" => { out += f"\t<integer>{entry.number}</integer>\n" }
    "list" => {
      out += "\t<array>\n"
      for each in entry.scalars { out += xml_scalar(each, "\t\t") }
      out += "\t</array>\n"
    }
    else => { out += f"\t<dict>\n\t\t<key>{xml_escape(entry.inner)}</key>\n\t\t<string>{xml_escape(entry.text)}</string>\n\t</dict>\n" }
  }
  out
}

proc xml_plist(entries: List[Entry]) -> Bytes {
  var out = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n"
  if entries.len() == 0 {
    out += "<dict/>\n"
  } else {
    out += "<dict>\n"
    for each in by_key(entries) { out += xml_entry(each) }
    out += "</dict>\n"
  }
  b.bytes_of(out + "</plist>\n")
}

proc scalar_obj(scalar: Scalar) -> Obj {
  if scalar.numeric { Obj(tag: "int", number: scalar.number) } else { Obj(tag: "str", text: scalar.text) }
}

proc intern(pool: Pool, obj: Obj) -> Interned {
  let key = if obj.tag == "str" { "s:" + obj.text } else { f"i:{obj.number}" }
  if key in pool.table { return Interned(pool: pool, ref: pool.table.get(key) ?? 0) }
  let ref = pool.objects.len()
  Interned(pool: Pool(objects: pool.objects.push(obj), table: pool.table.set(key, ref)), ref: ref)
}

proc width_of(count: Int) -> Int {
  if count < 256 { 1 } else if count < 65536 { 2 } else if count < 4294967296 { 4 } else { 8 }
}

proc size_head(token: Int, size: Int) -> Result[Bytes, Error] {
  if size < 15 { return Ok(bytes.pack_be(token + size, 1)?) }
  let width = width_of(size)
  let marker = if width == 1 { 16 } else if width == 2 { 17 } else { 18 }
  Ok(bytes.concat([bytes.pack_be(token + 15, 1)?, bytes.pack_be(marker, 1)?, bytes.pack_be(size, width)?]))
}

proc utf16_units(raw: Bytes) -> Result[List[Int], Error] {
  var units: List[Int] = []
  var at = 0
  while at < raw.len() {
    let lead = bytes.unpack_be(raw, 1, at)?
    if lead < 128 {
      units = units.push(lead)
      at += 1
    } else if lead < 224 {
      units = units.push((lead - 192) * 64 + (bytes.unpack_be(raw, 1, at + 1)? - 128))
      at += 2
    } else if lead < 240 {
      units = units.push((lead - 224) * 4096 + (bytes.unpack_be(raw, 1, at + 1)? - 128) * 64 + (bytes.unpack_be(raw, 1, at + 2)? - 128))
      at += 3
    } else {
      let point = (lead - 240) * 262144 + (bytes.unpack_be(raw, 1, at + 1)? - 128) * 4096 + (bytes.unpack_be(raw, 1, at + 2)? - 128) * 64 + (bytes.unpack_be(raw, 1, at + 3)? - 128) - 65536
      units = units.push(55296 + point / 1024)
      units = units.push(56320 + point % 1024)
      at += 4
    }
  }
  Ok(units)
}

proc is_ascii(raw: Bytes) -> Result[Bool, Error] {
  for at in range(raw.len()) { if bytes.unpack_be(raw, 1, at)? >= 128 { return Ok(false) } }
  Ok(true)
}

proc ref_bytes(refs: List[Int], width: Int) -> Result[Bytes, Error] {
  bytes.concat([bytes.pack_be(each, width)? for each in refs])
}

proc object_bytes(obj: Obj, width: Int) -> Result[Bytes, Error] {
  match obj.tag {
    "str" => {
      let raw = bytes.from_text(obj.text)
      if is_ascii(raw)? { return Ok(bytes.concat([size_head(80, raw.len())?, raw])) }
      let units = utf16_units(raw)?
      Ok(bytes.concat([size_head(96, units.len())?, bytes.concat([bytes.pack_be(each, 2)? for each in units])]))
    }
    "int" => {
      let size = width_of(obj.number)
      let marker = if size == 1 { 16 } else if size == 2 { 17 } else if size == 4 { 18 } else { 19 }
      Ok(bytes.concat([bytes.pack_be(marker, 1)?, bytes.pack_be(obj.number, size)?]))
    }
    "list" => Ok(bytes.concat([size_head(160, obj.refs.len())?, ref_bytes(obj.refs, width)?]))
    else => Ok(bytes.concat([size_head(208, obj.refs.len())?, ref_bytes(obj.refs, width)?, ref_bytes(obj.values, width)?]))
  }
}

proc bplist(entries: List[Entry]) -> Result[Bytes, Error] {
  let ordered = by_key(entries)
  var pool = Pool(objects: [Obj(tag: "dict")], table: {})
  var key_refs: List[Int] = []
  for each in ordered {
    let made = intern(pool, Obj(tag: "str", text: each.key))
    pool = made.pool
    key_refs = key_refs.push(made.ref)
  }
  var value_refs: List[Int] = []
  for each in ordered {
    if each.kind == "list" {
      let index = pool.objects.len()
      pool = Pool(objects: pool.objects.push(Obj(tag: "list")), table: pool.table)
      var refs: List[Int] = []
      for scalar in each.scalars {
        let made = intern(pool, scalar_obj(scalar))
        pool = made.pool
        refs = refs.push(made.ref)
      }
      let objects = pool.objects
      pool = Pool(objects: objects[0..index] + [Obj(tag: "list", refs: refs)] + objects[index + 1..objects.len()], table: pool.table)
      value_refs = value_refs.push(index)
    } else {
      let made = intern(pool, if each.kind == "int" { Obj(tag: "int", number: each.number) } else { Obj(tag: "str", text: each.text) })
      pool = made.pool
      value_refs = value_refs.push(made.ref)
    }
  }
  let objects = [Obj(tag: "dict", refs: key_refs, values: value_refs)] + pool.objects[1..pool.objects.len()]
  let width = width_of(objects.len())
  var chunks: List[Bytes] = [b.bytes_of("bplist00")]
  var offset = 8
  var offsets: List[Int] = []
  for obj in objects {
    let data = object_bytes(obj, width)?
    offsets = offsets.push(offset)
    offset += data.len()
    chunks = chunks.push(data)
  }
  let offset_width = width_of(offset)
  for each in offsets { chunks = chunks.push(bytes.pack_be(each, offset_width)?) }
  chunks = chunks.push(bytes.zero(6)?)
  chunks = chunks.push(bytes.concat([bytes.pack_be(offset_width, 1)?, bytes.pack_be(width, 1)?, bytes.pack_be(objects.len(), 8)?, bytes.pack_be(0, 8)?, bytes.pack_be(offset, 8)?]))
  Ok(bytes.concat(chunks))
}

type Player = {tag: Str = "v1", pin: Str = "9.0.2+" + b.R1, declared: Bool = true, etag: Str = "\"one\"", body: Bytes? = null, extension: Str = "", sums_digest: Str = "", sums: Bool = true,
               status: Int = 0, tags: List[List[Str]]? = null, feed: Bool = true, program: Str? = null, members: List[rig.Member]? = null, readme: Str? = null, plist: Bytes? = null,
               unranged: Int = 0, vendored: Bool = false}

proc player_runtime(options: Player) -> List[Entry] {
  let name = [p_str("CFBundleName", "Player")]
  if options.declared { name + [p_str("PlayerFFmpegRuntime", options.pin)] } else { name }
}

proc digest_line(name: Str, digest: Str) -> Map[Str] {
  let found: Map[Str] = {}
  found.set(name, digest)
}

proc player_release(c: xp.Case, options: Player = Player()) -> Result[Str, Error] {
  let repository = "joshuarli/play"
  if options.feed { rig.feed(c, repository, options.tags ?? [[options.tag, "2026-01-02T00:00:00Z"]])? }
  let script = b.bytes_of(options.program ?? "#!/bin/sh\nprintf 'player %s\\n' \"$*\" >> \"$HOME/../commands.log\"\nexit 0\n")
  let darwin = platform_of(c)? == "darwin"
  var stem = "player-x86_64-linux-musl"
  var kind = if options.extension == "" { if options.vendored { "tar.xz" } else { "tar.gz" } } else { options.extension }
  var packed = b.bytes_of("")
  if darwin {
    stem = "Player-aarch64-apple-darwin"
    kind = if options.extension == "" { if options.vendored { "tar.xz" } else { "zip" } } else { options.extension }
    let info = options.plist ?? xml_plist(player_runtime(options))
    let content = options.members ?? [rig.file("Player.app/Contents/MacOS/player", script, 0o755), rig.file("Player.app/Contents/Info.plist", info, 0o644)]
    packed = b.archived(c, content, if kind == "zip" { "zip" } else { "tar.xz" })?
  } else {
    let text = options.readme ?? (if options.declared { f"FFmpeg runtime: {options.pin}\n" } else { "" })
    let content = options.members ?? (if options.vendored {
      [rig.file("README", b.bytes_of(text), 0o644), rig.file("bin/player", script, 0o755),
       rig.file("lib/librust_fontconfig.so.5.0.2", b.bytes_of("lib"), 0o644), rig.file("licenses/FFmpeg-COPYING.LGPLv2.1", b.bytes_of("lgpl"), 0o644)]
    } else {
      [rig.file("player", script, 0o755), rig.file("README", b.bytes_of(text), 0o644)]
    })
    if kind == "tar.xz" { packed = b.archived(c, content, "tar.xz")? } else { packed = rig.packed(c, [{...each, mode: 0o644} for each in content], .Gzip)? }
  }
  packed = options.body ?? packed
  let name = f"{stem}.{kind}"
  let base = f"https://github.com/{repository}/releases/download/{options.tag}"
  if options.status != 0 {
    rig.refuse(c, f"{base}/{name}", options.status)?
  } else {
    var extra: Map[Any] = {}
    extra = extra.set("etag", options.etag)
    if options.unranged != 0 { extra = extra.set("status_unranged", options.unranged) }
    rig.put(c, f"{base}/{name}", packed, extra)?
  }
  if options.sums { rig.sums(c, base, digest_line(name, if options.sums_digest != "" { options.sums_digest } else { b.digest(packed) }))? }
  Ok(name)
}

proc player_host(c: xp.Case, platform: Str) -> Result[Unit, Error] {
  use_platform(c, platform)?
  if platform == "linux" { return rig.script(c, "bin/ldd", "#!/bin/sh\nprintf 'musl libc (x86_64)\\n' >&2\nexit 1\n") }
  let log = commands_log(c)
  rig.script(c, "bin/codesign", f"#!/bin/sh\nprintf 'codesign %s\\n' \"$*\" >> '{log}'\ncase \"$*\" in *Player.app*) [ ! -f '{signing(c)}' ] || exit \"$(cat '{signing(c)}')\" ;; esac\ncase \"$*\" in *--force*) [ ! -f '{c.root}/sign-fail' ] || exit 1 ;; esac\n")?
  rig.script(c, "bin/install_name_tool", f"#!/bin/sh\nprintf 'install_name_tool %s\\n' \"$*\" >> '{log}'\n[ ! -f '{c.root}/rpath-fail' ] || exit 1\n")
}

proc served_player(c: xp.Case, options: Player = Player(), spec: b.Runtime? = null) -> Result[Unit, Error] {
  let _ = b.ffmpeg_with(c, spec ?? b.runtime(platform_name_of(c)?, b.R1, "9.0.2"), b.Ffmpeg())?
  let _ = player_release(c, options)?
  Ok()
}

proc platform_name_of(c: xp.Case) -> Result[Str, Error] {
  b.platform_name(c)
}

proc both_tags(second: Str) -> List[List[Str]] {
  [[second, "2026-02-02T00:00:00Z"], [b.R1, "2026-01-02T00:00:00Z"]]
}

proc player_refusal(c: xp.Case, label: Str) -> Result[Unit, Error] {
  let darwin = platform_of(c)? == "darwin"
  let unknown = "9.0.2+release-" + b.repeated("9", 40)
  let home_dir = fp"{c.root}/home"
  var options = Player()
  var spec = b.runtime(platform_name_of(c)?, b.R1, "9.0.2")
  let readme_line = f"FFmpeg runtime: 9.0.2+{b.R1}\n"
  let sizes: List[rig.Member] = []
  match label {
    "no declaration" => { options = Player(declared: false) }
    "malformed declaration" => { options = Player(pin: "nine+release-1") }
    "declaration without a plus" => { options = Player(pin: "9.0.2") }
    "declaration without version" => { options = Player(pin: "+" + b.R1) }
    "two pluses" => { options = Player(pin: f"9.0.2+{b.R1}+x") }
    "dated runtime" => { options = Player(pin: "9.0.2+20250101") }
    "runtime not published" => { options = Player(pin: unknown) }
    "bad digest" => { options = Player(sums_digest: b.ONES) }
    "no checksums" => { options = Player(sums: false) }
    "download" => { options = Player(unranged: 500) }
    "unusable tag" => { options = Player(tag: "-v1", tags: [["-v1", "2026-01-02T00:00:00Z"]]) }
    "program fails" => { options = Player(program: "#!/bin/sh\necho 'no display' >&2\nexit 3\n") }
    "silent program failure" => { options = Player(program: "#!/bin/sh\nexit 4\n") }
    "runtime with a bad library" => { spec = {...spec, omit: ["libswscale"]} }
    "not an archive" => { options = Player(body: b.bytes_of("not a zip"), sums_digest: b.digest(b.bytes_of("not a zip"))) }
    "no executable" => { options = Player(members: [rig.file("Player.app/Contents/Info.plist", xml_plist([]), 0o644)]) }
    "no plist" => { options = Player(members: [rig.file("Player.app/Contents/MacOS/player", b.bytes_of("#!/bin/sh\n"), 0o755)]) }
    "unquoted plist" => { options = Player(plist: b.bytes_of("not xml")) }
    "runtime not a string" => { options = Player(plist: xml_plist([p_int("PlayerFFmpegRuntime", 3)])) }
    "nested declaration" => { options = Player(plist: xml_plist([p_dict("Other", "PlayerFFmpegRuntime", f"9.0.2+{b.R1}")])) }
    "no player" => { options = Player(members: [rig.file("README", b.bytes_of(readme_line), 0o644)]) }
    "no README" => { options = Player(members: [rig.file("player", b.bytes_of("#!/bin/sh\n"), 0o755)]) }
    "empty player" => { options = Player(members: [rig.file("player", b.bytes_of(""), 0o755), rig.file("README", b.bytes_of(readme_line), 0o644)]) }
    "two declarations" => { options = Player(readme: readme_line + readme_line) }
    "indented declaration" => { options = Player(readme: " " + readme_line) }
    "declaration with a space" => { options = Player(readme: "FFmpeg runtime: 9.0.2 +x\n") }
    "carriage return" => { options = Player(readme: f"FFmpeg runtime: 9.0.2+{b.R1}\r\n") }
    else => {}
  }
  served_player(c, options, spec)?
  match label {
    "signature" => signing(c).write("1")?
    "resigning" => fp"{c.root}/sign-fail".write("")?
    "rpath" => fp"{c.root}/rpath-fail".write("")?
    "app is a link" => {
      fp"{home_dir}/Applications".mkdir(parents: true)?
      fp"{home_dir}/Applications/Player.app".symlink(to: c.root)?
    }
    "app without a record" => fp"{home_dir}/Applications/Player.app".mkdir(parents: true)?
    "foreign launcher" => file_at(fp"{home_dir}/.local/bin/player")?
    "launcher is foreign" => link_at(fp"{home_dir}/.local/bin/player", c.root)?
    "current is a directory" => fp"{home_dir}/.local/share/player/current".mkdir(parents: true)?
    "releases is a file" => file_at(fp"{home_dir}/.local/share/player/releases")?
    else => {}
  }
  Ok()
}

proc player_binary(c: xp.Case, label: Str) -> Result[Unit, Error] {
  var entries: List[Entry] = [p_str("PlayerFFmpegRuntime", f"9.0.2+{b.R1}")]
  match label {
    "integer" => { entries = [p_int("PlayerFFmpegRuntime", 3)] }
    "other keys" => { entries = [p_str("A", "x"), p_str("PlayerFFmpegRuntime", f"9.0.2+{b.R1}"), p_list("Z", [s_int(1), s_str("y")])] }
    "no key" => { entries = [p_str("A", "x")] }
    "unicode" => { entries = [p_str("PlayerFFmpegRuntime", "9.0.2+é")] }
    "long" => {
      entries = []
      for number in range(40) { entries = entries.push(p_str(f"k{number}", b.repeated("v", number))) }
    }
    else => {}
  }
  served_player(c, Player(plist: bplist(entries)?))
}

proc player_acts(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  let home_dir = fp"{c.root}/home"
  let darwin = platform_of(c)? == "darwin"
  let second = f"{b.R2}"
  match name {
    "player_fresh" => served_player(c)
    "player_vendored_fresh" => served_player(c, Player(pin: f"9.1+vendored-{b.SHA}", vendored: true))
    "player_vendored_noop" => Ok()
    "player_vendored_failing_upgrade" => {
      let _ = player_release(c, Player(tag: "v2", pin: f"9.1+vendored-{b.OTHER}", vendored: true, tags: [["v2", "2026-03-02T00:00:00Z"], ["v1", "2026-01-02T00:00:00Z"]], etag: "\"two\"", program: "#!/bin/sh\nexit 5\n"))?
      Ok()
    }
    "player_vendored_upgrade" => {
      let _ = player_release(c, Player(tag: "v2", pin: f"9.1+vendored-{b.OTHER}", vendored: true, tags: [["v2", "2026-03-02T00:00:00Z"], ["v1", "2026-01-02T00:00:00Z"]], etag: "\"two\""))?
      Ok()
    }
    "player_vendored_missing_fontconfig" => {
      if darwin { return Ok() }
      let text = f"FFmpeg runtime: 9.1+vendored-{b.SHA}\n"
      served_player(c, Player(tag: "v3", pin: f"9.1+vendored-{b.SHA}", vendored: true, tags: [["v3", "2026-03-03T00:00:00Z"], ["v2", "2026-03-02T00:00:00Z"], ["v1", "2026-01-02T00:00:00Z"]], etag: "\"three\"",
        members: [rig.file("README", b.bytes_of(text), 0o644), rig.file("bin/player", b.bytes_of("#!/bin/sh\nexit 0\n"), 0o755),
                  rig.file("lib/libavformat.so.63", b.bytes_of("lib"), 0o644), rig.file("licenses/FFmpeg-COPYING.LGPLv2.1", b.bytes_of("lgpl"), 0o644)]))
    }
    "pin_player_held" => {
      let _ = b.ffmpeg_with(c, b.runtime(platform_name_of(c)?, b.R1, "9.0.2"), b.Ffmpeg())?
      let _ = player_release(c, Player(tag: "v1"))?
      let _ = player_release(c, Player(tag: "v2", pin: f"9.0.2+{b.R2}", tags: [["v2", "2026-03-02T00:00:00Z"], ["v1", "2026-01-02T00:00:00Z"]], etag: "\"two\""))?
      let asset = if darwin { "Player-aarch64-apple-darwin.zip" } else { "player-x86_64-linux-musl.tar.gz" }
      pin_build(c, "player", "v1", asset, served_digest(c, "v1", asset, "joshuarli/play")?, "joshuarli/play")
    }
    "player_aarch64" => served_player(c, Player(), b.runtime("linux-aarch64", b.R1, "9.0.2"))
    "player_newer" => {
      let _ = b.ffmpeg_release(c, b.Ffmpeg(tag: b.R2, tags: both_tags(b.R2)))?
      let _ = player_release(c, Player(tag: "v2", pin: f"9.0.2+{b.R2}", tags: [["v2", "2026-03-02T00:00:00Z"], ["v1", "2026-01-02T00:00:00Z"]], etag: "\"two\""))?
      Ok()
    }
    "player_retagged" => {
      let _ = player_release(c, Player(tag: "v2", pin: f"9.0.2+{b.R2}", tags: [["v2", "2026-03-02T00:00:00Z"]], etag: "\"three\"", program: "#!/bin/sh\nexit 0\n"))?
      Ok()
    }
    "player_damaged" => {
      let target = if darwin { fp"{home_dir}/Applications/Player.app/Contents/MacOS/player" } else { fp"{home_dir}/.local/share/player/current/bin/player" }
      target.unlink()
    }
    "player_forgotten" => fp"{home_dir}/.local/state/dl/player".unlink()
    "player_setgid" => {
      let _ = b.build(c, b.Build(members: setgid_members()?))?
      b.bctl_release(c)?
      served_player(c)
    }
    "player_refusal" => player_refusal(c, kit.str_of(arg)?)
    "player_kept" => {
      match kit.str_of(arg)? {
        "no feed" => rig.unserve(c, "https://github.com/joshuarli/play/releases.atom")
        "empty feed" => rig.feed(c, "joshuarli/play", [])
        else => {
          let _ = player_release(c, Player(tag: "v2", status: 404, tags: [["v2", "2026-03-02T00:00:00Z"]]))?
          Ok()
        }
      }
    }
    "player_failing_upgrade" => {
      let _ = b.ffmpeg_release(c, b.Ffmpeg(tag: b.R2, feed: false))?
      let _ = player_release(c, Player(tag: "v2", pin: f"9.0.2+{b.R2}", tags: [["v2", "2026-03-02T00:00:00Z"], ["v1", "2026-01-02T00:00:00Z"]], etag: "\"two\"", program: "#!/bin/sh\nexit 5\n"))?
      Ok()
    }
    "player_pinned_before" => {
      let _ = b.ffmpeg_release(c)?
      let _ = player_release(c, Player(program: "#!/bin/sh\nexit 6\n"))?
      file_at(fp"{home_dir}/.local/share/ffmpeg/pins/player", f"{b.R1}\n")
    }
    "player_stray_releases" => {
      served_player(c)?
      file_at(fp"{home_dir}/.local/share/ffmpeg/pins/other", f"{b.R3}\n")
    }
    "player_gnu" => {
      served_player(c)?
      rig.script(c, "bin/ldd", "#!/bin/sh\nprintf 'ldd (GNU libc) 2.35\\n'\n")
    }
    "player_format" => {
      let _ = b.ffmpeg_release(c)?
      let _ = player_release(c, Player(extension: kit.str_of(arg)?))?
      Ok()
    }
    "player_binary" => player_binary(c, kit.str_of(arg)?)
    "player_managed_launcher" => {
      player_binary(c, "plain")?
      link_at(fp"{home_dir}/.local/bin/player", fp"{home_dir}/Applications/Player.app/Contents/MacOS/player")
    }
    "player_retired_app" => {
      player_binary(c, "plain")?
      link_at(fp"{home_dir}/.local/bin/player", fp"{home_dir}/Applications/Player.app/Contents/MacOS/player")?
      file_at(fp"{home_dir}/Applications/Player.app/Contents/MacOS/player", "old")?
      file_at(fp"{home_dir}/.local/state/dl/player", "old\n")
    }
    "player_app_is_a_file" => {
      player_binary(c, "plain")?
      file_at(fp"{home_dir}/Applications/Player.app", "x")?
      file_at(fp"{home_dir}/.local/state/dl/player", "old\n")
    }
    "player_linux_layout" => player_linux_layout_act(c, kit.str_of(arg)?)
    "player_dated" => player_dated(c, kit.str_of(arg)?)
    else => unknown_act(c, name, arg)
  }
}

proc player_linux_layout_act(c: xp.Case, label: Str) -> Result[Unit, Error] {
  let home_dir = fp"{c.root}/home"
  let share = fp"{home_dir}/.local/share/player"
  served_player(c)?
  if label == "legacy launcher" {
    file_at(fp"{home_dir}/.local/bin/player", "#!/bin/sh\n")?
    rig.change_mode(c, "755", fp"{home_dir}/.local/bin/player")?
    return file_at(fp"{home_dir}/.local/state/dl/player", "old\n")
  }
  if label == "old releases" {
    file_at(fp"{share}/releases/old/file")?
    fp"{share}/releases/.hidden".mkdir(parents: true)?
    return file_at(fp"{share}/releases/loose")
  }
  link_at(fp"{share}/current", fp"{share}/releases/vanished")
}

proc setgid_members() -> Result[List[rig.Member], Error] {
  var members: List[rig.Member] = [rig.file(each, b.program(each, "1.2.3"), 0o755) for each in b.SSH_COMMANDS]
  members = members.push(rig.dir("share/doc/", 0o700))
  Ok(members.push(rig.file("share/doc/note", b.bytes_of("note"), 0o644)))
}

proc player_dated(c: xp.Case, label: Str) -> Result[Unit, Error] {
  let dated = "20250101"
  let host = triple(c)?
  let platform = platform_name_of(c)?
  var options = b.Ffmpeg(tag: dated, feed: false)
  match label {
    "bad digest" => { options = b.Ffmpeg(tag: dated, feed: false, sums_digest: b.ONES) }
    "unlisted" => { options = b.Ffmpeg(tag: dated, feed: false, listed: false) }
    "listed twice" => {
      var more: Map[Str] = {}
      more = more.set(f"ffmpeg-9.0.2+{dated}-other-{host}-runtime.tar.gz", b.ZEROS)
      options = b.Ffmpeg(tag: dated, feed: false, extra_sums: more)
    }
    "other version" => { options = b.Ffmpeg(tag: dated, feed: false, version: "9.0.1") }
    "no checksums" => { options = b.Ffmpeg(tag: dated, feed: false, sums: false) }
    "download" => { options = b.Ffmpeg(tag: dated, feed: false, status: 500) }
    else => {}
  }
  let _ = b.ffmpeg_release(c)?
  let _ = b.ffmpeg_release(c, options)?
  let _ = player_release(c, Player(pin: f"9.0.2+{dated}"))?
  Ok()
}

proc unknown_act(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  xp.fail(f"unknown action {name}")
}

proc acts(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  pin_acts(c, name, arg)
}

proc cases() -> Result[List[Str], Error] {
  var found: List[Str] = []
  for name in [
    "ssh_installs_repeats_and_replaces_like_python",
    "oxish_installs_and_reports_the_missing_launcher_like_python",
    "a_pinned_ffmpeg_release_is_installed_and_a_newer_release_is_ignored",
    "pinned_bctl_and_player_releases_are_installed_and_newer_ignored",
    "a_pinned_build_release_is_installed_and_a_newer_release_is_ignored",
    "old_build_releases_are_pruned_to_the_current_and_one_previous",
    "a_pinned_build_release_that_differs_from_its_pin_is_refused",
    "a_pinned_build_release_that_is_not_served_keeps_the_installed_release",
    "bundle_refusals_match_python",
    "bundle_layout_conflicts_match_python",
    "bundle_archive_shapes_match_python",
    "only_the_five_newest_releases_are_searched_like_python",
    "mold_installs_its_locked_tar_xz_release_like_python",
    "mold_claims_missing_cache_parents_for_uninstall",
    "mold_on_macos_links_ld64_mold",
    "mold_upgrades_and_keeps_the_install_it_cannot_replace",
    "mold_refuses_an_alias_it_does_not_own",
    "bctl_installs_repeats_replaces_and_prunes_like_python",
    "bctl_keeps_a_release_a_running_process_uses_like_python",
    "bctl_refusals_and_kept_installs_match_python",
    "bctl_unsupported_hosts_are_refused_like_python",
    "bctl_without_gh_is_unchecked_like_python",
    "a_corrupted_fixture_fails_the_replay",
    "ctrs_installs_repeats_and_replaces_like_python",
    "stale_ctrs_and_launcher_staging_is_reclaimed",
    "ctrs_installs_tar_xz_like_python",
    "ctrs_pin_and_release_refusals_match_python",
    "ctrs_darwin_guest_and_signature_refusals_match_python",
    "ctrs_guest_directory_override_and_probe_match_python",
    "ffmpeg_installs_repeats_and_replaces_like_python",
    "ffmpeg_runtime_problems_and_refusals_match_python",
    "ffmpeg_layout_conflicts_pins_and_pruning_match_python",
    "ffmpeg_without_a_usable_release_keeps_the_install_like_python",
    "ffmpeg_darwin_signatures_are_checked_like_python",
    "player_installs_repeats_and_replaces_like_python",
    "release_directories_keep_the_set_group_id_bit_their_home_passes_down_like_python",
    "player_refusals_and_kept_installs_match_python",
    "player_kept_installs_failed_upgrades_and_hosts_match_python",
    "player_installs_from_the_other_archive_formats_like_python",
    "player_binary_plists_and_layout_conflicts_match_python",
    "player_linux_layout_conflicts_match_python",
    "player_has_no_release_for_linux_aarch64_like_python",
    "player_installs_a_dated_runtime_like_python",
    "player_vendored_releases_install_repeat_and_fail_cleanly",
    "player_vendored_replaces_legacy_runtime",
    "player_vendored_refuses_missing_fontconfig"
  ] { found = found.push(f"{CLASS}.test_{name}") }
  Ok(found)
}

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  match c.name.replace(f"{CLASS}.test_", with: "") {
    "ssh_installs_repeats_and_replaces_like_python" => ssh_installs_repeats_and_replaces(c)
    "oxish_installs_and_reports_the_missing_launcher_like_python" => oxish_installs_and_reports_the_missing_launcher(c)
    "a_pinned_ffmpeg_release_is_installed_and_a_newer_release_is_ignored" => pinned_ffmpeg_release_is_installed_and_a_newer_release_is_ignored(c)
    "pinned_bctl_and_player_releases_are_installed_and_newer_ignored" => pinned_bctl_and_player_releases_are_installed_and_newer_ignored(c)
    "a_pinned_build_release_is_installed_and_a_newer_release_is_ignored" => pinned_build_release_is_installed_and_a_newer_release_is_ignored(c)
    "old_build_releases_are_pruned_to_the_current_and_one_previous" => old_build_releases_are_pruned_to_the_current_and_one_previous(c)
    "a_pinned_build_release_that_differs_from_its_pin_is_refused" => a_pinned_build_release_that_differs_from_its_pin_is_refused(c)
    "a_pinned_build_release_that_is_not_served_keeps_the_installed_release" => a_pinned_build_release_that_is_not_served_keeps_the_installed_release(c)
    "bundle_refusals_match_python" => bundle_refusals(c)
    "bundle_layout_conflicts_match_python" => bundle_layout_conflicts(c)
    "bundle_archive_shapes_match_python" => bundle_archive_shapes(c)
    "only_the_five_newest_releases_are_searched_like_python" => only_the_five_newest_releases_are_searched(c)
    "mold_installs_its_locked_tar_xz_release_like_python" => mold_installs_its_locked_tar_xz_release(c)
    "mold_claims_missing_cache_parents_for_uninstall" => mold_claims_missing_cache_parents_for_uninstall(c)
    "mold_on_macos_links_ld64_mold" => mold_on_macos_links_ld64_mold(c)
    "mold_upgrades_and_keeps_the_install_it_cannot_replace" => mold_upgrades_and_keeps_the_install_it_cannot_replace(c)
    "mold_refuses_an_alias_it_does_not_own" => mold_refuses_an_alias_it_does_not_own(c)
    "bctl_installs_repeats_replaces_and_prunes_like_python" => bctl_installs_repeats_replaces_and_prunes(c)
    "bctl_keeps_a_release_a_running_process_uses_like_python" => bctl_keeps_a_release_a_running_process_uses(c)
    "bctl_refusals_and_kept_installs_match_python" => bctl_refusals_and_kept_installs(c)
    "bctl_unsupported_hosts_are_refused_like_python" => bctl_unsupported_hosts_are_refused(c)
    "bctl_without_gh_is_unchecked_like_python" => bctl_without_gh_is_unchecked(c)
    "a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    "ctrs_installs_repeats_and_replaces_like_python" => ctrs_installs_repeats_and_replaces(c)
    "stale_ctrs_and_launcher_staging_is_reclaimed" => stale_ctrs_and_launcher_staging_is_reclaimed(c)
    "ctrs_installs_tar_xz_like_python" => ctrs_installs_tar_xz(c)
    "ctrs_pin_and_release_refusals_match_python" => ctrs_pin_and_release_refusals(c)
    "ctrs_darwin_guest_and_signature_refusals_match_python" => ctrs_darwin_guest_and_signature_refusals(c)
    "ctrs_guest_directory_override_and_probe_match_python" => ctrs_guest_directory_override_and_probe(c)
    "ffmpeg_installs_repeats_and_replaces_like_python" => ffmpeg_installs_repeats_and_replaces(c)
    "ffmpeg_runtime_problems_and_refusals_match_python" => ffmpeg_runtime_problems_and_refusals(c)
    "ffmpeg_layout_conflicts_pins_and_pruning_match_python" => ffmpeg_layout_conflicts_pins_and_pruning(c)
    "ffmpeg_without_a_usable_release_keeps_the_install_like_python" => ffmpeg_without_a_usable_release_keeps_the_install(c)
    "ffmpeg_darwin_signatures_are_checked_like_python" => ffmpeg_darwin_signatures_are_checked(c)
    "player_installs_repeats_and_replaces_like_python" => player_installs_repeats_and_replaces(c)
    "release_directories_keep_the_set_group_id_bit_their_home_passes_down_like_python" => release_directories_keep_the_set_group_id_bit(c)
    "player_refusals_and_kept_installs_match_python" => player_refusals_and_kept_installs(c)
    "player_kept_installs_failed_upgrades_and_hosts_match_python" => player_kept_installs_failed_upgrades_and_hosts(c)
    "player_installs_from_the_other_archive_formats_like_python" => player_installs_from_the_other_archive_formats(c)
    "player_binary_plists_and_layout_conflicts_match_python" => player_binary_plists_and_layout_conflicts(c)
    "player_linux_layout_conflicts_match_python" => player_linux_layout_conflicts(c)
    "player_has_no_release_for_linux_aarch64_like_python" => player_has_no_release_for_linux_aarch64(c)
    "player_installs_a_dated_runtime_like_python" => player_installs_a_dated_runtime(c)
    "player_vendored_releases_install_repeat_and_fail_cleanly" => player_vendored_releases_install_repeat_and_fail_cleanly(c)
    "player_vendored_replaces_legacy_runtime" => player_vendored_replaces_legacy_runtime(c)
    "player_vendored_refuses_missing_fontconfig" => player_vendored_refuses_missing_fontconfig(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

const REPLAY_CASES = ["XshArchiveToolsTests.test_a_corrupted_fixture_fails_the_replay"]

const LINUX_ONLY = ["XshArchiveToolsTests.test_release_directories_keep_the_set_group_id_bit_their_home_passes_down_like_python"]

proc recorded_cases() -> Result[List[Str], Error] {
  let on_linux = system.uname()?.sysname == "Linux"
  Ok([name for name in cases()? if name not in REPLAY_CASES and (on_linux or name not in LINUX_ONLY)])
}

exit xp.suite(MODULE, recorded_cases()?, REPLAY_CASES, dispatch, args)
