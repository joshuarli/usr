##! The XSH single-binary release installers on disposable homes, over served GitHub feeds, sums and assets, offline, replayed against fixtures recorded from Python sync.

use sync_fetch
use xsh_prepared as xp
use xsh_tools_kit as kit

const MODULE = "test_xsh_tools_release"
const CLASS = "XshReleaseToolsTests"
const SHA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const OTHER_SHA = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const ZEROS = "0000000000000000000000000000000000000000000000000000000000000000"
const ONES = "1111111111111111111111111111111111111111111111111111111111111111"
const EVENS = "eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"
const SEEDED = [".local/share/buildlib/cache/fd", ".local/share/buildlib/cache/gluon", ".local/share/buildlib/cache/git", ".local/share/buildlib/cache/cpython"]
const STATIC = ["ish", "rage", "slsk", "shuck"]
const MUSL = ["e", "fz", "fastermod", "tm", "srv", "diff-pretty", "vault", "syncthing", "stuff", "gh"]
const OWNED_RECORD = ".local/state/sync/dl-owned"
const V1_TAGS = [["v2", "2026-02-01T00:00:00Z"], ["v1", "2026-01-02T00:00:00Z"]]

type Step = {stdout: List[Str], stderr: List[Str], report: Map[Any], home: Map[List[Any]], commands: List[Str], tree: Map[Str]}
type Plan = {act: Str, arg: Any, status: Int}
type Opts = {tag: Str = "v1", etag: Str = "\"one\"", extension: Str = "tar.xz", candidate: Str = "", members: List[kit.Member]? = null, tags: List[List[Str]]? = null, feed: Bool = true, body: Bytes? = null, extra: Map[Any] = {}}
type Pre = {tag: Str = "release-" + SHA, etag: Str = "\"one\"", extension: Str = "tar.xz", members: List[kit.Member]? = null, listed: Bool = true, digest: Str = "", sums: Bool = true, feed: Bool = true, extra: Map[Any] = {}}

proc plan(act: Str, status: Int = 0, arg: Any = null) -> Plan {
  Plan(act: act, arg: arg, status: status)
}

proc bytes_of(text: Str) -> Bytes {
  bytes.from_text(text)
}

proc digest(data: Bytes) -> Str {
  data.sha256().hex()
}

proc repeated(text: Str, count: Int) -> Str {
  var found = ""
  for _ in range(count) { found += text }
  found
}

proc owner_of(tool: Str) -> List[Str] {
  match tool {
    "ish" => ["joshuarli", "ish"]
    "gh" => ["joshuarli", "gh"]
    "syncthing" => ["joshuarli", "syncthing"]
    "slsk" => ["joshuarli", "slsk"]
    "bylaws" => ["joshuarli", "swift-bylaws"]
    "shuck" => ["joshuarli", "shck"]
    "mactop" => ["joshuarli", "mactop"]
    "view" => ["joshuarli", "view"]
    else => ["laputa-systems", tool]
  }
}

type Rules = {bin: Regex, apps: Regex}

proc rules() -> Result[Rules, Error] {
  Ok(Rules(bin: regex.compile("(\\.local/bin/)\\.([\\w-]+)\\.\\w{6,}(?:\\.tmp)?")?, apps: regex.compile("(Applications/\\.(?:mactop|view)(?:-previous)?)\\.\\w{6,}")?))
}

proc normalize(text: Str, found: Rules) -> Str {
  found.apps.replace(found.bin.replace(text, with: r"${1}.${2}.<stage>"), with: r"${1}.<stage>")
}

proc normalized(rows: List[Str], found: Rules) -> List[Str] {
  [normalize(row, found) for row in rows]
}

proc platform_of(c: xp.Case) -> Result[Str, Error] {
  Ok(fp"{c.scratch}/platform".read_text()?)
}

proc arch_of(platform: Str) -> Str {
  if platform == "darwin" { "aarch64" } else { "x86_64" }
}

proc use_platform(c: xp.Case, platform: Str) -> Result[Unit, Error] {
  let kernel = if platform == "darwin" { "Darwin" } else { "Linux" }
  let machine = if platform == "darwin" { "arm64" } else { "x86_64" }
  kit.script(c, "bin/uname", f"#!/bin/sh\ncase \"$1\" in -s) echo {kernel} ;; -m) echo {machine} ;; *) exec /usr/bin/uname \"$@\" ;; esac\n")?
  c.scratch.mkdir(parents: true)?
  fp"{c.scratch}/platform".write(platform)
}

proc target(c: xp.Case, tool: Str) -> Result[Str, Error] {
  let platform = platform_of(c)?
  let arch = arch_of(platform)
  if platform == "darwin" { return Ok(f"{arch}-apple-darwin") }
  if tool in STATIC { return Ok(f"{arch}-unknown-linux-musl-static") }
  Ok(if tool in MUSL { f"{arch}-unknown-linux-musl" } else { f"{arch}-unknown-linux-gnu" })
}

proc program(tool: Str, version: Str) -> Str {
  "#!/bin/sh\nprintf '%s\\n' '" + tool + " " + version + "'\n"
}

proc regular(name: Str, text: Str) -> kit.Member {
  kit.file(name, bytes_of(text), 0o644)
}

proc home(c: xp.Case, relative: Str) -> Path {
  kit.home_at(c, relative)
}

proc commands_log(c: xp.Case) -> Path {
  fp"{c.root}/commands.log"
}

proc signing(c: xp.Case) -> Path {
  fp"{c.root}/signing-status"
}

proc packed(c: xp.Case, members: List[kit.Member], format: Str = "xz") -> Result[Bytes, Error] {
  let plain = kit.tar(members)?
  let memo = fp"{c.scratch}/packs/{format}-{digest(plain)}"
  if xp.has_file(memo) { return Ok(memo.read_bytes()?) }
  let made = kit.compressed(plain, format, fp"{c.scratch}/pack")?
  memo.parent().mkdir(parents: true)?
  kit.put_bytes(memo, made)?
  Ok(made)
}

proc archive_of(c: xp.Case, extension: Str, members: List[kit.Member]) -> Result[Bytes, Error] {
  if extension == "tar.xz" { return packed(c, members) }
  kit.zip(members)
}

proc put_url(c: xp.Case, url: Str, body: Bytes, extra: Map[Any] = {}) -> Result[Unit, Error] {
  let location = kit.release_file(c, digest(bytes_of(url)), body)?
  var found = kit.from_file(location)
  for pair in extra { found = found.set(pair.key, pair.value) }
  kit.offer(c, kit.one(url, found))
}

proc refuse(c: xp.Case, url: Str, status: Int, extra: Map[Any] = {}) -> Result[Unit, Error] {
  var found = kit.from_status(status)
  for pair in extra { found = found.set(pair.key, pair.value) }
  kit.offer(c, kit.one(url, found))
}

proc clear_urls(c: xp.Case) -> Result[Unit, Error] {
  let nothing: Map[Any] = {}
  kit.serve(c, nothing)
}

proc feed(c: xp.Case, repository: Str, tags: List[List[Str]]) -> Result[Unit, Error] {
  var entries = ""
  for row in tags {
    entries += f"<entry><updated>{row[1]}</updated><link rel=\"alternate\" href=\"https://github.com/{repository}/releases/tag/{row[0]}\"/></entry>"
  }
  put_url(c, f"https://github.com/{repository}/releases.atom", bytes_of(f"<?xml version=\"1.0\"?><feed>{entries}</feed>"))
}

proc sums(c: xp.Case, base: Str, rows: List[List[Str]]) -> Result[Unit, Error] {
  var text = ""
  for row in rows { text += f"{row[1]}  {row[0]}\n" }
  put_url(c, f"{base}/SHA256SUMS", bytes_of(text))
}

proc etag_extra(etag: Str, extra: Map[Any]) -> Map[Any] {
  var found: Map[Any] = {etag: etag}
  for pair in extra { found = found.set(pair.key, pair.value) }
  found
}

proc release(c: xp.Case, tool: Str, o: Opts = Opts()) -> Result[Str, Error] {
  let row = owner_of(tool)
  if o.feed { feed(c, f"{row[0]}/{row[1]}", o.tags ?? [[o.tag, "2026-01-02T00:00:00Z"]])? }
  let stem = if o.candidate != "" { o.candidate } else { f"{tool}-{target(c, tool)?}" }
  let inner = if tool == "bylaws" { "bylaws" } else { stem }
  let content = o.members ?? [regular(inner, program(tool, o.tag))]
  let bundle = o.body ?? archive_of(c, o.extension, content)?
  let url = f"https://github.com/{row[0]}/{row[1]}/releases/download/{o.tag}/{stem}.{o.extension}"
  put_url(c, url, bundle, etag_extra(o.etag, o.extra))?
  Ok(url)
}

proc prerelease(c: xp.Case, tool: Str, repository: Str, o: Pre = Pre()) -> Result[Str, Error] {
  if o.feed { feed(c, repository, [[o.tag, "2026-01-02T00:00:00Z"]])? }
  let platform = platform_of(c)?
  let arch = arch_of(platform)
  let stem = if platform == "darwin" { f"{tool}-{arch}-apple-darwin" } else { f"{tool}-{arch}-unknown-linux-musl-static" }
  let content = o.members ?? [regular(stem, program(tool, o.tag))]
  let bundle = archive_of(c, o.extension, content)?
  let name = f"{stem}.{o.extension}"
  let base = f"https://github.com/{repository}/releases/download/{o.tag}"
  put_url(c, f"{base}/{name}", bundle, etag_extra(o.etag, o.extra))?
  if o.sums {
    let listed = if o.digest != "" { o.digest } else { digest(bundle) }
    sums(c, base, if o.listed { [[name, listed]] } else { [["other.tar.xz", ZEROS]] })?
  }
  Ok(name)
}

proc snapshot(c: xp.Case, found_rules: Rules) -> Result[Map[List[Any]], Error] {
  let root = fp"{c.root}/home"
  var found: Map[List[Any]] = {}
  for entry in fs.walk(root, hidden: true, gitignore: false)? {
    continue when entry.path == root
    let relative = normalize(entry.path.relative_to(root).display(), found_rules)
    let mode = entry.mode.bit_and(0o777)
    var row: List[Any] = ["file", mode]
    if entry.kind == "symlink" {
      row = ["link", entry.path.readlink()?.display()]
    } else if entry.kind == "dir" {
      row = if relative.starts_with("Applications") or relative.starts_with("Library") { ["dir", mode] } else { ["dir"] }
    } else if entry.name == "dl-owned.lock" {
      row = ["lock"]
    } else if entry.name == "dl-owned" {
      row = ["record", mode, kit.lines_of(entry.path.read_text()?)]
    } else if entry.name.ends_with(".verified.json") {
      row = ["record", mode, json.decode(entry.path.read_text()?)?]
    } else {
      row = ["file", mode, digest(entry.path.read_bytes()?)]
    }
    found = found.set(relative, row)
  }
  Ok(found)
}

proc tree_of(c: xp.Case, found_rules: Rules) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  let listed = xp.tree(fp"{c.root}/home", c.root, SEEDED)?
  for name in listed.keys() { found = found.set(normalize(name, found_rules), listed.get(name)?) }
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
  let known = rules()?
  let report = json.decode(normalize(rows[rows.len() - 1], known))?.require(Map[Any])?
  Ok(Step(stdout: normalized(rows[0..rows.len() - 1], known), stderr: normalized([each for each in kit.lines_of(ran.err) if !each.starts_with("sh: ")], known),
          report: report, home: snapshot(c, known)?, commands: normalized(commands, known), tree: tree_of(c, known)?))
}

proc recorded(step: Step) -> Result[Map[Any], Error] {
  let host = system.uname()?.nodename.split(".")[0]
  xp.same("host", step.report.get("host")?.require(Str)?, host)?
  let kept: Map[Any] = {commands: step.commands, report: step.report.set("host", "$HOST"), stderr: step.stderr, stdout: step.stdout, tree: step.tree}
  let text = json.encode(kept)?.replace(f"gui/{unix.id()?.uid}", with: "gui/$UID")
  Ok(json.decode(text)?.require(Map[Any])?)
}

proc trace(c: xp.Case, doer: kit.Act, tools: List[Str], plans: List[Plan]) -> Result[List[Step], Error] {
  kit.reset_home(c)?
  clear_urls(c)?
  if xp.kind_at(commands_log(c)) != "" { commands_log(c).unlink()? }
  if xp.kind_at(signing(c)) != "" { signing(c).unlink()? }
  var found: List[Step] = []
  for item in plans {
    doer(c, item.act, item.arg)?
    found = found.push(observe(c, kit.sync_with(c, ["tools"] + tools + ["--json"], item.status)?)?)
  }
  Ok(found)
}

proc compare(c: xp.Case, doer: kit.Act, tools: List[Str], plans: List[Plan]) -> Result[List[Step], Error] {
  let found = trace(c, doer, tools, plans)?
  for step in found { xp.check(c.fixture, recorded(step)?)? }
  Ok(found)
}

proc tasks_of(step: Step) -> Result[List[Any], Error] {
  Ok(step.report.get("tasks")?.require(List[Any])?)
}

proc field_of(step: Step, name: Str) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for task in tasks_of(step)? { found = found.push(task.require(Map[Any])?.get(name)?.require(Str)?) }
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

proc fresh_lines(step: Step, prefix: Str) -> List[Str] {
  [each for each in step.stderr if each.starts_with(prefix)]
}

proc same_home(label: Str, got: Step, want: Step) -> Result[Unit, Error] {
  xp.same_json(label, got.home, want.home)
}

proc fingerprint(tool: Str, version: Str) -> Str {
  digest(bytes_of(program(tool, version)))
}

proc strings(values: List[Any]) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for each in values { found = found.push(each.require(Str)?) }
  Ok(found)
}


proc start(c: xp.Case) -> Result[Unit, Error] {
  kit.setup(c)?
  kit.set_env(c, "SYNC_VERBOSE", "1")?
  kit.set_env(c, "SYNC_JOBS", "1")?
  let log = commands_log(c)
  kit.script(c, "bin/xattr", f"#!/bin/sh\nprintf 'xattr %s\\n' \"$*\" >> '{log}'\nprintf 'xattr: No such xattr: com.apple.quarantine\\n' >&2\nexit 1\n")?
  kit.script(c, "bin/codesign", f"#!/bin/sh\nprintf 'codesign %s\\n' \"$*\" >> '{log}'\ncksum \"$3\" >> '{log}'\n[ ! -f '{signing(c)}' ] || exit \"$(cat '{signing(c)}')\"\n")?
  use_platform(c, "darwin")
}

proc count_of(rows: List[Str], needle: Str) -> Int {
  [each for each in rows if needle in each].len()
}

proc last_word(line: Str) -> Str {
  let parts = line.split(" ")
  parts[parts.len() - 1]
}

proc generic_fresh(c: xp.Case) -> Result[Unit, Error] {
  let platform = platform_of(c)?
  let extras = [regular("docs/readme", "readme"), kit.symlink("evil", "../../escape")]
  let fastermod = f"fastermod-{target(c, "fastermod")?}"
  let _ = release(c, "fastermod", Opts(members: [regular(fastermod, program("fastermod", "v1")), kit.fifo("pipe")] + extras))?
  let _ = release(c, "tm", Opts(extension: "zip", members: [regular(f"tm-{target(c, "tm")?}", program("tm", "v1"))] + extras))?
  let _ = release(c, "fz", Opts(candidate: if platform == "linux" { f"fz-{target(c, "fz")?}-static" } else { "" }))?
  let _ = release(c, "ish")?
  if platform == "darwin" { let _ = release(c, "bylaws")? }
  let _ = release(c, "shuck", Opts(tag: "release-7", tags: [["v9", "2026-03-01T00:00:00Z"], ["release-7", "2026-01-02T00:00:00Z"], ["release-6", "2026-01-01T00:00:00Z"]]))?
  let _ = release(c, "vault", Opts(tag: "release-3", tags: [["v9", "2026-03-01T00:00:00Z"], ["release-3", "2026-01-02T00:00:00Z"]]))?
  let _ = release(c, "e")?
  let _ = release(c, "rage")?
  let _ = release(c, "gh")?
  let bin = home(c, ".local/bin")
  bin.mkdir(parents: true)?
  fp"{bin}/rage-keygen".write("stale")?
  fp"{bin}/ish".write("legacy launcher without a record")?
  fp"{bin}/e".symlink(to: fp"{c.root}/elsewhere")
}

proc newer_release(c: xp.Case, tool: Str) -> Result[Unit, Error] {
  let _ = release(c, tool, Opts(tag: "v2", etag: "\"two\"", tags: V1_TAGS))?
  Ok()
}

proc generic_release_tools(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] { generic_release_tools_on(c, platform)? }
  Ok()
}

proc generic_release_tools_on(c: xp.Case, platform: Str) -> Result[Unit, Error] {
  use_platform(c, platform)?
  let all = ["fastermod", "tm", "fz", "ish", "bylaws", "shuck", "vault", "e", "rage", "gh"]
  let tools = if platform == "linux" { [each for each in all if each != "bylaws"] } else { all }
  let elsewhere = fp"{c.root}/elsewhere"
  elsewhere.write("kept")?
  let steps = compare(c, doer, tools, [plan("generic_fresh"), plan("noop"), plan("generic_newer"), plan("generic_repaired")])?
  let bin = f"{c.root}/home/.local/bin"
  xp.same_json(f"{platform} repaired", fresh_lines(steps[3], "✓ Installed "), [f"✓ Installed {bin}/fz"])?
  xp.same_json(f"{platform} fz", entry_of(steps[3], ".local/bin/fz")?, entry_of(steps[0], ".local/bin/fz")?)?
  xp.same_json(f"{platform} states", states(steps[0])?, [each for each in ["applied" for _ in tools]])?
  xp.same_int(f"{platform} installed", fresh_lines(steps[0], "✓ Installed ").len(), tools.len())?
  xp.same_int(f"{platform} current", count_of(steps[1].stderr, " is current ("), tools.len())?
  xp.same_json(f"{platform} repeat", [each for each in steps[1].stderr if each.starts_with("✓") or each.starts_with("↓")], [])?
  let upgraded = [last_word(each) for each in fresh_lines(steps[2], "✓ Installed ")] |> sort() |> collect()
  xp.same_json(f"{platform} upgraded", upgraded, [f"{bin}/fastermod", f"{bin}/ish", f"{bin}/rage"] |> sort() |> collect())?
  let home_map = steps[0].home
  xp.same_json("fastermod", home_map.get(".local/bin/fastermod")?, file_row(0o711, fingerprint("fastermod", "v1")))?
  xp.same(f"{platform} shellcheck", home_map.get(".local/bin/shellcheck")?[0].require(Str)?, "file")?
  xp.same_json("rage-keygen", home_map.get(".local/bin/rage-keygen")?, ["link", "rage"])?
  xp.same_json("ish", home_map.get(".local/bin/ish")?, file_row(0o711, fingerprint("ish", "v1")))?
  xp.same("e", home_map.get(".local/bin/e")?[0].require(Str)?, "file")?
  xp.same("elsewhere", elsewhere.read_text()?, "kept")?
  xp.same_json("repeat home", steps[1].home, home_map)?
  xp.same("fastermod v2", steps[2].home.get(".local/bin/fastermod")?[2].require(Str)?, fingerprint("fastermod", "v2"))?
  xp.same_json("fastermod record", steps[2].home.get(".local/state/dl/fastermod")?, file_row(0o644, digest(bytes_of("\"two\"\n"))))?
  xp.same_json(f"{platform} commands", steps[0].commands == [], platform == "linux")?
  xp.expect(f"↓ Downloading tm-{target(c, "tm")?}.zip ..." in steps[0].stderr, f"{platform}: no tm download")
}

proc archive_damage(c: xp.Case, name: Str) -> Result[Unit, Error] {
  let stem = f"fastermod-{target(c, "fastermod")?}"
  match name {
    "no release" => kit.unserve(c, "https://github.com/laputa-systems/fastermod/releases.atom")
    "unavailable" => refuse(c, f"https://github.com/laputa-systems/fastermod/releases/download/v1/{stem}.tar.xz", 404)
    "download" => {
      let unranged: Map[Any] = {status_unranged: 500}
      let _ = release(c, "fastermod", Opts(etag: "\"two\"", extra: unranged))?
    }
    "member" => { let _ = release(c, "fastermod", Opts(etag: "\"two\"", members: [regular("other", "x")]))? }
    "not an archive" => { let _ = release(c, "fastermod", Opts(etag: "\"two\"", body: bytes_of("not an archive")))? }
    else => xp.fail(f"unknown damage {name}")
  }
}

proc archive_refusals_and_kept_installs(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] {
    use_platform(c, platform)?
    let stem = f"fastermod-{target(c, "fastermod")?}"
    let rows = [["no release", "install fastermod skipped: no release found", "kept"], ["unavailable", f"{stem} archive is not available for {platform}/{arch_of(platform)} in the newest 1 release(s): v1", "kept"],
                ["download", f"{stem}.tar.xz is not available in v1", ""], ["member", f"{stem}.tar.xz does not contain {stem}", ""], ["not an archive", "does not contain", ""]]
    for row in rows {
      let kept = row[2] == "kept"
      let refused = compare(c, doer, ["fastermod"], [plan("archive_broken", 1, row[0])])?
      expect_failure(refused[0], [row[1]])?
      xp.expect(".local/bin/fastermod" not in refused[0].home, f"{platform} {row[0]}: a launcher was installed")?
      let result = compare(c, doer, ["fastermod"], [plan("archive_fresh"), plan("archive_broken", if kept { 0 } else { 1 }, row[0])])?
      xp.same_json(f"{platform} {row[0]}", states(result[1])?, if kept { ["current"] } else { ["failed"] })?
      if kept {
        xp.has("kept", result[1].stderr.join(separator: "\n"), "! Warning: keeping installed fastermod (")?
        xp.same_json("kept launcher", entry_of(result[1], ".local/bin/fastermod")?, entry_of(result[0], ".local/bin/fastermod")?)?
      }
    }
  }
  Ok()
}

proc a_directory_at_the_launcher_is_not_an_install(c: xp.Case) -> Result[Unit, Error] {
  let result = compare(c, doer, ["fastermod"], [plan("launcher_directory", 1)])?
  expect_failure(result[0], ["install fastermod skipped: no release found"])
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  let source = xp.open_fixture(MODULE, f"{CLASS}.test_a_directory_at_the_launcher_is_not_an_install", c.root, fp"{c.scratch}/source-observed")?
  let saved = (source.recorded ?? []).require(List[Any])?
  let observation = recorded(trace(c, doer, ["fastermod"], [plan("launcher_directory", 1)])?[0])?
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

proc replay(c: xp.Case, name: Str, document: Any, index: Int, observation: Any) -> Result[Unit, Error] {
  let directory = fp"{c.scratch}/corrupted-{index}"
  directory.mkdir(parents: true)?
  fp"{directory}/{name}.json".write(json.encode([document])?)?
  let fixture = xp.open_fixture(MODULE, name, c.root, fp"{c.scratch}/corrupted-{index}-observed", directory)?
  xp.check(fixture, observation)
}

proc a_missing_quarantine_tool_fails(c: xp.Case) -> Result[Unit, Error] {
  let tools = fp"{c.root}/minimal-bin"
  tools.mkdir()?
  for name in ["sh", "dirname", "cat", "mkdir", "mv", "rm", "ls", "env", "cksum", "printf", "uname", "date", "sleep", "tr", "head", "sed"] {
    for directory in ["/bin", "/usr/bin"] {
      if xp.followed_kind(fp"{directory}/{name}") != "" and xp.kind_at(fp"{tools}/{name}") == "" and xp.followed_kind(fp"{tools}/{name}") == "" {
        fp"{tools}/{name}".symlink(to: fp"{directory}/{name}")?
      }
    }
  }
  fp"{tools}/uname".unlink()?
  fp"{tools}/uname".symlink(to: fp"{c.root}/bin/uname")?
  fp"{tools}/codesign".symlink(to: fp"{c.root}/bin/codesign")?
  kit.set_env(c, "PATH", tools.display())?
  let result = compare(c, doer, ["fastermod"], [plan("serve_fastermod", 1)])?
  expect_failure(result[0], ["FileNotFoundError: [Errno 2] No such file or directory: 'xattr'"])?
  xp.expect(".local/bin/.fastermod.<stage>" in result[0].home, "the staged file is gone")
}

proc failed_signing_leaves_the_staged_file(c: xp.Case) -> Result[Unit, Error] {
  let result = compare(c, doer, ["fastermod"], [plan("signing_fails", 1)])?
  expect_failure(result[0], ["InstallError: command failed (7): codesign -fs - "])?
  xp.expect(".local/bin/.fastermod.<stage>" in result[0].home, "the staged file is gone")?
  xp.expect(".local/bin/fastermod" not in result[0].home, "the launcher was installed")?
  xp.expect(".local/state/dl/fastermod" not in result[0].home, "the install was recorded")
}

proc commands_run_with_the_managed_nodejs_first_on_path(c: xp.Case) -> Result[Unit, Error] {
  let steps = compare(c, doer, ["fastermod"], [plan("managed_node")])?
  xp.same_json("codesign", [each for each in steps[0].commands if "codesign" in each], ["managed codesign"])
}


proc other_stem(c: xp.Case, tool: Str) -> Result[Str, Error] {
  Ok(if platform_of(c)? == "darwin" { f"{tool}-x86_64-unknown-linux-musl" } else { f"{tool}-aarch64-apple-darwin" })
}

# A feed of `tags`, newest first. A tag in `complete` publishes this host's archive, as every other tag publishes only another platform's, as a producer does while its macOS job is still pending or was cancelled; `sums` serves each release's SHA256SUMS, otherwise the archives alone say what exists.
proc serve_releases(c: xp.Case, tool: Str, options: Map[Any]) -> Result[Unit, Error] {
  let tags = strings((options.get("tags") ?? ["release-1"]).require(List[Any])?)?
  let complete = strings((options.get("complete") ?? ["release-1"]).require(List[Any])?)?
  let with_sums = (options.get("sums") ?? true).require(Bool)?
  let owner = owner_of(tool)
  var rows: List[List[Str]] = []
  var index = 0
  for tag in tags {
    rows = rows.push([tag, f"2026-03-{30 - index}T00:00:00Z"])
    index += 1
  }
  feed(c, f"{owner[0]}/{owner[1]}", rows)?
  let mine = f"{tool}-{target(c, tool)?}"
  let other = other_stem(c, tool)?
  for tag in tags {
    let base = f"https://github.com/{owner[0]}/{owner[1]}/releases/download/{tag}"
    if tag == (options.get("busy") ?? "") {
      for name in ["SHA256SUMS", f"{mine}.tar.xz", f"{mine}.zip"] { kit.serve(c, kit.urls_of(c)?.set(f"{base}/{name}", kit.from_status(429)))? }
      continue
    }
    let name = if tag in complete { mine } else { other }
    put_url(c, f"{base}/{name}.tar.xz", archive_of(c, "tar.xz", [regular(name, program(tool, if tag in complete { tag } else { "pending" }))])?, etag_extra(f"\"{tag}\"", {}))?
    if with_sums { sums(c, base, [[f"{name}.tar.xz", ONES]])? }
  }
  Ok()
}

proc newest_complete_release(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] { newest_complete_release_on(c, platform)? }
  Ok()
}

proc newest_complete_release_on(c: xp.Case, platform: Str) -> Result[Unit, Error] {
  use_platform(c, platform)?
  let host = f"{platform}/{arch_of(platform)}"
  let stem = f"vault-{target(c, "vault")?}"
  let skip = "! vault: newest release release-4 has no "
  let listed: Map[Any] = {tags: ["release-4", "release-3"], complete: ["release-3"]}
  let steps = compare(c, doer, ["vault"], [plan("releases", 0, listed), plan("noop")])?
  xp.same_json(f"{platform} fallback", states(steps[0])?, ["applied"])?
  xp.same_json(f"{platform} skip line", fresh_lines(steps[0], "! vault: "), [f"{skip}{stem}.tar.xz for {host} (not in its SHA256SUMS); using release-3"])?
  xp.same_json(f"{platform} installed", entry_of(steps[0], ".local/bin/vault")?, file_row(0o711, fingerprint("vault", "release-3")))?
  xp.same_json(f"{platform} status", states(steps[1])?, ["current"])?
  xp.same_int(f"{platform} current", count_of(steps[1].stderr, "vault is current (release-3)"), 1)?
  xp.same_json(f"{platform} repeat home", steps[1].home, steps[0].home)?
  let unpublished: Map[Any] = {tags: ["release-2", "release-1"], complete: ["release-1"], sums: false}
  let probed = compare(c, doer, ["vault"], [plan("releases", 0, unpublished)])?
  xp.same_json(f"{platform} probed skip line", fresh_lines(probed[0], "! vault: "), ["! vault: newest release release-2 has no " + f"{stem}.tar.xz for {host} (not published); using release-1"])?
  xp.same_json(f"{platform} probed", entry_of(probed[0], ".local/bin/vault")?, file_row(0o711, fingerprint("vault", "release-1")))?
  let current: Map[Any] = {tags: ["release-2", "release-1"], complete: ["release-2", "release-1"]}
  let newest = compare(c, doer, ["vault"], [plan("releases", 0, current)])?
  xp.same_json(f"{platform} complete newest", fresh_lines(newest[0], "! vault: "), [])?
  xp.same_json(f"{platform} newest installed", entry_of(newest[0], ".local/bin/vault")?, file_row(0o711, fingerprint("vault", "release-2")))?
  let none_published: Map[Any] = {tags: [f"release-{12 - index}" for index in range(12)], complete: []}
  let refused = compare(c, doer, ["vault"], [plan("releases", 1, none_published)])?
  let examined = [f"release-{12 - index}" for index in range(10)].join(separator: ", ")
  expect_failure(refused[0], [f"{stem} archive is not available for {host} in the newest 10 release(s): {examined}"])?
  xp.lacks("older releases", details(refused[0])?[0], "release-2")?
  xp.expect(".local/bin/vault" not in refused[0].home, f"{platform}: a launcher was installed from an incomplete release")
}

# A release that GitHub is too busy to show may be complete, so sync neither calls it incomplete nor installs an older one.
proc unreadable_newest_release(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  let busy: Map[Any] = {tags: ["release-3", "release-2", "release-1"], complete: ["release-3", "release-2", "release-1"], busy: "release-3"}
  let reason = "cannot read https://github.com/laputa-systems/vault/releases/download/release-3/SHA256SUMS: HTTP status 429"
  let fresh = trace(c, doer, ["vault"], [plan("releases", 1, busy)])?
  expect_failure(fresh[0], [reason])?
  xp.expect(".local/bin/vault" not in fresh[0].home, "an older release was installed")?
  let only_second: Map[Any] = {tags: ["release-2"], complete: ["release-2"]}
  let kept = trace(c, doer, ["vault"], [plan("releases", 0, only_second), plan("releases", 0, busy)])?
  xp.same_json("kept", entry_of(kept[1], ".local/bin/vault")?, file_row(0o711, fingerprint("vault", "release-2")))?
  xp.same_json("kept line", fresh_lines(kept[1], "! Warning: "), [f"! Warning: keeping installed vault ({reason}; will retry next run)"])
}

# The archive library reports a full disk without an errno, so its text counts too. Any other failure stays the caller's to judge.
proc full_disk_is_named() -> Result[Unit, Error] {
  let dest = p"/tmp/stage/tree"
  let named = "no space left on the disk that holds /tmp/stage/tree"
  var failures: List[Error] = [sync_fetch.FetchError.Status("Io: No space left on device (os error 28)"), sync_fetch.FetchError.Status("Io: Disk quota exceeded (os error 122)")]
  if p"/dev/full".exists()? {
    if let Err(failure) = p"/dev/full".write("x") { failures = failures.push(failure) } else { return xp.fail("/dev/full took a write") }
  }
  for failure in failures {
    match sync_fetch.room(failure, dest) {
      Ok(_) => { return xp.fail(f"passed over: {failure.message}") }
      Err(found) => xp.same("named", found.message, named)?
    }
  }
  sync_fetch.room(sync_fetch.FetchError.Status("HTTP status 500"), dest)?
  sync_fetch.room(sync_fetch.FetchError.Status("Truncated: archive has no end-of-archive blocks (offset 0)"), dest)
}

proc raw(c: xp.Case, options: Map[Any]) -> Result[Str, Error] {
  let tag = (options.get("tag") ?? "v1").require(Str)?
  let etag = (options.get("etag") ?? "\"one\"").require(Str)?
  let mode = (options.get("sums") ?? "ok").require(Str)?
  var extra: Map[Any] = {}
  if "status_unranged" in options { extra = extra.set("status_unranged", options.get("status_unranged")?) }
  let base = f"https://github.com/laputa-systems/stuff/releases/download/{tag}"
  let asset = f"stuff-{target(c, "stuff")?}"
  feed(c, "laputa-systems/stuff", [[tag, "2026-01-02T00:00:00Z"]])?
  let content = bytes_of(program("stuff", tag))
  put_url(c, f"{base}/{asset}", content, etag_extra(etag, extra))?
  if mode == "ok" { sums(c, base, [[asset, digest(content)]])? }
  if mode == "unlisted" { sums(c, base, [["other", ZEROS]])? }
  if mode == "wrong" { sums(c, base, [[asset, ONES]])? }
  Ok(base)
}

proc raw_damaged(c: xp.Case, name: Str) -> Result[Unit, Error] {
  let _ = raw(c, {})?
  let asset = f"stuff-{target(c, "stuff")?}"
  if name == "missing" { return kit.unserve(c, f"https://github.com/laputa-systems/stuff/releases/download/v1/{asset}") }
  kit.unserve(c, "https://github.com/laputa-systems/stuff/releases.atom")
}

proc raw_stuff_release(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] { raw_stuff_release_on(c, platform)? }
  Ok()
}

proc raw_stuff_release_on(c: xp.Case, platform: Str) -> Result[Unit, Error] {
  use_platform(c, platform)?
  let asset = f"stuff-{target(c, "stuff")?}"
  let steps = compare(c, doer, ["stuff"], [plan("raw"), plan("raw"), plan("raw", 0, {tag: "v2", etag: "\"two\""})])?
  xp.same_json(platform, states(steps[0])?, ["applied"])?
  xp.expect(f"↓ Downloading {asset} ..." in steps[0].stderr, f"{platform}: no download announced")?
  xp.has("current", steps[1].stderr.join(separator: "\n"), " is current (v1)")?
  xp.same_json("v2", entry_of(steps[2], ".local/bin/stuff")?, file_row(0o711, fingerprint("stuff", "v2")))?
  xp.same("record", entry_of(steps[2], ".local/state/dl/stuff")?[0].require(Str)?, "file")?
  let refusals: List[List[Any]] = [["sums missing", {sums: "none"}, "SHA256SUMS download failed"], ["sums unlisted", {sums: "unlisted"}, f"{asset} archive is not available for {platform}/{arch_of(platform)} in the newest 1 release(s): v1"],
                                   ["digest", {sums: "wrong"}, f"{asset} checksum mismatch"], ["download", {status_unranged: 500}, f"{asset} is not available in v1"]]
  for row in refusals {
    let refused = compare(c, doer, ["stuff"], [plan("raw", 1, row[1])])?
    expect_failure(refused[0], [kit.str_of(row[2])?])?
    xp.expect(".local/bin/stuff" not in refused[0].home, f"{platform} {kit.str_of(row[0])?}: stuff was installed")?
  }
  for name in ["missing", "no feed"] {
    let refused = compare(c, doer, ["stuff"], [plan("raw_damaged", 1, name)])?
    expect_failure(refused[0], [if name == "missing" { "is not available in v1" } else { "no release found" }])?
    let kept = compare(c, doer, ["stuff"], [plan("raw"), plan("raw_damaged", 0, name)])?
    xp.has(f"{platform} {name}", kept[1].stderr.join(separator: "\n"), "! Warning: keeping installed stuff (")?
  }
  Ok()
}

proc img_stem(c: xp.Case) -> Result[Str, Error] {
  let platform = platform_of(c)?
  let arch = arch_of(platform)
  Ok(if platform == "darwin" { f"img-{arch}-apple-darwin" } else { f"img-{arch}-unknown-linux-musl-static" })
}

proc prerelease_repository(tool: Str) -> Str {
  match tool {
    "gdrive" => "joshuarli/gdrive"
    "img" => "joshuarli/img"
    "lz" => "joshuarli/lz"
    else => "laputa-systems/cargo-mutants"
  }
}

proc prerelease_refusal(c: xp.Case, name: Str) -> Result[Unit, Error] {
  let repository = prerelease_repository("img")
  let stem = img_stem(c)?
  let base = f"https://github.com/{repository}/releases/download/release-{SHA}"
  match name {
    "digest" => { let _ = prerelease(c, "img", repository, Pre(digest: ONES))? }
    "unlisted" => { let _ = prerelease(c, "img", repository, Pre(listed: false))? }
    "sums" => { let _ = prerelease(c, "img", repository, Pre(sums: false))? }
    "download" => {
      let unranged: Map[Any] = {status_unranged: 500}
      let _ = prerelease(c, "img", repository, Pre(extra: unranged))?
    }
    "member" => { let _ = prerelease(c, "img", repository, Pre(members: [regular("other", "x")]))? }
    "tag" => { let _ = prerelease(c, "img", repository, Pre(tag: "release-latest"))? }
    "no feed" => {
      let _ = prerelease(c, "img", repository)?
      kit.unserve(c, f"https://github.com/{repository}/releases.atom")?
    }
    "archive" => {
      let _ = prerelease(c, "img", repository)?
      kit.unserve(c, f"{base}/{stem}.tar.xz")?
    }
    else => { return xp.fail(f"unknown refusal {name}") }
  }
  Ok()
}

proc prerelease_act(c: xp.Case, name: Str) -> Result[Unit, Error] {
  match name {
    "fresh" => {
      let _ = prerelease(c, "gdrive", prerelease_repository("gdrive"))?
      let _ = prerelease(c, "img", prerelease_repository("img"))?
      let _ = prerelease(c, "lz", prerelease_repository("lz"), Pre(extension: "zip"))?
      let _ = prerelease(c, "cargo-mutants", prerelease_repository("cargo-mutants"))?
      Ok()
    }
    "newer" => {
      let _ = prerelease(c, "img", prerelease_repository("img"), Pre(tag: f"release-{OTHER_SHA}", etag: "\"two\""))?
      let _ = prerelease(c, "cargo-mutants", prerelease_repository("cargo-mutants"), Pre(etag: "\"three\""))?
      Ok()
    }
    "img" => {
      let _ = prerelease(c, "img", prerelease_repository("img"))?
      Ok()
    }
    else => prerelease_refusal(c, name)
  }
}

proc sha_prerelease_tools(c: xp.Case) -> Result[Unit, Error] {
  for platform in ["darwin", "linux"] { sha_prerelease_tools_on(c, platform)? }
  Ok()
}

proc sha_prerelease_tools_on(c: xp.Case, platform: Str) -> Result[Unit, Error] {
  use_platform(c, platform)?
  let steps = compare(c, doer, ["gdrive", "img", "lz", "cargo-mutants"], [plan("prerelease", 0, "fresh"), plan("prerelease", 0, "fresh"), plan("prerelease", 0, "newer")])?
  xp.same_json(platform, states(steps[0])?, ["applied", "applied", "applied", "applied"])?
  xp.same("gdrive record", entry_of(steps[0], ".local/state/dl/gdrive")?[0].require(Str)?, "file")?
  xp.same_int("gdrive mode", entry_of(steps[0], ".local/bin/gdrive")?[1].require(Int)?, 0o711)?
  xp.same("less record", entry_of(steps[0], ".local/state/dl/less")?[0].require(Str)?, "file")?
  xp.same_int("less mode", entry_of(steps[0], ".local/bin/less")?[1].require(Int)?, 0o711)?
  xp.same_int(f"{platform} current", count_of(steps[1].stderr, " is current (release-"), 4)?
  let bin = f"{c.root}/home/.local/bin"
  xp.expect(f"✓ Installed {bin}/img" in steps[2].stderr, "img was not upgraded")?
  xp.expect(f"✓ Installed {bin}/less" not in steps[2].stderr, "less was reinstalled")?
  xp.same_json("img record", entry_of(steps[2], ".local/state/dl/img")?, file_row(0o644, digest(bytes_of(f"release-{OTHER_SHA}:\"two\"\n"))))?
  let stem = img_stem(c)?
  let base = f"https://github.com/joshuarli/img/releases/download/release-{SHA}"
  let refusals = [["digest", "release checksum mismatch"], ["unlisted", f"{stem} archive is not available for {platform}/{arch_of(platform)} in the newest 1 release(s): release-{SHA}"], ["sums", "SHA256SUMS download failed"],
                  ["download", f"{stem}.tar.xz download failed"], ["member", f"{stem}.tar.xz does not contain {stem}"], ["tag", "no valid release-<sha> prerelease found"],
                  ["no feed", "no valid release-<sha> prerelease found"], ["archive", f"{base}/{stem} archive is unreachable"]]
  for row in refusals {
    let refused = compare(c, doer, ["img"], [plan("prerelease", 1, row[0])])?
    expect_failure(refused[0], [row[1]])?
    xp.expect(".local/bin/img" not in refused[0].home, f"{platform} {row[0]}: img was installed")?
  }
  for name in ["tag", "no feed", "archive"] {
    let kept = compare(c, doer, ["img"], [plan("prerelease", 0, "img"), plan("prerelease", 0, name)])?
    xp.has(f"{platform} {name}", kept[1].stderr.join(separator: "\n"), "! Warning: keeping installed img (")?
  }
  Ok()
}

proc zzz_served(c: xp.Case, options: Map[Any]) -> Result[Unit, Error] {
  let tag = (options.get("tag") ?? "release-1").require(Str)?
  let etag = (options.get("etag") ?? "\"one\"").require(Str)?
  let extension = (options.get("extension") ?? "tar.xz").require(Str)?
  let given = (options.get("digest") ?? "").require(Str)?
  let stem = "zzz-linux-musl-static-x86_64"
  let repository = "laputa-systems/zzz"
  if (options.get("feed") ?? true).require(Bool)? { feed(c, repository, [[tag, "2026-01-02T00:00:00Z"]])? }
  let content = if (options.get("members") ?? "") == "other" { [regular("other", "x")] } else { [regular(stem, program("zzz", tag))] }
  let bundle = archive_of(c, extension, content)?
  let base = f"https://github.com/{repository}/releases/download/{tag}"
  var extra: Map[Any] = {}
  if "status_unranged" in options { extra = extra.set("status_unranged", options.get("status_unranged")?) }
  put_url(c, f"{base}/{stem}.{extension}", bundle, etag_extra(etag, extra))?
  if (options.get("sums") ?? true).require(Bool)? { sums(c, base, [[f"{stem}.{extension}", if given != "" { given } else { digest(bundle) }]])? }
  Ok()
}

proc zzz(c: xp.Case) -> Result[Unit, Error] {
  let refused = compare(c, doer, ["zzz"], [plan("noop", 1)])?
  expect_failure(refused[0], ["only Linux x86_64 and aarch64 musl static releases are published"])?
  use_platform(c, "linux")?
  let stem = "zzz-linux-musl-static-x86_64"
  let steps = compare(c, doer, ["zzz"], [plan("zzz_served"), plan("zzz_served"), plan("zzz_served", 0, {tag: "release-2", etag: "\"two\"", extension: "zip"})])?
  xp.same_json("zzz", entry_of(steps[0], ".local/bin/zzz")?, file_row(0o711, fingerprint("zzz", "release-1")))?
  xp.expect("· zzz is current (release-1)" in steps[1].stderr, "the repeat did not report current")?
  xp.same("record", entry_of(steps[2], ".local/state/dl/zzz")?[0].require(Str)?, "file")?
  let rows: List[List[Any]] = [[{feed: false}, "no release found"], [{digest: ONES}, "release checksum mismatch"], [{sums: false}, f"{stem}.tar.xz is not listed in SHA256SUMS"],
                               [{status_unranged: 500}, f"{stem}.tar.xz download failed"], [{members: "other"}, f"{stem}.tar.xz does not contain {stem}"]]
  for row in rows {
    let failed = compare(c, doer, ["zzz"], [plan("zzz_served", 1, row[0])])?
    expect_failure(failed[0], [kit.str_of(row[1])?])?
  }
  let unavailable = compare(c, doer, ["zzz"], [plan("zzz_served"), plan("zzz_refused")])?
  xp.has("kept", unavailable[1].stderr.join(separator: "\n"), "! Warning: keeping installed zzz (")
}

proc cargo_llvm_cov(c: xp.Case) -> Result[Unit, Error] {
  let source = fp"{xp.source()?}/sync_release_tools.xsh".read_text()?
  let finder = regex.compile("\"([A-Za-z0-9_-]+)\", \"([0-9a-f]{64})\"")?
  var mirrored: List[Any] = []
  var triples: List[Str] = []
  for found in finder.find(source) {
    let groups = finder.captures(found.text)
    let pair: List[Any] = [groups[groups.len() - 2], groups[groups.len() - 1]]
    triples = triples.push(groups[groups.len() - 2])
    mirrored = mirrored.push(pair)
  }
  xp.same_json("mirrored triples", triples |> sort() |> collect(), ["aarch64-apple-darwin", "aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"])?
  xp.check(c.fixture, mirrored)?
  for platform in ["darwin", "linux"] { cargo_llvm_cov_on(c, platform)? }
  Ok()
}

proc cargo_llvm_cov_on(c: xp.Case, platform: Str) -> Result[Unit, Error] {
  use_platform(c, platform)?
  let arch = arch_of(platform)
  let name = if platform == "darwin" { f"{arch}-apple-darwin" } else { f"{arch}-unknown-linux-musl" }
  let asset = f"cargo-llvm-cov-{name}.tar.gz"
  let current = compare(c, doer, ["cargo-llvm-cov"], [plan("llvm_installed")])?
  xp.expect("· cargo-llvm-cov is current (0.9.2)" in current[0].stderr, f"{platform}: not current")?
  let mismatch = compare(c, doer, ["cargo-llvm-cov"], [plan("llvm_replaced", 1, f"https://github.com/taiki-e/cargo-llvm-cov/releases/download/v0.9.2/{asset}")])?
  expect_failure(mismatch[0], [f"{asset} checksum mismatch"])?
  xp.same("download", mismatch[0].stderr[0], f"↓ Downloading {asset} ...")?
  let absent = compare(c, doer, ["cargo-llvm-cov"], [plan("noop", 1)])?
  expect_failure(absent[0], [f"{asset} download failed"])
}

proc macos_only_tools_are_skipped_on_linux(c: xp.Case) -> Result[Unit, Error] {
  use_platform(c, "linux")?
  let tools = ["mactop", "view", "bylaws"]
  let steps = compare(c, doer, tools, [plan("release_each", 1, tools)])?
  xp.same_json("states", states(steps[0])?, ["failed", "failed", "failed"])?
  var found: Map[Str] = {}
  for task in tasks_of(steps[0])? {
    let row = task.require(Map[Any])?
    found = found.set(row.get("name")?.require(Str)?, row.get("detail")?.require(Str)?)
  }
  xp.same_json("names", found.keys() |> sort() |> collect(), [f"tool:{tool}" for tool in tools] |> sort() |> collect())?
  for tool in tools { xp.has(tool, found.get(f"tool:{tool}")?, f"install {tool} skipped: no linux musl release is published")? }
  xp.same_json("installed", [name for name in steps[0].home.keys() if name.starts_with(".local/bin/") or name.starts_with("Applications") or name.starts_with("Library")], [])?
  xp.same_json("commands", steps[0].commands, [])
}


proc file_row(mode: Int, sha: Str) -> List[Any] {
  let found: List[Any] = ["file", mode, sha]
  found
}

proc dir_row(mode: Int) -> List[Any] {
  let found: List[Any] = ["dir", mode]
  found
}

proc link_row(target: Str) -> List[Any] {
  let found: List[Any] = ["link", target]
  found
}

proc app_stubs(c: xp.Case) -> Result[Unit, Error] {
  let log = commands_log(c)
  let hook = fp"{c.root}/codesign-hook"
  let launch_hook = fp"{c.root}/launchctl-hook"
  let status = fp"{c.root}/app-signing-status"
  let boot = fp"{c.root}/bootstrap-status"
  let once = fp"{c.root}/bootstrap-once"
  kit.script(c, "bin/codesign", f"#!/bin/sh\nprintf 'codesign %s\\n' \"$*\" >> '{log}'\nif [ \"$1\" = --force ]; then\n  (cd \"$4\" && find . -type f | sort | xargs cksum) >> '{log}'\n  [ ! -f '{hook}' ] || sh '{hook}' \"$4\"\n  [ ! -f '{status}' ] || exit \"$(cat '{status}')\"\nfi\n")?
  kit.script(c, "bin/launchctl", f"#!/bin/sh\nprintf 'launchctl %s\\n' \"$*\" >> '{log}'\nif [ \"$1\" = bootstrap ] && [ -f '{boot}' ]; then\n  code=$(cat '{boot}')\n  [ ! -f '{launch_hook}' ] || sh '{launch_hook}'\n  [ ! -f '{once}' ] || rm -f '{boot}' '{once}'\n  exit \"$code\"\nfi\n")
}

proc apps_dir(c: xp.Case) -> Path {
  fp"{c.root}/home/Applications"
}

proc agent_path(c: xp.Case) -> Path {
  fp"{c.root}/home/Library/LaunchAgents/com.mactop.plist"
}

proc stub_files(c: xp.Case) -> List[Path] {
  [fp"{c.root}/{name}" for name in ["app-signing-status", "bootstrap-status", "bootstrap-once", "codesign-hook", "launchctl-hook"]]
}

proc serve_apps(c: xp.Case, versions: List[Any]) -> Result[Unit, Error] {
  apps_dir(c).mkdir(parents: true)?
  for row in versions {
    let found = strings(row.require(List[Any])?)?
    let _ = release(c, found[0], Opts(tag: found[1], etag: found[2]))?
  }
  for stub in stub_files(c) { if xp.kind_at(stub) != "" { stub.unlink()? } }
  Ok()
}

proc serve_one(c: xp.Case, tool: Str, tag: Str, etag: Str) -> Result[Unit, Error] {
  serve_apps(c, [[tool, tag, etag]])
}

proc hidden(step: Step) -> List[Str] {
  [name for name in step.home.keys() if name.starts_with("Applications/.") or name.starts_with("Library/LaunchAgents/.")] |> sort() |> collect()
}

proc app_files(step: Step) -> Map[List[Any]] {
  var found: Map[List[Any]] = {}
  for name in step.home.keys() {
    if name.starts_with("Applications") or name.starts_with("Library") { found = found.set(name, step.home.get(name) ?? []) }
  }
  found
}

proc sorted_names(names: List[Str]) -> List[Str] {
  names |> sort() |> collect()
}

proc launchctl_lines(step: Step) -> List[Str] {
  [each for each in step.commands if each.starts_with("launchctl")]
}

proc claimed_files(c: xp.Case) -> List[Str] {
  let record = fp"{c.root}/home/{OWNED_RECORD}"
  if !xp.has_file(record) { return [] }
  [each for each in kit.lines_of(record.read_text() ?? "") if !each.starts_with("E\t")]
}

proc inode_of(location: Path) -> Result[Int, Error] {
  Ok(fs.stat(location)?.ino)
}

proc plist_text(c: xp.Case) -> Str {
  "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\"\n  \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">\n<plist version=\"1.0\">\n<dict>\n  <key>Label</key><string>com.mactop</string>\n"
    + f"  <key>ProgramArguments</key><array>\n    <string>{c.root}/home/.local/bin/mactop</string>\n  </array>\n" + "  <key>RunAtLoad</key><true/>\n</dict>\n</plist>\n"
}

proc mactop_and_view_install_their_apps(c: xp.Case) -> Result[Unit, Error] {
  app_stubs(c)?
  let apps = apps_dir(c)
  let agent = agent_path(c)
  let uid = unix.id()?.uid
  let umask = fs.umask()?
  let first: List[Any] = [["mactop", "v1", "\"one\""], ["view", "v1", "\"one\""]]
  let steps = compare(c, doer, ["mactop", "view"], [plan("serve_apps", 0, first), plan("noop"), plan("lose_apps"), plan("upgrade_apps"), plan("lose_view")])?
  let fresh = steps[0]
  let repeat = steps[1]
  let reinstalled = steps[2]
  let upgraded = steps[3]
  let partial = steps[4]
  xp.same_json("states", states(fresh)?, ["applied", "applied"])?
  let home_map = fresh.home
  xp.same_int("mactop mode", entry_of(fresh, "Applications/mactop.app/Contents/MacOS/mactop")?[1].require(Int)?, 0o711)?
  xp.same_int("plist mode", entry_of(fresh, "Applications/mactop.app/Contents/Info.plist")?[1].require(Int)?, 0o666 - 0o666.bit_and(umask))?
  xp.same_json("app mode", entry_of(fresh, "Applications/mactop.app")?, dir_row(0o700))?
  xp.same_json("contents mode", entry_of(fresh, "Applications/mactop.app/Contents")?, dir_row(0o777 - 0o777.bit_and(umask)))?
  xp.same_json("agents mode", entry_of(fresh, "Library/LaunchAgents")?, dir_row(0o777 - 0o777.bit_and(umask)))?
  xp.same("agent", entry_of(fresh, "Library/LaunchAgents/com.mactop.plist")?[0].require(Str)?, "file")?
  xp.same_json("hidden", [name for name in home_map.keys() if name.starts_with("Applications/.")], [])?
  let claims = strings(entry_of(fresh, OWNED_RECORD)?[2].require(List[Any])?)?
  let wanted = [f"D\t{apps}/mactop.app", f"D\t{apps}/View.app", f"F\t{agent}", f"E\t{agent.parent()}", f"E\t{agent.parent().parent()}"]
  for line in wanted { xp.expect(line in claims, f"the ownership record does not claim {line}")? }
  let domain = f"gui/{uid}"
  let commands = fresh.commands
  let launches = [f"launchctl bootout {domain} {agent}", f"launchctl bootstrap {domain} {agent}", f"launchctl kickstart -k {domain}/com.mactop"]
  for expected in launches { xp.same_int(expected, [each for each in commands if each == expected].len(), 1)? }
  xp.same_int("mactop signing", [each for each in commands if each == f"codesign --force --sign - {apps}/.mactop.<stage>"].len(), 1)?
  xp.same_int("view quarantine", [each for each in commands if each == f"xattr -dr com.apple.quarantine {apps}/.view.<stage>"].len(), 1)?
  xp.same_json("launchctl", launchctl_lines(fresh), launches)?
  xp.expect(f"↓ Installing {apps}/mactop.app ..." in fresh.stderr, "mactop was not announced")?
  xp.expect(f"✓ Installed {apps}/View.app" in fresh.stderr, "View was not installed")?
  xp.expect(f"✓ Loaded {agent}" in fresh.stderr, "the agent was not loaded")?

  xp.same_json("repeat commands", repeat.commands, [])?
  xp.lacks("repeat", repeat.stderr.join(separator: "\n"), "Installing")?
  same_home("repeat home", repeat, fresh)?

  xp.same_json("reinstalled record", entry_of(reinstalled, OWNED_RECORD)?, entry_of(fresh, OWNED_RECORD)?)?
  xp.expect(f"↓ Installing {apps}/mactop.app ..." in reinstalled.stderr, "mactop was not reinstalled")?
  xp.expect("· mactop is current (v1)" in reinstalled.stderr, "mactop was not current")?
  xp.same_int("reinstalled launchctl", launchctl_lines(reinstalled).len(), 3)?
  xp.same_json("reinstalled binary", entry_of(reinstalled, "Applications/mactop.app/Contents/MacOS/mactop")?, entry_of(fresh, "Applications/mactop.app/Contents/MacOS/mactop")?)?

  for pair in [["mactop", "mactop.app"], ["view", "View.app"]] {
    let bundled = entry_of(upgraded, f"Applications/{pair[1]}/Contents/MacOS/{pair[0]}")?[2].require(Str)?
    xp.same(f"{pair[0]} bundle", bundled, fingerprint(pair[0], "v2"))?
    xp.same(f"{pair[0]} launcher", bundled, entry_of(upgraded, f".local/bin/{pair[0]}")?[2].require(Str)?)?
  }
  xp.same_json("upgraded hidden", [name for name in upgraded.home.keys() if name.starts_with("Applications/.")], [])?
  xp.same_json("upgraded agent", entry_of(upgraded, "Library/LaunchAgents/com.mactop.plist")?, entry_of(fresh, "Library/LaunchAgents/com.mactop.plist")?)?
  xp.same_json("upgraded agent leftovers", [name for name in upgraded.home.keys() if name.starts_with("Library/LaunchAgents/.")], [])?

  xp.same_json("partial", [each for each in partial.commands if each.starts_with("launchctl") or each.starts_with("codesign --force")], [f"codesign --force --sign - {apps}/.view.<stage>"])?
  xp.same("plist text", agent.read_text()?, plist_text(c))
}

proc unmanaged_prepare(c: xp.Case, name: Str) -> Result[Unit, Error] {
  serve_apps(c, [["mactop", "v1", "\"one\""], ["view", "v1", "\"one\""]])?
  let apps = apps_dir(c)
  let agent = agent_path(c)
  let elsewhere = fp"{c.root}/elsewhere"
  elsewhere.mkdir(parents: true)?
  fp"{elsewhere}/Contents".mkdir(parents: true)?
  fp"{elsewhere}/Contents/mine".write("mine")?
  fp"{elsewhere}/plist".write("mine")?
  match name {
    "bundles" => {
      for app in ["mactop.app", "View.app"] {
        fp"{apps}/{app}/Contents".mkdir(parents: true)?
        fp"{apps}/{app}/Contents/mine".write("mine")?
      }
      Ok()
    }
    "symlinked apps" => {
      fp"{apps}/mactop.app".symlink(to: elsewhere)?
      fp"{apps}/View.app".symlink(to: elsewhere)
    }
    "plist" => {
      agent.parent().mkdir(parents: true)?
      agent.write("mine")
    }
    "symlinked plist" => {
      agent.parent().mkdir(parents: true)?
      agent.symlink(to: fp"{elsewhere}/plist")
    }
    else => xp.fail(f"unknown case {name}")
  }
}

proc unmanaged_apps_and_agents_are_refused_untouched(c: xp.Case) -> Result[Unit, Error] {
  app_stubs(c)?
  let apps = apps_dir(c)
  let agent = agent_path(c)
  let elsewhere = fp"{c.root}/elsewhere"
  let mine = digest(bytes_of("mine"))
  let rows: List[List[Any]] = [["bundles", ["mactop", "view"]], ["symlinked apps", ["mactop", "view"]], ["plist", ["mactop"]], ["symlinked plist", ["mactop"]]]
  for row in rows {
    let name = kit.str_of(row[0])?
    let tools = strings(row[1].require(List[Any])?)?
    let step = compare(c, doer, tools, [plan("unmanaged", 1, name)])?[0]
    xp.same_json(name, states(step)?, [each for each in ["failed" for _ in tools]])?
    var index = 0
    for detail in details(step)? {
      let tool = tools[index]
      let found = if name == "bundles" or name == "symlinked apps" { fp"{apps}/{if tool == "mactop" { "mactop.app" } else { "View.app" }}" } else { agent }
      xp.same(f"{name} {tool}", detail, f"RuntimeError: install {tool} skipped: existing {found} is not managed by sync")?
      index += 1
    }
    xp.same_json(f"{name} commands", step.commands, [])?
    xp.same_json(f"{name} hidden", hidden(step), [])?
    xp.same_json(f"{name} claimed", claimed_files(c), [])?
    for tool in tools { xp.expect(f".local/bin/{tool}" not in step.home, f"{name}: {tool} was installed")? }
    if name == "bundles" {
      for app in ["mactop.app", "View.app"] {
        xp.same_json(f"{app} mine", entry_of(step, f"Applications/{app}/Contents/mine")?, file_row(0o644, mine))?
        xp.same_json(f"{app} entries", sorted_names([each for each in step.home.keys() if each.starts_with(f"Applications/{app}/")]), [f"Applications/{app}/Contents", f"Applications/{app}/Contents/mine"])?
      }
    } else if name == "symlinked apps" {
      xp.same_json("mactop link", entry_of(step, "Applications/mactop.app")?, link_row(elsewhere.display()))?
      xp.same_json("view link", entry_of(step, "Applications/View.app")?, link_row(elsewhere.display()))?
      xp.same("link target", fp"{elsewhere}/Contents/mine".read_text()?, "mine")?
    } else if name == "plist" {
      xp.same_json("plist", entry_of(step, "Library/LaunchAgents/com.mactop.plist")?, file_row(0o644, mine))?
      xp.expect("Applications/mactop.app" not in step.home, "an app was installed")?
    } else {
      xp.same_json("plist link", entry_of(step, "Library/LaunchAgents/com.mactop.plist")?, link_row(f"{elsewhere}/plist"))?
      xp.same("plist target", fp"{elsewhere}/plist".read_text()?, "mine")?
      xp.expect("Applications/mactop.app" not in step.home, "an app was installed")?
    }
  }
  Ok()
}

proc upgrade_pair(c: xp.Case) -> Result[Unit, Error] {
  newer_release(c, "mactop")?
  newer_release(c, "view")
}

proc recorded_apps_upgrade_and_changed_ones_are_refused(c: xp.Case) -> Result[Unit, Error] {
  app_stubs(c)?
  let apps = apps_dir(c)
  let first: List[Any] = [["mactop", "v1", "\"one\""], ["view", "v1", "\"one\""]]
  let steps = compare(c, doer, ["mactop", "view"], [plan("serve_apps", 0, first), plan("before_manifest")])?
  let legacy = steps[1].home
  xp.same_json("states", states(steps[1])?, ["applied", "applied"])?
  xp.same_json("leftovers", [name for name in legacy.keys() if name.ends_with("/old") or name.ends_with("dl-owned.verified.json")], [".local/state/sync/dl-owned.verified.json"])?
  xp.same_json("agent", entry_of(steps[1], "Library/LaunchAgents/com.mactop.plist")?, entry_of(steps[0], "Library/LaunchAgents/com.mactop.plist")?)?
  xp.same("view v2", entry_of(steps[1], "Applications/View.app/Contents/MacOS/view")?[2].require(Str)?, fingerprint("view", "v2"))?
  for row in [["app", "edit_app", "mactop.app"], ["agent", "edit_agent", "com.mactop.plist"]] {
    let one: List[Any] = [["mactop", "v1", "\"one\""]]
    let outcome = compare(c, doer, ["mactop"], [plan("serve_apps", 0, one), plan(row[1], 1)])?
    expect_failure(outcome[1], ["install mactop skipped: existing "])?
    xp.expect(details(outcome[1])?[0].ends_with(f"{row[2]} is not managed by sync"), f"{row[0]}: {details(outcome[1])?[0]}")?
    let before = sorted_names(app_files(outcome[0]).keys() |> collect())
    let after = sorted_names([name for name in app_files(outcome[1]).keys() if name != "Applications/mactop.app/Contents/mine"])
    xp.same_json(f"{row[0]} files", after, before)?
    xp.same_json(f"{row[0]} launcher", entry_of(outcome[1], ".local/bin/mactop")?, entry_of(outcome[0], ".local/bin/mactop")?)?
    xp.same_json(f"{row[0]} commands", outcome[1].commands, [])?
    xp.same_json(f"{row[0]} hidden", hidden(outcome[1]), [])?
  }
  Ok()
}

proc recorded_links_and_unrecorded_apps_beside_other_records_are_refused(c: xp.Case) -> Result[Unit, Error] {
  app_stubs(c)?
  let elsewhere = fp"{c.root}/elsewhere"
  let one: List[Any] = [["mactop", "v1", "\"one\""]]
  let steps = compare(c, doer, ["mactop"], [plan("serve_apps", 0, one), plan("linked_app", 1)])?
  xp.expect(details(steps[1])?[0].ends_with("mactop.app is not managed by sync"), details(steps[1])?[0])?
  xp.same_json("link", entry_of(steps[1], "Applications/mactop.app")?, link_row(elsewhere.display()))?
  xp.same("kept", fp"{elsewhere}/kept".read_text()?, "kept")?
  let step = compare(c, doer, ["mactop"], [plan("beside", 1)])?[0]
  xp.expect(details(step)?[0].ends_with("mactop.app is not managed by sync"), details(step)?[0])?
  xp.same("mine", entry_of(step, "Applications/mactop.app/Contents/mine")?[0].require(Str)?, "file")?
  xp.same_json("commands", step.commands, [])
}

proc rollback_failures_are_appended_to_the_original(c: xp.Case) -> Result[Unit, Error] {
  app_stubs(c)?
  let agent = agent_path(c)
  let domain = f"gui/{unix.id()?.uid}"
  let one: List[Any] = [["mactop", "v1", "\"one\""]]
  let steps = compare(c, doer, ["mactop"], [plan("serve_apps", 0, one), plan("bootstrap_fails", 1)])?
  let installed = steps[0]
  let failed = steps[1]
  let command = f"command failed (5): launchctl bootstrap {domain} {agent}"
  xp.same_json("details", details(failed)?, [f"InstallError: {command}; rollback failed: {command}"])?
  xp.same_json("files", app_files(failed), app_files(installed))?
  xp.same_json("hidden", hidden(failed), [])?
  xp.same_json("launchctl", launchctl_lines(failed), [f"launchctl bootout {domain} {agent}", f"launchctl bootstrap {domain} {agent}", f"launchctl bootout {domain}/com.mactop", f"launchctl bootstrap {domain} {agent}"])
}

proc hook_script(c: xp.Case, kind: Str) -> Str {
  let apps = apps_dir(c)
  let agent = agent_path(c)
  let appear = f"mkdir -p '{apps}/mactop.app/Contents' && printf mine > '{apps}/mactop.app/Contents/mine'\n"
  if kind == "appear" { return appear }
  if kind == "replace" { return f"rm -rf '{apps}/mactop.app' && " + appear }
  f"mkdir -p '{agent.parent()}' && printf mine > '{agent}'\n"
}

proc signing_plans(name: Str) -> List[Plan] {
  let one: List[Any] = [["mactop", "v1", "\"one\""]]
  if name == "new app" { return [plan("hook_first", 1, "appear")] }
  if name == "new plist" { return [plan("hook_first", 1, "plist")] }
  [plan("serve_apps", 0, one), plan("hook_upgrade", 1)]
}

proc an_unmanaged_app_that_appears_during_signing_survives(c: xp.Case) -> Result[Unit, Error] {
  app_stubs(c)?
  let mine = digest(bytes_of("mine"))
  let rows: List[List[Str]] = [["new app", "Applications/mactop.app/Contents/mine"], ["replaced app", "Applications/mactop.app/Contents/mine"], ["new plist", "Library/LaunchAgents/com.mactop.plist"]]
  for row in rows {
    let name = row[0]
    let step = compare(c, doer, ["mactop"], signing_plans(name))?[if name == "replaced app" { 1 } else { 0 }]
    xp.expect(details(step)?[0].ends_with("is not managed by sync"), f"{name}: {details(step)?[0]}")?
    xp.same_json(f"{name} hidden", hidden(step), [])?
    xp.same_json(f"{name} survivor", entry_of(step, row[1])?, file_row(0o644, mine))?
    if name != "new plist" {
      xp.same_json(f"{name} entries", sorted_names([each for each in step.home.keys() if each.starts_with("Applications/mactop.app/")]), ["Applications/mactop.app/Contents", "Applications/mactop.app/Contents/mine"])?
    } else {
      xp.expect("Applications/mactop.app" not in step.home, "an app was installed")?
    }
    xp.same_json(f"{name} launchctl", launchctl_lines(step), [])?
  }
  Ok()
}

proc thaw(c: xp.Case) -> Result[Unit, Error] {
  let variables = kit.env_of(c)?
  let place = fp"{c.root}/home"
  if !kit.on_linux()? { let _ = xp.exec(["/usr/bin/chflags", "-R", "nouchg", place.display()], variables, c.root) }
  let _ = xp.exec(["/bin/chmod", "-R", "u+w", place.display()], variables, c.root)
  Ok()
}

proc compare_frozen(c: xp.Case, tools: List[Str], plans: List[Plan]) -> Result[List[Step], Error] {
  defer { let _ = thaw(c) }
  let found = trace(c, doer, tools, plans)?
  thaw(c)?
  for step in found {
    let kept = recorded(step)?
    var tasks: List[Any] = []
    for task in kept.get("report")?.require(Map[Any])?.get("tasks")?.require(List[Any])? {
      var stripped: Map[Any] = {}
      let row = task.require(Map[Any])?
      for key in row.keys() { if key != "detail" { stripped = stripped.set(key, row.get(key)?) } }
      tasks = tasks.push(stripped)
    }
    let report = kept.get("report")?.require(Map[Any])?.set("tasks", tasks)
    xp.check(c.fixture, kept.set("report", report).set("stderr", []))?
  }
  Ok(found)
}

proc a_swap_that_fails_restores_the_previous_app(c: xp.Case) -> Result[Unit, Error] {
  app_stubs(c)?
  let one: List[Any] = [["mactop", "v1", "\"one\""]]
  let outcome = compare_frozen(c, ["mactop"], [plan("serve_apps", 0, one), plan("swap_blocked", 1)])?
  let installed = outcome[0]
  let failed = outcome[1]
  xp.same_json("states", states(failed)?, ["failed"])?
  xp.has("blocked", details(failed)?[0], "Operation not permitted")?
  xp.lacks("rollback", details(failed)?[0], "rollback failed")?
  var kept: Map[List[Any]] = {}
  let now = app_files(failed)
  for name in now.keys() { if "/.mactop" not in name { kept = kept.set(name, now.get(name)?) } }
  xp.same_json("files", kept, app_files(installed))?
  xp.same_json("hidden", [name for name in hidden(failed) if "/." in name and !name.starts_with("Applications/.mactop.<stage>")], [])
}

proc a_new_bundle_that_cannot_be_removed_is_reported(c: xp.Case) -> Result[Unit, Error] {
  app_stubs(c)?
  let apps = apps_dir(c)
  let agent = agent_path(c)
  let domain = f"gui/{unix.id()?.uid}"
  let one: List[Any] = [["mactop", "v1", "\"one\""]]
  let outcome = compare_frozen(c, ["mactop"], [plan("serve_apps", 0, one), plan("stuck", 1)])?
  let command = f"command failed (5): launchctl bootstrap {domain} {agent}"
  let expected = f"InstallError: {command}; rollback failed: cannot remove {apps}/mactop.app: Permission denied (os error 13); previous bundle is at {apps}/.mactop-previous.<stage>"
  xp.same_json("details", details(outcome[1])?, [expected])?
  xp.same_json("agent", entry_of(outcome[1], "Library/LaunchAgents/com.mactop.plist")?, entry_of(outcome[0], "Library/LaunchAgents/com.mactop.plist")?)?
  xp.expect("Applications/.mactop-previous.<stage>/Contents/MacOS/mactop" in outcome[1].home, "the previous bundle is gone")
}

proc app_failures_clean_up_restore_and_retry(c: xp.Case) -> Result[Unit, Error] {
  app_stubs(c)?
  let apps = apps_dir(c)
  let agent = agent_path(c)
  let domain = f"gui/{unix.id()?.uid}"
  let signing_message = "InstallError: command failed (7): codesign --force --sign - "
  let rows: List[List[Any]] = [["mactop", "codesign", "app-signing-status", "7", signing_message], ["view", "codesign", "app-signing-status", "7", signing_message],
                               ["mactop", "bootstrap", "bootstrap-status", "5", "InstallError: command failed (5): launchctl bootstrap "]]
  for row in rows {
    let found = strings(row)?
    let tool = found[0]
    let name = found[1]
    let message = found[4]
    let name_app = if tool == "mactop" { "mactop.app" } else { "View.app" }
    let one: List[Any] = [[tool, "v1", "\"one\""]]
    let flag: Map[Any] = {tool: tool, flag: found[2], code: found[3]}
    let steps = compare(c, doer, [tool], [plan("failure_first", 1, flag), plan("noop", 1), plan("failure_fixed", 0, flag), plan("noop")])?
    for step in [steps[0], steps[1]] {
      expect_failure(step, [message])?
      xp.same_json(f"{tool} {name} hidden", hidden(step), [])?
      xp.same_json(f"{tool} {name} files", sorted_names([key for key in app_files(step).keys() if key != "Applications" and key != "Library" and key != "Library/LaunchAgents"]), [])?
      xp.same(f"{tool} {name} launcher", xp.followed_kind(fp"{c.root}/home/.local/bin/{tool}"), "file")?
      let recorded_lines = strings(entry_of(step, OWNED_RECORD)?[2].require(List[Any])?)?
      xp.same_json(f"{tool} {name} claims", [each for each in recorded_lines if !each.starts_with("E\t")], [f"F\t{c.root}/home/.local/state/dl/{tool}"])?
      xp.expect(f"E\t{c.root}/home/.local/state/dl" in recorded_lines, "the state directory is not claimed")?
      xp.expect(f"↓ Installing {apps}/{name_app} ..." in step.stderr, f"{tool}: not announced")?
    }
    if name == "bootstrap" {
      xp.same_json("first launchctl", launchctl_lines(steps[0]), [f"launchctl bootout {domain} {agent}", f"launchctl bootstrap {domain} {agent}", f"launchctl bootout {domain}/com.mactop"])?
    }
    xp.same_json(f"{tool} {name} app", entry_of(steps[2], f"Applications/{name_app}")?, dir_row(0o700))?
    xp.same_json(f"{tool} {name} retried", states(steps[2])?, ["applied"])?
    xp.same_json(f"{tool} {name} retried hidden", hidden(steps[2]), [])?
    xp.expect(f"· {tool} is current (v1)" in steps[3].stderr, f"{tool}: not current")?
    xp.same_json(f"{tool} {name} repeat commands", steps[3].commands, [])?

    let upgrade: Map[Any] = {tool: tool, flag: found[2], code: found[3], once: name == "bootstrap"}
    let outcome = compare(c, doer, [tool], [plan("serve_apps", 0, one), plan("failure_upgrade", 1, upgrade), plan("failure_fixed", 0, flag), plan("noop")])?
    let installed = outcome[0]
    let failed = outcome[1]
    let retried = outcome[2]
    let repeated = outcome[3]
    expect_failure(failed, [message])?
    xp.lacks("rollback", details(failed)?[0], "rollback failed")?
    xp.same_json(f"{tool} {name} upgrade hidden", hidden(failed), [])?
    xp.same_json(f"{tool} {name} upgrade files", app_files(failed), app_files(installed))?
    xp.same(f"{tool} {name} v2", entry_of(failed, f".local/bin/{tool}")?[2].require(Str)?, fingerprint(tool, "v2"))?
    xp.same_json(f"{tool} {name} record", entry_of(failed, OWNED_RECORD)?, entry_of(installed, OWNED_RECORD)?)?
    if name == "bootstrap" {
      xp.same_json("upgrade launchctl", launchctl_lines(failed), [f"launchctl bootout {domain} {agent}", f"launchctl bootstrap {domain} {agent}", f"launchctl bootout {domain}/com.mactop", f"launchctl bootstrap {domain} {agent}"])?
    }
    xp.same_json(f"{tool} {name} retry", states(retried)?, ["applied"])?
    xp.same_json(f"{tool} {name} retry hidden", hidden(retried), [])?
    xp.same(f"{tool} {name} retried bundle", entry_of(retried, f"Applications/{name_app}/Contents/MacOS/{tool}")?[2].require(Str)?, fingerprint(tool, "v2"))?
    xp.expect(f"· {tool} is current (v2)" in repeated.stderr, f"{tool}: v2 not current")?
    xp.expect(f"↓ Installing {apps}/{name_app} ..." not in repeated.stderr, f"{tool}: reinstalled")?
    xp.same_json(f"{tool} {name} final commands", repeated.commands, [])?
  }
  Ok()
}


proc options_of(arg: Any) -> Result[Map[Any], Error] {
  if arg == null { return Ok({}) }
  Ok(arg.require(Map[Any])?)
}

proc state_dir(c: xp.Case) -> Path {
  fp"{c.root}/home/.local/state/sync"
}

proc stub_file(c: xp.Case, name: Str) -> Path {
  fp"{c.root}/{name}"
}

proc remove_if_present(location: Path) -> Result[Unit, Error] {
  if xp.kind_at(location) != "" { location.unlink()? }
  Ok()
}

proc app_act(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  let apps = apps_dir(c)
  let agent = agent_path(c)
  let elsewhere = fp"{c.root}/elsewhere"
  match name {
    "serve_apps" => serve_apps(c, arg.require(List[Any])?)
    "lose_apps" => {
      fp"{apps}/mactop.app".remove()?
      fp"{apps}/View.app".remove()?
      c.scratch.mkdir(parents: true)?
      fp"{c.scratch}/inode".write(f"{inode_of(agent)?}")
    }
    "upgrade_apps" => {
      xp.expect(f"{inode_of(agent)?}" != fp"{c.scratch}/inode".read_text()?, "the agent was rewritten in place")?
      upgrade_pair(c)
    }
    "lose_view" => fp"{apps}/View.app".remove()
    "unmanaged" => unmanaged_prepare(c, kit.str_of(arg)?)
    "before_manifest" => {
      fp"{state_dir(c)}/dl-owned.verified.json".unlink()?
      fp"{apps}/mactop.app/Contents/old".write("old")?
      fp"{apps}/View.app/Contents/old".write("old")?
      agent.write("old agent")?
      upgrade_pair(c)
    }
    "edit_app" => {
      fp"{apps}/mactop.app/Contents/mine".write("mine")?
      upgrade_pair(c)
    }
    "edit_agent" => {
      agent.write("mine")?
      upgrade_pair(c)
    }
    "linked_app" => {
      fp"{state_dir(c)}/dl-owned.verified.json".unlink()?
      fp"{apps}/mactop.app".remove()?
      elsewhere.mkdir(parents: true)?
      fp"{elsewhere}/kept".write("kept")?
      fp"{apps}/mactop.app".symlink(to: elsewhere)?
      newer_release(c, "mactop")
    }
    "beside" => {
      serve_one(c, "mactop", "v1", "\"one\"")?
      fp"{apps}/mactop.app/Contents".mkdir(parents: true)?
      fp"{apps}/mactop.app/Contents/mine".write("mine")?
      state_dir(c).mkdir(parents: true)?
      fp"{state_dir(c)}/dl-owned".write(f"F\t{c.root}/home/.local/bin/other\n")
    }
    "bootstrap_fails" => {
      serve_one(c, "mactop", "v2", "\"two\"")?
      newer_release(c, "mactop")?
      stub_file(c, "bootstrap-status").write("5")
    }
    "hook_first" => {
      serve_one(c, "mactop", "v1", "\"one\"")?
      stub_file(c, "codesign-hook").write(hook_script(c, kit.str_of(arg)?))
    }
    "hook_upgrade" => {
      serve_one(c, "mactop", "v2", "\"two\"")?
      newer_release(c, "mactop")?
      stub_file(c, "codesign-hook").write(hook_script(c, "replace"))
    }
    "swap_blocked" => {
      serve_one(c, "mactop", "v2", "\"two\"")?
      newer_release(c, "mactop")?
      stub_file(c, "codesign-hook").write("chflags uchg \"$1\"\n")
    }
    "stuck" => {
      serve_one(c, "mactop", "v2", "\"two\"")?
      newer_release(c, "mactop")?
      stub_file(c, "bootstrap-status").write("5")?
      stub_file(c, "bootstrap-once").write("")?
      stub_file(c, "launchctl-hook").write(f"chmod -R a-w '{apps}/mactop.app'\n")
    }
    "failure_first" => {
      let found = options_of(arg)?
      serve_one(c, found.get("tool")?.require(Str)?, "v1", "\"one\"")?
      stub_file(c, found.get("flag")?.require(Str)?).write(found.get("code")?.require(Str)?)
    }
    "failure_upgrade" => {
      let found = options_of(arg)?
      let tool = found.get("tool")?.require(Str)?
      serve_one(c, tool, "v2", "\"two\"")?
      newer_release(c, tool)?
      stub_file(c, found.get("flag")?.require(Str)?).write(found.get("code")?.require(Str)?)?
      if found.get("once")?.require(Bool)? { stub_file(c, "bootstrap-once").write("")? }
      Ok()
    }
    "failure_fixed" => remove_if_present(stub_file(c, options_of(arg)?.get("flag")?.require(Str)?))
    else => xp.fail(f"unknown action {name}")
  }
}

proc doer(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  let bin = home(c, ".local/bin")
  match name {
    "noop" => Ok()
    "generic_fresh" => generic_fresh(c)
    "generic_newer" => {
      for tool in ["fastermod", "ish", "rage"] { newer_release(c, tool)? }
      Ok()
    }
    "generic_repaired" => fp"{bin}/fz".unlink()
    "archive_fresh" => {
      let _ = release(c, "fastermod")?
      Ok()
    }
    "archive_broken" => {
      let _ = release(c, "fastermod")?
      archive_damage(c, kit.str_of(arg)?)
    }
    "launcher_directory" => fp"{bin}/fastermod".mkdir(parents: true)
    "serve_fastermod" => {
      let _ = release(c, "fastermod")?
      Ok()
    }
    "signing_fails" => {
      let _ = release(c, "fastermod")?
      signing(c).write("7")
    }
    "managed_node" => {
      let managed = fp"{c.root}/home/.local/share/nodejs/current/bin"
      managed.mkdir(parents: true)?
      kit.put(fp"{managed}/node", "#!/bin/sh\n", 0o755)?
      kit.put(fp"{managed}/codesign", f"#!/bin/sh\nprintf 'managed codesign\\n' >> '{commands_log(c)}'\n", 0o755)?
      let _ = release(c, "fastermod")?
      Ok()
    }
    "releases" => serve_releases(c, "vault", options_of(arg)?)
    "raw" => {
      let _ = raw(c, options_of(arg)?)?
      Ok()
    }
    "raw_damaged" => raw_damaged(c, kit.str_of(arg)?)
    "prerelease" => prerelease_act(c, kit.str_of(arg)?)
    "zzz_served" => zzz_served(c, options_of(arg)?)
    "zzz_refused" => refuse(c, "https://github.com/laputa-systems/zzz/releases/download/release-1/zzz-linux-musl-static-x86_64.tar.xz", 404)
    "llvm_installed" => {
      kit.put(fp"{bin}/cargo-llvm-cov", "#!/bin/sh\n", 0o755)?
      kit.put(home(c, ".local/state/dl/cargo-llvm-cov"), "0.9.2\n")
    }
    "llvm_replaced" => put_url(c, kit.str_of(arg)?, packed(c, [regular("cargo-llvm-cov", "x")], "gz")?)
    "release_each" => {
      for tool in strings(arg.require(List[Any])?)? { let _ = release(c, tool)? }
      Ok()
    }
    else => app_act(c, name, arg)
  }
}

proc supported() -> Result[Bool, Error] {
  Ok(true)
}

proc cases() -> Result[List[Str], Error] {
  let hosted = kit.on_linux()?
  let root_user = applet.current_euid() == 0
  var found: List[Str] = []
  for name in ["generic_release_tools_install_repeat_and_replace_like_python", "archive_refusals_and_kept_installs_match_python", "a_directory_at_the_launcher_is_not_an_install",
               "a_missing_quarantine_tool_fails_like_python", "failed_signing_leaves_the_staged_file_like_python", "commands_run_with_the_managed_nodejs_first_on_path",
               "the_newest_complete_release_is_installed_when_the_newest_lacks_this_platform", "a_newest_release_that_cannot_be_read_is_not_passed_over", "a_full_disk_is_named", "raw_stuff_release_matches_python", "sha_prerelease_tools_match_python", "zzz_matches_python", "cargo_llvm_cov_matches_python",
               "macos_only_tools_are_skipped_on_linux_like_python", "mactop_and_view_install_their_apps_like_python", "unmanaged_apps_and_agents_are_refused_untouched_like_python",
               "recorded_apps_upgrade_and_changed_ones_are_refused_like_python", "recorded_links_and_unrecorded_apps_beside_other_records_are_refused_like_python",
               "rollback_failures_are_appended_to_the_original_like_python", "an_unmanaged_app_that_appears_during_signing_survives_like_python"] {
    found = found.push(f"{CLASS}.test_{name}")
  }
  if !hosted { found = found.push(f"{CLASS}.test_a_swap_that_fails_restores_the_previous_app_like_python") }
  if !root_user { found = found.push(f"{CLASS}.test_a_new_bundle_that_cannot_be_removed_is_reported_like_python") }
  found = found.push(f"{CLASS}.test_app_failures_clean_up_restore_and_retry_like_python")
  Ok(found)
}

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  match c.name.replace(f"{CLASS}.test_", with: "") {
    "generic_release_tools_install_repeat_and_replace_like_python" => generic_release_tools(c)
    "archive_refusals_and_kept_installs_match_python" => archive_refusals_and_kept_installs(c)
    "a_directory_at_the_launcher_is_not_an_install" => a_directory_at_the_launcher_is_not_an_install(c)
    "a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    "a_missing_quarantine_tool_fails_like_python" => a_missing_quarantine_tool_fails(c)
    "failed_signing_leaves_the_staged_file_like_python" => failed_signing_leaves_the_staged_file(c)
    "commands_run_with_the_managed_nodejs_first_on_path" => commands_run_with_the_managed_nodejs_first_on_path(c)
    "the_newest_complete_release_is_installed_when_the_newest_lacks_this_platform" => newest_complete_release(c)
    "a_newest_release_that_cannot_be_read_is_not_passed_over" => unreadable_newest_release(c)
    "a_full_disk_is_named" => full_disk_is_named()
    "raw_stuff_release_matches_python" => raw_stuff_release(c)
    "sha_prerelease_tools_match_python" => sha_prerelease_tools(c)
    "zzz_matches_python" => zzz(c)
    "cargo_llvm_cov_matches_python" => cargo_llvm_cov(c)
    "macos_only_tools_are_skipped_on_linux_like_python" => macos_only_tools_are_skipped_on_linux(c)
    "mactop_and_view_install_their_apps_like_python" => mactop_and_view_install_their_apps(c)
    "unmanaged_apps_and_agents_are_refused_untouched_like_python" => unmanaged_apps_and_agents_are_refused_untouched(c)
    "recorded_apps_upgrade_and_changed_ones_are_refused_like_python" => recorded_apps_upgrade_and_changed_ones_are_refused(c)
    "recorded_links_and_unrecorded_apps_beside_other_records_are_refused_like_python" => recorded_links_and_unrecorded_apps_beside_other_records_are_refused(c)
    "rollback_failures_are_appended_to_the_original_like_python" => rollback_failures_are_appended_to_the_original(c)
    "an_unmanaged_app_that_appears_during_signing_survives_like_python" => an_unmanaged_app_that_appears_during_signing_survives(c)
    "a_swap_that_fails_restores_the_previous_app_like_python" => a_swap_that_fails_restores_the_previous_app(c)
    "a_new_bundle_that_cannot_be_removed_is_reported_like_python" => a_new_bundle_that_cannot_be_removed_is_reported(c)
    "app_failures_clean_up_restore_and_retry_like_python" => app_failures_clean_up_restore_and_retry(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

const REPLAY_CASES = ["XshReleaseToolsTests.test_a_corrupted_fixture_fails_the_replay"]

exit xp.suite(MODULE, [name for name in cases()? if name not in REPLAY_CASES], REPLAY_CASES, dispatch, args)
