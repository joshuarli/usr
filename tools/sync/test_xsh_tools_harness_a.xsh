##! The XSH claude, devin and opencode installers over served mirror archives and fake programs, offline, replayed against fixtures recorded from Python sync.

use xsh_prepared as xp
use xsh_tools_rig as rig

const MODULE = "test_xsh_tools_harness_a"
const OWNER = "XshHarnessATests."
const SOURCE_FILE = "sync_harness_tools.xsh"
const FILE_TYPES = "#!/bin/sh\ncase \"\x24(head -c 4 \"\x242\")\" in MACH) echo \"Mach-O 64-bit executable arm64\" ;; ELF!) echo \"ELF 64-bit LSB executable\" ;; *) echo \"POSIX shell script text executable\" ;; esac\n"
const MINIMAL = ["sh", "dirname", "cat", "mkdir", "mv", "rm", "ls", "env", "cksum", "printf", "uname", "date", "sleep", "tr", "head", "sed", "ln", "chmod",
                 "basename", "cut", "cp", "touch"]
const PROGRAM = "#!/bin/sh\necho harness\n"
const SHIM_TEXT = "#!/bin/sh\nexec \"\x24{HOME}/.opencode/bin/opencode\" \"\x24@\""
const OPENCODE_VERSION = "2.3.0"

type Pins = {claude: Str, mirror_base: Str, devin_base: Str}

proc constant(text: Str, name: Str) -> Result[Str, Error] {
  let found = regex.compile("(?m)^const " + name + " = \"([^\"]*)\"")?.captures(text)
  xp.expect(found.len() > 1, f"no constant {name}")?
  Ok(found[1])
}

proc module_text() -> Result[Str, Error] {
  Ok(fp"{xp.source()?}/{SOURCE_FILE}".read_text()?)
}

proc pins() -> Result[Pins, Error] {
  let text = module_text()?
  Ok(Pins(claude: constant(text, "CLAUDE_INSTALL_SHA256")?, mirror_base: constant(text, "MIRROR_BASE")?, devin_base: constant(text, "DEVIN_BASE")?))
}

proc opencode_target(platform: rig.Platform) -> Str {
  if platform == .Darwin { "darwin-arm64" } else { "linux-x64" }
}

proc devin_target(platform: rig.Platform) -> Str {
  if platform == .Darwin { "aarch64-apple-darwin" } else { "x86_64-unknown-linux" }
}

proc platforms() -> List[rig.Platform] {
  [.Darwin, .Linux]
}

proc label(platform: rig.Platform) -> Str {
  if platform == .Darwin { "darwin" } else { "linux" }
}

proc normalize(text: Str) -> Result[Str, Error] {
  let staged = regex.compile("/\\.(opencode|opencode-shim)\\.\\w{6,}(?:\\.tmp)?")?
  let temporary = regex.compile("\\.tmp[A-Za-z0-9_]{4,}")?
  let script = regex.compile("\\w+\\.install\\.\\w+")?
  Ok(script.replace(temporary.replace(staged.replace(text, with: "/." + r"${1}" + ".<stage>"), with: "<stage>"), with: "<script>"))
}

proc commands_log(c: xp.Case) -> Path {
  fp"{c.root}/commands.log"
}

proc start(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c, true)?
  let log = commands_log(c)
  let signing = fp"{c.root}/signing-status"
  rig.script(c, "bin/xattr", "#!/bin/sh\nprintf 'xattr %s\\n' \"\x24*\" >> '" + log.display() + "'\nexit 1\n")?
  rig.script(c, "bin/codesign", "#!/bin/sh\nprintf 'codesign %s\\n' \"\x24*\" >> '" + log.display() + "'\n[ ! -f '" + signing.display() + "' ] || exit \"\x24(cat '" + signing.display() + "')\"\n")?
  rig.script(c, "bin/file", FILE_TYPES)?
  rig.setenv(c, "SYNC_VERBOSE", "1")?
  rig.setenv(c, "SYNC_JOBS", "1")?
  rig.setenv(c, "SYNC_TEST_LOG", log.display())?
  rig.use_platform(c, .Darwin)
}

proc ldd(c: xp.Case, text: Str) -> Result[Unit, Error] {
  rig.script(c, "bin/ldd", "#!/bin/sh\nprintf '%s\\n' '" + text + "' >&2\n")
}

proc minimal(c: xp.Case, extra: List[Str] = [], programs: List[Str] = MINIMAL) -> Result[Unit, Error] {
  let tools = fp"{c.root}/minimal-bin"
  tools.mkdir(parents: true)?
  for name in ["uname", "codesign", "xattr"] {
    if !xp.has_entry(fp"{tools}/{name}") { fp"{tools}/{name}".symlink(to: fp"{c.root}/bin/{name}")? }
  }
  for name in programs + extra {
    for directory in ["/bin", "/usr/bin"] {
      if xp.has_entry(fp"{directory}/{name}") and !xp.has_entry(fp"{tools}/{name}") { fp"{tools}/{name}".symlink(to: fp"{directory}/{name}")? }
    }
  }
  rig.setenv(c, "PATH", tools.display())
}

proc without_minimal(programs: List[Str], removed: Str) -> List[Str] {
  [name for name in programs if name != removed]
}

proc begin(c: xp.Case) -> Result[Unit, Error] {
  rig.begin(c)?
  ldd(c, "ldd (GNU libc) 2.39")
}

proc observe(c: xp.Case, ran: xp.Run) -> Result[rig.Seen, Error] {
  rig.observe(c, ran, normalize, ["sh: ", "bash: "])
}

proc step_unchecked(c: xp.Case, tools: List[Str], status: Int) -> Result[rig.Seen, Error] {
  observe(c, rig.tools_run(c, tools, status)?)
}

proc step(c: xp.Case, tools: List[Str], status: Int) -> Result[rig.Seen, Error] {
  let seen = step_unchecked(c, tools, status)?
  xp.check(c.fixture, rig.recorded(seen))?
  Ok(seen)
}

proc same(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  xp.same_json(label, got, want)
}

proc stage_names(home: Map[Str]) -> List[Str] {
  [name for name in home.keys() if "<stage>" in name]
}

proc github_release(c: xp.Case, repo: Str, tag: Str, asset: Str, body: Bytes, checksum: Str?, download: Bool = true) -> Result[Str, Error] {
  let url = f"https://github.com/{repo}/releases/download/{tag}/{asset}"
  var entry: Map[Any] = {name: asset, browser_download_url: url}
  if let found = checksum { entry = entry.set("digest", f"sha256:{found}") }
  rig.feed(c, repo, [[tag, "2026-01-01T00:00:00Z"]])?
  rig.put_text(c, f"https://api.github.com/repos/{repo}/releases/tags/{tag}", json.encode({tag_name: tag, assets: [entry]})?)?
  if download { rig.put(c, url, body)? } else { rig.refuse(c, url)? }
  Ok(url)
}

proc pin(c: xp.Case, body: Bytes) -> Result[Unit, Error] {
  let source = fp"{c.root}/tools/sync/{SOURCE_FILE}"
  let text = source.read_text()?
  let pattern = regex.compile("(const CLAUDE_INSTALL_SHA256 = \")[0-9a-f]{64}(\")")?
  xp.expect(pattern.matches(text), "the checkout pins no Claude installer digest")?
  source.write(pattern.replace(text, with: r"${1}" + rig.digest(body) + r"${2}"))
}

const CLAUDE_HEAD = "#!/bin/bash\n{ printf \"script %s\\n\" \"\x24*\"; printf \"base %s\\n\" \"\x24(basename \"\x240\" | cut -d. -f1-2)\"; printf \"home %s\\n\" \"\x24HOME\"; printf \"path %s\\n\" \"\x24PATH\"; } >> \"\x24SYNC_TEST_LOG\"\n"
const CLAUDE_NATIVE = "mkdir -p \"\x24HOME/.local/share/claude/versions\" \"\x24HOME/.local/bin\"\nprintf \"#!/bin/sh\\necho claude\\n\" > \"\x24HOME/.local/share/claude/versions/2.0.0\"\nchmod 755 \"\x24HOME/.local/share/claude/versions/2.0.0\"\nln -sf \"\x24HOME/.local/share/claude/versions/2.0.0\" \"\x24HOME/.local/bin/claude\""

proc claude(c: xp.Case, body: Str = CLAUDE_NATIVE, member: Str = "install.sh", pinned: Bool = true, serve: Bool = true) -> Result[Bytes, Error] {
  var members = [rig.text_file(member, CLAUDE_HEAD + body + "\n")]
  if !pinned { members = members.push(rig.text_file("unpinned", "x")) }
  let bundle = rig.packed(c, members)?
  if pinned { pin(c, bundle)? }
  if serve { rig.put(c, f"{pins()?.mirror_base}/claude-install.tar.xz", bundle)? }
  Ok(bundle)
}

proc claude_default(c: xp.Case) -> Result[Unit, Error] {
  let _ = claude(c)?
  Ok()
}

proc pinned_digests_and_versions(c: xp.Case) -> Result[Unit, Error] {
  let known = pins()?
  xp.check(c.fixture, {claude: known.claude, mirror_base: known.mirror_base, devin_base: known.devin_base, shim: SHIM_TEXT})?
  xp.has("the shim text is in the module", module_text()?, "f\"#!/bin/sh\\nexec \\\"\x24{{HOME}}/.opencode/bin/opencode\\\" \\\"\x24@\\\"\"")
}

proc claude_install_repeat_and_legacy_reinstall(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Darwin)?
  let versions = ".local/share/claude/versions"
  let launcher = f"{c.root}/home/.local/bin/claude"
  begin(c)?
  claude_default(c)?
  let first = step(c, ["claude"], 0)?
  let second = step(c, ["claude"], 0)?
  rig.home(c, ".local/bin/claude").remove()?
  rig.write(c, f"{versions}/1.0.0", PROGRAM)?
  rig.link(c, ".local/bin/claude", rig.home(c, f"{versions}/1.0.0").display())?
  rig.write(c, ".local/state/dl/claude", "claude-1.0.0\n", 0o644)?
  let third = step(c, ["claude"], 0)?
  rig.home(c, ".local/bin/claude").remove()?
  rig.write(c, ".local/bin/claude", "MACH-binary")?
  rig.write(c, ".local/state/dl/claude", "stale\n", 0o644)?
  let fourth = step(c, ["claude"], 0)?
  rig.home(c, ".local/bin/claude").remove()?
  rig.write(c, ".local/bin/claude", "#!/bin/sh\n")?
  rig.write(c, ".local/state/dl/claude", "kept\n", 0o644)?
  let fifth = step(c, ["claude"], 0)?
  rig.home(c, ".local/bin/claude").remove()?
  rig.write(c, "elsewhere/claude", PROGRAM)?
  rig.link(c, ".local/bin/claude", rig.home(c, "elsewhere/claude").display())?
  rig.write(c, ".local/state/dl/claude", "claude-1.0.0\n", 0o644)?
  let sixth = step(c, ["claude"], 0)?
  same("foreign link", sixth.stderr, ["· claude is installed"])?
  same("applied", rig.states(first)?, ["applied"])?
  xp.same("installing", first.stderr[0], "↓ Installing Claude Code with the native installer ...")?
  xp.same("installed", first.stderr[first.stderr.len() - 1], f"✓ Installed Claude Code ({launcher})")?
  same("script", first.commands[0..2], ["script latest", "base claude.install"])?
  xp.expect(first.commands[3].starts_with(f"path {c.root}/home/.local/bin:"), "the installer did not run with the home bin first on PATH")?
  same("repeat", second.stderr, ["· claude is installed"])?
  same("repeat commands", second.commands, [])?
  for seen in [third, fourth] {
    xp.same("legacy reinstall", seen.stderr[0], "↓ Installing Claude Code with the native installer ...")?
    xp.lacks("legacy record", json.encode(seen.home.keys())?, ".local/state/dl/claude")?
  }
  same("own binary", fifth.stderr, ["· claude is installed"])?
  xp.expect(fifth.home.get(".local/state/dl/claude")?.starts_with("file "), "the record of an own binary was removed")?
  same("owned", rig.owned(first.home)?, [f"E\t{c.root}/home/.local/bin", f"E\t{c.root}/home/.local/state/dl", f"F\t{launcher}", f"F\t{c.root}/home/{versions}/2.0.0"])
}

type LinkBody = {name: Str, body: Str, claims: Int}

proc claude_ownership_of_a_link_target(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Linux)?
  let home = f"{c.root}/home"
  let rows = [
    LinkBody(name: "versions", body: linked(f"{home}/.local/share/claude/versions/9"), claims: 2),
    LinkBody(name: "claude home", body: linked(f"{home}/.claude/local/claude"), claims: 2),
    LinkBody(name: "relative", body: "mkdir -p \"\x24HOME/.local/share/claude/versions\"; printf x > \"\x24HOME/.local/share/claude/versions/9\"; chmod 755 \"\x24HOME/.local/share/claude/versions/9\"; ln -sf ../share/claude/versions/9 \"\x24HOME/.local/bin/claude\"", claims: 1),
    LinkBody(name: "outside", body: linked(f"{home}/elsewhere/claude"), claims: 1),
    LinkBody(name: "traversal", body: f"mkdir -p {home}/elsewhere {home}/.claude; printf x > {home}/elsewhere/claude; chmod 755 {home}/elsewhere/claude; ln -sf {home}/.claude/../elsewhere/claude \"\x24HOME/.local/bin/claude\"", claims: 1),
    LinkBody(name: "regular", body: "printf \"#!/bin/sh\\n\" > \"\x24HOME/.local/bin/claude\"; chmod 755 \"\x24HOME/.local/bin/claude\"", claims: 1),
  ]
  for row in rows {
    begin(c)?
    let _ = claude(c, "mkdir -p \"\x24HOME/.local/bin\"\n" + row.body)?
    let seen = step(c, ["claude"], 0)?
    same(row.name, rig.states(seen)?, ["applied"])?
    let claimed = [line for line in rig.owned(seen.home)? if !line.starts_with("E\t")]
    xp.same_int(row.name, claimed.len(), row.claims)?
  }
  Ok()
}

proc linked(target: Str) -> Str {
  "mkdir -p \"\x24(dirname " + target + ")\"; printf \"#!/bin/sh\\n\" > " + target + "; chmod 755 " + target + "; ln -sf " + target + " \"\x24HOME/.local/bin/claude\""
}

enum ClaudeFault { Unavailable, Refused, Mismatch, BadMember, Failing, Nothing }
type ClaudeFailure = {name: Str, fault: ClaudeFault, reason: Str}

proc damage_claude(c: xp.Case, fault: ClaudeFault) -> Result[Unit, Error] {
  if fault == .Refused { rig.refuse(c, f"{pins()?.mirror_base}/claude-install.tar.xz")? }
  if fault == .Mismatch { let _ = claude(c, pinned: false)? }
  if fault == .BadMember { let _ = claude(c, member: "./install.sh")? }
  if fault == .Failing { let _ = claude(c, "printf \"partial output\"; echo failing >&2; exit 3")? }
  if fault == .Nothing { let _ = claude(c, "true")? }
  Ok()
}

proc claude_installer_failures(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Darwin)?
  let launcher = f"{c.root}/home/.local/bin/claude"
  let rows = [
    ClaudeFailure(name: "unavailable", fault: .Unavailable, reason: "the mirror installer is unavailable"),
    ClaudeFailure(name: "refused", fault: .Refused, reason: "the mirror installer is unavailable"),
    ClaudeFailure(name: "digest", fault: .Mismatch, reason: "the mirror installer checksum mismatch"),
    ClaudeFailure(name: "member", fault: .BadMember, reason: "the mirror installer archive is missing install.sh"),
    ClaudeFailure(name: "failure", fault: .Failing, reason: "official installer failed"),
    ClaudeFailure(name: "nothing", fault: .Nothing, reason: f"official installer did not install {launcher}"),
  ]
  for row in rows {
    begin(c)?
    damage_claude(c, row.fault)?
    let seen = step(c, ["claude"], 1)?
    rig.expect_failure(seen, [f"RuntimeError: install claude skipped: {row.reason}"])?
    xp.same(row.name, seen.stderr[seen.stderr.len() - 1], f"✗ Skipping claude: {row.reason}")?
    xp.expect(".local/bin/claude" not in seen.home, f"{row.name}: a launcher was installed")?
  }
  begin(c)?
  damage_claude(c, .Failing)?
  let failed = step(c, ["claude"], 1)?
  same("failing installer", failed.stderr, ["↓ Installing Claude Code with the native installer ...", "partial outputfailing", "✗ Skipping claude: official installer failed"])
}

proc claude_without_bash(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Darwin)?
  minimal(c, programs: without_minimal(MINIMAL, "sh") + ["sh"])?
  begin(c)?
  claude_default(c)?
  let seen = step(c, ["claude"], 1)?
  rig.expect_failure(seen, ["FileNotFoundError: [Errno 2] No such file or directory: 'bash'"])
}

proc a_missing_file_command_warns_about_kept_launchers(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Darwin)?
  minimal(c, ["bash"])?
  for row in [["claude", "Claude"], ["opencode", "OpenCode"]] {
    begin(c)?
    rig.write(c, f".local/bin/{row[0]}", "#!/bin/sh\n")?
    rig.write(c, f".local/state/dl/{row[0]}", "recorded\n", 0o644)?
    let seen = step(c, [row[0]], 0)?
    same(row[0], seen.stderr, [f"! Warning: file is required to identify the existing {row[1]} launcher; keeping it", f"· {row[0]} is installed"])?
  }
  Ok()
}

const CLAUDE_LATEST = "https://downloads.claude.ai/claude-code-releases/latest"
const ZEROS = "0000000000000000000000000000000000000000000000000000000000000000"

proc an_old_cpu_installs_the_portable_defaults(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  begin(c)?
  rig.setenv(c, "DL_PROFILE", "desktop")?
  rig.setenv(c, "SYNC_CPU", "portable")?
  rig.use_platform(c, .Linux)?
  ldd(c, "musl libc")?
  rig.switch(c, {opencode: false, pi: true, "opencode-go": true})?
  let disabled = rig.tools_run(c, ["opencode"], 1)?
  xp.has("disabled", disabled.err + disabled.out, "disabled in harnesses.json")?
  xp.lacks("disabled defaults", rig.sync(c, ["list"], 0)?.out, "opencode")?
  rig.switch(c, {opencode: true})?
  let source = fp"{c.root}/tools/sync/{SOURCE_FILE}"
  let text = source.read_text()?
  let url = constant(text, "PORTABLE_OPENCODE_URL")?
  let bundle = rig.packed(c, [rig.text_file("opencode", "#!/bin/sh\necho unrecognized-version\n")], .Gzip)?
  rig.put(c, url, bundle)?
  let rejected = rig.tools_run(c, ["opencode"], 1)?
  xp.has("digest", rejected.err + rejected.out, "checksum mismatch")?
  source.write(text.replace(constant(text, "PORTABLE_OPENCODE_SHA256")?, with: rig.digest(bundle)))?
  let asset = "zzz-linux-musl-static-x86_64"
  let base = "https://github.com/laputa-systems/zzz/releases/download/release-1"
  let zzz = rig.packed(c, [rig.text_file(asset, PROGRAM)])?
  rig.feed(c, "laputa-systems/zzz", [["release-1", "2026-01-02T00:00:00Z"]])?
  rig.put(c, f"{base}/{asset}.tar.xz", zzz, {etag: "\"one\""})?
  rig.put_text(c, f"{base}/SHA256SUMS", f"{rig.digest(zzz)}  {asset}.tar.xz\n")?
  let ish_asset = "ish-x86_64-unknown-linux-musl-portable-static"
  let ish_base = "https://github.com/joshuarli/ish/releases/download/release-1"
  let ish_bundle = rig.packed(c, [rig.text_file(ish_asset, "#!/bin/sh\necho ish-portable 0.0.0\n")])?
  rig.feed(c, "joshuarli/ish", [["release-1", "2026-01-02T00:00:00Z"]])?
  rig.put(c, f"{ish_base}/{ish_asset}.tar.xz", ish_bundle, {etag: "\"ish-one\""})?
  rig.put_text(c, f"{ish_base}/SHA256SUMS", f"{rig.digest(ish_bundle)}  {ish_asset}.tar.xz\n")?
  let refused = rig.tools_run(c, ["pi"], 1)?
  xp.has("refusal", refused.err, "this CPU is older than x86-64-v3")?
  let ran = rig.tools_run(c, [], 0)?
  xp.has("report", ran.out, "skipped")?
  xp.has("report", ran.out, "pi")?
  xp.expect(xp.kind_at(rig.home(c, ".local/bin/zzz")) == "file", "missing zzz")?
  xp.expect(xp.kind_at(rig.home(c, ".local/bin/opencode")) == "file", "missing portable OpenCode launcher")?
  xp.expect(xp.kind_at(rig.home(c, ".local/bin/ish")) == "file", "missing portable ish")?
  let state = rig.home(c, ".local/state/dl/opencode")
  state.write("opencode-2.6.7-portable-old\n")?
  let updated = rig.tools_run(c, ["opencode"], 0)?
  xp.has("changed build", updated.err, "Downloading opencode")?
  xp.has("updated pin", state.read_text()?, rig.digest(bundle))?
  rig.unserve(c, url)?
  let repeat = rig.tools_run(c, ["opencode"], 0)?
  xp.has("repeat", repeat.err, "opencode is current")?
  xp.has("current plan", rig.sync(c, ["plan"], 0)?.out, "installed 2.6.7 (portable)")?
  rig.home(c, ".opencode/bin/opencode").remove()?
  xp.has("missing plan", rig.sync(c, ["plan"], 0)?.out, "portable OpenCode needs installation")?
  rig.write(c, ".local/bin/ish", "#!/bin/sh\nkill -s SEGV $$\n")?
  xp.has("broken ish plan", rig.sync(c, ["plan"], 0)?.out, "portable ish needs installation")?
  let ish_again = rig.tools_run(c, ["ish"], 0)?
  xp.has("ish reinstall", ish_again.err + ish_again.out, "Downloading")?
  xp.expect("ish-portable" in rig.home(c, ".local/bin/ish").read_text()?, "portable ish was not restored")?
  let missing = rig.tools_run(c, ["opencode"], 1)?
  xp.has("missing", missing.err + missing.out, "download failed")
}

proc platforms_doc(target: Str, entry: Any) -> Any {
  let empty: Map[Any] = {}
  empty.set(target, entry)
}

proc manifest_json(version: Any, platforms: Any) -> Str {
  json.encode({version: version, platforms: platforms}) ?? ""
}

proc devin(c: xp.Case, version: Str = "1.2.3", sha: Str = "", url: Str = "", members: List[rig.Member]? = null, format: Str = "tar.gz", manifest: Bytes? = null,
           body: Bytes? = null, serve: Bool = true) -> Result[Bytes, Error] {
  let target = devin_target(rig.platform_of(c)?)
  let content = members ?? [rig.text_file("bin/devin", PROGRAM), rig.text_file("lib/x", "x")]
  let bundle = if let given = body { given } else if format == "zip" { rig.zip_pack(content)? } else { rig.packed(c, content, .Gzip)? }
  let location = if url != "" { url } else { f"https://static.devin.ai/cli/{version}/devin-{target}.{format}" }
  let entry: Map[Any] = {url: location, sha256: if sha != "" { sha } else { rig.digest(bundle) }}
  let document = manifest ?? bytes.from_text(manifest_json(version, platforms_doc(target, entry)))
  rig.put(c, f"{pins()?.devin_base}/current/manifest.json", document)?
  if serve { rig.put(c, location, bundle)? }
  Ok(bundle)
}

proc devin_default(c: xp.Case) -> Result[Unit, Error] {
  let _ = devin(c)?
  Ok()
}

proc devin_version(c: xp.Case, version: Str, format: Str = "tar.gz") -> Result[Unit, Error] {
  let _ = devin(c, version, format: format)?
  Ok()
}

proc devin_install_upgrade_and_reuse(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  for platform in platforms() {
    rig.use_platform(c, platform)?
    let target = devin_target(platform)
    let versions = ".local/share/devin/cli/_versions"
    let launcher = f"{c.root}/home/.local/bin/devin"
    begin(c)?
    devin_default(c)?
    let first = step(c, ["devin"], 0)?
    devin_default(c)?
    let second = step(c, ["devin"], 0)?
    devin_version(c, "1.2.4", "zip")?
    let third = step(c, ["devin"], 0)?
    devin_version(c, "1.2.3")?
    let fourth = step(c, ["devin"], 0)?
    rig.home(c, ".local/state/dl/devin").write("stale\n")?
    devin_version(c, "1.2.3")?
    let fifth = step(c, ["devin"], 0)?
    same("applied", rig.states(first)?, ["applied"])?
    same("first", first.stderr, ["↓ Downloading devin 1.2.3 ...", f"✓ Installed {launcher}"])?
    same("reuse", second.stderr, ["· devin is current (1.2.3)"])?
    same("upgrade", third.stderr, ["↓ Downloading devin 1.2.4 ...", f"✓ Installed {launcher}"])?
    same("downgrade", fourth.stderr, [f"✓ Installed {launcher}"])?
    same("stale", fifth.stderr, [f"✓ Installed {launcher}"])?
    let home = first.home
    xp.same("launcher", home.get(".local/bin/devin")?, f"link {c.root}/home/{versions}/current/bin/devin")?
    xp.same("current", home.get(f"{versions}/current")?, f"link {c.root}/home/{versions}/1.2.3")?
    xp.same("distribution", home.get(f"{versions}/1.2.3/distribution")?, "file 644 text:curl-bash\n")?
    xp.same_int("binary mode", rig.mode_of(home.get(f"{versions}/1.2.3/bin/devin")?), 0o755)?
    xp.same("version directory", home.get(f"{versions}/1.2.3")?, "dir 700")?
    xp.same("record", rig.content_of(home.get(".local/state/dl/devin")?), f"devin-1.2.3-{target}\n")?
    xp.same("downgraded current", fourth.home.get(f"{versions}/current")?, f"link {c.root}/home/{versions}/1.2.3")?
  }
  Ok()
}

proc devin_keeps_the_set_group_id_bit_its_home_passes_down(c: xp.Case) -> Result[Unit, Error] {
  return Ok() when system.uname()?.sysname != "Linux"
  start(c)?
  rig.use_platform(c, .Linux)?
  rig.change_mode(c, "2755", c.root)?
  rig.reset_home(c)?
  let versions = ".local/share/devin/cli/_versions"
  begin(c)?
  rig.change_mode(c, "2755", c.root)?
  devin_default(c)?
  let first = step(c, ["devin"], 0)?
  xp.expect(first.stderr.len() > 0, "the first install printed nothing")?
  let directories = [f"{versions}/1.2.3", f"{versions}/1.2.3/lib"]
  var modes: Map[Str] = {}
  for name in directories { modes = modes.set(name, rig.oct_text(xp.mode_at(rig.home(c, name))?)) }
  var want: Map[Any] = {}
  want = want.set(directories[0], "0o2700")
  want = want.set(directories[1], "0o2755")
  xp.same_json("modes", modes, want)?
  devin_version(c, "1.2.4")?
  let upgraded = step(c, ["devin"], 0)?
  same("upgraded", upgraded.stderr, ["↓ Downloading devin 1.2.4 ...", f"✓ Installed {c.root}/home/.local/bin/devin"])?
  devin_version(c, "1.2.3")?
  let downgraded = step(c, ["devin"], 0)?
  same("downgraded", downgraded.stderr, [f"✓ Installed {c.root}/home/.local/bin/devin"])?
  let uninstall = rig.sync(c, ["uninstall"], 0)?
  let left = [name for name in rig.listing(c, normalize)?.keys() if name.starts_with(f"{versions}/1.2.")]
  same("left after uninstall", left, [])?
  Ok()
}

enum DevinLink { RelativeCurrent, ManagedElsewhere, Unmanaged, Dangling, Regular, CurrentOutside, CurrentRelativeOutside, CurrentWithoutBinary, VersionsFile, VersionsLink,
                 ExistingEmpty, ExistingLink }
type DevinLayout = {name: Str, layout: DevinLink, reason: Str?}

proc relative_current(c: xp.Case, versions: Str, target: Str) -> Result[Unit, Error] {
  devin_default(c)?
  rig.write(c, f"{versions}/1.2.3/bin/devin", PROGRAM)?
  rig.link(c, f"{versions}/current", "1.2.3")?
  rig.link(c, ".local/bin/devin", rig.home(c, f"{versions}/current/bin/devin").display())?
  rig.write(c, ".local/state/dl/devin", f"devin-1.2.3-{target}\n", 0o644)
}

proc lay_out_devin(c: xp.Case, layout: DevinLink, versions: Str, target: Str) -> Result[Unit, Error] {
  if layout == .RelativeCurrent { relative_current(c, versions, target)? }
  if layout == .CurrentWithoutBinary {
    relative_current(c, versions, target)?
    rig.home(c, f"{versions}/1.2.3/bin/devin").remove()?
  }
  if layout == .ManagedElsewhere {
    devin_default(c)?
    rig.write(c, f"{versions}/0.9/bin/devin", PROGRAM)?
    rig.link(c, ".local/bin/devin", rig.home(c, f"{versions}/0.9/bin/devin").display())?
  }
  if layout == .Unmanaged {
    devin_default(c)?
    rig.write(c, "elsewhere/devin", PROGRAM)?
    rig.link(c, ".local/bin/devin", rig.home(c, "elsewhere/devin").display())?
  }
  if layout == .Dangling {
    devin_default(c)?
    rig.link(c, ".local/bin/devin", rig.home(c, f"{versions}/gone/bin/devin").display())?
  }
  if layout == .Regular {
    devin_default(c)?
    rig.write(c, ".local/bin/devin", PROGRAM)?
  }
  if layout == .CurrentOutside {
    devin_default(c)?
    rig.write(c, f"{versions}/x", "")?
    rig.link(c, f"{versions}/current", rig.home(c, "elsewhere").display())?
  }
  if layout == .CurrentRelativeOutside {
    devin_default(c)?
    rig.write(c, f"{versions}/x", "")?
    rig.link(c, f"{versions}/current", "../escape")?
  }
  if layout == .VersionsFile {
    devin_default(c)?
    rig.write(c, ".local/share/devin/cli/_versions", "file")?
  }
  if layout == .VersionsLink {
    devin_default(c)?
    rig.mkdir(c, ".local/share/devin/cli")?
    rig.link(c, ".local/share/devin/cli/_versions", c.root.display())?
  }
  if layout == .ExistingEmpty {
    devin_default(c)?
    rig.mkdir(c, f"{versions}/1.2.3")?
  }
  if layout == .ExistingLink {
    devin_default(c)?
    rig.mkdir(c, versions)?
    rig.link(c, f"{versions}/1.2.3", c.root.display())?
  }
  Ok()
}

proc devin_relative_current_and_foreign_links(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Darwin)?
  let target = devin_target(.Darwin)
  let versions = ".local/share/devin/cli/_versions"
  let launcher = f"{c.root}/home/.local/bin/devin"
  let home = f"{c.root}/home"
  begin(c)?
  lay_out_devin(c, .RelativeCurrent, versions, target)?
  let current = step(c, ["devin"], 0)?
  same("current", rig.states(current)?, ["current"])?
  same("current stderr", current.stderr, ["· devin is current (1.2.3)"])?
  begin(c)?
  lay_out_devin(c, .ManagedElsewhere, versions, target)?
  same("managed elsewhere", rig.states(step(c, ["devin"], 0)?)?, ["applied"])?
  let outside = f"{home}/{versions}/current points outside the versions directory"
  let not_directory = f"{home}/{versions} is not a directory"
  let exists = f"{home}/{versions}/1.2.3 already exists"
  let unmanaged = f"{launcher} is not a dl-managed symlink"
  let rows = [
    DevinLayout(name: "current without binary", layout: .CurrentWithoutBinary, reason: exists),
    DevinLayout(name: "unmanaged link", layout: .Unmanaged, reason: unmanaged),
    DevinLayout(name: "dangling link", layout: .Dangling, reason: null),
    DevinLayout(name: "regular launcher", layout: .Regular, reason: unmanaged),
    DevinLayout(name: "current outside", layout: .CurrentOutside, reason: outside),
    DevinLayout(name: "current relative outside", layout: .CurrentRelativeOutside, reason: outside),
    DevinLayout(name: "versions file", layout: .VersionsFile, reason: not_directory),
    DevinLayout(name: "versions link", layout: .VersionsLink, reason: not_directory),
    DevinLayout(name: "existing empty", layout: .ExistingEmpty, reason: exists),
    DevinLayout(name: "existing link", layout: .ExistingLink, reason: exists),
  ]
  for row in rows {
    begin(c)?
    lay_out_devin(c, row.layout, versions, target)?
    if let reason = row.reason {
      let seen = step(c, ["devin"], 1)?
      rig.expect_failure(seen, [f"RuntimeError: install devin skipped: {reason}"])?
    } else {
      let _ = step(c, ["devin"], 0)?
    }
  }
  Ok()
}

enum DevinFault { DevinAbsent, DevinRefused, DevinManifest, DevinNoServe, DevinMismatch, DevinNotArchive, DevinNoBinary, DevinUnsafeMember, DevinAbsoluteLink }
type DevinFailure = {name: Str, fault: DevinFault, manifest: Str, reason: Str}

proc damage_devin(c: xp.Case, row: DevinFailure) -> Result[Unit, Error] {
  let fault = row.fault
  if fault == .DevinRefused { rig.refuse(c, f"{pins()?.devin_base}/current/manifest.json", 500)? }
  if fault == .DevinManifest { let _ = devin(c, manifest: bytes.from_text(row.manifest))? }
  if fault == .DevinNoServe { let _ = devin(c, serve: false)? }
  if fault == .DevinMismatch { let _ = devin(c, sha: "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb")? }
  if fault == .DevinNotArchive { let _ = devin(c, body: bytes.from_text("not an archive"))? }
  if fault == .DevinNoBinary { let _ = devin(c, members: [rig.text_file("lib/x", "x")])? }
  if fault == .DevinUnsafeMember { let _ = devin(c, members: [rig.text_file("bin/devin", PROGRAM), rig.text_file("../x", "x")])? }
  if fault == .DevinAbsoluteLink { let _ = devin(c, members: [rig.text_file("bin/devin", PROGRAM), rig.sym("bin/x", "/etc")])? }
  Ok()
}

proc devin_manifest_and_download_failures(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Darwin)?
  let target = devin_target(.Darwin)
  let location = f"https://static.devin.ai/cli/1.2.3/devin-{target}.tar.gz"
  let entry: Map[Any] = {url: location, sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}
  let no_entry = f"release manifest has no {target} entry"
  let manifest_failed = "release manifest download failed"
  let extract = "release archive could not be extracted"
  let rows = [
    DevinFailure(name: "absent", fault: .DevinAbsent, manifest: "", reason: manifest_failed),
    DevinFailure(name: "refused", fault: .DevinRefused, manifest: "", reason: manifest_failed),
    DevinFailure(name: "not json", fault: .DevinManifest, manifest: "not json", reason: manifest_failed),
    DevinFailure(name: "empty", fault: .DevinManifest, manifest: "", reason: manifest_failed),
    DevinFailure(name: "list", fault: .DevinManifest, manifest: "[1]", reason: no_entry),
    DevinFailure(name: "string", fault: .DevinManifest, manifest: "\"x\"", reason: no_entry),
    DevinFailure(name: "no platforms", fault: .DevinManifest, manifest: json.encode({version: "1"})?, reason: no_entry),
    DevinFailure(name: "other platform", fault: .DevinManifest, manifest: manifest_json("1", platforms_doc("x", entry)), reason: no_entry),
    DevinFailure(name: "entry list", fault: .DevinManifest, manifest: manifest_json("1", platforms_doc(target, [])), reason: no_entry),
    DevinFailure(name: "no version", fault: .DevinManifest, manifest: json.encode({platforms: platforms_doc(target, entry)})?, reason: no_entry),
    DevinFailure(name: "empty version", fault: .DevinManifest, manifest: manifest_json("", platforms_doc(target, entry)), reason: no_entry),
    DevinFailure(name: "numeric version", fault: .DevinManifest, manifest: manifest_json(1, platforms_doc(target, entry)), reason: no_entry),
    DevinFailure(name: "no url", fault: .DevinManifest, manifest: manifest_json("1", platforms_doc(target, {sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"})), reason: no_entry),
    DevinFailure(name: "empty url", fault: .DevinManifest, manifest: manifest_json("1", platforms_doc(target, {url: "", sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"})), reason: no_entry),
    DevinFailure(name: "no sha", fault: .DevinManifest, manifest: manifest_json("1", platforms_doc(target, {url: location})), reason: no_entry),
    DevinFailure(name: "short sha", fault: .DevinManifest, manifest: manifest_json("1", platforms_doc(target, {url: location, sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"})), reason: no_entry),
    DevinFailure(name: "long sha", fault: .DevinManifest, manifest: manifest_json("1", platforms_doc(target, {url: location, sha256: "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"})), reason: no_entry),
    DevinFailure(name: "download", fault: .DevinNoServe, manifest: "", reason: "release download failed"),
    DevinFailure(name: "digest", fault: .DevinMismatch, manifest: "", reason: "release checksum mismatch"),
    DevinFailure(name: "not an archive", fault: .DevinNotArchive, manifest: "", reason: extract),
    DevinFailure(name: "no binary", fault: .DevinNoBinary, manifest: "", reason: extract),
    DevinFailure(name: "unsafe member", fault: .DevinUnsafeMember, manifest: "", reason: extract),
    DevinFailure(name: "absolute link", fault: .DevinAbsoluteLink, manifest: "", reason: extract),
  ]
  for row in rows {
    begin(c)?
    damage_devin(c, row)?
    let seen = step(c, ["devin"], 1)?
    rig.expect_failure(seen, [f"RuntimeError: install devin skipped: {row.reason}"])?
    xp.expect(f"✗ Skipping devin: {row.reason}" in seen.stderr, f"{row.name}: skip line missing")?
    xp.expect(".local/state/dl/devin" not in seen.home, f"{row.name}: a record was written")?
  }
  Ok()
}

type DevinCrash = {name: Str, manifest: Str, message: Str}

proc devin_manifest_crashes(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Darwin)?
  let target = devin_target(.Darwin)
  let location = f"https://static.devin.ai/cli/1.2.3/devin-{target}.tar.gz"
  let sha = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let rows = [
    DevinCrash(name: "list platforms", manifest: manifest_json("1", []), message: "AttributeError: 'list' object has no attribute 'get'"),
    DevinCrash(name: "string platforms", manifest: manifest_json("1", "x"), message: "AttributeError: 'str' object has no attribute 'get'"),
    DevinCrash(name: "null platforms", manifest: manifest_json("1", null), message: "AttributeError: 'NoneType' object has no attribute 'get'"),
    DevinCrash(name: "number platforms", manifest: manifest_json("1", 7), message: "AttributeError: 'int' object has no attribute 'get'"),
    DevinCrash(name: "float platforms", manifest: manifest_json("1", 1.5), message: "AttributeError: 'float' object has no attribute 'get'"),
    DevinCrash(name: "bool platforms", manifest: manifest_json("1", true), message: "AttributeError: 'bool' object has no attribute 'get'"),
    DevinCrash(name: "numeric sha", manifest: manifest_json("1", platforms_doc(target, {url: location, sha256: 7})), message: "TypeError: object of type 'int' has no len()"),
    DevinCrash(name: "null sha", manifest: manifest_json("1", platforms_doc(target, {url: location, sha256: null})), message: "TypeError: object of type 'NoneType' has no len()"),
  ]
  for row in rows {
    begin(c)?
    let _ = devin(c, manifest: bytes.from_text(row.manifest))?
    let seen = step(c, ["devin"], 1)?
    same(row.name, rig.details(seen)?, [row.message])?
    same(row.name, seen.stderr, [])?
  }
  Ok()
}

proc opencode(c: xp.Case, content: Bytes? = null, pinned: Bool = true, body: Bytes? = null, suffix: Str = "", member: Str = "opencode", serve: Bool = true) -> Result[Str, Error] {
  let platform = rig.platform_of(c)?
  let target = opencode_target(platform) + suffix
  let zipped = platform == .Darwin
  let extension = if zipped { "zip" } else { "tar.gz" }
  let program = content ?? bytes.from_text(PROGRAM)
  let members = [rig.file(member, program)]
  let bundle = if let given = body { given } else if zipped { rig.zip_pack(members)? } else { rig.packed(c, members, .Gzip)? }
  github_release(c, "anomalyco/opencode", f"v{OPENCODE_VERSION}", f"opencode-{target}.{extension}", bundle, if pinned { rig.digest(bundle) } else { ZEROS }, serve)
}

proc opencode_default(c: xp.Case) -> Result[Unit, Error] {
  let _ = opencode(c)?
  Ok()
}

proc opencode_install_repeat_and_upgrade(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  for platform in platforms() {
    rig.use_platform(c, platform)?
    let target = opencode_target(platform)
    let launcher = f"{c.root}/home/.local/bin/opencode"
    begin(c)?
    opencode_default(c)?
    let first = step(c, ["opencode"], 0)?
    opencode_default(c)?
    let second = step(c, ["opencode"], 0)?
    rig.home(c, ".local/bin/opencode").write("#!/bin/sh\nexec something-else\n")?
    opencode_default(c)?
    let third = step(c, ["opencode"], 0)?
    rig.home(c, ".local/bin/opencode").remove()?
    rig.link(c, ".local/bin/opencode", rig.home(c, ".opencode/bin/opencode").display())?
    opencode_default(c)?
    let fourth = step(c, ["opencode"], 0)?
    let _ = opencode(c, bytes.from_text("#!/bin/sh\necho newer\n"))?
    let fifth = step(c, ["opencode"], 0)?
    same("applied", rig.states(first)?, ["applied"])?
    same("first", first.stderr, ["↓ Downloading opencode ...", f"✓ Installed {launcher}"])?
    let home = first.home
    xp.same("shim", home.get(".local/bin/opencode")?, f"file 755 text:{SHIM_TEXT}\n")?
    xp.same("binary", home.get(".opencode/bin/opencode")?, f"file 711 text:{PROGRAM}")?
    xp.same("record", rig.content_of(home.get(".local/state/dl/opencode")?), f"opencode-{OPENCODE_VERSION}-{target}\n")?
    same("repeat", second.stderr, ["· opencode is current"])?
    xp.same_json("repeat home", second.home, home)?
    same("drifted shim", third.stderr, ["· opencode is installed"])?
    xp.expect(third.home.get(".local/bin/opencode")? != home.get(".local/bin/opencode")?, "the drifted shim was not kept")?
    same("link launcher", fourth.stderr, ["· opencode is current"])?
    xp.same("link launcher shim", fourth.home.get(".local/bin/opencode")?, home.get(".local/bin/opencode")?)?
    same("newer", fifth.stderr, ["· opencode is current"])?
    xp.same_json("newer home", fifth.home, fourth.home)?
    xp.expect((first.commands.len() > 0) == (platform == .Darwin), f"{label(platform)}: signing commands are wrong")?
    if platform == .Darwin {
      xp.expect(first.commands[0].starts_with("xattr -d com.apple.quarantine "), "the quarantine was not removed first")?
      xp.expect(first.commands[1].starts_with("codesign -fs - "), "the binary was not signed second")?
    }
  }
  Ok()
}

enum OpencodeLauncher { Foreign, ForeignRecorded, LegacyBinary, LegacyElfCurrent, ManagedNotCurrent, ManagedLink, ForeignLink, UnrecordedBinary, UnmanagedBinary, DanglingBinary,
                        DirectoryLauncher }
type LauncherCase = {name: Str, layout: OpencodeLauncher, status: Int, detail: Str, first: Str}

proc recorded_state(c: xp.Case, text: Str = "recorded") -> Result[Unit, Error] {
  rig.write(c, ".local/state/dl/opencode", f"{text}\n", 0o644)
}

proc lay_out_opencode(c: xp.Case, layout: OpencodeLauncher, record: Str) -> Result[Unit, Error] {
  if layout == .Foreign or layout == .ForeignRecorded {
    rig.write(c, ".local/bin/opencode", "#!/bin/sh\necho foreign\n")?
    opencode_default(c)?
    if layout == .ForeignRecorded { recorded_state(c)? }
  }
  if layout == .LegacyBinary {
    rig.write(c, ".local/bin/opencode", "MACH-binary")?
    recorded_state(c)?
    opencode_default(c)?
  }
  if layout == .LegacyElfCurrent {
    rig.write(c, ".local/bin/opencode", "ELF!-binary")?
    recorded_state(c, record)?
    opencode_default(c)?
  }
  if layout == .ManagedNotCurrent {
    rig.write(c, ".local/bin/opencode", SHIM_TEXT + "\n")?
    recorded_state(c)?
    opencode_default(c)?
  }
  if layout == .ManagedLink {
    rig.write(c, ".opencode/bin/opencode", PROGRAM)?
    rig.link(c, ".local/bin/opencode", rig.home(c, ".opencode/bin/opencode").display())?
    opencode_default(c)?
  }
  if layout == .ForeignLink {
    rig.write(c, "elsewhere/opencode", PROGRAM)?
    rig.link(c, ".local/bin/opencode", rig.home(c, "elsewhere/opencode").display())?
    opencode_default(c)?
  }
  if layout == .UnrecordedBinary {
    rig.write(c, ".opencode/bin/opencode", PROGRAM)?
    rig.write(c, ".local/bin/opencode", SHIM_TEXT)?
    opencode_default(c)?
  }
  if layout == .UnmanagedBinary {
    rig.write(c, ".opencode/bin/opencode", PROGRAM)?
    rig.write(c, ".local/bin/opencode", SHIM_TEXT)?
    recorded_state(c)?
    rig.change_mode(c, "644", rig.home(c, ".local/bin/opencode"))?
    opencode_default(c)?
  }
  if layout == .DanglingBinary {
    rig.link(c, ".opencode/bin/opencode", rig.home(c, "nowhere").display())?
    opencode_default(c)?
  }
  if layout == .DirectoryLauncher {
    rig.mkdir(c, ".local/bin/opencode")?
    opencode_default(c)?
  }
  Ok()
}

proc opencode_launcher_states(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Darwin)?
  let record = f"opencode-{OPENCODE_VERSION}-{opencode_target(.Darwin)}"
  let download = "↓ Downloading opencode ..."
  let rows = [
    LauncherCase(name: "foreign", layout: .Foreign, status: 0, detail: "installed", first: "· opencode is installed"),
    LauncherCase(name: "foreign recorded", layout: .ForeignRecorded, status: 0, detail: "installed", first: "· opencode is installed"),
    LauncherCase(name: "legacy binary", layout: .LegacyBinary, status: 0, detail: "installed", first: download),
    LauncherCase(name: "legacy elf current", layout: .LegacyElfCurrent, status: 0, detail: "installed", first: download),
    LauncherCase(name: "managed not current", layout: .ManagedNotCurrent, status: 0, detail: "installed", first: download),
    LauncherCase(name: "managed link", layout: .ManagedLink, status: 1, detail: "opencode/bin/opencode already exists", first: ""),
    LauncherCase(name: "foreign link", layout: .ForeignLink, status: 0, detail: "installed", first: "· opencode is installed"),
    LauncherCase(name: "unrecorded binary", layout: .UnrecordedBinary, status: 1, detail: "opencode/bin/opencode already exists", first: ""),
    LauncherCase(name: "unmanaged binary", layout: .UnmanagedBinary, status: 1, detail: "missing opencode", first: "· opencode is installed"),
    LauncherCase(name: "dangling binary", layout: .DanglingBinary, status: 1, detail: "opencode/bin/opencode already exists", first: ""),
    LauncherCase(name: "directory launcher", layout: .DirectoryLauncher, status: 1, detail: "IsADirectoryError: [Errno 21] Is a directory: ", first: download),
  ]
  for row in rows {
    begin(c)?
    lay_out_opencode(c, row.layout, record)?
    let seen = step(c, ["opencode"], row.status)?
    xp.has(row.name, rig.details(seen)?[0], row.detail)?
    same(row.name, seen.stderr[0..if row.first == "" { 0 } else { 1 }], if row.first == "" { [] } else { [row.first] })?
  }
  Ok()
}

type LauncherBytes = {name: Str, data: Bytes}

proc blob(parts: List[Any]) -> Result[Bytes, Error] {
  var pieces: List[Bytes] = []
  for part in parts {
    match part.require(Str) {
      Ok(text) => { pieces = pieces.push(bytes.from_text(text)) }
      Err(_) => { pieces = pieces.push(rig.octets(part.require(List[Int])?)?) }
    }
  }
  Ok(bytes.concat(pieces))
}

proc opencode_binary_launcher_without_a_record_crashes(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Darwin)?
  let rows = [
    LauncherBytes(name: "mach-o", data: blob([[207, 250, 237, 254, 12, 0, 0, 1]])?),
    LauncherBytes(name: "start byte", data: blob(["#!/bin/sh\n", [255, 254]])?),
    LauncherBytes(name: "truncated", data: blob(["#!/bin/sh\n# ", [226, 130]])?),
    LauncherBytes(name: "continuation", data: blob(["abc", [226, 40, 161]])?),
    LauncherBytes(name: "surrogate", data: blob(["ab", [237, 160, 128]])?),
    LauncherBytes(name: "overlong", data: blob([[192, 175]])?),
    LauncherBytes(name: "overlong three", data: blob(["ab", [224, 128, 128]])?),
    LauncherBytes(name: "three byte", data: blob([[226, 130, 40]])?),
    LauncherBytes(name: "four byte", data: blob([[240, 159, 152, 40]])?),
    LauncherBytes(name: "four byte short", data: blob([[240, 159, 152]])?),
    LauncherBytes(name: "too large", data: blob([[244, 144, 128, 128]])?),
    LauncherBytes(name: "valid", data: blob(["#!/bin/sh\n# é €\n"])?),
  ]
  for row in rows {
    begin(c)?
    rig.write_bytes(c, ".local/bin/opencode", row.data)?
    let valid = row.name == "valid"
    let seen = step(c, ["opencode"], if valid { 0 } else { 1 })?
    if !valid {
      let first = rig.details(seen)?[0]
      xp.expect(first.starts_with("UnicodeDecodeError: 'utf-8' codec can't decode"), f"{row.name}: {first}")?
    }
  }
  Ok()
}

type AliasCase = {name: Str, layout: AliasLayout}
enum AliasLayout { Upgrade, UnrelatedRecord, KeepsForeign, PromotedCurrent, UnrelatedCurrent }

proc alias_files(c: xp.Case, text: Str) -> Result[Unit, Error] {
  let owned = rig.home(c, ".local/state/sync/dl-owned")
  owned.parent().mkdir(parents: true)?
  owned.write(f"F\t{rig.home(c, ".local/bin/opencode2")}\nF\t{rig.home(c, ".local/state/dl/opencode2")}\n")?
  rig.write(c, ".local/state/dl/opencode2", text, 0o644)?
  rig.write(c, ".local/bin/opencode2", SHIM_TEXT + "\n")?
  rig.write(c, ".opencode/bin/opencode2", SHIM_TEXT)?
  opencode_default(c)
}

proc lay_out_alias(c: xp.Case, layout: AliasLayout, record: Str) -> Result[Unit, Error] {
  if layout == .Upgrade { alias_files(c, "opencode2-9.9.9-linux-x64\n")? }
  if layout == .UnrelatedRecord { alias_files(c, "something\n")? }
  if layout == .KeepsForeign {
    alias_files(c, "opencode2-9.9.9-linux-x64\n")?
    rig.write(c, ".local/bin/opencode2", "#!/bin/sh\necho mine\n")?
    rig.home(c, ".opencode/bin/opencode2").remove()?
    rig.write(c, "elsewhere", SHIM_TEXT)?
    rig.link(c, ".opencode/bin/opencode2", rig.home(c, "elsewhere").display())?
  }
  if layout == .PromotedCurrent {
    alias_files(c, f"opencode2-{OPENCODE_VERSION}-linux-x64\n")?
    rig.write(c, ".local/bin/opencode", SHIM_TEXT + "\n")?
    rig.write(c, ".opencode/bin/opencode", PROGRAM)?
  }
  if layout == .UnrelatedCurrent {
    alias_files(c, "something\n")?
    rig.write(c, ".local/bin/opencode", SHIM_TEXT + "\n")?
    rig.write(c, ".opencode/bin/opencode", PROGRAM)?
    rig.write(c, ".local/state/dl/opencode", f"{record}\n", 0o644)?
  }
  Ok()
}

proc opencode_retires_the_alias(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Linux)?
  let record = f"opencode-{OPENCODE_VERSION}-{opencode_target(.Linux)}"
  let layouts = [
    AliasCase(name: "upgrade", layout: .Upgrade),
    AliasCase(name: "unrelated record", layout: .UnrelatedRecord),
    AliasCase(name: "foreign", layout: .KeepsForeign),
    AliasCase(name: "promoted current", layout: .PromotedCurrent),
    AliasCase(name: "unrelated current", layout: .UnrelatedCurrent),
  ]
  for row in layouts {
    begin(c)?
    lay_out_alias(c, row.layout, record)?
    let seen = step(c, ["opencode"], 0)?
    same(row.name, rig.states(seen)?, ["applied"])?
    xp.expect(".local/state/dl/opencode2" not in seen.home, f"{row.name}: the alias record stayed")?
  }
  begin(c)?
  lay_out_alias(c, .PromotedCurrent, record)?
  let promoted = step(c, ["opencode"], 0)?
  same("promoted", promoted.stderr, ["· opencode is current"])?
  xp.expect(".local/state/dl/opencode2" not in promoted.home, "the promoted alias record stayed")?
  xp.same("promoted record", rig.content_of(promoted.home.get(".local/state/dl/opencode")?), f"{record}\n")?
  begin(c)?
  lay_out_alias(c, .Upgrade, record)?
  let removal = step(c, ["opencode"], 0)?
  xp.expect(".local/bin/opencode2" not in removal.home, "the alias launcher stayed")?
  xp.expect(".opencode/bin/opencode2" not in removal.home, "the alias program stayed")
}

type MuslCase = {name: Str, text: Str?, alpine: Bool, suffix: Str}

proc opencode_musl_detection(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Linux)?
  let release = fp"{c.root}/host-root/etc/alpine-release"
  release.parent().mkdir(parents: true)?
  let rows = [
    MuslCase(name: "glibc", text: "ldd (GNU libc) 2.39", alpine: false, suffix: ""),
    MuslCase(name: "musl", text: "musl libc (x86_64)\nVersion 1.2.5", alpine: false, suffix: "-musl"),
    MuslCase(name: "loud musl", text: "MUSL LIBC", alpine: false, suffix: "-musl"),
    MuslCase(name: "alpine release", text: "ldd (GNU libc) 2.39", alpine: true, suffix: "-musl"),
    MuslCase(name: "no ldd", text: null, alpine: false, suffix: ""),
  ]
  for row in rows {
    begin(c)?
    if let text = row.text { ldd(c, text)? } else {
      fp"{c.root}/bin/ldd".remove()?
      minimal(c)?
    }
    if row.alpine { release.write("3.25.0\n")? } else { release.remove()? }
    let _ = opencode(c, suffix: row.suffix)?
    let seen = step(c, ["opencode"], 0)?
    xp.same(row.name, rig.content_of(seen.home.get(".local/state/dl/opencode")?), f"opencode-{OPENCODE_VERSION}-linux-x64{row.suffix}\n")?
  }
  Ok()
}

enum OpencodeFault { OpencodeNoMetadata, OpencodeUnavailable, OpencodeRefused, OpencodeMismatch, MissingMember, PrefixedMember, NestedMember, EmptyMember, DirectoryMember, OpencodeNotArchive }
type OpencodeRefusal = {name: Str, fault: OpencodeFault, reason: Str}

proc damage_opencode(c: xp.Case, fault: OpencodeFault, platform: rig.Platform) -> Result[Unit, Error] {
  if fault == .OpencodeUnavailable { let _ = opencode(c, serve: false)? }
  if fault == .OpencodeRefused { rig.refuse(c, opencode(c)?, 500)? }
  if fault == .OpencodeMismatch { let _ = opencode(c, pinned: false)? }
  if fault == .MissingMember { let _ = opencode(c, member: "other")? }
  if fault == .PrefixedMember { let _ = opencode(c, member: "./opencode")? }
  if fault == .NestedMember { let _ = opencode(c, member: "bin/opencode")? }
  if fault == .EmptyMember { let _ = opencode(c, bytes.from_text(""))? }
  if fault == .DirectoryMember {
    let body = if platform == .Darwin { rig.zip_pack([rig.text_file("opencode/", "")])? } else { rig.packed(c, [rig.dir("opencode")], .Gzip)? }
    let _ = opencode(c, body: body)?
  }
  if fault == .OpencodeNotArchive { let _ = opencode(c, body: bytes.from_text("not an archive"))? }
  Ok()
}

proc opencode_refusals(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  for platform in platforms() {
    rig.use_platform(c, platform)?
    let extension = if platform == .Darwin { "zip" } else { "tar.gz" }
    let asset = f"opencode-{opencode_target(platform)}.{extension}"
    let missing = f"{asset} is missing the opencode binary"
    let rows = [
      OpencodeRefusal(name: "metadata unavailable", fault: .OpencodeNoMetadata, reason: "could not resolve the latest GitHub release"),
      OpencodeRefusal(name: "unavailable", fault: .OpencodeUnavailable, reason: "download failed"),
      OpencodeRefusal(name: "refused", fault: .OpencodeRefused, reason: "download failed"),
      OpencodeRefusal(name: "digest", fault: .OpencodeMismatch, reason: "checksum mismatch"),
      OpencodeRefusal(name: "missing member", fault: .MissingMember, reason: missing),
      OpencodeRefusal(name: "prefixed member", fault: .PrefixedMember, reason: missing),
      OpencodeRefusal(name: "nested member", fault: .NestedMember, reason: missing),
      OpencodeRefusal(name: "empty member", fault: .EmptyMember, reason: missing),
      OpencodeRefusal(name: "directory member", fault: .DirectoryMember, reason: missing),
      OpencodeRefusal(name: "not an archive", fault: .OpencodeNotArchive, reason: missing),
    ]
    for row in rows {
      begin(c)?
      damage_opencode(c, row.fault, platform)?
      let seen = step(c, ["opencode"], 1)?
      rig.expect_failure(seen, [f"RuntimeError: install opencode skipped: {row.reason}"])?
      xp.expect(f"✗ Skipping opencode: {row.reason}" in seen.stderr, f"{label(platform)} {row.name}: skip line missing")?
      xp.expect(".local/state/dl/opencode" not in seen.home and ".local/bin/opencode" not in seen.home, f"{label(platform)} {row.name}: something was installed")?
      same(f"{label(platform)} {row.name} stages", stage_names_of(seen.home, ".opencode.<stage>"), [])?
    }
  }
  Ok()
}

proc stage_names_of(home: Map[Str], marker: Str) -> List[Str] {
  [name for name in home.keys() if marker in name]
}

proc opencode_signing_failures(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Darwin)?
  begin(c)?
  opencode_default(c)?
  fp"{c.root}/signing-status".write("7")?
  let failed = step(c, ["opencode"], 1)?
  rig.expect_failure(failed, ["InstallError: command failed (7): codesign -fs - "])?
  xp.expect(".opencode/bin/.opencode.<stage>" in failed.home, "the staged binary was not left behind")?
  xp.expect(".local/bin/opencode" not in failed.home, "a launcher was installed")?
  minimal(c, programs: without_minimal(MINIMAL, "cksum"))?
  fp"{c.root}/minimal-bin/xattr".remove()?
  begin(c)?
  opencode_default(c)?
  let missing = step(c, ["opencode"], 1)?
  rig.expect_failure(missing, ["FileNotFoundError: [Errno 2] No such file or directory: 'xattr'"])
}

proc commands_run_with_the_managed_nodejs_first_on_path(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Darwin)?
  begin(c)?
  rig.write(c, ".local/share/nodejs/current/bin/node", "#!/bin/sh\n")?
  rig.write(c, ".local/share/nodejs/current/bin/codesign", "#!/bin/sh\nprintf 'managed codesign\\n' >> '" + commands_log(c).display() + "'\n")?
  rig.write(c, ".local/share/nodejs/current/bin/file", "#!/bin/sh\necho 'Mach-O managed'\n")?
  rig.write(c, ".local/bin/opencode", "#!/bin/sh\n")?
  rig.write(c, ".local/state/dl/opencode", "legacy\n", 0o644)?
  opencode_default(c)?
  let seen = step(c, ["opencode"], 0)?
  same("managed codesign", [line for line in seen.commands if "codesign" in line], ["managed codesign"])?
  xp.same("download", seen.stderr[0], "↓ Downloading opencode ...")
}

proc plan_reports_harness_release_status(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.clear_urls(c)?
  rig.use_platform(c, .Linux)?
  rig.switch(c, {opencode: true, pi: false, "subagent-bridge": false})?
  rig.setenv(c, "DL_PROFILE", "desktop")?
  let state = rig.home(c, ".state")
  rig.setenv(c, "XDG_STATE_HOME", state.display())?
  let opencode_url = "https://github.com/anomalyco/opencode/releases.atom"
  let scenarios = [
    PlanScenario(name: "update", recorded: true, latest: "9.2.0", failing: false, detail: "installed 9.1.0, latest 9.2.0 (update available)"),
    PlanScenario(name: "current", recorded: false, latest: "9.1.0", failing: false, detail: "installed 9.1.0 (current)"),
    PlanScenario(name: "offline", recorded: true, latest: "", failing: false, detail: "installed 9.1.0, latest release unknown"),
    PlanScenario(name: "failed query", recorded: true, latest: "", failing: true, detail: "installed 9.1.0, latest release unknown"),
  ]
  for scenario in scenarios {
    let tool = PlanTool(name: "opencode", target: opencode_target(.Linux), prefix: "", url: opencode_url, tag: "v")
    let script = if scenario.recorded { "#!/bin/sh\nexit 1\n" } else { "#!/bin/sh\n[ \"\x241\" = --version ] && echo '" + tool.prefix + "9.1.0'\n" }
    rig.write(c, f".local/bin/{tool.name}", script)?
    let receipt = fp"{state}/dl/{tool.name}"
    receipt.parent().mkdir(parents: true)?
    if scenario.recorded { receipt.write(f"{tool.name}-9.1.0-{tool.target}\n")? } else { receipt.remove()? }
    if scenario.latest != "" {
      rig.feed(c, "anomalyco/opencode", [[tool.tag + scenario.latest, "2026-01-01T00:00:00Z"]])?
      rig.put_text(c, f"https://api.github.com/repos/anomalyco/opencode/releases/tags/{tool.tag}{scenario.latest}", json.encode({tag_name: tool.tag + scenario.latest, assets: []})?)?
    } else if scenario.failing {
      rig.refuse(c, tool.url, 503)?
    } else {
      rig.unserve(c, tool.url)?
    }
    let ran = rig.sync(c, ["plan"], 0)?
    xp.expect(plan_line(ran.out, "opencode", scenario.detail)?, f"{scenario.name}: no tool:opencode line with {scenario.detail}")?
  }
  Ok()
}

type PlanScenario = {name: Str, recorded: Bool, latest: Str, failing: Bool, detail: Str}
type PlanTool = {name: Str, target: Str, prefix: Str, url: Str, tag: Str}

proc plan_line(text: Str, tool: Str, detail: Str) -> Result[Bool, Error] {
  var escaped = detail
  for character in [".", "(", ")"] { escaped = escaped.replace(character, with: "\\" + character) }
  Ok(regex.compile("(?m)tool:" + tool + "\\s+" + escaped + "\x24")?.matches(text))
}

type LatestHarness = {tool: Str, recorded: Bool, outcome: Str}

proc check_latest_harness(c: xp.Case, tool: Str, recorded: Bool, outcome: Str) -> Result[Unit, Error] {
  rig.use_platform(c, .Linux)?
  let latest = "9.2.0"
  let installed = if outcome == "current" { latest } else { "9.1.0" }
  let target = opencode_target(.Linux)
  let launcher = f".local/bin/{tool}"
  let state = f".local/state/dl/{tool}"
  let old = ".opencode/bin/opencode"
  let old_body = f"#!/bin/sh\necho {installed}\n"
  let new_body = f"#!/bin/sh\necho {latest}\n"
  let repo = "anomalyco/opencode"
  let tag = f"v{latest}"
  let asset = f"opencode-{target}.tar.gz"
  let members = [rig.text_file("opencode", new_body)]
  let bundle = rig.packed(c, members, .Gzip)?
  let checksum: Str? = if outcome == "missing" { null } else if outcome == "mismatch" { ZEROS } else { rig.digest(bundle) }
  begin(c)?
  rig.write(c, old, old_body)?
  if recorded {
    rig.link(c, launcher, rig.home(c, old).display())?
  }
  if recorded { rig.write(c, state, f"{tool}-9.1.0-{target}\n", 0o644)? }
  let _ = github_release(c, repo, tag, asset, bundle, checksum, outcome != "current")?
  let failing = outcome == "missing" or outcome == "mismatch"
  let seen = step_unchecked(c, [tool], if failing { 1 } else { 0 })?
  if failing {
    rig.expect_failure(seen, [if outcome == "missing" { "no usable SHA-256" } else { "checksum mismatch" }])?
    xp.same("kept launcher", rig.home(c, launcher).read_text()?, old_body)?
    xp.same("kept record", rig.content_of(seen.home.get(state)?), f"{tool}-{installed}-{target}\n")?
  } else {
    xp.same("new launcher", rig.home(c, old).read_text()?, new_body)?
    xp.expect(xp.has_file(rig.home(c, launcher)), "the launcher is not a file")?
    xp.same("new record", rig.content_of(seen.home.get(state)?), f"{tool}-{latest}-{target}\n")?
    if outcome == "current" { xp.has("current", seen.stderr.join(separator: "\n"), f"{tool} is current")? }
  }
  Ok()
}

proc latest_harness_replaces_identified_older_installs(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  for recorded in [true, false] { check_latest_harness(c, "opencode", recorded, "upgrade")? }
  Ok()
}

proc latest_harness_keeps_old_install_on_bad_digest(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  for outcome in ["missing", "mismatch"] { check_latest_harness(c, "opencode", true, outcome)? }
  Ok()
}

proc latest_harness_does_not_download_current_asset(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  for recorded in [true, false] { check_latest_harness(c, "opencode", recorded, "current")? }
  Ok()
}

type ClaudeChannel = {name: Str, installed: Str, served: Str?, refused: Bool, stderr: List[Str]}

proc lay_out_claude(c: xp.Case, target: Str) -> Result[Unit, Error] {
  begin(c)?
  rig.write(c, target, PROGRAM)?
  rig.link(c, ".local/bin/claude", rig.home(c, target).display())
}

proc serve_claude_latest(c: xp.Case, served: Str?, refused: Bool) -> Result[Unit, Error] {
  if refused { return rig.refuse(c, CLAUDE_LATEST, 503) }
  if let text = served { return rig.put_text(c, CLAUDE_LATEST, text) }
  rig.unserve(c, CLAUDE_LATEST)
}

proc claude_timeout(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  lay_out_claude(c, ".local/share/claude/versions/2.0.0")?
  serve_claude_latest(c, "2.1.0\n", false)?
  let _ = claude(c, "echo waiting\nexec sleep 5")?
  let source = fp"{c.root}/tools/sync/{SOURCE_FILE}"
  source.write(source.read_text()?.replace("timeout: 600s", with: "timeout: 500ms"))?
  let failed = step_unchecked(c, ["claude"], 1)?
  xp.expect("waiting" in failed.stderr, "lost installer diagnostics")?
  xp.expect("timed out" in json.encode(failed.report)?, "missing installer timeout")?
  Ok()
}

proc claude_updates_a_native_install_to_the_latest_release(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  rig.use_platform(c, .Darwin)?
  let versions = ".local/share/claude/versions"
  let newer = f"{c.root}/home/{versions}/2.1.0"
  lay_out_claude(c, f"{versions}/2.0.0")?
  let _ = claude(c, linked(newer))?
  serve_claude_latest(c, "2.1.0\n", false)?
  let updated = step_unchecked(c, ["claude"], 0)?
  same("update", [updated.stderr[0], updated.stderr[updated.stderr.len() - 1]],
       ["↓ Updating Claude Code 2.0.0 to 2.1.0 with the native installer ...", f"✓ Installed Claude Code ({c.root}/home/.local/bin/claude)"])?
  same("update script", updated.commands[0..1], ["script latest"])?
  xp.same("updated launcher", rig.home(c, ".local/bin/claude").resolve()?.display(), rig.home(c, f"{versions}/2.1.0").resolve()?.display())?
  let rows = [
    ClaudeChannel(name: "current", installed: f"{versions}/2.1.0", served: "2.1.0", refused: false, stderr: ["· claude is current (2.1.0)"]),
    ClaudeChannel(name: "newer than the channel", installed: f"{versions}/2.2.0", served: "2.1.0", refused: false, stderr: ["· claude is current (2.2.0)"]),
    ClaudeChannel(name: "offline", installed: f"{versions}/2.0.0", served: null, refused: false, stderr: ["· claude is installed"]),
    ClaudeChannel(name: "refused", installed: f"{versions}/2.0.0", served: null, refused: true, stderr: ["· claude is installed"]),
    ClaudeChannel(name: "malformed", installed: f"{versions}/2.0.0", served: "<html>", refused: false, stderr: ["· claude is installed"]),
    ClaudeChannel(name: "foreign", installed: "elsewhere/claude", served: "9.9.9", refused: false, stderr: ["· claude is installed"]),
  ]
  for row in rows {
    lay_out_claude(c, row.installed)?
    serve_claude_latest(c, row.served, row.refused)?
    let seen = step_unchecked(c, ["claude"], 0)?
    same(row.name, seen.stderr, row.stderr)?
    same(f"{row.name} commands", seen.commands, [])?
  }
  rig.clear_urls(c)?
  rig.use_platform(c, .Linux)?
  rig.switch(c, {codex: false, opencode: false, pi: false, "subagent-bridge": false})?
  rig.setenv(c, "DL_PROFILE", "desktop")?
  let details = [["2.1.0", "installed 2.0.0, latest 2.1.0 (update available)"], ["2.0.0", "installed 2.0.0 (current)"], ["", "installed 2.0.0, latest release unknown"]]
  for pair in details {
    lay_out_claude(c, f"{versions}/2.0.0")?
    serve_claude_latest(c, if pair[0] == "" { null } else { pair[0] }, false)?
    let ran = rig.sync(c, ["plan"], 0)?
    xp.expect(plan_line(ran.out, "claude", pair[1])?, f"no tool:claude line with {pair[1]}")?
  }
  Ok()
}

const RECORDED = [
  "test_pinned_digests_and_versions_match_python",
  "test_devin_keeps_the_set_group_id_bit_its_home_passes_down",
  "test_claude_install_repeat_and_legacy_reinstall_match_python",
  "test_claude_ownership_of_a_link_target_matches_python",
  "test_claude_installer_failures_match_python",
  "test_claude_without_bash_fails_like_python",
  "test_a_missing_file_command_warns_about_kept_launchers_like_python",
  "test_devin_install_upgrade_and_reuse_match_python",
  "test_devin_relative_current_and_foreign_links_match_python",
  "test_devin_manifest_and_download_failures_match_python",
  "test_devin_manifest_crashes_match_python",
  "test_opencode_install_repeat_and_upgrade_match_python",
  "test_opencode_launcher_states_match_python",
  "test_opencode_binary_launcher_without_a_record_crashes_like_python",
  "test_opencode_retires_the_alias_like_python",
  "test_opencode_musl_detection_matches_python",
  "test_opencode_refusals_match_python",
  "test_opencode_signing_failures_match_python",
  "test_commands_run_with_the_managed_nodejs_first_on_path",
]

proc linux_only(name: Str) -> Bool {
  name == OWNER + "test_devin_keeps_the_set_group_id_bit_its_home_passes_down"
}

proc recorded_cases() -> Result[List[Str], Error] {
  let on_linux = system.uname()?.sysname == "Linux"
  Ok([OWNER + name for name in RECORDED if on_linux or !linux_only(OWNER + name)])
}

const UNRECORDED = [
  "test_claude_timeout",
  "test_an_old_cpu_installs_the_portable_defaults",
  "test_latest_harness_replaces_identified_older_installs",
  "test_latest_harness_keeps_old_install_on_bad_digest",
  "test_latest_harness_does_not_download_current_asset",
  "test_plan_reports_harness_release_status",
  "test_claude_updates_a_native_install_to_the_latest_release",
]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name[OWNER.byte_len()..c.name.byte_len()] {
    "test_pinned_digests_and_versions_match_python" => pinned_digests_and_versions(c)
    "test_claude_install_repeat_and_legacy_reinstall_match_python" => claude_install_repeat_and_legacy_reinstall(c)
    "test_claude_ownership_of_a_link_target_matches_python" => claude_ownership_of_a_link_target(c)
    "test_claude_installer_failures_match_python" => claude_installer_failures(c)
    "test_claude_without_bash_fails_like_python" => claude_without_bash(c)
    "test_a_missing_file_command_warns_about_kept_launchers_like_python" => a_missing_file_command_warns_about_kept_launchers(c)
    "test_an_old_cpu_installs_the_portable_defaults" => an_old_cpu_installs_the_portable_defaults(c)
    "test_devin_install_upgrade_and_reuse_match_python" => devin_install_upgrade_and_reuse(c)
    "test_devin_relative_current_and_foreign_links_match_python" => devin_relative_current_and_foreign_links(c)
    "test_devin_manifest_and_download_failures_match_python" => devin_manifest_and_download_failures(c)
    "test_devin_manifest_crashes_match_python" => devin_manifest_crashes(c)
    "test_opencode_install_repeat_and_upgrade_match_python" => opencode_install_repeat_and_upgrade(c)
    "test_opencode_launcher_states_match_python" => opencode_launcher_states(c)
    "test_opencode_binary_launcher_without_a_record_crashes_like_python" => opencode_binary_launcher_without_a_record_crashes(c)
    "test_opencode_retires_the_alias_like_python" => opencode_retires_the_alias(c)
    "test_opencode_musl_detection_matches_python" => opencode_musl_detection(c)
    "test_opencode_refusals_match_python" => opencode_refusals(c)
    "test_opencode_signing_failures_match_python" => opencode_signing_failures(c)
    "test_commands_run_with_the_managed_nodejs_first_on_path" => commands_run_with_the_managed_nodejs_first_on_path(c)
    "test_latest_harness_replaces_identified_older_installs" => latest_harness_replaces_identified_older_installs(c)
    "test_latest_harness_keeps_old_install_on_bad_digest" => latest_harness_keeps_old_install_on_bad_digest(c)
    "test_latest_harness_does_not_download_current_asset" => latest_harness_does_not_download_current_asset(c)
    "test_plan_reports_harness_release_status" => plan_reports_harness_release_status(c)
    "test_claude_timeout" => claude_timeout(c)
    "test_devin_keeps_the_set_group_id_bit_its_home_passes_down" => devin_keeps_the_set_group_id_bit_its_home_passes_down(c)
    "test_claude_updates_a_native_install_to_the_latest_release" => claude_updates_a_native_install_to_the_latest_release(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, recorded_cases()?, [OWNER + name for name in UNRECORDED], dispatch, args)
