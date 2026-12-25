##! The XSH Node.js, npm, pnpm, agent-browser and dsh installers on disposable homes, replayed against fixtures recorded from Python sync.

use sync_fetch
use sync_ownership
use xsh_prepared as xp
use xsh_tools_kit as kit

const MODULE = "test_xsh_tools_node"
const INSTALL_CASE = "XshNodeToolsTests.test_nodejs_install_repeat_heal_and_upgrade_match_python"
const NODE = ["nodejs"]
const NPM_TOOLS = [["cf", "cf", "cf@latest", "could not resolve the latest cf version"]]

proc nodejs_url() -> Result[Str, Error] {
  Ok(f"{kit.MIRROR}/{kit.mirror_asset()?}")
}

proc archive_of(c: xp.Case, spec: Map[Any]) -> Result[Path, Error] {
  var options = kit.NodeArchive()
  if "version" in spec { options = {...options, version: spec.get("version")?.require(Str)?} }
  if "drop" in spec { options = {...options, drop: spec.get("drop")?.require(List[Str])?} }
  if "raw" in spec { options = {...options, raw: bytes.from_text(spec.get("raw")?.require(Str)?)} }
  if "replace" in spec {
    var replaced: Map[Bytes] = {}
    let given = spec.get("replace")?.require(Map[Str])?
    for name in given.keys() { replaced = replaced.set(name, bytes.from_text(given.get(name)?)) }
    options = {...options, replace: replaced}
  }
  kit.node_archive(c, options)
}

proc nodejs_dir(c: xp.Case) -> Path {
  kit.home_at(c, ".local/share/nodejs")
}

proc stale_homes(c: xp.Case) -> Result[Unit, Error] {
  for version in ["26.11.0", "26.12.0"] {
    let _ = kit.node_home(c, f"{version}-npm10.0.0-{kit.node_target()?}", kit.NodeHome(link: null, launchers: false))?
  }
  Ok()
}

proc newest_home(c: xp.Case, link: Str? = "absolute", launchers: Bool = true) -> Result[Path, Error] {
  kit.node_home(c, kit.release_name("new")?, kit.NodeHome(link: link, launchers: launchers, npm: "11.1.0", version: kit.node_version()?))
}

proc wanted(o: Map[Str]) -> Str? {
  let given = o.get("version") ?? "2.0.0"
  if given == "" { null } else { given }
}

proc npm_ready(c: xp.Case, o: Map[Str]) -> Result[Unit, Error] {
  kit.current_node(c)?
  kit.view(c, o.get("spec")?, wanted(o))
}

proc npm_data(c: xp.Case, o: Map[Str]) -> Path {
  kit.home_at(c, f".local/share/{o.get("root") ?? ""}")
}

proc npm_state(c: xp.Case, o: Map[Str]) -> Result[Unit, Error] {
  kit.home_at(c, ".local/state/dl").mkdir(parents: true)?
  kit.home_at(c, f".local/state/dl/{o.get("tool") ?? ""}").write("1.0.0\n")
}

proc npm_launcher(c: xp.Case, o: Map[Str]) -> Path {
  kit.home_at(c, f".local/bin/{o.get("tool") ?? ""}")
}

proc npm_keeping(c: xp.Case, o: Map[Str]) -> Result[Unit, Error] {
  npm_ready(c, o)?
  let tool = o.get("tool")?
  let data = npm_data(c, o)
  fp"{data}/bin".mkdir(parents: true)?
  fp"{data}/bin/{tool}".write("#!/bin/sh\n")?
  npm_launcher(c, o).symlink(to: fp"{data}/bin/{tool}")?
  npm_state(c, o)
}

proc nodejs_change(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  let url = nodejs_url()?
  let nodejs = nodejs_dir(c)
  match name {
    "archive" => {
      let _ = archive_of(c, arg.require(Map[Any])?)?
      Ok()
    }
    "unlink_npx" => kit.home_at(c, ".local/bin/npx").unlink()
    "node_old" => {
      let _ = kit.node_home(c, kit.release_name("old")?)?
      Ok()
    }
    "stale_upgrade" => {
      let _ = kit.node_home(c, f"26.13.0-npm10.0.0-{kit.node_target()?}")?
      stale_homes(c)
    }
    "stale_current" => {
      let _ = newest_home(c)?
      stale_homes(c)
    }
    "relative_link" => {
      let _ = newest_home(c, link: kit.release_name("new")?)?
      Ok()
    }
    "dangling_link" => {
      nodejs.mkdir(parents: true)?
      fp"{nodejs}/current".symlink(to: fp"{nodejs}/gone")
    }
    "reusable_copy" => {
      let _ = kit.node_home(c, f"{kit.node_version()?}-npm10.0.0-{kit.node_target()?}", kit.NodeHome(npm: "10.5.0", version: kit.node_version()?))?
      Ok()
    }
    "wrong_bytes" => {
      let served = archive_of(c, {})?
      let other = kit.release_file(c, "other.tar.xz", bytes.concat([served.read_bytes()?, bytes.from_text("x")]))?
      kit.offer(c, kit.one(url, kit.from_file(other)))
    }
    "absent" => kit.unserve(c, url)
    "unavailable" => kit.offer(c, kit.one(url, kit.from_status(404)))
    "symlinked" => {
      nodejs.parent().mkdir(parents: true)?
      kit.root_at(c, "elsewhere").mkdir(parents: true)?
      nodejs.symlink(to: kit.root_at(c, "elsewhere"))
    }
    "foreign_root" => {
      nodejs.mkdir(parents: true)?
      fp"{nodejs}/stray".write("x")
    }
    "file_root" => {
      nodejs.parent().mkdir(parents: true)?
      nodejs.write("x")
    }
    "symlinked_release" => {
      let directory = newest_home(c, launchers: false)?
      let moved = kit.root_at(c, "elsewhere-release")
      directory.rename(to: moved)?
      directory.symlink(to: moved)
    }
    "outside" => {
      nodejs.mkdir(parents: true)?
      fp"{nodejs}/current".symlink(to: Path(arg.require(Str)?))
    }
    "foreign_launcher" => kit.home_at(c, ".local/bin/node").write("#!/bin/sh\n")
    "unmanaged_launcher" => kit.home_at(c, ".local/bin/npm").symlink(to: fp"{nodejs}/current/bin/npm")
    "mismatched_release" => {
      let _ = kit.node_home(c, kit.release_name("old")?)?
      let _ = kit.node_home(c, kit.release_name("new")?, kit.NodeHome(link: null, launchers: false, npm: "1.0.0", version: "26.0.0"))?
      Ok()
    }
    "not_a_release" => {
      let _ = kit.node_home(c, kit.release_name("old")?)?
      fp"{nodejs}/{kit.release_name("new")?}".write("file")
    }
    "unreadable_copy" => {
      let directory = kit.node_home(c, f"{kit.node_version()?}-npm10.0.0-{kit.node_target()?}", kit.NodeHome(npm: "10.5.0", version: kit.node_version()?))?
      kit.put(fp"{directory}/secret", "x", 0o000)
    }
    "unmanaged_after_current" => {
      let _ = newest_home(c, launchers: false)?
      kit.home_at(c, ".local/bin/node").symlink(to: kit.root_at(c, "elsewhere"))
    }
    else => xp.fail(f"unknown change: {name}")
  }
}

proc npm_change(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  let o = arg.require(Map[Str])?
  let tool = o.get("tool") ?? ""
  let data = npm_data(c, o)
  match name {
    "ready" => npm_ready(c, o)
    "view" => kit.view(c, o.get("spec")?, wanted(o))
    "keeping" => npm_keeping(c, o)
    "failing" => {
      npm_keeping(c, o.set("version", "3.0.0"))?
      kit.flag(c, "fail-install")
    }
    "flagged" => {
      npm_ready(c, o)?
      kit.flag(c, o.get("flag")?, o.get("text") ?? "")
    }
    "foreign" => {
      npm_ready(c, o)?
      npm_launcher(c, o).write("#!/bin/sh\n")
    }
    "link_without_state" => {
      npm_ready(c, o)?
      npm_launcher(c, o).symlink(to: fp"{data}/bin/{tool}")
    }
    "stray_root" => {
      npm_ready(c, o)?
      data.mkdir(parents: true)
    }
    "file_root" => {
      npm_ready(c, o)?
      data.parent().mkdir(parents: true)?
      data.write("x")?
      npm_state(c, o)
    }
    "elsewhere_link" => {
      npm_ready(c, o)?
      npm_launcher(c, o).symlink(to: kit.root_at(c, "elsewhere"))?
      npm_state(c, o)
    }
    "symlinked_root" => {
      npm_ready(c, o)?
      data.parent().mkdir(parents: true)?
      data.symlink(to: c.root)?
      npm_state(c, o)
    }
    else => xp.fail(f"unknown change: {name}")
  }
}

proc doer(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  return npm_change(c, name.replace("npm_", with: ""), arg) when name.starts_with("npm_")
  return pnpm_change(c, name, arg) when name.starts_with("pnpm_")
  return browser_change(c, name, arg) when name.starts_with("browser_")
  return dsh_change(c, name, arg) when name.starts_with("dsh_")
  nodejs_change(c, name, arg)
}

proc nodejs_install_repeat_heal_and_upgrade(c: xp.Case) -> Result[Unit, Error] {
  let _ = kit.node_archive(c)?
  let version = kit.node_version()?
  let target = kit.node_target()?
  let new = f".local/share/nodejs/{kit.release_name("new")?}"
  let steps = kit.journey(c, doer, [kit.go(NODE), kit.go(NODE), kit.act("unlink_npx"), kit.go(NODE)])?
  let installed = steps[0]
  let current = steps[1]
  let healed = steps[2]
  xp.same_json("states", kit.states(installed.report)? + kit.states(current.report)? + kit.states(healed.report)?, ["applied", "current", "applied"])?
  xp.same_json("installed stderr", installed.stderr, [f"↓ Downloading Node.js {version} ({target}) ...", f"✓ Installed <root>/home/.local/bin/node ({version}, npm 11.1.0)"])?
  xp.same_json("release mode", kit.entry(installed, new)?, kit.dir_of(0o700))?
  xp.same_json("share mode", kit.entry(installed, f"{new}/share")?, kit.dir_of(0o755))?
  xp.same("staged npm", installed.log[1], "npm --version | <root>/home/.local/share/nodejs/.nodejs.<stage>/bin")?
  xp.same_json("current stderr", current.stderr, [f"· nodejs is current ({version}, npm 11.1.0 bundled)"])?
  xp.same("current npm", current.log[0], f"npm --version | {kit.NODE_PATH}")?
  xp.same_json("healed link", kit.entry(healed, ".local/bin/npx")?, kit.link_of("<root>/home/.local/share/nodejs/current/bin/npx"))?
  xp.expect(f"D\t<root>/home/{new}" in kit.owned_lines(installed)?, "the release directory is not claimed")?
  let upgraded = kit.journey(c, doer, [kit.go(NODE)], [kit.act("node_old")])?[0]
  kit.absent(upgraded, f".local/share/nodejs/{kit.release_name("old")?}")?
  let _ = kit.entry(upgraded, new)?
  xp.lacks("ownership", kit.owned_lines(upgraded)?.join(separator: "\n"), kit.release_name("old")?)
}

proc stale_node_releases_are_removed(c: xp.Case) -> Result[Unit, Error] {
  let _ = kit.node_archive(c)?
  let new = kit.release_name("new")?
  let listed = regex.compile(r"^\.local/share/nodejs/[0-9][^/]+$")?
  for prepare in ["stale_upgrade", "stale_current"] {
    kit.reset_home(c)?
    kit.home_at(c, ".local/bin").mkdir(parents: true)?
    doer(c, prepare, null)?
    let found = kit.step(c, NODE)?
    var releases: List[Str] = []
    for name in found.tree.keys() {
      if listed.matches(name) { releases = releases.push(name.split("/")[3]) }
    }
    xp.same_json(f"{prepare} releases", releases |> sort() |> collect(), [new])?
    xp.same_json(f"{prepare} states", kit.states(found.report)?, ["applied"])?
    xp.same_json(f"{prepare} repeat", kit.states(kit.step(c, NODE)?.report)?, ["current"])?
  }
  Ok()
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  let opened = xp.open_fixture(MODULE, INSTALL_CASE, c.root, fp"{c.scratch}/source-observed")?
  let recorded = (opened.recorded ?? []).require(List[Any])?
  let first = recorded[0].require(Map[Any])?
  let tree = first.get("tree")?.require(Map[Any])?
  let corrupted = first.set("tree", tree.set("extra", "unexpected entry"))
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  for host in ["darwin", "linux"] { fp"{directory}/{INSTALL_CASE}.{host}.json".write(json.encode([corrupted])?)? }
  let _ = kit.node_archive(c)?
  let fixture = xp.open_fixture(MODULE, INSTALL_CASE, c.root, fp"{c.scratch}/corrupted-observed", directory)?
  let other = {...c, fixture: fixture}
  let outcome = kit.journey(other, doer, [kit.go(NODE)])
  match outcome {
    Ok(_) => xp.fail("corrupted recording: expected a failure")
    Err(e) => xp.has("corrupted recording", e.message, "observation 1 of")
  }
}

proc nodejs_heals_replaces_and_reuses_managed_layouts(c: xp.Case) -> Result[Unit, Error] {
  let _ = kit.node_archive(c)?
  let healed = kit.journey(c, doer, [kit.go(NODE)], [kit.act("relative_link")])?[0]
  xp.has("heal warning", healed.stderr.join(separator: "\n"), "! Warning: healing Node.js current link")?
  xp.has("heal stderr", healed.stderr.join(separator: "\n"), "nodejs is current")?
  let replaced = kit.journey(c, doer, [kit.go(NODE)], [kit.act("dangling_link")])?[0]
  xp.has("replace warning", replaced.stderr.join(separator: "\n"), "replacing stale Node.js current link")?
  let reused = kit.journey(c, doer, [kit.go(NODE)], [kit.act("reusable_copy")])?[0]
  xp.lacks("reuse stderr", reused.stderr.join(separator: "\n"), "Downloading")?
  let listed = regex.compile(r"^\.local/share/nodejs/[^/]+$")?
  var releases: List[Str] = []
  for name in reused.tree.keys() {
    if listed.matches(name) { releases = releases.push(name) }
  }
  xp.same_json("releases", releases |> sort() |> collect(), [f".local/share/nodejs/{kit.node_version()?}-npm10.5.0-{kit.node_target()?}", ".local/share/nodejs/current"])
}

type Row = {changes: List[kit.Step], detail: Str}

proc archived(spec: Map[Any], detail: Str) -> Row {
  Row(changes: [kit.act("archive", spec)], detail: detail)
}

proc changed(name: Str, detail: Str, arg: Any = null) -> Row {
  Row(changes: [kit.act("archive", {}), kit.act(name, arg)], detail: detail)
}

proc nodejs_refusal_rows() -> List[Row] {
  let shell = "#!/bin/sh\n"
  let started = "Node.js does not start"
  [
    changed("wrong_bytes", "checksum mismatch"), changed("absent", "download failed"), changed("unavailable", "download failed"),
    archived({raw: "not an archive"}, "could not be extracted"),
    archived({drop: ["bin/npm"]}, "Node.js archive is missing node or npm"),
    archived({drop: ["bin/node"]}, "Node.js archive is missing node or npm"),
    archived({replace: {"bin/node": f"{shell}echo 'libatomic.so.1 missing' >&2\nexit 3\n"}}, f"{started}: libatomic.so.1 missing; install libatomic1"),
    archived({replace: {"bin/node": f"{shell}exit 3\n"}}, started),
    archived({replace: {"bin/node": f"{shell}echo first >&2\necho last >&2\nexit 3\n"}}, f"{started}: last"),
    archived({replace: {"bin/npm": f"{shell}echo broken\n"}}, "working bundled npm"),
    archived({version: "26.13.9"}, "does not match the requested version"),
    changed("symlinked", "is a symlink"), changed("foreign_root", "already exists outside dl management"),
    changed("file_root", "already exists outside dl management"), changed("symlinked_release", "already exists without a matching Node.js install"),
    changed("outside", "points outside its install directory", "/elsewhere"), changed("outside", "points outside its install directory", "../escape"),
    changed("foreign_launcher", "already exists outside dl management"), changed("unmanaged_launcher", "already exists outside dl management"),
    changed("mismatched_release", "already exists without a matching Node.js install"),
    changed("not_a_release", "already exists without a matching Node.js install"),
    changed("unreadable_copy", "could not stage the existing Node.js installation"),
    changed("unmanaged_after_current", "already exists outside dl management"),
  ]
}

proc nodejs_refusals(c: xp.Case) -> Result[Unit, Error] {
  for row in nodejs_refusal_rows() {
    let outcome = kit.refusal(c, doer, NODE, row.changes, row.detail)?
    xp.same("refused state", kit.states(outcome.report)?[0], "failed")?
  }
  Ok()
}

proc npm_tools_install_repeat_and_upgrade(c: xp.Case) -> Result[Unit, Error] {
  for row in NPM_TOOLS {
    let tool = row[0]
    let root = row[1]
    let spec = row[2]
    let ready: Map[Str] = {tool: tool, root: root, spec: spec, version: "2.0.0"}
    let upgrade: Map[Str] = {tool: tool, root: root, spec: spec, version: "2.1.0"}
    let steps = kit.journey(c, doer, [kit.go([tool]), kit.go([tool]), kit.act("npm_view", upgrade), kit.go([tool])], [kit.act("npm_ready", ready)])?
    let installed = steps[0]
    let current = steps[1]
    let upgraded = steps[2]
    let label = if tool == "cmd" { "Installing Command Code ..." } else { "Installing Cloudflare cf ..." }
    let ended = if tool == "cf" { " (2.0.0)" } else { "" }
    xp.same_json(f"{tool} stderr", [line for line in installed.stderr if "nodejs" not in line], [f"↓ {label}", f"✓ Installed <root>/home/.local/bin/{tool}{ended}"])?
    xp.same(f"{tool} current", current.stderr[current.stderr.len() - 1], f"· {tool} is current (2.0.0)")?
    xp.same_json(f"{tool} data", kit.entry(installed, f".local/share/{root}")?, kit.dir_of(0o700))?
    xp.same_json(f"{tool} launcher", kit.entry(installed, f".local/bin/{tool}")?, kit.link_of(f"<root>/home/.local/share/{root}/bin/{tool}"))?
    xp.expect(f"D\t<root>/home/.local/share/{root}" in kit.owned_lines(installed)?, f"{tool} data is not claimed")?
    xp.same(f"{tool} state", kit.str_of(kit.entry(upgraded, f".local/state/dl/{tool}")?[0])?, "file")?
    let flags = if tool == "cf" { " --ignore-scripts" } else { "" }
    xp.same_json(f"{tool} install", [line for line in installed.log if line.starts_with("npm install")], [f"npm install --global{flags} --prefix <root>/home/.local/share/{root}.<stage> {root}@2.0.0 | {kit.NODE_PATH}"])?
    xp.same_json(f"{tool} upgrade", [line for line in upgraded.log if line.starts_with("npm install")], [f"npm install --global{flags} --prefix <root>/home/.local/share/{root} {root}@2.1.0 | {kit.NODE_PATH}"])?
  }
  Ok()
}

proc npm_refused(c: xp.Case, o: Map[Str], change: Str, detail: Str) -> Result[Unit, Error] {
  for name in ["fail-install", "no-bin", "appear"] { kit.unflag(c, name)? }
  let outcome = kit.refusal(c, doer, [o.get("tool")?], [kit.act("npm_" + change, o)], detail)?
  xp.same("failed", kit.states(outcome.report)?[outcome.report.len() - 1], "failed")
}

proc npm_tools_refuse_or_keep(c: xp.Case) -> Result[Unit, Error] {
  for row in NPM_TOOLS {
    let tool = row[0]
    let o: Map[Str] = {tool: tool, root: row[1], spec: row[2]}
    let data = npm_data(c, o).display()
    let no_release = row[3]
    let rows = [
      ["ready", "", no_release], ["ready", "not-a-version", no_release], ["ready", "2.0", no_release], ["ready", "v2.0.0", no_release],
      ["flagged", "fail-install", "npm install failed"], ["flagged", "no-bin", "npm did not install"], ["flagged", "appear", "appeared during install"],
      ["foreign", "", "already exists outside dl management"], ["link_without_state", "", "already exists outside dl management"],
      ["stray_root", "", "already exists without dl install records"], ["symlinked_root", "", "already exists without dl install records"],
      ["file_root", "", "already exists without dl install records"], ["elsewhere_link", "", "already exists outside dl management"],
    ]
    for each in rows {
      let text = if each[1] == "appear" { data } else { "" }
      let shaped: Map[Str] = if each[0] == "ready" { o.set("version", each[1]) } else { o.set("flag", each[1]).set("text", text) }
      npm_refused(c, shaped, each[0], each[2])?
    }
    kit.unflag(c, "fail-install")?
    let kept = kit.refusal(c, doer, [tool], [kit.act("npm_keeping", o.set("version", ""))], f"Warning: keeping installed {tool} ({no_release}; will retry next run)")?
    xp.same(f"{tool} kept state", kit.str_of(kit.entry(kept, f".local/state/dl/{tool}")?[0])?, "file")?
    let _ = kit.refusal(c, doer, [tool], [kit.act("npm_failing", o)], f"Warning: keeping installed {tool} (npm install failed; will retry next run)")?
    kit.unflag(c, "fail-install")?
  }
  Ok()
}


const PNPM_FEED = "https://github.com/pnpm/pnpm/releases.atom"
const BROWSER_FEED = "https://github.com/vercel-labs/agent-browser/releases.atom"
const PNPM_ASSETS: Map[Str] = {"darwin-arm64": "pnpm-darwin-arm64.tar.gz", "linux-arm64-musl": "pnpm-linux-arm64-musl.tar.gz", "linux-x64-musl": "pnpm-linux-x64-musl.tar.gz"}
const BROWSER_ASSETS: Map[Str] = {"darwin-arm64": "agent-browser-darwin-arm64", "linux-arm64-musl": "agent-browser-linux-musl-arm64", "linux-x64-musl": "agent-browser-linux-musl-x64"}
const SKILLS = ["core", "webmcp-gen", "modern-web-guidance"]
const DSH_VIEW = "@deepseek-ai/dsh@0.3.0-rc.2"
const TUI_VIEW = "@deepseek-harness-tui/dsh-tui@0.21.3"
const STALE_ROW = "- id: tool-ralph\n  disabled: true\n"
const SHELL = "#!/bin/sh\n"
const FAKE_PNPM = r"""#!/bin/sh
printf 'pnpm %s\n' "$*" >> "$FAKE_LOG"
echo @VERSION@
"""
const FAKE_BROWSER = r"""#!/bin/sh
printf 'agent-browser %s | %s\n' "$*" "${AGENT_BROWSER_SKILLS_DIR:-}" >> "$FAKE_LOG"
case "$1" in
  --version) echo 'agent-browser @VERSION@' ;;
  skills) [ ! -f "$AGENT_BROWSER_SKILLS_DIR/$3/SKILL.md" ] || printf -- '---\nname: %s\n---\n' "$3" ;;
esac
"""

proc patch_text(variant: Str) -> Str {
  let text = f"- id: tool-alpha\n  disabled: false\n{STALE_ROW}- id: tool-beta\n  disabled: true\n"
  match variant {
    "clean" => text.replace(STALE_ROW, with: "")
    "duplicated" => text + STALE_ROW
    else => text
  }
}

proc repeated(text: Str, count: Int) -> Str {
  var found = ""
  for _ in range(count) { found += text }
  found
}

proc document(value: Any) -> Str {
  json.encode(value) ?? ""
}

proc option(o: Map[Str], name: Str, fallback: Str) -> Str {
  o.get(name) ?? fallback
}

proc asset_text(c: xp.Case, text: Str) -> Result[Str, Error] {
  Ok(text.replace("@ASSET@", with: pnpm_asset()?))
}

proc pnpm_asset() -> Result[Str, Error] {
  Ok(PNPM_ASSETS.get(kit.node_target()?)?)
}

proc browser_asset() -> Result[Str, Error] {
  Ok(BROWSER_ASSETS.get(kit.node_target()?)?)
}

proc pnpm_members(variant: Str, version: Str) -> List[kit.Member] {
  match variant {
    "readme" => [kit.file("README", bytes.from_text("x"))]
    "directory" => [kit.dir("pnpm")]
    "exit4" => [kit.file("pnpm", bytes.from_text("#!/bin/sh\nexit 4\n"), 0o755)]
    "echo_exit4" => [kit.file("pnpm", bytes.from_text("#!/bin/sh\necho 10.1.0\nexit 4\n"), 0o755)]
    else => [kit.file("pnpm", bytes.from_text(FAKE_PNPM.replace("@VERSION@", with: version)), 0o755), kit.file("LICENSE", bytes.from_text("license\n"))]
  }
}

proc pnpm_serve(c: xp.Case, o: Map[Str]) -> Result[Path, Error] {
  let tag = option(o, "tag", "v10.1.0")
  let asset = pnpm_asset()?
  let version = option(o, "version", tag[1..tag.byte_len()])
  let body = if "raw" in o {
    bytes.from_text(o.get("raw")?)
  } else {
    kit.compressed(kit.tar(pnpm_members(option(o, "members", ""), version))?, "gz", fp"{c.scratch}/pack")?
  }
  let packed = kit.release_file(c, asset, body)?
  let checksum = hash.sha256(packed)?.hex()
  let other: Map[Any] = {name: "pnpm-other.tar.gz", digest: "sha256:" + repeated("0", 64)}
  let entry: Map[Any] = {name: asset, digest: option(o, "digest", f"sha256:{checksum}")}
  let listed: List[Any] = [other, entry]
  let latest: Map[Any] = {tag_name: tag, assets: listed}
  let text = if "metadata" in o { o.get("metadata")?.replace("@ASSET@", with: asset) } else { document(latest) }
  let listing = kit.release_file(c, "pnpm-latest.json", bytes.from_text(text))?
  kit.offer(c, kit.one(f"https://github.com/pnpm/pnpm/releases/download/{tag}/{asset}", kit.from_file(packed)))?
  if option(o, "metadata_served", "yes") == "yes" { kit.feed(c, "pnpm/pnpm", [[tag, "2026-01-01T00:00:00Z"], ["v9.99.0", "2026-01-02T00:00:00Z"], ["v99.0.0-alpha.0", "2026-01-03T00:00:00Z"]])?; kit.offer(c, kit.one(f"https://api.github.com/repos/pnpm/pnpm/releases/tags/{tag}", kit.from_file(listing)))? }
  Ok(packed)
}

proc skill_members(drop: List[Str], extra: List[kit.Member]) -> Result[List[kit.Member], Error] {
  var found = [kit.dir("package"), kit.file("package/package.json", bytes.from_text("{}")), kit.dir("package/bin"),
               kit.file("package/bin/agent-browser.js", bytes.from_text("run(1)\n")), kit.dir("package/skill-data"), kit.dir("package/skills"),
               kit.dir("package/skills/extra"), kit.file("package/skills/extra/doc.md", bytes.from_text("extra\n"))]
  for name in SKILLS {
    continue when name in drop
    found = found + [kit.dir(f"package/skill-data/{name}"), kit.file(f"package/skill-data/{name}/SKILL.md", bytes.from_text(f"name: {name}\n")),
                     kit.dir(f"package/skill-data/{name}/refs"), kit.file(f"package/skill-data/{name}/refs/a.md", bytes.from_text("a\n"))]
  }
  Ok(found + extra)
}

proc skills_variant(variant: Str) -> Result[List[kit.Member], Error] {
  let empty = bytes.from_text("")
  let one = bytes.from_text("x")
  match variant {
    "drop_webmcp" => skill_members(["webmcp-gen"], [])
    "symlink" => skill_members([], [kit.symlink("package/skill-data/core/link", "SKILL.md")])
    "hardlink" => skill_members([], [kit.hardlink("package/skill-data/core/hard", "package/skill-data/core/SKILL.md")])
    "dotdot" => skill_members([], [kit.file("package/../evil", one)])
    "absolute" => skill_members([], [kit.file("/abs/evil", one)])
    "big" => skill_members([], [kit.file("package/skills/big", bytes.zero(2097153)?)])
    "many" => skill_members([], [kit.file(f"package/skills/many/{index}", empty) for index in range(500)])
    "bulk" => skill_members([], [kit.file(f"package/skills/bulk/{index}", bytes.zero(2097152)?) for index in range(8)])
    "short" => skill_members([], [kit.file("package/skills/short", one), kit.file("package/skills", empty)])
    else => skill_members([], [])
  }
}

proc skills_tgz(c: xp.Case, variant: Str) -> Result[Bytes, Error] {
  Ok(kit.compressed(kit.tar(skills_variant(variant)?)?, "gz", fp"{c.scratch}/pack")?)
}

proc standard_integrity(c: xp.Case) -> Result[Str, Error] {
  Ok("sha512-" + skills_tgz(c, "")?.sha512().base64())
}

proc integrity_variant(c: xp.Case, token: Str) -> Result[Str, Error] {
  let standard = standard_integrity(c)?
  match token {
    "sha256_prefix" => Ok("sha256-" + standard[7..standard.byte_len()])
    "chop4" => Ok(standard[0..standard.byte_len() - 4])
    "pad_equals" => Ok(standard[0..standard.byte_len() - 3] + "=")
    "short" => Ok("sha512-" + bytes.from_text("short").base64())
    "bangs" => Ok("sha512-" + repeated("!", 88))
    else => Ok(standard)
  }
}

proc browser_urls(tag: Str) -> Result[Map[Str], Error] {
  let asset = browser_asset()?
  let number = tag[1..tag.byte_len()]
  let tarball = f"https://registry.npmjs.org/agent-browser/-/agent-browser-{number}.tgz"
  Ok({latest: f"https://api.github.com/repos/vercel-labs/agent-browser/releases/tags/{tag}", download: f"https://github.com/vercel-labs/agent-browser/releases/download/{tag}/{asset}", metadata: f"https://registry.npmjs.org/agent-browser/{number}", package: tarball})
}

proc browser_serve(c: xp.Case, o: Map[Str]) -> Result[Path, Error] {
  let tag = option(o, "tag", "v0.50.0")
  let asset = browser_asset()?
  let number = tag[1..tag.byte_len()]
  let urls = browser_urls(tag)?
  let version = option(o, "version", number)
  let body = bytes.from_text(if "script" in o { o.get("script")? } else { FAKE_BROWSER.replace("@VERSION@", with: version) })
  let binary = kit.release_file(c, f"{asset}-{tag}", body)?
  let tarball = kit.release_file(c, f"agent-browser-{number}.tgz", if "tgz" in o { bytes.from_text(o.get("tgz")?) } else { skills_tgz(c, option(o, "skills", ""))? })?
  let sri = if "integrity" in o { integrity_variant(c, o.get("integrity")?)? } else { "sha512-" + tarball.read_bytes()?.sha512().base64() }
  let other: Map[Any] = {name: "agent-browser-other", digest: "sha256:" + repeated("0", 64)}
  let entry: Map[Any] = {name: asset, digest: option(o, "digest", "sha256:" + body.sha256().hex())}
  let listed: List[Any] = [other, entry]
  let latest: Map[Any] = {tag_name: tag, assets: listed}
  let dist: Map[Any] = {tarball: urls.get("package")?, integrity: sri}
  let metadata: Map[Any] = {version: number, dist: dist}
  let latest_text = if "release" in o { o.get("release")?.replace("@ASSET@", with: asset) } else { document(latest) }
  let package_text = if "package" in o { o.get("package")?.replace("@URL@", with: urls.get("package")?).replace("@INTEGRITY@", with: standard_integrity(c)?) } else { document(metadata) }
  let latest_file = kit.release_file(c, "browser-latest.json", bytes.from_text(latest_text))?
  let package_file = kit.release_file(c, "browser-package.json", bytes.from_text(package_text))?
  kit.feed(c, "vercel-labs/agent-browser", [[tag, "2026-01-01T00:00:00Z"]])?
  var offered: Map[Any] = kit.one(f"https://api.github.com/repos/vercel-labs/agent-browser/releases/tags/{tag}", kit.from_file(latest_file))
  offered = offered.set(urls.get("download")?, kit.from_file(binary))
  offered = offered.set(urls.get("metadata")?, kit.from_file(package_file))
  offered = offered.set(urls.get("package")?, kit.from_file(tarball))
  kit.offer(c, offered)?
  Ok(binary)
}

proc legacy_pnpm(c: xp.Case, o: Map[Str]) -> Result[Unit, Error] {
  let legacy = kit.home_at(c, ".local/share/pnpm-npm")
  if option(o, "linked", "") != "" {
    fp"{legacy}/lib/node_modules".mkdir(parents: true)?
    kit.root_at(c, "linked-pnpm").mkdir(parents: true)?
    fp"{legacy}/lib/node_modules/pnpm".symlink(to: kit.root_at(c, "linked-pnpm"))?
  } else {
    fp"{legacy}/lib/node_modules/pnpm".mkdir(parents: true)?
  }
  fp"{legacy}/bin".mkdir(parents: true)?
  fp"{legacy}/bin/pnpm".symlink(to: Path("../lib/node_modules/pnpm/bin/pnpm.js"))?
  kit.home_at(c, ".local/bin/pnpm").symlink(to: fp"{legacy}/bin/pnpm")?
  if option(o, "extra", "") != "" { fp"{legacy}/stray".write("x")? }
  Ok()
}

proc legacy_browser(c: xp.Case, o: Map[Str]) -> Result[Unit, Error] {
  let legacy = kit.home_at(c, ".local/share/agent-browser")
  if option(o, "linked", "") != "" {
    fp"{legacy}/lib".mkdir(parents: true)?
    kit.root_at(c, "linked-modules").mkdir(parents: true)?
    fp"{legacy}/lib/node_modules".symlink(to: kit.root_at(c, "linked-modules"))?
  } else {
    fp"{legacy}/lib/node_modules".mkdir(parents: true)?
  }
  fp"{legacy}/bin".mkdir(parents: true)?
  kit.home_at(c, ".local/bin/agent-browser").symlink(to: fp"{legacy}/bin/agent-browser")?
  kit.home_at(c, ".local/state/dl").mkdir(parents: true)?
  kit.home_at(c, ".local/state/dl/agent-browser").write("legacy\n")?
  if option(o, "extra", "") != "" { fp"{legacy}/stray".write("x")? }
  Ok()
}

proc zeros() -> Str {
  repeated("0", 64)
}

proc pnpm_change(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  let o = arg.require(Map[Str])?
  let root = kit.home_at(c, ".local/share/pnpm-native")
  let launcher = kit.home_at(c, ".local/bin/pnpm")
  let asset = pnpm_asset()?
  let url = f"https://github.com/pnpm/pnpm/releases/download/v10.1.0/{asset}"
  match name {
    "pnpm_serve" => {
      let _ = pnpm_serve(c, o)?
      Ok()
    }
    "pnpm_legacy" => legacy_pnpm(c, o)
    "pnpm_unserved" => kit.unserve(c, PNPM_FEED)
    "pnpm_unavailable" => kit.offer(c, kit.one(PNPM_FEED, kit.from_status(404)))
    "pnpm_no_download" => kit.unserve(c, url)
    "pnpm_records" => {
      kit.home_at(c, ".local/state/dl").mkdir(parents: true)?
      kit.home_at(c, ".local/state/dl/pnpm").write("v0.0.1:" + zeros() + "\n")
    }
    "pnpm_foreign_file" => launcher.write(SHELL)
    "pnpm_foreign_link" => launcher.symlink(to: kit.root_at(c, "elsewhere"))
    "pnpm_stray_root" => root.mkdir(parents: true)
    "pnpm_symlinked_root" => {
      root.parent().mkdir(parents: true)?
      root.symlink(to: c.root)
    }
    "pnpm_file_root" => {
      root.parent().mkdir(parents: true)?
      root.write("x")
    }
    "pnpm_releases_file" => {
      root.mkdir(parents: true)?
      fp"{root}/releases".write("x")
    }
    "pnpm_releases_link" => {
      root.mkdir(parents: true)?
      fp"{root}/releases".symlink(to: c.root)
    }
    "pnpm_release_dir" => {
      let digest = hash.sha256(kit.root_at(c, f"release/{asset}"))?.hex()
      fp"{root}/releases/v10.1.0-{digest[0..12]}".mkdir(parents: true)
    }
    "pnpm_keeping" => {
      kit.put(launcher, SHELL, 0o644)
    }
    "pnpm_codesign" => kit.script(c, "bin/codesign", "#!/bin/sh\nexit 1\n")
    else => xp.fail(f"unknown change: {name}")
  }
}

proc browser_change(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  let o = arg.require(Map[Str])?
  let native = kit.home_at(c, ".local/share/agent-browser-native")
  let launcher = kit.home_at(c, ".local/bin/agent-browser")
  let asset = browser_asset()?
  let urls = browser_urls("v0.50.0")?
  match name {
    "browser_serve" => {
      let _ = browser_serve(c, o)?
      Ok()
    }
    "browser_legacy" => legacy_browser(c, o)
    "browser_without" => kit.unserve(c, urls.get(o.get("url")?)?)
    "browser_status" => kit.offer(c, kit.one(urls.get(o.get("url")?)?, kit.from_status(404)))
    "browser_state" => {
      kit.home_at(c, ".local/state/dl").mkdir(parents: true)?
      kit.home_at(c, ".local/state/dl/agent-browser").write(option(o, "state", "v0.0.1:" + zeros()) + "\n")
    }
    "browser_launcher_file" => launcher.write(SHELL)
    "browser_launcher_elsewhere" => launcher.symlink(to: kit.root_at(c, "elsewhere"))
    "browser_launcher_directory" => launcher.mkdir(parents: true)
    "browser_home_symlink" => {
      native.parent().mkdir(parents: true)?
      native.symlink(to: c.root)
    }
    "browser_home_file" => {
      native.parent().mkdir(parents: true)?
      native.write("x")
    }
    "browser_home_stray" => native.mkdir(parents: true)
    "browser_current_directory" => fp"{native}/current".mkdir(parents: true)
    "browser_releases_file" => {
      native.mkdir(parents: true)?
      fp"{native}/releases".write("x")
    }
    "browser_releases_link" => {
      native.mkdir(parents: true)?
      fp"{native}/releases".symlink(to: c.root)
    }
    "browser_release_dir" => {
      let digest = hash.sha256(kit.root_at(c, f"release/{asset}-v0.50.0"))?.hex()
      fp"{native}/releases/v0.50.0-{digest[0..12]}".mkdir(parents: true)
    }
    "browser_keeping" => {
      kit.put(launcher, SHELL, 0o644)?
      kit.home_at(c, ".local/state/dl").mkdir(parents: true)?
      kit.home_at(c, ".local/state/dl/agent-browser").write("v0.0.1:" + zeros() + "\n")
    }
    "browser_codesign" => kit.script(c, "bin/codesign", "#!/bin/sh\nexit 1\n")
    else => xp.fail(f"unknown change: {name}")
  }
}

const NONE: Map[Str] = {}


proc opts(key: Str, value: Str) -> Map[Str] {
  NONE.set(key, value)
}

proc maybe(o: Map[Str], key: Str, fallback: Str) -> Str? {
  let given = option(o, key, fallback)
  if given == "" { null } else { given }
}

proc serve(o: Map[Str]) -> List[kit.Step] {
  [kit.act("pnpm_serve", o)]
}

proc pnpm_row(changes: List[kit.Step], detail: Str) -> Row {
  Row(changes: changes, detail: detail)
}

proc pnpm_plain(name: Str, detail: Str) -> Row {
  pnpm_row(serve(NONE) + [kit.act(name, NONE)], detail)
}

proc pnpm_with_records(extra: List[kit.Step], detail: Str) -> Row {
  pnpm_row(serve(NONE) + [kit.act("pnpm_records", NONE)] + extra, detail)
}

proc pnpm_refusal_rows(asset: Str) -> List[Row] {
  let invalid = "invalid pnpm release metadata"
  let usable = "has no usable SHA-256"
  let metadata_failure = "cannot fetch pnpm release metadata"
  let none_found = f"no {asset} in pnpm v10.1.0"
  let release = "v10.1.0"
  let good: Map[Any] = {name: asset, digest: "sha256:" + repeated("a", 64)}
  let goods: List[Any] = [good]
  let listing: Map[Any] = {tag_name: release, assets: goods}
  let digest: Map[Any] = {name: asset}
  let digests: List[Any] = [digest]
  let numeric: Map[Any] = {name: asset, digest: 5}
  let nothing: Map[Any] = {name: asset, digest: null}
  let md5: Map[Any] = {name: asset, digest: "md5:" + repeated("a", 64)}
  let short: Map[Any] = {name: asset, digest: "sha256:" + repeated("a", 63)}
  let upper: Map[Any] = {name: asset, digest: "sha256:" + repeated("A", 64)}
  let bare: Map[Any] = {name: asset, digest: repeated("a", 64)}
  let nameless: Map[Any] = {digest: "x"}
  let empty: List[Any] = []
  let texts: List[Any] = ["text"]
  let tag = {tag_name: release}
  [
    pnpm_plain("pnpm_unserved", f"{metadata_failure}: <urlopen error offline fixture has no"),
    pnpm_plain("pnpm_unavailable", f"{metadata_failure}: HTTP Error 404: Not Found"),
    pnpm_row(serve(opts("metadata", "not json")), invalid), pnpm_row(serve(opts("metadata", document(empty))), invalid),
    pnpm_row(serve(opts("metadata", document({assets: empty}))), invalid), pnpm_row(serve(opts("metadata", document({tag_name: 5, assets: empty}))), invalid),
    pnpm_row(serve(opts("metadata", document({tag_name: "10.1.0", assets: empty}))), invalid),
    pnpm_row(serve(opts("metadata", document({tag_name: "v10.1", assets: empty}))), invalid),
    pnpm_row(serve(opts("metadata", document({tag_name: "v10.1.0-rc.1", assets: empty}))), invalid),
    pnpm_row(serve(opts("metadata", document(tag))), invalid),
    pnpm_row(serve(opts("metadata", document({tag_name: release, assets: {x: 1}}))), invalid),
    pnpm_row(serve(opts("metadata", document({tag_name: release, assets: texts}))), invalid),
    pnpm_row(serve(opts("metadata", document({tag_name: release, assets: [nameless]}))), invalid),
    pnpm_row(serve(opts("metadata", document({tag_name: release, assets: [numeric]}))), invalid),
    pnpm_row(serve(opts("metadata", document({tag_name: release, assets: empty}))), none_found),
    pnpm_row(serve(opts("metadata", document({tag_name: release, assets: digests}))), usable),
    pnpm_row(serve(opts("metadata", document({tag_name: release, assets: [nothing]}))), usable),
    pnpm_row(serve(opts("metadata", document({tag_name: release, assets: [md5]}))), usable),
    pnpm_row(serve(opts("metadata", document({tag_name: release, assets: [short]}))), usable),
    pnpm_row(serve(opts("metadata", document({tag_name: release, assets: [upper]}))), usable),
    pnpm_row(serve(opts("metadata", document({tag_name: release, assets: [bare]}))), usable),
    pnpm_plain("pnpm_no_download", "download failed"), pnpm_row(serve(opts("metadata", document(listing))), "checksum mismatch"),
    pnpm_row(serve(opts("raw", "not an archive")), "could not be extracted"),
    pnpm_row(serve(opts("members", "readme")), "does not contain a pnpm binary"),
    pnpm_row(serve(opts("members", "directory")), "does not contain a pnpm binary"),
    pnpm_row(serve(opts("version", "10.0.9")), "does not report version 10.1.0"),
    pnpm_row(serve(opts("members", "exit4")), "does not report version 10.1.0"),
    pnpm_plain("pnpm_foreign_file", "already exists outside dl management"), pnpm_plain("pnpm_foreign_link", "already exists outside dl management"),
    pnpm_plain("pnpm_stray_root", "already exists without dl install records"), pnpm_plain("pnpm_symlinked_root", "already exists without dl install records"),
    pnpm_plain("pnpm_file_root", "already exists without dl install records"),
    pnpm_with_records(serve(NONE) + [kit.act("pnpm_symlinked_root", NONE)], "already exists without dl install records"),
    pnpm_with_records(serve(NONE) + [kit.act("pnpm_file_root", NONE)], "already exists without dl install records"),
    pnpm_row(serve(opts("members", "echo_exit4")), "does not report version 10.1.0"),
    pnpm_with_records([kit.act("pnpm_releases_file", NONE)], "is not a directory"), pnpm_with_records([kit.act("pnpm_releases_link", NONE)], "is not a directory"),
    pnpm_with_records([kit.act("pnpm_release_dir", NONE)], "already exists; refusing to overwrite it"),
  ]
}

proc browser_serve_row(o: Map[Str]) -> List[kit.Step] {
  [kit.act("browser_serve", o)]
}

proc browser_row(changes: List[kit.Step], detail: Str) -> Row {
  Row(changes: changes, detail: detail)
}

proc browser_plain(name: Str, detail: Str, o: Map[Str] = NONE) -> Row {
  browser_row(browser_serve_row(NONE) + [kit.act(name, o)], detail)
}

proc browser_with_state(extra: List[kit.Step], detail: Str) -> Row {
  browser_row(browser_serve_row(NONE) + [kit.act("browser_state", NONE)] + extra, detail)
}

proc browser_release(text: Str, detail: Str) -> Row {
  browser_row(browser_serve_row(opts("release", text)), detail)
}

proc browser_package(text: Str, detail: Str) -> Row {
  browser_row(browser_serve_row(opts("package", text)), detail)
}

proc browser_refusal_rows(asset: Str) -> List[Row] {
  let number = "0.50.0"
  let missing = f"no {asset} in the latest release"
  let usable = f"the latest release has no usable SHA-256 for {asset}"
  let reported = f"{asset} does not report version {number}"
  let bundle = "no trustworthy skill bundle"
  let invalid = "skill bundle is invalid"
  let older = "older than the required v0.43.0"
  let tag = "v0.50.0"
  let empty: List[Any] = []
  let entry: Map[Any] = {name: asset, digest: "sha256:" + repeated("a", 64)}
  let entries: List[Any] = [entry]
  let nameless: Map[Any] = {digest: "x"}
  let numeric: Map[Any] = {name: asset, digest: 7}
  let plain: Map[Any] = {name: asset}
  let sha1: Map[Any] = {name: asset, digest: "sha1:" + repeated("a", 64)}
  let long: Map[Any] = {name: asset, digest: "sha256:" + repeated("a", 65)}
  let five: List[Any] = [5]
  let namelesses: List[Any] = [nameless]
  let numerics: List[Any] = [numeric]
  let plains: List[Any] = [plain]
  let sha1s: List[Any] = [sha1]
  let longs: List[Any] = [long]
  let older_entry: Map[Any] = {name: asset, digest: "sha256:" + repeated("a", 64)}
  let older_entries: List[Any] = [older_entry]
  let url = "@URL@"
  let sri = "@INTEGRITY@"
  let launcher_script = f"{SHELL}case \"$1\" in --version) echo 'agent-browser 0.50.0'; exit 3 ;; esac\n"
  let skills_script = f"{SHELL}case \"$1\" in --version) echo 'agent-browser 0.50.0' ;; skills) echo \"name: $3\"; exit 5 ;; esac\n"
  let silent_script = f"{SHELL}case \"$1\" in --version) echo 'agent-browser 0.50.0' ;; esac\n"
  let selective_script = f"{SHELL}case \"$1\" in --version) echo 'agent-browser 0.50.0' ;; skills) [ \"$3\" = webmcp-gen ] || echo \"name: $3\" ;; esac\n"
  [
    browser_plain("browser_without", missing, opts("url", "latest")), browser_plain("browser_status", missing, opts("url", "latest")),
    browser_release("not json", missing), browser_release(document(empty), missing), browser_release(document({assets: empty}), missing),
    browser_release(document({tag_name: tag}), missing), browser_release(document({tag_name: tag, assets: empty}), missing),
    browser_release(document({tag_name: tag, assets: five}), missing), browser_release(document({tag_name: tag, assets: namelesses}), missing),
    browser_release(document({tag_name: tag, assets: numerics}), "AttributeError: 'int' object has no attribute 'partition'"),
    browser_release(document({tag_name: tag, assets: plains}), usable), browser_release(document({tag_name: tag, assets: sha1s}), usable),
    browser_release(document({tag_name: tag, assets: longs}), usable), browser_release(document({tag_name: "0.50.0", assets: entries}), usable),
    browser_release(document({tag_name: "v0.50", assets: entries}), usable),
    browser_release(document({tag_name: 5, assets: entries}), "TypeError: expected string or bytes-like object, got 'int'"),
    browser_release(document({tag_name: "v0.42.9", assets: entries}), "latest release v0.42.9 is older than the required v0.43.0"),
    browser_release(document({tag_name: "v0.9.99", assets: older_entries}), older),
    browser_plain("browser_without", "download failed", opts("url", "download")), browser_row(browser_serve_row(opts("digest", "sha256:" + repeated("b", 64))), "checksum mismatch"),
    browser_row(browser_serve_row(opts("version", "0.49.0")), reported), browser_row(browser_serve_row(opts("script", f"{SHELL}exit 3\n")), reported),
    browser_plain("browser_without", f"no trustworthy skill bundle for {tag}", opts("url", "metadata")), browser_package("not json", bundle),
    browser_package(document(empty), bundle), browser_package(document({version: number}), bundle),
    browser_package(document({version: "0.49.0", dist: {tarball: url, integrity: sri}}), bundle),
    browser_package(document({version: number, dist: {tarball: url + "x", integrity: sri}}), bundle),
    browser_package(document({version: number, dist: {tarball: url}}), bundle),
    browser_package(document({version: number, dist: {tarball: url, integrity: 5}}), bundle),
    browser_row(browser_serve_row(opts("integrity", "sha256_prefix")), bundle), browser_row(browser_serve_row(opts("integrity", "chop4")), bundle),
    browser_row(browser_serve_row(opts("integrity", "pad_equals")), bundle), browser_row(browser_serve_row(opts("integrity", "short")), bundle),
    browser_row(browser_serve_row(opts("integrity", "bangs")), bundle),
    browser_plain("browser_without", f"{tag} skill bundle download failed", opts("url", "package")),
    browser_row(browser_serve_row(opts("tgz", "xxx").set("integrity", "standard")), "skill bundle checksum mismatch"),
    browser_row(browser_serve_row(opts("tgz", "xxxxxxxxxx")), invalid), browser_row(browser_serve_row(opts("skills", "drop_webmcp")), invalid),
    browser_row(browser_serve_row(opts("skills", "symlink")), invalid), browser_row(browser_serve_row(opts("skills", "hardlink")), invalid),
    browser_row(browser_serve_row(opts("skills", "dotdot")), invalid), browser_row(browser_serve_row(opts("skills", "absolute")), invalid),
    browser_row(browser_serve_row(opts("skills", "big")), invalid), browser_row(browser_serve_row(opts("skills", "many")), invalid),
    browser_row(browser_serve_row(opts("skills", "bulk")), invalid), browser_row(browser_serve_row(opts("skills", "short")), invalid),
    browser_row(browser_serve_row(opts("script", launcher_script)), reported),
    browser_row(browser_serve_row(opts("script", skills_script)), "does not load core from its bundle"),
    browser_row(browser_serve_row(opts("script", silent_script)), "does not load core from its bundle"),
    browser_row(browser_serve_row(opts("script", selective_script)), "does not load webmcp-gen from its bundle"),
    browser_plain("browser_launcher_file", "already exists outside dl management"),
    browser_with_state([kit.act("browser_launcher_elsewhere", NONE)], "is not a recognized managed link"),
    browser_with_state([kit.act("browser_launcher_directory", NONE)], "is not a managed file"),
    browser_with_state([kit.act("browser_home_symlink", NONE)], "already exists outside dl management"),
    browser_with_state([kit.act("browser_home_file", NONE)], "already exists outside dl management"),
    browser_plain("browser_home_stray", "already exists outside dl management"),
    browser_with_state([kit.act("browser_current_directory", NONE)], "is not a managed link"),
    browser_with_state([kit.act("browser_releases_file", NONE)], "is not a directory"), browser_with_state([kit.act("browser_releases_link", NONE)], "is not a directory"),
    browser_with_state([kit.act("browser_release_dir", NONE)], "already exists; refusing to overwrite it"),
  ]
}

proc dsh_open(c: xp.Case, o: Map[Str]) -> Result[Unit, Error] {
  kit.current_node(c)?
  let _ = pnpm_serve(c, NONE)?
  kit.script(c, "bin/pnpm", FAKE_PNPM.replace("@VERSION@", with: "10.1.0"))?
  let launcher = kit.home_at(c, ".local/bin/dsh")
  launcher.parent().mkdir(parents: true)?
  if xp.kind_at(launcher) != "symlink" { launcher.symlink(to: kit.home_at(c, ".local/share/dsh/bin/dsh"))? }
  kit.view(c, DSH_VIEW, maybe(o, "dsh", "0.3.0-rc.2"))?
  kit.view(c, TUI_VIEW, maybe(o, "tui", "0.21.3"))?
  let variant = option(o, "patch", "patch")
  let location = kit.root_at(c, "npm-fixtures/cordis.patch.yml")
  if variant == "none" { location.remove()? } else { location.write(patch_text(variant))? }
  Ok()
}

proc dsh_state(c: xp.Case) -> Path {
  kit.home_at(c, ".local/state/dl")
}

proc dsh_root(c: xp.Case) -> Path {
  kit.home_at(c, ".local/share/dsh")
}

proc dsh_package(c: xp.Case) -> Path {
  fp"{dsh_root(c)}/lib/node_modules/@deepseek-harness-tui/dsh-tui"
}

proc dsh_installed(c: xp.Case, o: Map[Str]) -> Result[Unit, Error] {
  let root = dsh_root(c)
  fp"{root}/bin".mkdir(parents: true)?
  for name in ["dsh", "dsh-tui"] {
    kit.put(fp"{root}/bin/{name}", SHELL, 0o755)?
  }
  let directory = dsh_package(c)
  directory.mkdir(parents: true)?
  let variant = option(o, "patch", "patch")
  if option(o, "patch_link", "") != "" {
    kit.root_at(c, "elsewhere.yml").write(if variant == "none" { "" } else { patch_text(variant) })?
    fp"{directory}/cordis.patch.yml".symlink(to: kit.root_at(c, "elsewhere.yml"))?
  } else if variant != "none" {
    kit.put(fp"{directory}/cordis.patch.yml", patch_text(variant), 0o644)?
  }
  dsh_state(c).mkdir(parents: true)?
  fp"{dsh_state(c)}/dsh".write("0.3.0-rc.2\n")?
  fp"{dsh_state(c)}/dsh-tui".write("0.21.3\n")
}

proc dsh_legacy(c: xp.Case, o: Map[Str]) -> Result[Unit, Error] {
  let package = kit.home_at(c, ".local/lib/node_modules/@deepseek-ai/dsh")
  if option(o, "linked", "") != "" {
    kit.root_at(c, "linked-dsh/lib").mkdir(parents: true)?
    package.parent().mkdir(parents: true)?
    package.symlink(to: kit.root_at(c, "linked-dsh"))?
  } else {
    fp"{package}/lib".mkdir(parents: true)?
  }
  fp"{package}/lib/bin.js".write("legacy\n")?
  let launcher = kit.home_at(c, ".local/bin/dsh")
  launcher.parent().mkdir(parents: true)?
  if xp.kind_at(launcher) != "" { launcher.unlink()? }
  if option(o, "file", "") != "" {
    kit.put(launcher, SHELL, 0o755)?
  } else {
    let link = option(o, "link", "../lib/node_modules/@deepseek-ai/dsh/lib/bin.js")
    if link != "" { launcher.symlink(to: Path(link.replace("<package>", with: package.display())))? }
  }
  Ok()
}

proc dsh_change(c: xp.Case, name: Str, arg: Any) -> Result[Unit, Error] {
  let o = arg.require(Map[Str])?
  let root = dsh_root(c)
  match name {
    "dsh_ready" => dsh_open(c, o)
    "dsh_view_tui" => {
      # Simulate a checked-in pin update, never a moving npm dist-tag.
      let next = option(o, "version", "0.21.3")
      let source = kit.root_at(c, "tools/sync/sync_node.xsh")
      let before = source.read_text()?
      let after = before.replace("const DSH_TUI_VERSION = \"0.21.3\"", with: f"const DSH_TUI_VERSION = \"{next}\"")
      xp.expect(after != before, "the TUI pin did not change")?
      source.write(after)?
      kit.view(c, f"@deepseek-harness-tui/dsh-tui@{next}", next)
    }
    "dsh_installed" => dsh_installed(c, o)
    "dsh_legacy" => dsh_legacy(c, o)
    "dsh_stale" => {
      kit.put(fp"{dsh_package(c)}/cordis.patch.yml", patch_text("patch"), 0o640)
    }
    "dsh_unprotect" => sync_ownership.set_directory_mode(dsh_package(c), 0o755)
    "dsh_flag" => kit.flag(c, o.get("name")?)
    "dsh_stray_root" => root.mkdir(parents: true)
    "dsh_symlinked_root" => {
      root.parent().mkdir(parents: true)?
      root.symlink(to: c.root)?
      dsh_state(c).mkdir(parents: true)?
      fp"{dsh_state(c)}/dsh".write("0.3.0-rc.2\n")
    }
    "dsh_half_recorded" => {
      fp"{dsh_state(c)}/dsh-tui".unlink()?
      fp"{dsh_state(c)}/dsh".write("0.9.0\n")
    }
    "dsh_pnpm_missing" => kit.root_at(c, "bin/pnpm").unlink()
    "dsh_missing_record" => fp"{dsh_state(c)}/dsh".unlink()
    "dsh_unwritable" => sync_ownership.set_directory_mode(dsh_package(c), 0o500)
    "dsh_patch_directory" => fp"{dsh_package(c)}/cordis.patch.yml".mkdir(parents: true)
    "dsh_keeping" => {
      fp"{root}/bin".mkdir(parents: true)?
      fp"{root}/bin/dsh".write(SHELL)?
      dsh_state(c).mkdir(parents: true)?
      fp"{dsh_state(c)}/dsh".write("0.3.0-rc.2\n")
    }
    else => xp.fail(f"unknown change: {name}")
  }
}

proc dsh_installed_steps(o: Map[Str]) -> List[kit.Step] {
  [kit.act("dsh_ready", NONE), kit.act("dsh_installed", o)]
}

proc dsh_row(changes: List[kit.Step], detail: Str) -> Row {
  Row(changes: changes, detail: detail)
}

proc dsh_ready_row(o: Map[Str], detail: Str) -> Row {
  dsh_row([kit.act("dsh_ready", o)], detail)
}

proc dsh_flagged(name: Str, detail: Str) -> Row {
  dsh_row([kit.act("dsh_ready", NONE), kit.act("dsh_flag", opts("name", name))], detail)
}

proc dsh_after(name: Str, detail: Str, base: List[kit.Step]) -> Row {
  dsh_row(base + [kit.act(name, NONE)], detail)
}

proc dsh_refusal_rows() -> List[Row] {
  let not_found = "no npm release found"
  let no_tui = "no dsh-tui release found"
  let commands = "npm packages did not install the dsh and dsh-tui commands"
  let records = "already exists without dl install records"
  let patch_missing = "dsh-tui patch is missing or is a symlink"
  let ready = [kit.act("dsh_ready", NONE)]
  let installed = dsh_installed_steps(NONE)
  [
    dsh_ready_row(opts("dsh", ""), not_found), dsh_ready_row(opts("dsh", "not-a-version"), not_found), dsh_ready_row(opts("dsh", "1.0"), not_found),
    dsh_ready_row(opts("dsh", "v1.0.0"), not_found), dsh_ready_row(opts("tui", ""), no_tui), dsh_ready_row(opts("tui", "x.y.z"), no_tui),
    dsh_after("dsh_pnpm_missing", "pnpm is required by dsh-tui", ready),
    dsh_flagged("fail-install", "npm install failed"), dsh_flagged("no-bin", commands), dsh_flagged("no-bin-dsh", commands), dsh_flagged("no-bin-dsh-tui", commands),
    dsh_after("dsh_missing_record", records, installed),
    dsh_ready_row(opts("patch", "none"), patch_missing), dsh_after("dsh_stray_root", records, ready), dsh_after("dsh_symlinked_root", records, ready),
    dsh_after("dsh_half_recorded", records, installed),
    dsh_row(dsh_installed_steps(opts("patch", "none")), patch_missing), dsh_row(dsh_installed_steps(opts("patch_link", "yes")), patch_missing),
    dsh_after("dsh_patch_directory", patch_missing, dsh_installed_steps(opts("patch", "none"))),
    dsh_row(dsh_installed_steps(opts("patch", "duplicated")), "cannot repair the dsh-tui compatibility patch"),
    dsh_row(installed + [kit.act("dsh_legacy", NONE), kit.act("dsh_flag", opts("name", "fail-uninstall"))], "could not remove the previous global dsh installation"),
  ]
}

proc browser_release_name(found: kit.Obs, root: Str, version: Str) -> Result[Str, Error] {
  let pattern = regex.compile(f"^\\.local/share/{root}/releases/{version}-[0-9a-f]{{12}}$")?
  for name in found.tree.keys() {
    if pattern.matches(name) { return Ok(name) }
  }
  Err(xp.TestError.Failed(f"no {root} release {version} in the tree"))
}

proc pnpm_install_repeat_upgrade_and_npm_retirement(c: xp.Case) -> Result[Unit, Error] {
  let asset = pnpm_asset()?
  let pnpm = ["pnpm"]
  let steps = kit.journey(c, doer, [kit.go(pnpm), kit.go(pnpm), kit.act("pnpm_serve", opts("tag", "v10.2.0")), kit.go(pnpm)], [kit.act("pnpm_serve", NONE)])?
  let installed = steps[0]
  let current = steps[1]
  let upgraded = steps[2]
  xp.same_json("installed stderr", installed.stderr, [f"↓ Downloading pnpm 10.1.0 ({asset}) ...", "✓ Installed pnpm 10.1.0 (v10.1.0)"])?
  xp.same_json("current stderr", current.stderr, ["· pnpm is current (10.1.0)"])?
  xp.same("upgraded stderr", upgraded.stderr[upgraded.stderr.len() - 1], "✓ Installed pnpm 10.2.0 (v10.2.0)")?
  xp.same_json("launcher", kit.entry(installed, ".local/bin/pnpm")?, kit.link_of("<root>/home/.local/share/pnpm-native/bin/pnpm"))?
  xp.same("native link", kit.str_of(kit.entry(installed, ".local/share/pnpm-native/bin/pnpm")?[0])?, "link")?
  let release = browser_release_name(installed, "pnpm-native", "v10\\.1\\.0")?
  xp.same_json("release mode", kit.entry(installed, release)?, kit.dir_of(0o755))?
  xp.same_int("binary mode", kit.entry(installed, f"{release}/pnpm")?[1].require(Int)?, 0o755)?
  xp.same("state", kit.str_of(kit.entry(installed, ".local/state/dl/pnpm")?[0])?, "file")?
  let retired = kit.journey(c, doer, [kit.go(pnpm)], [kit.act("pnpm_serve", NONE), kit.act("pnpm_legacy", NONE)])?[0]
  xp.same_json("retired stderr", retired.stderr[retired.stderr.len() - 2..retired.stderr.len()], ["✓ Removed the previous npm install at <root>/home/.local/share/pnpm-npm", "✓ Installed pnpm 10.1.0 (v10.1.0)"])?
  kit.absent(retired, ".local/share/pnpm-npm")?
  let kept = kit.journey(c, doer, [kit.go(pnpm)], [kit.act("pnpm_serve", NONE), kit.act("pnpm_legacy", opts("extra", "yes"))])?[0]
  xp.has("kept warning", kept.stderr.join(separator: "\n"), "Warning: leaving <root>/home/.local/share/pnpm-npm; it holds files the npm install did not create")?
  let _ = kit.entry(kept, ".local/share/pnpm-npm/stray")?
  Ok()
}

proc legacy_layouts_reached_through_symlinks(c: xp.Case) -> Result[Unit, Error] {
  let linked = opts("linked", "yes")
  let retired = kit.journey(c, doer, [kit.go(["pnpm"])], [kit.act("pnpm_serve", NONE), kit.act("pnpm_legacy", linked)])?[0]
  xp.has("legacy pnpm", json.encode(retired.stderr)? + json.encode(retired.tree.keys() |> sort() |> collect())?, "pnpm-npm")?
  let _ = kit.journey(c, doer, [kit.go(["agent-browser"])], [kit.act("browser_serve", NONE), kit.act("browser_legacy", linked)])?
  let _ = kit.journey(c, doer, [kit.go(["dsh"], 1)], dsh_installed_steps(NONE) + [kit.act("dsh_legacy", linked)])?
  Ok()
}

proc pnpm_metadata_from_the_environment(c: xp.Case) -> Result[Unit, Error] {
  let _ = pnpm_serve(c, opts("metadata_served", "no"))?
  let asset = pnpm_asset()?
  let checksum = hash.sha256(kit.root_at(c, f"release/{asset}"))?.hex()
  let listed: Map[Any] = {name: asset, digest: f"sha256:{checksum}"}
  let assets: List[Any] = [listed]
  let text = document({tag_name: "v10.1.0", assets: assets})
  let rows: List[List[Any]] = [[text, "Installed pnpm 10.1.0", 0], ["", "invalid pnpm release metadata", 1], ["{", "invalid pnpm release metadata", 1]]
  for row in rows {
    kit.set_env(c, "USR_PNPM_RELEASE_METADATA", kit.str_of(row[0])?)?
    let status = row[2].require(Int)?
    let outcome = kit.journey(c, doer, [kit.go(["pnpm"], status)])?[0]
    xp.has("metadata outcome", (outcome.stdout + outcome.stderr).join(separator: "\n") + json.encode(outcome.report)?, kit.str_of(row[1])?)?
  }
  kit.drop_env(c, "USR_PNPM_RELEASE_METADATA")
}

proc pnpm_sends_the_github_token_to_the_metadata_api_only(c: xp.Case) -> Result[Unit, Error] {
  let asset = pnpm_asset()?
  let _ = pnpm_serve(c, NONE)?
  let download = f"https://github.com/pnpm/pnpm/releases/download/v10.1.0/{asset}"
  let urls = kit.urls_of(c)?
  let api = urls.get("https://api.github.com/repos/pnpm/pnpm/releases/tags/v10.1.0")?.require(Map[Any])?
  let file = urls.get(download)?.require(Map[Any])?
  kit.serve(c, urls.set("https://api.github.com/repos/pnpm/pnpm/releases/tags/v10.1.0", api.set("authorization", "Bearer tok-a")).set(download, file.set("authorization", "")))?
  kit.reset_home(c)?
  kit.home_at(c, ".local/bin").mkdir(parents: true)?
  kit.set_env(c, "GITHUB_TOKEN", "tok-a")?
  let installed = kit.sync_with(c, ["tools", "pnpm", "--json"])?
  xp.has("installed", installed.out + installed.err, "Installed pnpm 10.1.0")?
  kit.reset_home(c)?
  kit.home_at(c, ".local/bin").mkdir(parents: true)?
  kit.drop_env(c, "GITHUB_TOKEN")?
  let refused = kit.sync_with(c, ["tools", "pnpm", "--json"], 1)?
  xp.has("refused", refused.out + refused.err, "cannot fetch pnpm release metadata: HTTP Error 401: Unauthorized")
}

proc pnpm_refusals(c: xp.Case) -> Result[Unit, Error] {
  let asset = pnpm_asset()?
  for row in pnpm_refusal_rows(asset) {
    let outcome = kit.refusal(c, doer, ["pnpm"], row.changes, row.detail)?
    xp.same("refused state", kit.states(outcome.report)?[outcome.report.len() - 1], "failed")?
  }
  let invalid = "invalid pnpm release metadata"
  let listed: List[Any] = []
  let documents: List[List[Str]] = [["not json", invalid], [document({tag_name: "v10.1.0", assets: listed}), f"no {asset} in pnpm v10.1.0"]]
  for row in documents {
    let changes = serve(opts("metadata", row[0])) + [kit.act("pnpm_keeping", NONE)]
    let outcome = kit.refusal(c, doer, ["pnpm"], changes, f"Warning: keeping installed pnpm ({row[1]}")?
    xp.same_json("kept launcher", kit.entry(outcome, ".local/bin/pnpm")?, kit.file_of(0o644, kit.sha_text(SHELL)))?
  }
  Ok()
}

proc pnpm_codesign_failure(c: xp.Case) -> Result[Unit, Error] {
  kit.script(c, "bin/codesign", "#!/bin/sh\nexit 1\n")?
  let outcome = kit.refusal(c, doer, ["pnpm"], serve(NONE), "InstallError: command failed (1): codesign -fs - <root>/home/.local/share/.pnpm.<stage>/payload/pnpm")?
  kit.absent(outcome, ".local/state/dl/pnpm")
}

proc agent_browser_install_repeat_upgrade_and_npm_retirement(c: xp.Case) -> Result[Unit, Error] {
  let asset = browser_asset()?
  let tool = ["agent-browser"]
  let steps = kit.journey(c, doer, [kit.go(tool), kit.go(tool), kit.act("browser_serve", opts("tag", "v0.51.0")), kit.go(tool)], [kit.act("browser_serve", NONE)])?
  let installed = steps[0]
  let current = steps[1]
  let upgraded = steps[2]
  xp.same_json("installed stderr", installed.stderr, [f"↓ Downloading agent-browser v0.50.0 ({asset}) ...", "✓ Installed agent-browser v0.50.0 with verified skills"])?
  xp.same_json("current stderr", current.stderr, ["· agent-browser is current (v0.50.0, with skills)"])?
  xp.same("upgraded stderr", upgraded.stderr[upgraded.stderr.len() - 1], "✓ Installed agent-browser v0.51.0 with verified skills")?
  let release = browser_release_name(installed, "agent-browser-native", "v0\\.50\\.0")?
  xp.same_json("release mode", kit.entry(installed, release)?, kit.dir_of(0o700))?
  let reference = kit.entry(installed, f"{release}/skill-data/core/refs/a.md")?
  xp.same("reference kind", kit.str_of(reference[0])?, "file")?
  xp.same_int("reference mode", reference[1].require(Int)?, 0o644)?
  kit.absent(installed, f"{release}/bin/agent-browser.js")?
  let _ = kit.entry(installed, f"{release}/skills/extra/doc.md")?
  xp.same_json("current link", kit.entry(installed, ".local/share/agent-browser-native/current")?, kit.link_of(f"<root>/home/{release}"))?
  xp.same_json("launcher", kit.entry(installed, ".local/bin/agent-browser")?, kit.link_of("<root>/home/.local/share/agent-browser-native/current/bin/agent-browser"))?
  let prefix = "agent-browser skills get core | <root>/home/.local/share/agent-browser-native/releases/.agent-browser.<stage>/skill-data"
  xp.expect([line for line in installed.log if line.starts_with(prefix)].len() > 0, "no skills get core command was logged")?
  let retired = kit.journey(c, doer, [kit.go(tool)], [kit.act("browser_serve", NONE), kit.act("browser_legacy", NONE)])?[0]
  xp.expect("✓ Removed the previous npm install at <root>/home/.local/share/agent-browser" in retired.stderr, "the previous npm install was not removed")?
  kit.absent(retired, ".local/share/agent-browser")?
  let kept = kit.journey(c, doer, [kit.go(tool)], [kit.act("browser_serve", NONE), kit.act("browser_legacy", opts("extra", "yes"))])?[0]
  xp.has("kept warning", kept.stderr.join(separator: "\n"), "Warning: leaving <root>/home/.local/share/agent-browser; it holds files the npm install did not create")
}

proc old_native_releases_are_pruned_to_the_current_and_one_previous(c: xp.Case) -> Result[Unit, Error] {
  let rows: List[List[Any]] = [["pnpm", "pnpm_serve", "pnpm-native", ["v10.1.0", "v10.2.0", "v10.3.0"]], ["agent-browser", "browser_serve", "agent-browser-native", ["v0.50.0", "v0.51.0", "v0.52.0"]]]
  for row in rows {
    let tool = kit.str_of(row[0])?
    let root = kit.str_of(row[2])?
    let versions = row[3].require(List[Str])?
    kit.reset_home(c)?
    kit.home_at(c, ".local/bin").mkdir(parents: true)?
    let listed = regex.compile(f"^\\.local/share/{root}/releases/v[0-9.]+-[0-9a-f]{{12}}$")?
    var runs: List[kit.Obs] = []
    for version in versions {
      doer(c, kit.str_of(row[1])?, opts("tag", version))?
      runs = runs.push(kit.step(c, [tool])?)
    }
    let expected = [versions[0..1], versions[0..2], versions[1..3]]
    for index in range(3) {
      var found: List[Str] = []
      for name in runs[index].tree.keys() {
        if listed.matches(name) { found = found.push(name.split("/")[4].split("-")[0]) }
      }
      xp.same_json(f"{tool} releases {index}", found |> sort() |> collect(), expected[index])?
    }
    xp.lacks(f"{tool} ownership", kit.owned_lines(runs[2])?.join(separator: "\n"), f"{versions[0]}-")?
  }
  Ok()
}

proc agent_browser_refusals(c: xp.Case) -> Result[Unit, Error] {
  let asset = browser_asset()?
  let tool = ["agent-browser"]
  for row in browser_refusal_rows(asset) {
    let outcome = kit.refusal(c, doer, tool, row.changes, row.detail)?
    xp.same("refused state", kit.states(outcome.report)?[outcome.report.len() - 1], "failed")?
  }
  let regular = kit.journey(c, doer, [kit.go(tool)], [kit.act("browser_serve", NONE), kit.act("browser_state", NONE), kit.act("browser_launcher_file", NONE)])?[0]
  xp.same("regular launcher", kit.str_of(kit.entry(regular, ".local/bin/agent-browser")?[0])?, "link")?
  let missing = f"no {asset} in the latest release"
  let listed: List[Any] = [{name: asset, digest: "sha256:" + repeated("a", 64)}]
  let rows: List[List[Str]] = [["not json", missing], [document({tag_name: "v0.42.0", assets: listed}), "latest release v0.42.0 is older than the required v0.43.0"]]
  for row in rows {
    let changes = browser_serve_row(opts("release", row[0])) + [kit.act("browser_keeping", NONE)]
    let outcome = kit.refusal(c, doer, tool, changes, f"Warning: keeping installed agent-browser ({row[1]}")?
    xp.same("kept launcher", kit.str_of(kit.entry(outcome, ".local/bin/agent-browser")?[0])?, "file")?
  }
  Ok()
}

proc agent_browser_codesign_failure(c: xp.Case) -> Result[Unit, Error] {
  kit.script(c, "bin/codesign", "#!/bin/sh\nexit 1\n")?
  let _ = kit.refusal(c, doer, ["agent-browser"], browser_serve_row(NONE), "InstallError: command failed (1): codesign -fs - <root>/home/.local/share/agent-browser-native/releases/.agent-browser.<stage>/bin/agent-browser")?
  Ok()
}

proc release_directories_keep_the_set_group_id_bit(c: xp.Case) -> Result[Unit, Error] {
  kit.setgid_home(c)?
  let _ = kit.node_archive(c)?
  let _ = pnpm_serve(c, NONE)?
  let tree = kit.journey(c, doer, [kit.go(["nodejs", "pnpm"])], [kit.act("pnpm_serve", NONE)])?[0].tree
  var bits: Map[Any] = {}
  var released: List[Str] = []
  for name in tree.keys() {
    if (name.starts_with(".local/share/nodejs/") or name.starts_with(".local/share/pnpm-native/")) and tree.get(name)?[0] == "dir" { released = released.push(name) }
  }
  xp.expect([name for name in released if name.ends_with("/share")].len() > 0, "no release share directory was observed")?
  var missing: List[Str] = []
  for name in released {
    let mode = xp.mode_at(kit.home_at(c, name))?
    bits = bits.set(name, kit.octal_text(mode))
    if mode.bit_and(0o2000) == 0 { missing = missing.push(name) }
  }
  xp.check(c.fixture, bits)?
  xp.same_json("directories without the set-group-ID bit", missing, [])
}

proc dsh_install_repeat_and_upgrade(c: xp.Case) -> Result[Unit, Error] {
  let tool = ["dsh"]
  let steps = kit.journey(c, doer, [kit.go(tool), kit.go(tool), kit.act("dsh_view_tui", opts("version", "0.21.4")), kit.go(tool)], [kit.act("dsh_ready", NONE)])?
  let installed = steps[0]
  let current = steps[1]
  let upgraded = steps[2]
  xp.same_json("installed dsh lines", [line for line in installed.stderr if "dsh" in line], ["↓ Installing dsh (0.3.0-rc.2) and dsh-tui (0.21.3) ...", "✓ Removed dsh-tui's stale tool-ralph patch row", "✓ Installed dsh and dsh-tui under <root>/home/.local/share/dsh"])?
  xp.same("current stderr", current.stderr[current.stderr.len() - 1], "· dsh and dsh-tui are current (0.3.0-rc.2, 0.21.3)")?
  xp.same("upgraded stderr", [line for line in upgraded.stderr if "dsh" in line][0], "↓ Installing dsh (0.3.0-rc.2) and dsh-tui (0.21.4) ...")?
  let packages = "@deepseek-ai/dsh@0.3.0-rc.2 @deepseek-harness-tui/dsh-tui@0.21.3"
  xp.same_json("install log", [line for line in installed.log if line.starts_with("npm install")], [f"npm install --global --prefix <root>/home/.local/share/dsh.<stage>/payload {packages} | {kit.NODE_PATH}"])?
  xp.same("dsh record", kit.str_of(kit.entry(installed, ".local/state/dl/dsh")?[0])?, "file")?
  xp.same("dsh-tui record", kit.str_of(kit.entry(installed, ".local/state/dl/dsh-tui")?[0])?, "file")?
  let location = ".local/share/dsh/lib/node_modules/@deepseek-harness-tui/dsh-tui/cordis.patch.yml"
  xp.same("patch digest", kit.str_of(kit.entry(installed, location)?[2])?, kit.sha_text(patch_text("clean")))?
  xp.expect("D\t<root>/home/.local/share/dsh" in kit.owned_lines(installed)?, "dsh is not claimed")?
  xp.expect("F\t<root>/home/.local/state/dl/dsh-tui" in kit.owned_lines(installed)?, "the dsh-tui record is not claimed")?
  xp.same_json("current install log", [line for line in current.log if line.starts_with("npm install")], [])?
  # The previous journey changed the scratch checkout pin; restore it for the next scenario.
  let source = kit.root_at(c, "tools/sync/sync_node.xsh")
  source.write(source.read_text()?.replace("const DSH_TUI_VERSION = \"0.21.4\"", with: "const DSH_TUI_VERSION = \"0.21.3\""))?
  let repaired = kit.journey(c, doer, [kit.go(tool)], [kit.act("dsh_ready", opts("patch", "clean"))])?[0]
  xp.same("clean patch stderr", repaired.stderr[repaired.stderr.len() - 1], "✓ Installed dsh and dsh-tui under <root>/home/.local/share/dsh")
}

proc legacy_steps(o: Map[Str]) -> List[kit.Step] {
  dsh_installed_steps(NONE) + [kit.act("dsh_legacy", o)]
}

proc dsh_repairs_the_patch_and_retires_the_legacy_package(c: xp.Case) -> Result[Unit, Error] {
  let tool = ["dsh"]
  let repaired = kit.journey(c, doer, [kit.go(tool)], dsh_installed_steps(NONE) + [kit.act("dsh_stale", NONE)])?[0]
  xp.same_json("repaired stderr", repaired.stderr[repaired.stderr.len() - 2..repaired.stderr.len()], ["✓ Removed dsh-tui's stale tool-ralph patch row", "· dsh and dsh-tui are current (0.3.0-rc.2, 0.21.3)"])?
  let mended = kit.entry(repaired, ".local/share/dsh/lib/node_modules/@deepseek-harness-tui/dsh-tui/cordis.patch.yml")?
  xp.same("patch kind", kit.str_of(mended[0])?, "file")?
  xp.same_int("patch mode", mended[1].require(Int)?, 0o640)?
  xp.same_json("temporary patch files", [name for name in repaired.tree.keys() if ".cordis.patch.yml." in name], [])?
  for link in ["../lib/node_modules/@deepseek-ai/dsh/lib/bin.js", "<package>/lib/bin.js", ""] {
    let outcome = kit.journey(c, doer, [kit.go(tool, 1)], legacy_steps(opts("link", link)))?[0]
    kit.absent(outcome, ".local/lib/node_modules/@deepseek-ai/dsh")?
    xp.has("uninstall", outcome.log.join(separator: "\n"), "npm uninstall --global --prefix <root>/home/.local @deepseek-ai/dsh")?
  }
  for row in [["link", "/elsewhere", "1"], ["file", "yes", "0"]] {
    let status = if row[2] == "1" { 1 } else { 0 }
    let kept = kit.journey(c, doer, [kit.go(tool, status)], legacy_steps(opts(row[0], row[1])))?[0]
    let _ = kit.entry(kept, ".local/lib/node_modules/@deepseek-ai/dsh/lib/bin.js")?
    xp.expect("· Keeping existing dsh launcher at <root>/home/.local/bin/dsh; leaving the previous npm package installed" in kept.stderr, "the launcher was not kept")?
    xp.same_json("uninstall log", [line for line in kept.log if line.starts_with("npm uninstall")], [])?
  }
  Ok()
}

proc dsh_refusals(c: xp.Case) -> Result[Unit, Error] {
  let tool = ["dsh"]
  let cannot = "cannot repair the dsh-tui compatibility patch"
  if applet.current_euid() != 0 {
    let steps = [kit.go(tool, 1), kit.act("dsh_unprotect", NONE)]
    let outcome = kit.journey(c, doer, steps, dsh_installed_steps(NONE) + [kit.act("dsh_unwritable", NONE)])?[0]
    xp.has("unwritable", json.encode(outcome.report)? + outcome.stderr.join(separator: "\n"), cannot)?
  }
  for row in dsh_refusal_rows() {
    for flag in ["fail-install", "no-bin", "no-bin-dsh", "no-bin-dsh-tui", "fail-uninstall"] { kit.unflag(c, flag)? }
    let outcome = kit.refusal(c, doer, tool, row.changes, row.detail)?
    xp.same("refused state", kit.states(outcome.report)?[outcome.report.len() - 1], "failed")?
  }
  for version in ["", "bad"] {
    let changes = [kit.act("dsh_ready", opts("dsh", version)), kit.act("dsh_keeping", NONE)]
    let outcome = kit.refusal(c, doer, tool, changes, "Warning: keeping installed dsh (no npm release found; will retry next run)")?
    xp.same("kept launcher", kit.str_of(kit.entry(outcome, ".local/bin/dsh")?[0])?, "link")?
  }
  Ok()
}

const API_URLS = ["https://api.github.com/repos/pnpm/pnpm/releases/latest", "https://API.GITHUB.COM/x", "https://user@api.github.com/x", "http://api.github.com:8080/x",
                  "https://api.github.com:443", "https://api.github.com?x=1", "https://api.github.com/"]
const OTHER_URLS = ["https://github.com/pnpm/pnpm/releases/download/v1/asset", "https://api.github.com.evil.example/x", "https://evil.example/api.github.com",
                    "https://evil.example/?next=//api.github.com/x", "https://api.github.com@evil.example/x", "https://objects.githubusercontent.com/x",
                    "https://sub.api.github.com/x", "https://api.github.com./x", "api.github.com/x", "https://[::1]/api.github.com"]

proc fetched(c: xp.Case, label: Str, urls: List[Str], required: Map[Str], variables: Map[Str]) -> Result[List[Str], Error] {
  var served: Map[Any] = {}
  for url in urls { served = served.set(url, {authorization: required.get(url) ?? ""}) }
  fetched_from(c, label, "test_fetch_driver", urls, served, variables)
}

# Run a driver over `argv` against an offline fixture map and return its output lines.
proc fetched_from(c: xp.Case, label: Str, driver: Str, argv: List[Str], served: Map[Any], variables: Map[Str]) -> Result[List[Str], Error] {
  let directory = fp"{c.scratch}/fetch-{label}"
  directory.mkdir(parents: true)?
  kit.private_cache()?
  json.write(fp"{directory}/offline-urls.json", served)?
  let ran = xp.run_script(fp"{xp.source()?}/{driver}.xsh", argv, xp.environment(directory, variables)?, directory, limit: 60s)?
  xp.same_int("fetch status", ran.code, 0)?
  Ok(lines_of_output(ran.out))
}

proc lines_of_output(text: Str) -> List[Str] {
  [line for line in text.split("\n") if line != ""]
}

proc the_token_is_sent_only_where_python_sends_it(c: xp.Case) -> Result[Unit, Error] {
  let urls = API_URLS + OTHER_URLS
  let environments: List[Map[Str]] = [opts("GITHUB_TOKEN", "tok-a"), opts("GH_TOKEN", "tok-b"), opts("GITHUB_TOKEN", "tok-a").set("GH_TOKEN", "tok-b"), NONE]
  var index = 0
  for variables in environments {
    var required: Map[Str] = {}
    let token = if (variables.get("GITHUB_TOKEN") ?? "") != "" { variables.get("GITHUB_TOKEN")? } else { variables.get("GH_TOKEN") ?? "" }
    if token != "" { for url in API_URLS { required = required.set(url, f"Bearer {token}") } }
    let found = fetched(c, f"token-{index}", urls, required, variables)?
    xp.same_json(f"fetched {index}", found, ["ok 200" for _ in urls])?
    index += 1
  }
  Ok()
}

proc required_header(c: xp.Case, label: Str, url: Str, authorization: Str, variables: Map[Str]) -> Result[Str, Error] {
  let found = fetched(c, label, [url], opts(url, authorization), variables)?
  Ok(found[0])
}

proc the_header_is_present_on_api_github_com_and_absent_elsewhere(c: xp.Case) -> Result[Unit, Error] {
  let api = "https://api.github.com/repos/pnpm/pnpm/releases/latest"
  let elsewhere = "https://github.com/pnpm/pnpm/releases/download/v1/asset"
  let a = opts("GITHUB_TOKEN", "tok-a")
  let b = opts("GH_TOKEN", "tok-b")
  let both = a.set("GH_TOKEN", "tok-b")
  let empty = opts("GITHUB_TOKEN", "")
  let rows: List[List[Any]] = [
    [api, "Bearer tok-a", a, "ok 200"], [api, "Bearer tok-b", b, "ok 200"], [api, "Bearer tok-a", both, "ok 200"], [api, "Bearer tok-b", both, "err HTTP status 401"],
    [api, "Bearer tok-a", NONE, "err HTTP status 401"], [api, "", a, "err HTTP status 401"], [api, "", empty, "ok 200"],
    [elsewhere, "", a, "ok 200"], [elsewhere, "Bearer tok-a", a, "err HTTP status 401"],
    ["https://api.github.com.evil.example/x", "", a, "ok 200"], ["https://api.github.com@evil.example/x", "", a, "ok 200"],
  ]
  var index = 0
  for row in rows {
    let got = required_header(c, f"header-{index}", kit.str_of(row[0])?, kit.str_of(row[1])?, row[2].require(Map[Str])?)?
    xp.same(f"header {index}", got, kit.str_of(row[3])?)?
    index += 1
  }
  Ok()
}

const FORGE = "https://forge.example"
const FORGE_ENV: Map[Str] = {GH_HOST: "forge.example", GH_ENTERPRISE_TOKEN: "forge-tok", GITHUB_TOKEN: "gh-tok"}
const FEED_AT = "joshuarli/kache/releases.atom"

# One fixture entry that must receive `authorization` and answers with `body` (none when empty).
proc entry(c: xp.Case, label: Str, authorization: Str, body: Str) -> Result[Map[Any], Error] {
  if body == "" { return Ok({authorization: authorization}) }
  let file = fp"{c.scratch}/body-{label}"
  file.write(body)?
  Ok({authorization: authorization, path: file.display()})
}

proc atom(entries: List[List[Str]]) -> Str {
  var text = "<?xml version=\"1.0\"?><feed>"
  for item in entries { text += f"<entry><updated>{item[1]}</updated><link rel=\"alternate\" href=\"https://x.example/releases/tag/{item[0]}\"/></entry>" }
  text + "</feed>"
}

proc one_line(c: xp.Case, label: Str, driver_args: List[Str], served: Map[Any], variables: Map[Str]) -> Result[Str, Error] {
  let found = fetched_from(c, label, "test_forge_driver", driver_args, served, variables)?
  xp.same_int(f"{label} lines", found.len(), 1)?
  Ok(found[0])
}

proc owned_repositories_use_the_forge_and_third_parties_stay_on_github(c: xp.Case) -> Result[Unit, Error] {
  let owned = ["https://github.com/joshuarli/kache/releases.atom", "https://github.com/laputa-systems/fx/releases/download/v1/fx.tar.xz",
               "https://api.github.com/repos/laputa-systems/fx/releases/tags/v1"]
  let forge_urls = [f"{FORGE}/joshuarli/kache/releases.atom", f"{FORGE}/laputa-systems/fx/releases/download/v1/fx.tar.xz",
                    f"{FORGE}/api/v3/repos/laputa-systems/fx/releases/tags/v1"]
  let third = ["https://github.com/pnpm/pnpm/releases.atom", "https://api.github.com/repos/pnpm/pnpm/releases/tags/v1",
               "https://github.com/joshuarlix/x/releases.atom", "https://github.com/laputa-systems-evil/x/releases.atom"]
  let third_required = ["", "Bearer gh-tok", "", ""]
  var served: Map[Any] = {}
  for url in forge_urls { served = served.set(url, {authorization: "Bearer forge-tok"}) }
  var index = 0
  for url in third {
    served = served.set(url, {authorization: third_required[index]})
    index += 1
  }
  # The forge is configured: owned URLs move there with the forge token alone; every other repository stays on GitHub with the GitHub token alone.
  let both = owned + third
  let found = fetched_from(c, "forge-routes", "test_fetch_driver", both, served, FORGE_ENV)?
  xp.same_json("forge routes", found, ["ok 200" for _ in both])?
  # GH_HOST naming github.com or no GH_HOST at all leaves every URL where the callers wrote it, and the forge token goes nowhere.
  var github: Map[Any] = {}
  let github_required = ["", "", "Bearer gh-tok"]
  index = 0
  for url in owned {
    github = github.set(url, {authorization: github_required[index]})
    index += 1
  }
  index = 0
  for url in third {
    github = github.set(url, {authorization: third_required[index]})
    index += 1
  }
  let unset: Map[Str] = {GH_ENTERPRISE_TOKEN: "forge-tok", GITHUB_TOKEN: "gh-tok"}
  var variant = 0
  for variables in [unset, unset.set("GH_HOST", "github.com"), unset.set("GH_HOST", "GitHub.com")] {
    variant += 1
    let kept = fetched_from(c, f"github-routes-{variant}", "test_fetch_driver", both, github, variables)?
    xp.same_json("github routes", kept, ["ok 200" for _ in both])?
  }
  Ok()
}

proc a_forge_refuses_a_missing_or_wrong_credential_with_a_clear_error(c: xp.Case) -> Result[Unit, Error] {
  let feed = f"{FORGE}/{FEED_AT}"
  let served: Map[Any] = {[feed]: entry(c, "feed", "Bearer forge-tok", atom([["v1.0.0", "2026-01-01T00:00:00Z"]]))?}
  let url = f"https://github.com/{FEED_AT}"
  let host: Map[Str] = {GH_HOST: "forge.example"}
  let missing = one_line(c, "no-token", ["feed", url], served, host.set("GITHUB_TOKEN", "gh-tok").set("GH_TOKEN", "gh-tok"))?
  xp.same("no credential", missing, f"err {FORGE} answered HTTP status 401 and no forge credential is set; set GH_ENTERPRISE_TOKEN")?
  # A GitHub token is never a forge credential: with only GITHUB_TOKEN and GH_TOKEN set, the forge receives no Authorization header.
  let anonymous = one_line(c, "github-token-only", ["fetch", url], {[feed]: entry(c, "anon", "", "feed body")?}, host.set("GITHUB_TOKEN", "gh-tok").set("GH_TOKEN", "gh-tok"))?
  xp.same("github token stays home", anonymous, "ok feed body")?
  let wrong = one_line(c, "wrong-token", ["feed", url], served, host.set("GH_ENTERPRISE_TOKEN", "other"))?
  xp.has("wrong credential", wrong, "answered HTTP status 401: it refused the credential in GH_ENTERPRISE_TOKEN")?
  let fallback = one_line(c, "fallback-token", ["feed", url], served, host.set("GITHUB_ENTERPRISE_TOKEN", "forge-tok"))?
  xp.same("fallback credential", fallback, "ok v1.0.0")?
  let download = one_line(c, "no-token-download", ["fetch", f"https://github.com/laputa-systems/fx/releases/download/v1/fx"], {[f"{FORGE}/laputa-systems/fx/releases/download/v1/fx"]: {authorization: "Bearer forge-tok"}}, host)?
  xp.has("download", download, "no forge credential is set")?
  # A GitHub 401 stays the bare status, and a GH_HOST that names no host fails an owned request alone.
  let github = one_line(c, "github-401", ["fetch", "https://api.github.com/repos/pnpm/pnpm/releases/latest"], {"https://api.github.com/repos/pnpm/pnpm/releases/latest": {authorization: "Bearer gh-tok"}}, host.set("GITHUB_TOKEN", "other"))?
  xp.same("github 401", github, "err HTTP status 401")?
  let broken: Map[Str] = {GH_HOST: "forge.example/x"}
  let refused = one_line(c, "bad-host", ["fetch", url], {}, broken)?
  xp.has("bad host", refused, "GH_HOST forge.example/x is not a host name or host:port")?
  let third = one_line(c, "bad-host-third", ["fetch", "https://github.com/pnpm/pnpm/releases.atom"], {"https://github.com/pnpm/pnpm/releases.atom": {authorization: ""}}, broken)?
  xp.same("bad host, third party", third, "ok ")?
  Ok()
}

proc the_forge_token_does_not_follow_a_redirect_to_another_origin(c: xp.Case) -> Result[Unit, Error] {
  let download = f"{FORGE}/laputa-systems/fx/releases/download/v1/fx"
  let blob = "https://objects.example/blob/1"
  let github_blob = "https://api.github.com/blob/2"
  let same = f"{FORGE}/blob/3"
  let sink: Map[Any] = entry(c, "blob", "", "bytes")?
  # The forge answers with a redirect: another host and GitHub's API host get no credential, the forge itself does.
  var hop = 0
  for target in [blob, github_blob] {
    hop += 1
    let served: Map[Any] = {[download]: {location: target}, [target]: sink}
    let found = one_line(c, f"redirect-{hop}", ["fetch", "https://github.com/laputa-systems/fx/releases/download/v1/fx"], served, FORGE_ENV)?
    xp.same(f"redirect to {target}", found, "ok bytes")?
  }
  let kept: Map[Any] = {[download]: {location: same}, [same]: entry(c, "kept", "Bearer forge-tok", "bytes")?}
  let found = one_line(c, "redirect-same", ["fetch", "https://github.com/laputa-systems/fx/releases/download/v1/fx"], kept, FORGE_ENV)?
  xp.same("same-origin redirect", found, "ok bytes")?
  # A GitHub API answer that redirects to the forge carries no credential to it.
  let api = "https://api.github.com/repos/pnpm/pnpm/releases/tags/v1"
  let reverse: Map[Any] = {[api]: {location: f"{FORGE}/leak"}, [f"{FORGE}/leak"]: sink}
  let back = one_line(c, "redirect-back", ["fetch", api], reverse, FORGE_ENV)?
  xp.same("redirect to the forge", back, "ok bytes")?
  # A leaked credential is caught: the sink requires none, so one that arrives answers 401 and fails the test above.
  let leaking: Map[Any] = {[download]: {location: blob}, [blob]: {authorization: "Bearer forge-tok", path: sink.get("path")?.require(Str)?}}
  let caught = one_line(c, "redirect-sentinel", ["fetch", "https://github.com/laputa-systems/fx/releases/download/v1/fx"], leaking, FORGE_ENV)?
  xp.has("sentinel", caught, "err HTTP status 401")?
  Ok()
}

proc the_forge_feed_selects_the_highest_stable_release(c: xp.Case) -> Result[Unit, Error] {
  let feed = atom([["v2.0.0-rc.1", "2026-03-01T00:00:00Z"], ["v1.9.1", "2026-02-01T00:00:00Z"], ["v1.10.0", "2026-01-15T00:00:00Z"], ["v1.9.0", "2026-01-01T00:00:00Z"]])
  let served: Map[Any] = {[f"{FORGE}/{FEED_AT}"]: entry(c, "stable", "Bearer forge-tok", feed)?}
  let url = f"https://github.com/{FEED_AT}"
  xp.same("tags newest first", one_line(c, "tags", ["feed", url], served, FORGE_ENV)?, "ok v2.0.0-rc.1 v1.9.1 v1.10.0 v1.9.0")?
  xp.same("highest stable", one_line(c, "highest", ["newest", url], served, FORGE_ENV)?, "ok v1.10.0")?
  Ok()
}

proc a_forge_download_is_checked_against_the_pinned_digest_as_strictly_as_github(c: xp.Case) -> Result[Unit, Error] {
  let asset = fp"{c.scratch}/asset"
  asset.write("pinned bytes")?
  let digest = hash.sha256(asset)?.hex()
  let wrong = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  let url = "https://github.com/laputa-systems/fx/releases/download/v1/fx.tar.xz"
  let served: Map[Any] = {[f"{FORGE}/laputa-systems/fx/releases/download/v1/fx.tar.xz"]: {authorization: "Bearer forge-tok", path: asset.display()}}
  let good = one_line(c, "pinned-good", ["pinned", url, f"{c.scratch}/good", digest], served, FORGE_ENV)?
  xp.same("pinned good", good, "ok")?
  xp.same("pinned bytes", fp"{c.scratch}/good".read_text()?, "pinned bytes")?
  let bad = one_line(c, "pinned-bad", ["pinned", url, f"{c.scratch}/bad", wrong], served, FORGE_ENV)?
  xp.has("pinned bad", bad, f"err download failed: asset: no URL served the pinned bytes: asset: {url} served sha256 {digest}, pinned {wrong}")?
  let refused = one_line(c, "pinned-401", ["pinned", url, f"{c.scratch}/none", digest], served, FORGE_ENV.set("GH_ENTERPRISE_TOKEN", ""))?
  xp.has("pinned 401", refused, "no forge credential is set")
}

proc download_https_routes_owned_urls_and_keeps_github_credential_free(c: xp.Case) -> Result[Unit, Error] {
  let asset = fp"{c.scratch}/https-body"
  asset.write("https bytes")?
  let url = "https://github.com/laputa-systems/buildlib/releases/download/release-1/buildlib-xsh.zip"
  let forge_url = f"{FORGE}/laputa-systems/buildlib/releases/download/release-1/buildlib-xsh.zip"
  let forge_served: Map[Any] = {[forge_url]: {authorization: "Bearer forge-tok", path: asset.display()}}
  let found = one_line(c, "https-forge", ["https", url, f"{c.scratch}/forge-dest"], forge_served, FORGE_ENV)?
  xp.same("forge download_https", found, "ok https bytes")?
  # A redirect to another origin drops the forge token.
  let sink = fp"{c.scratch}/https-sink"
  sink.write("redirected bytes")?
  let redirected: Map[Any] = {[forge_url]: {location: "https://objects.example/blob"}, ["https://objects.example/blob"]: {authorization: "", path: sink.display()}}
  let moved = one_line(c, "https-redirect", ["https", url, f"{c.scratch}/redirect-dest"], redirected, FORGE_ENV)?
  xp.same("redirected download_https", moved, "ok redirected bytes")?
  # With no forge configured, the same owned URL stays on GitHub and sends no credentials.
  let github_served: Map[Any] = {[url]: {authorization: "", path: asset.display()}}
  let plain: Map[Str] = {GH_ENTERPRISE_TOKEN: "forge-tok", GITHUB_TOKEN: "gh-tok"}
  let kept = one_line(c, "https-github", ["https", url, f"{c.scratch}/github-dest"], github_served, plain)?
  xp.same("github download_https", kept, "ok https bytes")?
  # A third-party URL stays on GitHub even when the forge is configured.
  let third_url = "https://github.com/astral-sh/uv/releases/download/1/uv.tar.gz"
  let third_served: Map[Any] = {[third_url]: {authorization: "", path: asset.display()}}
  let third = one_line(c, "https-third", ["https", third_url, f"{c.scratch}/third-dest"], third_served, FORGE_ENV)?
  xp.same("third-party download_https", third, "ok https bytes")?
  let none = one_line(c, "https-401", ["https", url, f"{c.scratch}/none-dest"], forge_served, FORGE_ENV.set("GH_ENTERPRISE_TOKEN", ""))?
  xp.has("download_https 401", none, "no forge credential is set")
}

proc cases() -> Result[List[Str], Error] {
  let hosted = kit.on_linux()?
  var found: List[Str] = []
  found = found.push("XshNodeToolsTests.test_nodejs_install_repeat_heal_and_upgrade_match_python")
  found = found.push("XshNodeToolsTests.test_stale_node_releases_are_removed_when_the_selected_release_is_installed_or_current")
  found = found.push("XshNodeToolsTests.test_a_corrupted_fixture_fails_the_replay")
  found = found.push("XshNodeToolsTests.test_nodejs_heals_replaces_and_reuses_managed_layouts_like_python")
  found = found.push("XshNodeToolsTests.test_nodejs_refusals_match_python")
  found = found.push("XshNodeToolsTests.test_npm_tools_install_repeat_and_upgrade_match_python")
  found = found.push("XshNodeToolsTests.test_npm_tools_refuse_or_keep_like_python")
  if hosted { found = found.push("XshNodeToolsTests.test_release_directories_keep_the_set_group_id_bit_their_home_passes_down_like_python") }
  found = found.push("XshNodeToolsTests.test_pnpm_install_repeat_upgrade_and_npm_retirement_match_python")
  found = found.push("XshNodeToolsTests.test_legacy_layouts_reached_through_symlinks_match_python")
  found = found.push("XshNodeToolsTests.test_pnpm_metadata_from_the_environment_matches_python")
  found = found.push("XshNodeToolsTests.test_pnpm_sends_the_github_token_to_the_metadata_api_only")
  found = found.push("XshNodeToolsTests.test_pnpm_refusals_match_python")
  if !hosted { found = found.push("XshNodeToolsTests.test_pnpm_codesign_failure_matches_python") }
  found = found.push("XshNodeToolsTests.test_agent_browser_install_repeat_upgrade_and_npm_retirement_match_python")
  found = found.push("XshNodeToolsTests.test_old_native_releases_are_pruned_to_the_current_and_one_previous")
  found = found.push("XshNodeToolsTests.test_agent_browser_refusals_match_python")
  if !hosted { found = found.push("XshNodeToolsTests.test_agent_browser_codesign_failure_matches_python") }
  found = found.push("XshNodeToolsTests.test_dsh_install_repeat_and_upgrade_match_python")
  found = found.push("XshNodeToolsTests.test_dsh_repairs_the_patch_and_retires_the_legacy_package_like_python")
  found = found.push("XshNodeToolsTests.test_dsh_refusals_match_python")
  found = found.push("XshFetchAuthorizationTests.test_the_token_is_sent_only_where_python_sends_it")
  found = found.push("XshFetchAuthorizationTests.test_the_header_is_present_on_api_github_com_and_absent_elsewhere")
  found = found.push("XshFetchAuthorizationTests.test_owned_repositories_use_the_forge_and_third_parties_stay_on_github")
  found = found.push("XshFetchAuthorizationTests.test_a_forge_refuses_a_missing_or_wrong_credential_with_a_clear_error")
  found = found.push("XshFetchAuthorizationTests.test_the_forge_token_does_not_follow_a_redirect_to_another_origin")
  found = found.push("XshFetchAuthorizationTests.test_the_forge_feed_selects_the_highest_stable_release")
  found = found.push("XshFetchAuthorizationTests.test_a_forge_download_is_checked_against_the_pinned_digest_as_strictly_as_github")
  found = found.push("XshFetchAuthorizationTests.test_download_https_routes_owned_urls_and_keeps_github_credential_free")
  found = found.push("XshFetchAuthorizationTests.test_lookup_and_connect_failures_retry_then_fail")
  found = found.push("XshFetchAuthorizationTests.test_a_silent_server_times_out_and_is_retried")
  found = found.push("XshFetchAuthorizationTests.test_a_server_failure_is_retried_and_a_missing_file_is_not")
  Ok(found)
}

proc lookup_and_connect_failures_retry_then_fail(c: xp.Case) -> Result[Unit, Error] {
  for url in ["http://nonexistent.invalid/", "http://127.0.0.1:9/"] {
    let started = time.now()
    match sync_fetch.get(url, 1024) {
      Ok(_) => xp.fail(f"{url}: unexpected success")?
      Err(failure) => xp.expect(sync_fetch.retryable(failure), f"{url}: failure is not a lookup or connect failure")?
    }
    xp.expect(time.now() - started >= 2000, f"{url}: fetch did not retry a lookup or connect failure")?
  }
  match sync_fetch.download_https("https://192.0.2.1/", 1024, fp"{c.root}/unroutable", 60s, 30s, connect: 1s) {
    Ok(_) => xp.fail("unroutable address: unexpected success")?
    Err(failure) => xp.expect(sync_fetch.retryable(failure), "unroutable address: the connection used the whole request timeout")?
  }
  Ok()
}

proc a_silent_server_times_out_and_is_retried(c: xp.Case) -> Result[Unit, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  defer { let _ = listener.close() }
  let address = f"127.0.0.1:{listener.port}"
  match sync_fetch.get(f"http://{address}/", 1024, timeout: 2s) {
    Ok(_) => xp.fail("silent server: unexpected success")?
    Err(failure) => xp.expect(failure is NetError.Timeout, f"silent server: {failure.message}")?
  }
  for scheme in ["http", "https"] {
    match sync_fetch.download(f"{scheme}://{address}/", 1024, fp"{c.root}/silent-{scheme}", idle: 1s) {
      Ok(_) => xp.fail(f"silent {scheme} download: unexpected success")?
      Err(failure) => xp.expect(failure is NetError.Timeout, f"silent {scheme} download: {failure.message}")?
    }
  }
  for attempt in range(9) {
    xp.expect(listener.accept(timeout: 1s) is Ok(_), f"silent server: connection {attempt + 1} of 9 never arrived")?
  }
  Ok()
}

# What sync_fetch.get prints for a server that answers each connection with the next of these status lines, and fails if it asks more or fewer times.
proc answered(c: xp.Case, label: Str, statuses: List[Str]) -> Result[Str, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  defer { let _ = listener.close() }
  let directory = fp"{c.scratch}/answered-{label}"
  directory.mkdir(parents: true)?
  let printed = fp"{directory}/out"
  let driver = fp"{xp.source()?}/test_fetch_driver.xsh"
  let variables = xp.environment(directory)?.set("XSH_MODULE_PATH", xp.module_path()?).set("SYNC_XSH_OFFLINE_URLS", "")
  let words = ["/usr/bin/env", "-i"] + xp.assignments_for(variables) + [xp.runtime()?.exe, driver.display(), "--", f"http://127.0.0.1:{listener.port}/"]
  let child = spawn process.command_argv("/usr/bin/env", words, cwd: directory, stdin: p"/dev/null", stdout: printed, stderr: fp"{directory}/err")?
  for status in statuses {
    let connection = listener.accept(timeout: 20s)?
    let _ = connection.recv(65536, timeout: 10s)?
    connection.send(bytes.from_text(f"HTTP/1.1 {status}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n"), timeout: 10s)?
    connection.close()?
  }
  xp.expect(process.wait_timeout([child], 20s)? != null, f"{label}: the fetch did not end after {statuses.len()} answers")?
  xp.expect(!(listener.accept(timeout: 100ms) is Ok(_)), f"{label}: the fetch asked again")?
  Ok(printed.read_text()?.trim())
}

proc a_server_failure_is_retried_and_a_missing_file_is_not(c: xp.Case) -> Result[Unit, Error] {
  xp.same("recovers", answered(c, "recovers", ["503 Service Unavailable", "502 Bad Gateway", "200 OK"])?, "ok 200")?
  xp.has("gives up", answered(c, "gives-up", ["500 Internal Server Error", "504 Gateway Timeout", "503 Service Unavailable"])?, "503")?
  xp.has("missing", answered(c, "missing", ["404 Not Found"])?, "404")
}

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  if !c.name.starts_with("XshFetchAuthorizationTests.") { kit.node_setup(c)? }
  match c.name {
    "XshNodeToolsTests.test_nodejs_install_repeat_heal_and_upgrade_match_python" => nodejs_install_repeat_heal_and_upgrade(c)
    "XshNodeToolsTests.test_stale_node_releases_are_removed_when_the_selected_release_is_installed_or_current" => stale_node_releases_are_removed(c)
    "XshNodeToolsTests.test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    "XshNodeToolsTests.test_nodejs_heals_replaces_and_reuses_managed_layouts_like_python" => nodejs_heals_replaces_and_reuses_managed_layouts(c)
    "XshNodeToolsTests.test_nodejs_refusals_match_python" => nodejs_refusals(c)
    "XshNodeToolsTests.test_npm_tools_install_repeat_and_upgrade_match_python" => npm_tools_install_repeat_and_upgrade(c)
    "XshNodeToolsTests.test_npm_tools_refuse_or_keep_like_python" => npm_tools_refuse_or_keep(c)
    "XshNodeToolsTests.test_release_directories_keep_the_set_group_id_bit_their_home_passes_down_like_python" => release_directories_keep_the_set_group_id_bit(c)
    "XshNodeToolsTests.test_pnpm_install_repeat_upgrade_and_npm_retirement_match_python" => pnpm_install_repeat_upgrade_and_npm_retirement(c)
    "XshNodeToolsTests.test_legacy_layouts_reached_through_symlinks_match_python" => legacy_layouts_reached_through_symlinks(c)
    "XshNodeToolsTests.test_pnpm_metadata_from_the_environment_matches_python" => pnpm_metadata_from_the_environment(c)
    "XshNodeToolsTests.test_pnpm_sends_the_github_token_to_the_metadata_api_only" => pnpm_sends_the_github_token_to_the_metadata_api_only(c)
    "XshNodeToolsTests.test_pnpm_refusals_match_python" => pnpm_refusals(c)
    "XshNodeToolsTests.test_pnpm_codesign_failure_matches_python" => pnpm_codesign_failure(c)
    "XshNodeToolsTests.test_agent_browser_install_repeat_upgrade_and_npm_retirement_match_python" => agent_browser_install_repeat_upgrade_and_npm_retirement(c)
    "XshNodeToolsTests.test_old_native_releases_are_pruned_to_the_current_and_one_previous" => old_native_releases_are_pruned_to_the_current_and_one_previous(c)
    "XshNodeToolsTests.test_agent_browser_refusals_match_python" => agent_browser_refusals(c)
    "XshNodeToolsTests.test_agent_browser_codesign_failure_matches_python" => agent_browser_codesign_failure(c)
    "XshNodeToolsTests.test_dsh_install_repeat_and_upgrade_match_python" => dsh_install_repeat_and_upgrade(c)
    "XshNodeToolsTests.test_dsh_repairs_the_patch_and_retires_the_legacy_package_like_python" => dsh_repairs_the_patch_and_retires_the_legacy_package(c)
    "XshNodeToolsTests.test_dsh_refusals_match_python" => dsh_refusals(c)
    "XshFetchAuthorizationTests.test_the_token_is_sent_only_where_python_sends_it" => the_token_is_sent_only_where_python_sends_it(c)
    "XshFetchAuthorizationTests.test_the_header_is_present_on_api_github_com_and_absent_elsewhere" => the_header_is_present_on_api_github_com_and_absent_elsewhere(c)
    "XshFetchAuthorizationTests.test_owned_repositories_use_the_forge_and_third_parties_stay_on_github" => owned_repositories_use_the_forge_and_third_parties_stay_on_github(c)
    "XshFetchAuthorizationTests.test_a_forge_refuses_a_missing_or_wrong_credential_with_a_clear_error" => a_forge_refuses_a_missing_or_wrong_credential_with_a_clear_error(c)
    "XshFetchAuthorizationTests.test_the_forge_token_does_not_follow_a_redirect_to_another_origin" => the_forge_token_does_not_follow_a_redirect_to_another_origin(c)
    "XshFetchAuthorizationTests.test_the_forge_feed_selects_the_highest_stable_release" => the_forge_feed_selects_the_highest_stable_release(c)
    "XshFetchAuthorizationTests.test_a_forge_download_is_checked_against_the_pinned_digest_as_strictly_as_github" => a_forge_download_is_checked_against_the_pinned_digest_as_strictly_as_github(c)
    "XshFetchAuthorizationTests.test_download_https_routes_owned_urls_and_keeps_github_credential_free" => download_https_routes_owned_urls_and_keeps_github_credential_free(c)
    "XshFetchAuthorizationTests.test_lookup_and_connect_failures_retry_then_fail" => lookup_and_connect_failures_retry_then_fail(c)
    "XshFetchAuthorizationTests.test_a_silent_server_times_out_and_is_retried" => a_silent_server_times_out_and_is_retried(c)
    "XshFetchAuthorizationTests.test_a_server_failure_is_retried_and_a_missing_file_is_not" => a_server_failure_is_retried_and_a_missing_file_is_not(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

const REPLAY_CASES = ["XshNodeToolsTests.test_a_corrupted_fixture_fails_the_replay"]

exit xp.suite(MODULE, [name for name in cases()? if name not in REPLAY_CASES], REPLAY_CASES, dispatch, args)
