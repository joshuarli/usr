##! The XSH zig, node-build and uv release-bundle installers on disposable homes, over served releases, offline, replayed against fixtures recorded from Python sync.

use sync_json_text
use sync_ownership
use xsh_prepared as xp
use xsh_tools_kit as kit

const MODULE = "test_xsh_tools_bundles"
const CLASS = "XshToolsBundlesTests"
const TAG = "release-cccccccccccccccccccccccccccccccccccccccc"
const OTHER_TAG = "release-dddddddddddddddddddddddddddddddddddddddd"
const NEWEST = "release-1111111111111111111111111111111111111111"
const LAST = "release-2222222222222222222222222222222222222222"
const OWNED = ".local/state/sync/dl-owned"
const SKIPPED = ".local/share/buildlib/cache"
const WATCHED = [".local/bin", ".local/share/zig", ".local/share/node-build", ".local/state/dl"]
const HELP_LINE = "Maintained by Joshua Li: https://github.com/laputa-systems/zig-build"
const ZIG = "#!/bin/sh\ncase \"$1\" in\nversion) echo 0.17.1 ;;\n--help) echo \"usage: zig\"; echo \"Maintained by Joshua Li: https://github.com/laputa-systems/zig-build\" ;;\nrun) [ -f \"$2\" ] && printf zig-smoke-ok ;;\n*) exit 2 ;;\nesac\n"
const NODE = "#!/bin/sh\necho v20.0.0\n"
const UV = "#!/bin/sh\necho uv 0.9.0\n"
const NODE_FEED = "https://github.com/laputa-systems/node-build/releases.atom"
const UV_FEED = "https://github.com/astral-sh/uv/releases.atom"
const NONE: Map[Str] = {}

type Seen = {report: List[Any], stdout: List[Str], stderr: List[Str], tree: Map[Str], owned: List[Any]}
type Rel = {tag: Str, name: Str, base: Str, archive: Bytes, sha256: Str, size: Int, manifest_name: Str}
type ZigShape = {script: Str = ZIG, identity: Bytes? = null, lib: Bool = true, bin_mode: Int = 0o755, top: Str? = null, extra: List[kit.Member] = []}
type Served = {tag: Str = TAG, manifest: Str? = null, listed: Str? = null, served: Bytes? = null}
type Row = {label: Str, members: List[kit.Member], reason: Str?}

proc bytes_of(text: Str) -> Bytes {
  bytes.from_text(text)
}

proc digest(data: Bytes) -> Str {
  data.sha256().hex()
}

proc triple() -> Result[Str, Error] {
  kit.triple()
}

proc mask(text: Str, root: Str) -> Result[Str, Error] {
  let stage = regex.compile("\\.(?:node-build|zig|uvx?)\\.[A-Za-z0-9_]+|\\.tmp[A-Za-z0-9_]+")?
  let transport = regex.compile("HTTP Error [0-9]+: fixture status|HTTP status [0-9]+")?
  let kept = text.replace(root, with: "\u{1}root")
  Ok(transport.replace(stage.replace(kept, with: "<stage>"), with: "HTTP <status>").replace("\u{1}root", with: root))
}

proc masked(rows: List[Str], root: Str) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for row in rows { found = found.push(mask(row, root)?) }
  Ok(found)
}

proc home(c: xp.Case, relative: Str) -> Path {
  kit.home_at(c, relative)
}

proc listing(c: xp.Case) -> Result[Map[Str], Error] {
  xp.tree(home(c, ""), c.root, [SKIPPED])
}

proc watched(name: Str) -> Bool {
  [each for each in WATCHED if name == each or name.starts_with(each + "/")].len() > 0
}

proc ownership(c: xp.Case, found: Map[Str]) -> Result[List[Any], Error] {
  let owned = home(c, OWNED)
  var lines: Any = null
  if xp.has_file(owned) { lines = masked(kit.lines_of(owned.read_text()?), c.root.display())? |> sort() |> collect() }
  var proof: Any = null
  if OWNED + ".verified.json" in found { proof = found.get(OWNED + ".verified.json")? }
  Ok([lines, proof])
}

proc run_tool(c: xp.Case, tool: Str, status: Int = 0) -> Result[Seen, Error] {
  let ran = kit.sync_with(c, ["tools", tool, "--json"], status)?
  let rows = kit.lines_of(ran.out)
  let found = listing(c)?
  let noise = regex.compile("^(sh: |xattr: |.*replacing existing signature)")?
  var tree: Map[Str] = {}
  for name in found.keys() {
    if watched(name) { tree = tree.set(mask(name, c.root.display())?, found.get(name)?) }
  }
  let report = json.decode(mask(rows[rows.len() - 1], c.root.display())?)?.require(Map[Any])?.get("tasks")?.require(List[Any])?
  Ok(Seen(report: report, stdout: masked(rows[0..rows.len() - 1], c.root.display())?, stderr: masked([each for each in kit.lines_of(ran.err) if !noise.matches(each)], c.root.display())?,
          tree: tree, owned: ownership(c, found)?))
}

proc as_map(s: Seen) -> Map[Any] {
  let found: Map[Any] = {owned: s.owned, report: s.report, stderr: s.stderr, stdout: s.stdout, tree: s.tree}
  found
}

proc maps(rows: List[Seen]) -> List[Any] {
  var found: List[Any] = []
  for each in rows { found = found.push(as_map(each)) }
  found
}

proc detail(s: Seen) -> Result[Str, Error] {
  Ok(s.report[0].require(Map[Any])?.get("detail")?.require(Str)?)
}

proc state_of(s: Seen) -> Result[Str, Error] {
  Ok(s.report[0].require(Map[Any])?.get("state")?.require(Str)?)
}

proc states_of(rows: List[Seen]) -> Result[List[Str], Error] {
  var found: List[Str] = []
  for each in rows { found = found.push(state_of(each)?) }
  Ok(found)
}

proc fresh_home(c: xp.Case) -> Result[Unit, Error] {
  kit.reset_home(c)
}

proc single(c: xp.Case, tool: Str, status: Int) -> Result[Seen, Error] {
  fresh_home(c)?
  let seen = run_tool(c, tool, status)?
  xp.check(c.fixture, as_map(seen))?
  Ok(seen)
}

proc with_header(url: Str, location: Path, headers: Map[Str]) -> Map[Any] {
  kit.one(url, kit.from_file(location).set("headers", headers))
}

proc put(c: xp.Case, url: Str, data: Bytes, headers: Map[Str] = {}) -> Result[Unit, Error] {
  let location = kit.release_file(c, digest(bytes_of(url))[0..12] + "-" + digest(data)[0..12], data)?
  if headers.len() > 0 { return kit.offer(c, with_header(url, location, headers)) }
  kit.offer(c, kit.one(url, kit.from_file(location)))
}

proc refuse(c: xp.Case, url: Str, status: Int = 404) -> Result[Unit, Error] {
  kit.offer(c, kit.one(url, kit.from_status(status)))
}

proc clear_urls(c: xp.Case) -> Result[Unit, Error] {
  let nothing: Map[Any] = {}
  kit.serve(c, nothing)
}

proc atom(repository: Str, tags: List[Str]) -> Bytes {
  var entries = ""
  var index = 0
  for tag in tags {
    let day = 10 + index
    entries += f"<entry><updated>2026-01-{day}T00:00:00Z</updated><link rel=\"alternate\" href=\"https://github.com/{repository}/releases/tag/{tag}\"/></entry>"
    index += 1
  }
  bytes_of(f"<feed>{entries}</feed>")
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

proc text_of(tokens: List[sync_json_text.Token]) -> Result[Str, Error] {
  Ok(sync_json_text.render_flat(tokens, true)?)
}

proc flat(text: Str) -> Result[Str, Error] {
  text_of(sync_json_text.tokens(text)?)
}

proc quoted(text: Str) -> Result[Str, Error] {
  text_of(sync_json_text.string(text))
}

proc manifest_text(product: Str, version: Str, revision: Str, schema: Str = "1") -> Result[Str, Error] {
  flat("{\"schema_version\": " + schema + ", \"product\": " + quoted(product)? + ", \"version\": " + quoted(version)? + ", \"target\": " + quoted(triple()?)? + ", \"source_revision\": " + quoted(revision)? + "}")
}

proc release(c: xp.Case, repository: Str, product: Str, version: Str, bundle: Bytes, options: Served = Served()) -> Result[Rel, Error] {
  let name = f"{product}-{version}-{triple()?}.tar.xz"
  let manifest_name = f"{product}-{version}-{triple()?}.manifest.json"
  let document = options.manifest ?? manifest_text(product, version, options.tag[8..options.tag.byte_len()])?
  let manifest_bytes = bytes_of(document)
  let base = f"https://github.com/{repository}/releases/download/{options.tag}"
  let sums = f"{options.listed ?? digest(bundle)}  {name}\n{digest(manifest_bytes)}  {manifest_name}\n"
  put(c, f"{base}/SHA256SUMS", bytes_of(sums))?
  put(c, f"{base}/{manifest_name}", manifest_bytes)?
  put(c, f"{base}/{name}", options.served ?? bundle)?
  Ok(Rel(tag: options.tag, name: name, base: base, archive: bundle, sha256: digest(bundle), size: bundle.len(), manifest_name: manifest_name))
}

type Pin = {sha256: Str? = null, size: Int? = null, tag: Str? = null, name: Str? = null}

proc pin_zig(c: xp.Case, rel: Rel, pin: Pin = Pin()) -> Result[Unit, Error] {
  let lock = fp"{c.root}/tools.lock.json"
  let document = json.read(lock)?.require(Map[Any])?
  let tools = document.get("tools")?.require(Map[Any])?
  let asset: Map[Any] = {name: pin.name ?? rel.name, size: pin.size ?? rel.size, sha256: pin.sha256 ?? rel.sha256}
  var assets: Map[Any] = {}
  assets = assets.set(triple()?, asset)
  let entry: Map[Any] = {repository: "laputa-systems/zig-build", tag: pin.tag ?? rel.tag, product: "zig", version: "0.17.1", assets: assets}
  json.write(lock, document.set("tools", tools.set("zig", entry)))
}

proc identity_text(script: Str) -> Result[Str, Error] {
  let sum = digest(bytes_of(script))
  flat("{\"schema_version\": 1, \"upstream\": {\"version\": \"0.17.1\", \"revision\": \"" + repeated("u", 40) + "\"}, \"downstream\": {\"dirty\": false, \"revision\": \"" + repeated("d", 40) + "\"}, \"llvm\": {\"repository\": \"laputa-systems/llvm-prebuilt-musl\", \"source_revision\": \"" + repeated("l", 40) + "\", \"release_tag\": null}, \"compiler_sha256\": \"" + sum + "\"}")
}

proc repeated(text: Str, count: Int) -> Str {
  var found = ""
  for _ in range(count) { found += text }
  found
}

proc located(found: List[sync_json_text.Token], keys: List[Str]) -> Result[Int, Error] {
  var start = 0
  for key in keys[0..keys.len() - 1] {
    let at = sync_json_text.lookup(found, start, key) ?? -1
    xp.expect(at >= 0, f"the document has no {key}")?
    start = at
  }
  Ok(start)
}

proc with_value(text: Str, keys: List[Str], value: Str) -> Result[Str, Error] {
  let found = sync_json_text.tokens(text)?
  let start = located(found, keys)?
  text_of(sync_json_text.set_member(found, start, keys[keys.len() - 1], sync_json_text.tokens(value)?))
}

proc without(text: Str, keys: List[Str]) -> Result[Str, Error] {
  let found = sync_json_text.tokens(text)?
  let start = located(found, keys)?
  text_of(sync_json_text.remove_member(found, start, keys[keys.len() - 1]))
}

proc zig_members(c: xp.Case, shape: ZigShape = ZigShape()) -> Result[List[kit.Member], Error] {
  let top = shape.top ?? f"zig-0.17.1-{triple()?}"
  let body = shape.identity ?? bytes_of(identity_text(shape.script)?)
  var found = [kit.file(f"{top}/bin/zig", bytes_of(shape.script), shape.bin_mode), kit.file(f"{top}/share/zig-build/identity.json", body)]
  if shape.lib { found = found.push(kit.file(f"{top}/lib/zig/std.zig", bytes_of("// std\n"))) }
  Ok(found + shape.extra)
}

proc zig(c: xp.Case, members: List[kit.Member]? = null) -> Result[Rel, Error] {
  let bundle = packed(c, members ?? zig_members(c)?)?
  let rel = release(c, "laputa-systems/zig-build", "zig", "0.17.1", bundle)?
  pin_zig(c, rel)?
  Ok(rel)
}

proc node_feed(c: xp.Case, tags: List[Str]) -> Result[Unit, Error] {
  put(c, NODE_FEED, atom("laputa-systems/node-build", tags))
}

proc node(c: xp.Case, members: List[kit.Member]? = null, options: Served = Served()) -> Result[Rel, Error] {
  let given = members ?? [kit.file("node/bin/node", bytes_of(NODE), 0o755), kit.file("node/LICENSE", bytes_of("license\n"))]
  let rel = release(c, "laputa-systems/node-build", "node", "20.1.0", packed(c, given)?, options)?
  node_feed(c, [options.tag])?
  Ok(rel)
}

proc uv_target() -> Result[Str, Error] {
  let name = triple()?
  let arch = name.split("-")[0]
  Ok(if "darwin" in name { f"{arch}-apple-darwin" } else { f"{arch}-unknown-linux-musl" })
}

type UvShape = {tag: Str = "0.9.0", etag: Str? = "\"abc123\"", sums: Str? = null, served: Bytes? = null, key: Str = "ETag"}

proc uv_url(tag: Str) -> Result[Str, Error] {
  Ok(f"https://github.com/astral-sh/uv/releases/download/{tag}/uv-{uv_target()?}.tar.gz")
}

proc uv_pair(asset: Str, script: Str = UV) -> List[kit.Member] {
  [kit.file(f"{asset}/uv", bytes_of(script), 0o755), kit.file(f"{asset}/uvx", bytes_of(script), 0o755)]
}

proc uv(c: xp.Case, members: List[kit.Member]? = null, shape: UvShape = UvShape()) -> Result[Bytes, Error] {
  let asset = f"uv-{uv_target()?}"
  let bundle = packed(c, members ?? uv_pair(asset), "gz")?
  let url = uv_url(shape.tag)?
  put(c, UV_FEED, atom("astral-sh/uv", [shape.tag]))?
  var headers: Map[Str] = {}
  if let found = shape.etag { headers = headers.set(shape.key, found) }
  put(c, url, shape.served ?? bundle, headers)?
  put(c, url + ".sha256", bytes_of(shape.sums ?? f"{digest(bundle)}  {asset}.tar.gz\n"))?
  Ok(bundle)
}


proc releases_dir(c: xp.Case) -> Path {
  home(c, ".local/share/zig/releases")
}

proc zig_launcher(c: xp.Case) -> Str {
  home(c, ".local/bin/zig").display()
}

proc release_slot(c: xp.Case) -> Result[Path, Error] {
  Ok(fp"{releases_dir(c)}/{TAG}-{triple()?}")
}

proc receipt_slot(c: xp.Case) -> Result[Path, Error] {
  Ok(fp"{releases_dir(c)}/.{TAG}-{triple()?}.json")
}

proc unlink_links(c: xp.Case) -> Result[Unit, Error] {
  for relative in [".local/bin/zig", ".local/share/zig/current", ".local/state/dl/zig"] { home(c, relative).unlink()? }
  Ok()
}

proc count_downloads(rows: List[Str]) -> Int {
  [each for each in rows if each.starts_with("↓")].len()
}

proc zig_install_cached_reuse_and_unverified_refusal(c: xp.Case) -> Result[Unit, Error] {
  let _ = zig(c)?
  fresh_home(c)?
  let fresh = run_tool(c, "zig")?
  let repeat = run_tool(c, "zig")?
  unlink_links(c)?
  let reused = run_tool(c, "zig")?
  unlink_links(c)?
  fp"{release_slot(c)?}/lib/extra".write("tampered\n")?
  let refused = run_tool(c, "zig", 1)?
  xp.check(c.fixture, maps([fresh, repeat, reused, refused]))?
  xp.same_json("states", states_of([fresh, repeat, reused, refused])?, ["applied", "current", "applied", "failed"])?
  xp.same_json("repeat stderr", repeat.stderr, [f"· zig is current ({TAG})"])?
  let installed = f"✓ Installed {zig_launcher(c)} ({TAG})"
  xp.expect(installed in fresh.stderr, "the fresh run did not report the install")?
  xp.expect(installed in reused.stderr, "the reuse did not report the install")?
  xp.same_int("reused downloads", count_downloads(reused.stderr), 0)?
  xp.has("refusal", detail(refused)?, "is not a verified cached release")?
  xp.same("current absent", xp.kind_at(home(c, ".local/share/zig/current")), "")?
  let receipt = json.read(receipt_slot(c)?)?.require(Map[Any])?
  xp.same_json("receipt keys", receipt.keys() |> sort() |> collect(), ["fingerprint", "sha256"])
}

proc zig_reuse_reselects(c: xp.Case) -> Result[Unit, Error] {
  let _ = zig(c)?
  for which in ["stale_state", "foreign_current"] {
    fresh_home(c)?
    let _ = run_tool(c, "zig")?
    if which == "stale_state" {
      home(c, ".local/state/dl/zig").write("stale\n")?
    } else {
      fp"{releases_dir(c)}/other".mkdir()?
      home(c, ".local/share/zig/current").unlink()?
      home(c, ".local/share/zig/current").symlink(to: fp"{releases_dir(c)}/other")?
    }
    let outcome = run_tool(c, "zig")?
    xp.check(c.fixture, as_map(outcome))?
    xp.same_json(f"{which} stderr", outcome.stderr, [f"✓ Installed {zig_launcher(c)} ({TAG})"])?
    xp.same(f"{which} current", home(c, ".local/share/zig/current").readlink()?.display(), release_slot(c)?.display())?
  }
  Ok()
}

proc zig_reinstall_over_current_links(c: xp.Case) -> Result[Unit, Error] {
  let _ = zig(c)?
  fresh_home(c)?
  let _ = run_tool(c, "zig")?
  release_slot(c)?.remove()?
  receipt_slot(c)?.unlink()?
  let outcome = run_tool(c, "zig")?
  xp.check(c.fixture, as_map(outcome))?
  xp.same("last line", outcome.stderr[outcome.stderr.len() - 1], f"✓ Installed {zig_launcher(c)} ({TAG})")?
  xp.expect(xp.has_file(receipt_slot(c)?), "the receipt was not rewritten")
}

const SPECIAL = "\"r\\u00e9sum\\u00e9 \\\"q\\\" \\\\ \\u2603 \\ud83d\\ude00 \\ud801\\udc00 \\udbff\\udffe \\t\""

proc zig_state_record(c: xp.Case) -> Result[Unit, Error] {
  let edited = with_value(with_value(identity_text(ZIG)?, ["llvm", "release_tag"], quoted("llvm-tag")?)?, ["upstream", "revision"], SPECIAL)?
  let _ = zig(c, zig_members(c, ZigShape(identity: bytes_of(edited)))?)?
  let outcome = single(c, "zig", 0)?
  let state = json.read(home(c, ".local/state/dl/zig"))?.require(Map[Any])?
  xp.same_json("upstream revision", state.get("upstream_revision")?, json.decode(SPECIAL)?)?
  xp.same_json("llvm release tag", state.get("llvm_release_tag")?, "llvm-tag")?
  xp.same("state", state_of(outcome)?, "applied")
}

proc entry_edit(c: xp.Case, target: Path, key: Str, value: Str?) -> Result[Unit, Error] {
  let manifest = home(c, ".local/state/sync/dl-owned.verified.json")
  let document = json.read(manifest)?.require(Map[Any])?
  let entries = document.get("entries")?.require(Map[Any])?
  var changed: Map[Any] = {}
  for name in entries.keys() {
    if name != target.display() {
      changed = changed.set(name, entries.get(name)?)
    } else if let given = value {
      changed = changed.set(name, entries.get(name)?.require(Map[Any])?.set(key, given))
    }
  }
  json.write(manifest, document.set("entries", changed))
}

proc receipt_json_edit(c: xp.Case, key: Str, value: Str?) -> Result[Unit, Error] {
  let receipt = receipt_slot(c)?
  let found = sync_json_text.tokens(receipt.read_text()?)?
  let edited = if let given = value { sync_json_text.set_member(found, 0, key, sync_json_text.tokens(given)?) } else { sync_json_text.remove_member(found, 0, key) }
  receipt.write(text_of(edited)?)?
  home(c, ".local/state/sync/dl-owned.verified.json").unlink()
}

proc receipt_symlink(c: xp.Case) -> Result[Unit, Error] {
  let receipt = receipt_slot(c)?
  fp"{c.root}/elsewhere.json".write(receipt.read_text()?)?
  receipt.unlink()?
  receipt.symlink(to: fp"{c.root}/elsewhere.json")
}

proc release_symlink(c: xp.Case) -> Result[Unit, Error] {
  let slot = release_slot(c)?
  let moved = fp"{releases_dir(c)}/moved"
  slot.rename(to: moved)?
  slot.symlink(to: moved)
}

proc drop_manifest(c: xp.Case) -> Result[Unit, Error] {
  home(c, ".local/state/sync/dl-owned.verified.json").unlink()
}

proc release_as_file(c: xp.Case) -> Result[Unit, Error] {
  release_slot(c)?.remove()?
  release_slot(c)?.write("not a directory")
}

proc proof_mutation(c: xp.Case, label: Str) -> Result[Unit, Error] {
  let zeros = repeated("0", 64)
  let slot = release_slot(c)?
  let receipt = receipt_slot(c)?
  match label {
    "forget" => entry_edit(c, receipt, "", null)
    "corrupt" => home(c, ".local/state/sync/dl-owned.verified.json").write("{")
    "drop" => drop_manifest(c)
    "digest" => {
      let found = json.read(receipt)?.require(Map[Any])?
      receipt.write(flat("{\"sha256\": \"" + zeros + "\", \"fingerprint\": " + quoted(found.get("fingerprint")?.require(Str)?)? + "}")?)
    }
    "receipt" => receipt.write("not json")
    "link" => receipt_symlink(c)
    "release" => release_symlink(c)
    "forget-bundle" => entry_edit(c, slot, "", null)
    "bundle-kind" => entry_edit(c, slot, "kind", "F")
    "bundle-digest" => entry_edit(c, slot, "fingerprint", zeros)
    "receipt-kind" => entry_edit(c, receipt, "kind", "D")
    "receipt-digest" => entry_edit(c, receipt, "fingerprint", zeros)
    "unproved-digest" => receipt_json_edit(c, "sha256", quoted(zeros)?)
    "unproved-fingerprint" => receipt_json_edit(c, "fingerprint", quoted(zeros)?)
    "unproved-empty" => receipt_json_edit(c, "fingerprint", "\"\"")
    "unproved-no-digest" => receipt_json_edit(c, "sha256", null)
    "unproved-no-fingerprint" => receipt_json_edit(c, "fingerprint", null)
    "unproved-link" => {
      receipt_symlink(c)?
      drop_manifest(c)
    }
    "unproved-release" => {
      release_symlink(c)?
      drop_manifest(c)
    }
    "unproved-number" => receipt_json_edit(c, "fingerprint", "7")
    "null-fingerprint-file" => {
      release_as_file(c)?
      receipt_json_edit(c, "fingerprint", "null")
    }
    "absent-fingerprint-file" => {
      release_as_file(c)?
      receipt_json_edit(c, "fingerprint", null)
    }
    "number-fingerprint-file" => {
      release_as_file(c)?
      receipt_json_edit(c, "fingerprint", "7")
    }
    "null-fingerprint-link" => {
      release_symlink(c)?
      receipt_json_edit(c, "fingerprint", "null")
    }
    else => xp.fail(f"unknown mutation {label}")
  }
}

proc zig_cached_reuse_requires_the_ownership_proof(c: xp.Case) -> Result[Unit, Error] {
  let _ = zig(c)?
  let rows = [["forget", "1"], ["corrupt", "1"], ["drop", "0"], ["digest", "1"], ["receipt", "1"], ["link", "1"], ["release", "1"], ["forget-bundle", "1"],
              ["bundle-kind", "1"], ["bundle-digest", "1"], ["receipt-kind", "1"], ["receipt-digest", "1"], ["unproved-digest", "1"], ["unproved-fingerprint", "1"],
              ["unproved-empty", "1"], ["unproved-no-digest", "1"], ["unproved-no-fingerprint", "1"], ["unproved-link", "1"], ["unproved-release", "1"],
              ["unproved-number", "1"], ["null-fingerprint-file", "1"], ["absent-fingerprint-file", "1"], ["number-fingerprint-file", "1"], ["null-fingerprint-link", "1"]]
  for row in rows {
    let label = row[0]
    let status = if row[1] == "1" { 1 } else { 0 }
    fresh_home(c)?
    let _ = run_tool(c, "zig")?
    unlink_links(c)?
    proof_mutation(c, label)?
    let outcome = run_tool(c, "zig", status)?
    xp.check(c.fixture, as_map(outcome))?
    if label == "null-fingerprint-file" {
      xp.expect(detail(outcome)?.ends_with("skipped: invalid identity.json"), f"{label}: {detail(outcome)?}")?
    } else if status != 0 {
      xp.has(label, detail(outcome)?, "is not a verified cached release")?
    } else {
      xp.same(label, state_of(outcome)?, "applied")?
    }
  }
  Ok()
}


proc script_with(version: Str, help: Str, smoke: Str) -> Str {
  "#!/bin/sh\ncase \"$1\" in version) " + version + ";; --help) " + help + ";; run) " + smoke + ";; esac\n"
}

proc help_echo(prefix: Str = "") -> Str {
  "echo \"" + prefix + HELP_LINE + "\""
}

proc broken(c: xp.Case, script: Str) -> Result[List[kit.Member], Error] {
  zig_members(c, ZigShape(script: script, identity: bytes_of(identity_text(script)?)))
}

proc edited(rows: List[List[Str]]) -> Result[Bytes, Error] {
  var text = identity_text(ZIG)?
  for row in rows {
    let keys = row[0].split("/")
    text = if row[1] == "pop" { without(text, keys)? } else { with_value(text, keys, row[1])? }
  }
  Ok(bytes_of(text))
}

proc shaped(c: xp.Case, rows: List[List[Str]]) -> Result[List[kit.Member], Error] {
  zig_members(c, ZigShape(identity: edited(rows)?))
}

proc row_of(label: Str, members: List[kit.Member], reason: Str?) -> Row {
  Row(label: label, members: members, reason: reason)
}

proc identity_rows(c: xp.Case) -> Result[List[Row], Error] {
  let invalid = "invalid identity.json"
  let toolchain = "invalid identity.json or toolchain"
  let releases = releases_dir(c).display()
  let top = f"zig-0.17.1-{triple()?}"
  let smoke = "staged version or help smoke failed"
  let run_smoke = "staged compile/run smoke failed"
  let zero = quoted(repeated("0", 64))?
  let found: List[Row] = [
    row_of("not json", zig_members(c, ZigShape(identity: bytes_of("{")))?, invalid),
    row_of("not utf8", zig_members(c, ZigShape(identity: bytes.from_ints([255, 254])?))?, invalid),
    row_of("list", zig_members(c, ZigShape(identity: bytes_of("[]")))?, invalid),
    row_of("no identity", [each for each in zig_members(c)? if "identity" not in each.name], invalid),
    row_of("no schema", shaped(c, [["schema_version", "pop"]])?, invalid),
    row_of("schema 2", shaped(c, [["schema_version", "2"]])?, toolchain),
    row_of("schema true", shaped(c, [["schema_version", "true"]])?, null),
    row_of("schema 1.0", shaped(c, [["schema_version", "1.0"]])?, null),
    row_of("schema string", shaped(c, [["schema_version", "\"1\""]])?, toolchain),
    row_of("no upstream", shaped(c, [["upstream", "pop"]])?, invalid),
    row_of("upstream list", shaped(c, [["upstream", "[]"]])?, invalid),
    row_of("no upstream version", shaped(c, [["upstream/version", "pop"]])?, invalid),
    row_of("old version", shaped(c, [["upstream/version", "\"0.17.0\""]])?, toolchain),
    row_of("old version, no revision", shaped(c, [["upstream/version", "\"0.17.0\""], ["upstream/revision", "pop"]])?, invalid),
    row_of("dirty", shaped(c, [["downstream/dirty", "true"]])?, toolchain),
    row_of("dirty string", shaped(c, [["downstream/dirty", "\"false\""]])?, toolchain),
    row_of("no dirty", shaped(c, [["downstream/dirty", "pop"]])?, invalid),
    row_of("foreign llvm", shaped(c, [["llvm/repository", "\"other/llvm\""]])?, toolchain),
    row_of("no llvm repository", shaped(c, [["llvm/repository", "pop"]])?, invalid),
    row_of("wrong compiler digest", shaped(c, [["compiler_sha256", zero]])?, toolchain),
    row_of("digest number", shaped(c, [["compiler_sha256", "7"]])?, toolchain),
    row_of("no compiler digest", shaped(c, [["compiler_sha256", "pop"]])?, invalid),
    row_of("empty revision", shaped(c, [["upstream/revision", "\"\""]])?, toolchain),
    row_of("number revision", shaped(c, [["downstream/revision", "5"]])?, toolchain),
    row_of("empty llvm revision", shaped(c, [["llvm/source_revision", "\"\""]])?, toolchain),
    row_of("no llvm revision", shaped(c, [["llvm/source_revision", "pop"]])?, invalid),
    row_of("number release tag", shaped(c, [["llvm/release_tag", "5"]])?, toolchain),
    row_of("no release tag", shaped(c, [["llvm/release_tag", "pop"]])?, invalid),
    row_of("schema 2 and no revision", shaped(c, [["schema_version", "2"], ["downstream/revision", "pop"]])?, invalid),
    row_of("schema 2 and no compiler digest", shaped(c, [["schema_version", "2"], ["compiler_sha256", "pop"]])?, toolchain),
    row_of("no lib", zig_members(c, ZigShape(lib: false))?, toolchain),
    row_of("not executable", zig_members(c, ZigShape(bin_mode: 0o644))?, toolchain),
    row_of("symlinked binary", [kit.file(f"{top}/bin/real", bytes_of(ZIG), 0o755), kit.symlink(f"{top}/bin/zig", "real"), zig_members(c)?[1], zig_members(c)?[2]], toolchain),
    row_of("wrong version", broken(c, script_with("echo 0.17.0", help_echo(), "printf zig-smoke-ok"))?, smoke),
    row_of("failing version", broken(c, script_with("echo 0.17.1; exit 3", help_echo(), "printf zig-smoke-ok"))?, smoke),
    row_of("no help line", broken(c, script_with("echo 0.17.1", help_echo("x "), "printf zig-smoke-ok"))?, smoke),
    row_of("failing help", broken(c, script_with("echo 0.17.1", help_echo() + "; exit 4", "printf zig-smoke-ok"))?, smoke),
    row_of("failing run", broken(c, script_with("echo 0.17.1", help_echo(), "printf zig-smoke-ok; exit 5"))?, run_smoke),
    row_of("silent run", broken(c, script_with("echo 0.17.1", help_echo(), "printf nothing"))?, run_smoke),
    row_of("exec format", broken(c, "not a program\n")?, f"staged smoke failed: [Errno 8] Exec format error: '{releases}/<stage>/bin/zig'"),
    row_of("missing interpreter", broken(c, "#!/nonexistent/interpreter\n")?, f"staged smoke failed: [Errno 2] No such file or directory: '{releases}/<stage>/bin/zig'"),
    row_of("run on stderr", broken(c, script_with("echo 0.17.1", help_echo(), "printf zig-smoke-ok >&2"))?, null),
  ]
  Ok(found)
}

proc zig_identity_and_smoke_failures(c: xp.Case) -> Result[Unit, Error] {
  for row in identity_rows(c)? {
    let _ = zig(c, row.members)?
    let outcome = single(c, "zig", if row.reason == null { 0 } else { 1 })?
    if let reason = row.reason {
      xp.expect(detail(outcome)?.ends_with(f"skipped: {reason}"), f"{row.label}: {detail(outcome)?}")?
      let listed = if xp.kind_at(releases_dir(c)) == "dir" { [each for each in fs.children(releases_dir(c))?].len() } else { 0 }
      xp.same_int(f"{row.label} leftover releases", listed, 0)?
      xp.same(f"{row.label} launcher", xp.kind_at(home(c, ".local/bin/zig")), "")?
    } else {
      xp.same(row.label, state_of(outcome)?, "applied")?
    }
  }
  Ok()
}

proc zig_only(c: xp.Case, members: List[kit.Member]) -> Result[Unit, Error] {
  let _ = zig(c, members)?
  Ok()
}

proc listing_case(c: xp.Case, which: Str) -> Result[Unit, Error] {
  let top = f"zig-0.17.1-{triple()?}"
  let wrong = manifest_text("zig", "0.17.1", repeated("f", 40))?
  let extra = zig_members(c)?
  match which {
    "pinned_elsewhere" => {
      let rel = zig(c)?
      pin_zig(c, rel, Pin(sha256: repeated("e", 64)))
    }
    "listed_elsewhere" => {
      let rel = release(c, "laputa-systems/zig-build", "zig", "0.17.1", packed(c, extra)?, Served(listed: repeated("e", 64)))?
      pin_zig(c, rel)
    }
    "unlisted" => {
      let rel = zig(c)?
      put(c, f"{rel.base}/SHA256SUMS", bytes_of(""))
    }
    "two_listed" => {
      let rel = zig(c)?
      put(c, f"{rel.base}/SHA256SUMS", bytes_of(f"{rel.sha256}  {rel.name}\n{rel.sha256}  {rel.name}\n"))
    }
    "no_sums" => {
      let rel = zig(c)?
      refuse(c, f"{rel.base}/SHA256SUMS")
    }
    "no_manifest" => {
      let rel = zig(c)?
      refuse(c, f"{rel.base}/{rel.manifest_name}")
    }
    "manifest_unavailable" => {
      let rel = zig(c)?
      refuse(c, f"{rel.base}/{rel.manifest_name}", 503)
    }
    "bad_manifest_json" => {
      let rel = zig(c)?
      put(c, f"{rel.base}/{rel.manifest_name}", bytes_of("{"))
    }
    "manifest_not_object" => {
      let rel = zig(c)?
      put(c, f"{rel.base}/{rel.manifest_name}", bytes_of("[]"))
    }
    "manifest_digest" => {
      let rel = zig(c)?
      put(c, f"{rel.base}/{rel.manifest_name}", bytes_of("{\"schema_version\": 1}"))
    }
    "manifest_unlisted" => {
      let rel = zig(c)?
      put(c, f"{rel.base}/SHA256SUMS", bytes_of(f"{rel.sha256}  {rel.name}\n"))
    }
    "manifest_revision" => pin_zig(c, release(c, "laputa-systems/zig-build", "zig", "0.17.1", packed(c, extra)?, Served(manifest: wrong))?)
    "manifest_schema" => pin_zig(c, release(c, "laputa-systems/zig-build", "zig", "0.17.1", packed(c, extra)?, Served(manifest: manifest_text("zig", "0.17.1", TAG[8..TAG.byte_len()], "2")?))?)
    "digest_mismatch" => {
      let rel = zig(c)?
      put(c, f"{rel.base}/{rel.name}", bytes.concat([rel.archive[..rel.archive.len() - 1], bytes.zero(1)?]))
    }
    "short_body" => {
      let rel = zig(c)?
      put(c, f"{rel.base}/{rel.name}", rel.archive[..rel.archive.len() - 4])
    }
    "long_body" => {
      let rel = zig(c)?
      put(c, f"{rel.base}/{rel.name}", bytes.concat([rel.archive, bytes_of("x")]))
    }
    "missing_archive" => {
      let rel = zig(c)?
      refuse(c, f"{rel.base}/{rel.name}")
    }
    "escaping" => zig_only(c, zig_members(c, ZigShape(extra: [kit.file(f"{top}/../evil", bytes_of("x"))]))?)
    "absolute" => zig_only(c, zig_members(c, ZigShape(extra: [kit.file("/abs/evil", bytes_of("x"))]))?)
    "outside_top" => zig_only(c, zig_members(c, ZigShape(extra: [kit.file("other/file", bytes_of("x"))]))?)
    "sibling_prefix" => zig_only(c, zig_members(c, ZigShape(extra: [kit.file(f"{top}-sibling/file", bytes_of("x"))]))?)
    "not_an_archive" => pin_zig(c, release(c, "laputa-systems/zig-build", "zig", "0.17.1", bytes_of("not an archive"))?)
    "link_escape" => zig_only(c, zig_members(c, ZigShape(extra: [kit.symlink(f"{top}/lib/out", "../../../../etc/passwd")]))?)
    "hardlink_missing" => zig_only(c, zig_members(c, ZigShape(extra: [kit.hardlink(f"{top}/lib/hard", f"{top}/absent")]))?)
    "top_is_file" => zig_only(c, [kit.file(top, bytes_of("file"))])
    "two_tops" => zig_only(c, [kit.file(f"{top}/x", bytes_of("1")), kit.file("zig-other/y", bytes_of("2"))])
    "empty_archive" => zig_only(c, [])
    "top_with_trailing_directory" => zig_only(c, zig_members(c, ZigShape(extra: [kit.dir(f"{top}/empty", 0o755)]))?)
    else => xp.fail(f"unknown case {which}")
  }
}


proc zig_release_listing_manifest_and_download_refusals(c: xp.Case) -> Result[Unit, Error] {
  let sums = "SHA256SUMS differs from tools.lock.json"
  let verified = "is missing or does not match SHA256SUMS"
  let described = "does not describe"
  let failed = "download failed: "
  let invalid = "archive contains an invalid path"
  let extracted = "archive could not be extracted"
  let rows: List[List[Str]] = [
    ["pinned_elsewhere", "1", sums], ["listed_elsewhere", "1", sums], ["unlisted", "1", "lists no zig asset"], ["two_listed", "1", "lists no zig asset"],
    ["no_sums", "1", "lists no zig asset"], ["no_manifest", "1", verified], ["bad_manifest_json", "1", verified], ["manifest_not_object", "1", verified],
    ["manifest_digest", "1", verified], ["manifest_unlisted", "1", verified], ["manifest_revision", "1", described], ["manifest_schema", "1", described],
    ["digest_mismatch", "1", failed], ["short_body", "1", failed], ["long_body", "1", failed], ["missing_archive", "1", failed],
    ["escaping", "1", invalid], ["absolute", "1", invalid], ["outside_top", "1", invalid], ["sibling_prefix", "1", invalid], ["not_an_archive", "1", invalid],
    ["link_escape", "1", extracted], ["hardlink_missing", "1", extracted], ["top_is_file", "1", extracted], ["two_tops", "1", invalid], ["empty_archive", "1", extracted],
    ["top_with_trailing_directory", "0", ""], ["manifest_unavailable", "1", "manifest.json download failed: HTTP <status>"],
  ]
  for row in rows {
    clear_urls(c)?
    listing_case(c, row[0])?
    let failing = row[1] == "1"
    let outcome = single(c, "zig", if failing { 1 } else { 0 })?
    if failing {
      xp.has(row[0], detail(outcome)?, row[2])?
      xp.same(f"{row[0]} launcher", xp.kind_at(home(c, ".local/bin/zig")), "")?
    } else {
      xp.same(row[0], state_of(outcome)?, "applied")?
    }
  }
  Ok()
}

proc zig_keeps_an_installed_release_when_the_listing_is_missing(c: xp.Case) -> Result[Unit, Error] {
  let rel = zig(c)?
  fresh_home(c)?
  let _ = zig(c)?
  let fresh = run_tool(c, "zig")?
  put(c, f"{rel.base}/SHA256SUMS", bytes_of(""))?
  let kept = run_tool(c, "zig")?
  xp.check(c.fixture, maps([fresh, kept]))?
  xp.same("kept state", state_of(kept)?, "current")?
  xp.same_json("warnings", [each for each in kept.stderr if each.starts_with("!")],
               [f"! Warning: keeping installed zig ({TAG} lists no zig asset for {triple()?}; will retry next run)"])
}

proc layout_mutation(c: xp.Case, which: Str) -> Result[Unit, Error] {
  let place = fp"{c.root}/home"
  let slot = fp"{place}/.local/share/zig"
  match which {
    "state_link" => {
      fp"{place}/.local/state/dl".mkdir(parents: true)?
      fp"{place}/.local/state/dl/zig".symlink(to: fp"{place}/elsewhere")
    }
    "zig_home_file" => {
      fp"{place}/.local/share".mkdir(parents: true)?
      slot.write("file")
    }
    "releases_link" => {
      slot.mkdir(parents: true)?
      fp"{slot}/releases".symlink(to: place)
    }
    "foreign_launcher" => {
      fp"{place}/.local/bin".mkdir(parents: true)?
      kit.put(fp"{place}/.local/bin/zig", "#!/bin/sh\nexit 0\n", 0o755)
    }
    "foreign_current" => {
      slot.mkdir(parents: true)?
      fp"{slot}/current".symlink(to: place)?
      fp"{place}/.local/state/dl".mkdir(parents: true)?
      fp"{place}/.local/state/dl/zig".write("x\n")
    }
    "relative_current" => {
      slot.mkdir(parents: true)?
      fp"{slot}/current".symlink(to: Path("releases/x"))?
      fp"{place}/.local/state/dl".mkdir(parents: true)?
      fp"{place}/.local/state/dl/zig".write("x\n")
    }
    "unrecorded_current" => {
      fp"{slot}/releases".mkdir(parents: true)?
      fp"{slot}/current".symlink(to: fp"{slot}/releases/x")
    }
    "launcher_elsewhere" => {
      fp"{place}/.local/bin".mkdir(parents: true)?
      fp"{place}/.local/bin/zig".symlink(to: fp"{place}/elsewhere")?
      fp"{place}/.local/state/dl".mkdir(parents: true)?
      fp"{place}/.local/state/dl/zig".write("x\n")
    }
    "unrecorded_launcher" => {
      fp"{place}/.local/bin".mkdir(parents: true)?
      fp"{place}/.local/bin/zig".symlink(to: fp"{slot}/current/bin/zig")
    }
    "stray_receipt" => {
      fp"{slot}/releases".mkdir(parents: true)?
      fp"{slot}/releases/.{TAG}-{triple()?}.json".write("{}")
    }
    "pre_existing_release" => {
      fp"{slot}/releases".mkdir(parents: true)?
      fp"{slot}/releases/{TAG}-{triple()?}".mkdir()
    }
    else => xp.fail(f"unknown layout {which}")
  }
}

proc zig_managed_layout_refusals(c: xp.Case) -> Result[Unit, Error] {
  let _ = zig(c)?
  let rows = [["state_link", "is not a managed state file"], ["zig_home_file", "is not a managed directory"], ["releases_link", "is not a managed directory"],
              ["foreign_launcher", "is not a managed launcher"], ["launcher_elsewhere", "is not a managed launcher"], ["unrecorded_launcher", "is not a managed launcher"],
              ["foreign_current", "is not a managed release link"], ["relative_current", "is not a managed release link"], ["unrecorded_current", "is not a managed release link"],
              ["stray_receipt", "already exists"], ["pre_existing_release", "is not a verified cached release"]]
  for row in rows {
    fresh_home(c)?
    layout_mutation(c, row[0])?
    let outcome = run_tool(c, "zig", 1)?
    xp.check(c.fixture, as_map(outcome))?
    xp.has(row[0], detail(outcome)?, row[1])?
  }
  Ok()
}

proc lock_change(c: xp.Case, rel: Rel, which: Str) -> Result[Unit, Error] {
  pin_zig(c, rel)?
  let lock = fp"{c.root}/tools.lock.json"
  let document = json.read(lock)?.require(Map[Any])?
  let tools = document.get("tools")?.require(Map[Any])?
  var entry = tools.get("zig")?.require(Map[Any])?
  let name = triple()?
  var assets = entry.get("assets")?.require(Map[Any])?
  var asset = assets.get(name)?.require(Map[Any])?
  match which {
    "no_assets" => {
      let nothing: Map[Any] = {}
      assets = nothing
    }
    "no_tag" => {
      var kept: Map[Any] = {}
      for key in entry.keys() { if key != "tag" { kept = kept.set(key, entry.get(key)?) } }
      entry = kept
    }
    "empty_tag" => { entry = entry.set("tag", "") }
    "empty_name" => { asset = asset.set("name", "") }
    "zero_size" => { asset = asset.set("size", 0) }
    "bool_size" => { asset = asset.set("size", true) }
    "empty_sha" => { asset = asset.set("sha256", "") }
    "number_name" => { asset = asset.set("name", 7) }
    "short_tag" => { entry = entry.set("tag", "release-abc") }
    "upper_tag" => { entry = entry.set("tag", rel.tag.upper()) }
    "old_name" => { asset = asset.set("name", "zig-0.17.0-x.tar.xz") }
    else => { return xp.fail(f"unknown lock change {which}") }
  }
  if which != "no_assets" { assets = assets.set(name, asset) }
  entry = entry.set("assets", assets)
  json.write(lock, document.set("tools", tools.set("zig", entry)))
}

proc zig_lock_problems(c: xp.Case) -> Result[Unit, Error] {
  let rel = zig(c)?
  let missing = "tools.lock.json has no zig asset"
  let invalid = "invalid release tag or asset"
  let rows = [["no_assets", missing], ["no_tag", missing], ["empty_tag", missing], ["empty_name", missing], ["zero_size", missing], ["bool_size", missing],
              ["empty_sha", missing], ["number_name", missing], ["short_tag", invalid], ["upper_tag", invalid], ["old_name", invalid]]
  for row in rows {
    fresh_home(c)?
    lock_change(c, rel, row[0])?
    let outcome = run_tool(c, "zig", 1)?
    xp.check(c.fixture, as_map(outcome))?
    xp.has(row[0], detail(outcome)?, row[1])?
    pin_zig(c, rel)?
  }
  Ok()
}

proc zig_lock_with_a_short_digest_is_unchecked(c: xp.Case) -> Result[Unit, Error] {
  let rel = zig(c)?
  put(c, f"{rel.base}/SHA256SUMS", bytes_of(f"abc  {rel.name}\n"))?
  pin_zig(c, rel, Pin(sha256: "abc"))?
  let outcome = single(c, "zig", 1)?
  xp.has("short digest", detail(outcome)?, f"laputa-systems/zig-build {TAG} has no {triple()?} artifact")
}


proc node_build_install_and_reuse(c: xp.Case) -> Result[Unit, Error] {
  let _ = node(c)?
  let release_dir = home(c, f".local/share/node-build/{TAG}")
  fresh_home(c)?
  let fresh = run_tool(c, "node-build")?
  let repeat = run_tool(c, "node-build")?
  home(c, ".local/bin/node-build").unlink()?
  home(c, ".local/state/dl/node-build").unlink()?
  let reused = run_tool(c, "node-build")?
  xp.check(c.fixture, maps([fresh, repeat, reused]))?
  xp.same_json("states", states_of([fresh, repeat, reused])?, ["applied", "current", "applied"])?
  xp.expect(f"↓ Downloading node-build {TAG} ({triple()?}) ..." in fresh.stderr, "the fresh run did not announce the download")?
  xp.same_json("repeat stderr", repeat.stderr, [f"· node-build is current ({TAG})"])?
  xp.same_int("reused downloads", [each for each in reused.stderr if each.starts_with("↓")].len(), 0)?
  xp.same("installed binary", xp.kind_at(fp"{release_dir}/node/bin/node"), "file")?
  xp.same("launcher", home(c, ".local/bin/node-build").readlink()?.display(), f"{release_dir}/node/bin/node")
}

proc node_build_picks_the_first_listed_candidate(c: xp.Case) -> Result[Unit, Error] {
  let _ = node(c, null, Served(tag: OTHER_TAG))?
  let _ = node(c, null, Served(tag: NEWEST))?
  put(c, NODE_FEED, atom("laputa-systems/node-build", [OTHER_TAG, NEWEST, "unrelated", LAST]))?
  put(c, f"https://github.com/laputa-systems/node-build/releases/download/{LAST}/SHA256SUMS", bytes_of(""))?
  let outcome = single(c, "node-build", 0)?
  xp.same("state", state_of(outcome)?, "applied")?
  xp.same("unlisted release", xp.kind_at(home(c, f".local/share/node-build/{LAST}")), "")?
  xp.same("newest release", xp.kind_at(home(c, f".local/share/node-build/{NEWEST}")), "dir")
}

proc discovery_prepare(c: xp.Case, which: Str) -> Result[Unit, Error] {
  let sums = f"https://github.com/laputa-systems/node-build/releases/download/{TAG}/SHA256SUMS"
  match which {
    "empty_feed" => put(c, NODE_FEED, atom("laputa-systems/node-build", []))
    "bare_feed" => put(c, NODE_FEED, bytes_of("<feed></feed>"))
    "refused_feed" => {
      let _ = node(c)?
      refuse(c, NODE_FEED)
    }
    "launcher_directory" => {
      let _ = node(c)?
      refuse(c, NODE_FEED)?
      home(c, ".local/bin/node-build").mkdir(parents: true)
    }
    "unrelated_tags" => {
      let _ = node(c)?
      put(c, NODE_FEED, atom("laputa-systems/node-build", ["v1", "latest"]))
    }
    "unlisted" => {
      let _ = node(c)?
      put(c, sums, bytes_of(""))
    }
    "short_digest" => {
      let _ = node(c)?
      put(c, sums, bytes_of(f"abc  node-20.1.0-{triple()?}.tar.xz\n"))
    }
    else => xp.fail(f"unknown discovery case {which}")
  }
}

proc node_build_release_discovery_refusals(c: xp.Case) -> Result[Unit, Error] {
  let none = "no release found"
  let rows = [["empty_feed", none], ["bare_feed", none], ["refused_feed", none], ["launcher_directory", none], ["unrelated_tags", none], ["unlisted", none], ["short_digest", "has no"]]
  for row in rows {
    clear_urls(c)?
    fresh_home(c)?
    discovery_prepare(c, row[0])?
    let outcome = run_tool(c, "node-build", 1)?
    xp.check(c.fixture, as_map(outcome))?
    xp.has(row[0], detail(outcome)?, row[1])?
  }
  Ok()
}

proc node_build_tries_only_five_candidates(c: xp.Case) -> Result[Unit, Error] {
  let _ = node(c, null, Served(tag: OTHER_TAG))?
  var crowd: List[Str] = []
  for index in range(5) { crowd = crowd.push(f"release-{index}" + repeated("0", 39)) }
  put(c, NODE_FEED, atom("laputa-systems/node-build", [OTHER_TAG] + crowd))?
  let refused = single(c, "node-build", 1)?
  xp.has("crowded", detail(refused)?, "no release found")?
  put(c, NODE_FEED, atom("laputa-systems/node-build", [OTHER_TAG] + crowd[1..]))?
  let outcome = single(c, "node-build", 0)?
  xp.same("state", state_of(outcome)?, "applied")
}

proc node_build_keeps_an_installed_launcher(c: xp.Case) -> Result[Unit, Error] {
  fresh_home(c)?
  let _ = node(c)?
  let fresh = run_tool(c, "node-build")?
  let launcher = home(c, ".local/bin/node-build")
  launcher.unlink()?
  kit.put(launcher, "#!/bin/sh\n", 0o755)?
  node_feed(c, [])?
  let kept = run_tool(c, "node-build")?
  xp.check(c.fixture, maps([fresh, kept]))?
  xp.same("state", state_of(kept)?, "current")?
  xp.same_json("stderr", kept.stderr, ["! Warning: keeping installed node-build (no release found; will retry next run)"])
}

proc node_manifest_text(version: Str, revision: Str) -> Result[Str, Error] {
  manifest_text("node", version, revision)
}

proc node_refusal_prepare(c: xp.Case, which: Str) -> Result[Unit, Error] {
  let base_url = f"https://github.com/laputa-systems/node-build/releases/download/{TAG}"
  let name = f"node-20.1.0-{triple()?}.tar.xz"
  let manifest = f"node-20.1.0-{triple()?}.manifest.json"
  let script = bytes_of(NODE)
  match which {
    "manifest_refused" => {
      let _ = node(c)?
      refuse(c, f"{base_url}/{manifest}")
    }
    "manifest_junk" => {
      let _ = node(c)?
      put(c, f"{base_url}/{manifest}", bytes_of("nope"))
    }
    "manifest_revision" => { let _ = node(c, null, Served(manifest: node_manifest_text("20.1.0", repeated("f", 40))?))? }
    "manifest_version" => { let _ = node(c, null, Served(manifest: node_manifest_text("20.1.1", TAG[8..TAG.byte_len()])?))? }
    "listed_elsewhere" => { let _ = node(c, null, Served(listed: repeated("e", 64)))? }
    "short_archive" => {
      let rel = node(c)?
      put(c, f"{base_url}/{name}", rel.archive[..rel.archive.len() - 1])
    }
    "archive_refused" => {
      let _ = node(c)?
      refuse(c, f"{base_url}/{name}")
    }
    "served_junk" => { let _ = node(c, null, Served(served: bytes_of("not an archive")))? }
    "archive_junk" => {
      let _ = release(c, "laputa-systems/node-build", "node", "20.1.0", bytes_of("not an archive"))?
      node_feed(c, [TAG])
    }
    "parent_member" => { let _ = node(c, [kit.file("../node/bin/node", script, 0o755)])? }
    "absolute_member" => { let _ = node(c, [kit.file("/node/bin/node", script, 0o755)])? }
    "plain_binary" => { let _ = node(c, [kit.file("node/bin/node", script, 0o644)])? }
    "license_only" => { let _ = node(c, [kit.file("node/LICENSE", bytes_of("x"))])? }
    "binary_directory" => { let _ = node(c, [kit.dir("node/bin/node", 0o755)])? }
    "failing_binary" => { let _ = node(c, [kit.file("node/bin/node", bytes_of("#!/bin/sh\nexit 1\n"), 0o755)])? }
    "not_a_program" => { let _ = node(c, [kit.file("node/bin/node", bytes_of("not a program\n"), 0o755)])? }
    "missing_interpreter" => { let _ = node(c, [kit.file("node/bin/node", bytes_of("#!/nonexistent/interpreter\n"), 0o755)])? }
    "escaping_link" => { let _ = node(c, [kit.file("node/bin/node", script, 0o755), kit.symlink("node/link", "../../../x")])? }
    else => xp.fail(f"unknown refusal {which}")
  }
}

proc node_build_manifest_download_and_archive_refusals(c: xp.Case) -> Result[Unit, Error] {
  let nodes = home(c, ".local/share/node-build")
  let missing = "is missing or does not match SHA256SUMS"
  let described = "does not describe"
  let failed = "download failed: "
  let invalid = "archive contains an invalid path"
  let absent = "archive is missing node/bin/node"
  let rows = [["manifest_refused", missing], ["manifest_junk", missing], ["manifest_revision", described], ["manifest_version", described], ["listed_elsewhere", failed],
              ["short_archive", failed], ["archive_refused", failed], ["served_junk", failed], ["archive_junk", invalid], ["parent_member", invalid], ["absolute_member", invalid],
              ["plain_binary", absent], ["license_only", absent], ["binary_directory", absent], ["failing_binary", "staged node binary does not run"],
              ["not_a_program", f"OSError: [Errno 8] Exec format error: '{nodes}/<stage>/node/bin/node'"],
              ["missing_interpreter", f"FileNotFoundError: [Errno 2] No such file or directory: '{nodes}/<stage>/node/bin/node'"],
              ["escaping_link", "archive could not be extracted"]]
  for row in rows {
    clear_urls(c)?
    fresh_home(c)?
    node_refusal_prepare(c, row[0])?
    let outcome = run_tool(c, "node-build", 1)?
    xp.check(c.fixture, as_map(outcome))?
    xp.has(row[0], detail(outcome)?, row[1])?
    xp.same(f"{row[0]} release", xp.kind_at(home(c, f".local/share/node-build/{TAG}")), "")?
  }
  Ok()
}

proc node_build_existing_release_directory(c: xp.Case) -> Result[Unit, Error] {
  let _ = node(c)?
  fresh_home(c)?
  let _ = run_tool(c, "node-build")?
  home(c, ".local/bin/node-build").unlink()?
  home(c, ".local/state/dl/node-build").unlink()?
  let binary = home(c, f".local/share/node-build/{TAG}/node/bin/node")
  binary.write("#!/bin/sh\nexit 1\n")?
  let broken = run_tool(c, "node-build", 1)?
  kit.set_mode(binary, 0o644)?
  let plain = run_tool(c, "node-build", 1)?
  binary.unlink()?
  let missing = run_tool(c, "node-build", 1)?
  kit.put(binary, "not a program\n", 0o755)?
  let malformed = run_tool(c, "node-build", 1)?
  xp.check(c.fixture, maps([broken, plain, missing, malformed]))?
  for outcome in [broken, plain, missing] { xp.has("existing release", detail(outcome)?, "already exists")? }
  xp.has("malformed", detail(malformed)?, "OSError: [Errno 8] Exec format error")
}


proc uv_install_and_current(c: xp.Case) -> Result[Unit, Error] {
  let asset = f"uv-{uv_target()?}"
  let uvx = UV.replace("uv ", with: "uvx ")
  let _ = uv(c, [kit.file(f"{asset}/uvx", bytes_of(uvx), 0o755), kit.file(f"{asset}/uv", bytes_of(UV), 0o755)])?
  fresh_home(c)?
  let fresh = run_tool(c, "uv")?
  let repeat = run_tool(c, "uv")?
  home(c, ".local/bin/uvx").unlink()?
  let reinstalled = run_tool(c, "uv")?
  home(c, ".local/bin/uv").unlink()?
  let restored = run_tool(c, "uv")?
  home(c, ".local/state/dl/uvx").write("stale\n")?
  let refreshed = run_tool(c, "uv")?
  xp.check(c.fixture, maps([fresh, repeat, reinstalled, restored, refreshed]))?
  xp.same_json("states", states_of([fresh, repeat, reinstalled, restored, refreshed])?, ["applied", "current", "applied", "applied", "applied"])?
  xp.same_json("installed", [each for each in fresh.stderr if each.starts_with("✓ Installed ")],
               [f"✓ Installed {home(c, ".local/bin/uv")}", f"✓ Installed {home(c, ".local/bin/uvx")}"])?
  xp.same("uv launcher", fresh.tree.get(".local/bin/uv")?, f"file 711 text:{UV}")?
  xp.same("uvx launcher", fresh.tree.get(".local/bin/uvx")?, f"file 711 text:{uvx}")?
  xp.same("uv record", fresh.tree.get(".local/state/dl/uv")?, "file 644 text:\"abc123\"\n")?
  xp.same("uvx record", fresh.tree.get(".local/state/dl/uvx")?, "file 644 text:\"abc123\"\n")?
  let download = f"↓ Downloading uv-{uv_target()?}.tar.gz ..."
  xp.same("restored", restored.stderr[0], download)?
  xp.same("refreshed", refreshed.stderr[0], download)?
  xp.same_json("repeat", repeat.stderr, ["· uv is current (0.9.0)"])?
  xp.same("reinstalled", reinstalled.stderr[0], download)?
  xp.same("record", home(c, ".local/state/dl/uv").read_text()?, "\"abc123\"\n")?
  xp.same_int("launcher mode", xp.mode_at(home(c, ".local/bin/uv"))?, 0o711)
}

proc uv_partial_install_with_unusable_second_member(c: xp.Case) -> Result[Unit, Error] {
  let asset = f"uv-{uv_target()?}"
  let first = kit.file(f"{asset}/uv", bytes_of(UV), 0o755)
  var rows: List[List[Any]] = [["missing", []], ["link to the first member", [kit.symlink(f"{asset}/uvx", "uv")]]]
  if applet.current_euid() != 0 { rows = rows.push(["unreadable", [kit.file(f"{asset}/uvx", bytes_of(UV), 0)]]) }
  for row in rows {
    fresh_home(c)?
    let _ = uv(c, [first] + row[1].require(List[kit.Member])?)?
    let outcome = run_tool(c, "uv", 1)?
    let label = kit.str_of(row[0])?
    xp.has(label, detail(outcome)?, "does not contain uvx")?
    xp.expect(f"✓ Installed {home(c, ".local/bin/uv")}" in outcome.stderr, f"{label}: uv was not installed")?
    xp.same(f"{label} binary", home(c, ".local/bin/uv").read_text()?, UV)?
    xp.same(f"{label} record", home(c, ".local/state/dl/uv").read_text()?, "\"abc123\"\n")?
    xp.expect(".local/bin/uvx" not in outcome.tree, f"{label}: uvx was installed")?
    xp.expect(".local/state/dl/uvx" not in outcome.tree, f"{label}: uvx was recorded")?
  }
  Ok()
}

proc uv_repeated_member_keeps_the_last_match(c: xp.Case) -> Result[Unit, Error] {
  let asset = f"uv-{uv_target()?}"
  let _ = uv(c, [kit.file(f"{asset}/uv", bytes_of("earlier"), 0o755), kit.file(f"{asset}/uvx", bytes_of(UV), 0o755), kit.file(f"{asset}/uv", bytes_of(UV), 0o755)])?
  let _ = single(c, "uv", 0)?
  xp.same("binary", home(c, ".local/bin/uv").read_text()?, UV)
}

proc uv_refuses_a_bad_gzip_trailer(c: xp.Case) -> Result[Unit, Error] {
  let asset = f"uv-{uv_target()?}"
  let whole = packed(c, uv_pair(asset), "gz")?
  let at = whole.len() - 8
  let byte = bytes.unpack_le(whole, 1, at)?
  let corrupt = bytes.concat([whole[..at], bytes.from_ints([if byte % 2 == 1 { byte - 1 } else { byte + 1 }])?, whole[at + 1..]])
  let _ = uv(c, null, UvShape(served: corrupt, sums: f"{digest(corrupt)}  {asset}.tar.gz\n"))?
  fresh_home(c)?
  let outcome = run_tool(c, "uv", 1)?
  xp.has("trailer", detail(outcome)?, "does not contain uv")?
  xp.expect(".local/bin/uv" not in outcome.tree, "uv was installed")?
  xp.expect(".local/state/dl/uv" not in outcome.tree, "uv was recorded")
}

proc uv_prepare(c: xp.Case, which: Str) -> Result[Unit, Error] {
  let target = uv_target()?
  let url = uv_url("0.9.0")?
  let asset = f"uv-{target}"
  let script = bytes_of(UV)
  match which {
    "empty_feed" => put(c, UV_FEED, atom("astral-sh/uv", []))
    "refused_feed" => {
      let _ = uv(c)?
      refuse(c, UV_FEED)
    }
    "no_etag" => { let _ = uv(c, null, UvShape(etag: null))? }
    "refused_archive" => {
      let _ = uv(c)?
      refuse(c, url)
    }
    "blank_etag" => {
      let _ = uv(c)?
      put(c, url, packed(c, uv_pair(asset), "gz")?, {ETag: "  "})
    }
    "lowercase_etag" => {
      let _ = uv(c)?
      put(c, url, packed(c, uv_pair(asset), "gz")?, {etag: "\"lower\""})?
      refuse(c, url + ".sha256")
    }
    "empty_sums" => { let _ = uv(c, null, UvShape(sums: ""))? }
    "zero_sums" => { let _ = uv(c, null, UvShape(sums: f"{repeated("0", 64)}  {asset}.tar.gz\n"))? }
    "short_sums" => { let _ = uv(c, null, UvShape(sums: f"abc  {asset}.tar.gz\n"))? }
    "other_name" => { let _ = uv(c, null, UvShape(sums: f"{digest(packed(c, uv_pair(asset), "gz")?)}  other.tar.gz\n"))? }
    "no_uv" => { let _ = uv(c, [kit.file(f"{asset}/uvx", script, 0o755)])? }
    "no_uvx" => { let _ = uv(c, [kit.file(f"{asset}/uv", script, 0o755)])? }
    "uvx_directory" => { let _ = uv(c, [kit.file(f"{asset}/uv", script, 0o755), kit.dir(f"{asset}/uvx", 0o755)])? }
    "other_top" => { let _ = uv(c, [kit.file("other/uv", script), kit.file("other/uvx", script)])? }
    else => xp.fail(f"unknown uv case {which}")
  }
}

proc uv_unchecked_and_download_refusals(c: xp.Case) -> Result[Unit, Error] {
  let none = "no release found"
  let unavailable = "is not available in 0.9.0"
  let mismatch = "checksum mismatch"
  let rows = [["empty_feed", none], ["refused_feed", none], ["no_etag", unavailable], ["refused_archive", unavailable], ["blank_etag", unavailable],
              ["lowercase_etag", "checksum download failed"], ["empty_sums", mismatch], ["zero_sums", mismatch], ["short_sums", mismatch], ["other_name", mismatch],
              ["no_uv", "does not contain uv"], ["no_uvx", "does not contain uvx"], ["uvx_directory", "does not contain uvx"], ["other_top", "does not contain uv"]]
  for row in rows {
    clear_urls(c)?
    fresh_home(c)?
    uv_prepare(c, row[0])?
    let outcome = run_tool(c, "uv", 1)?
    xp.check(c.fixture, as_map(outcome))?
    xp.has(row[0], detail(outcome)?, row[1])?
  }
  Ok()
}

proc bad_macho() -> Result[Bytes, Error] {
  let head = bytes.from_ints([207, 250, 237, 254, 12, 0, 0, 1, 0, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 0, 16, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 255, 255, 255, 255])?
  Ok(bytes.concat([head, bytes_of(repeated("x", 100))]))
}

proc uv_codesign_failure(c: xp.Case) -> Result[Unit, Error] {
  kit.script(c, "bin/codesign", "#!/bin/sh\nexit 1\n")?
  let asset = f"uv-{uv_target()?}"
  let _ = uv(c, [kit.file(f"{asset}/uv", bad_macho()?, 0o755), kit.file(f"{asset}/uvx", bytes_of(UV), 0o755)])?
  let outcome = single(c, "uv", 1)?
  let expected = regex.compile("^InstallError: command failed \\([0-9]+\\): codesign -fs - .*/\\.local/bin/<stage>$")?
  xp.expect(expected.matches(detail(outcome)?), f"unexpected codesign failure: {detail(outcome)?}")
}

proc stage_managed_node(c: xp.Case, mode: Int) -> Result[Path, Error] {
  let managed = fp"{c.root}/home/.local/share/nodejs/current/bin"
  managed.mkdir(parents: true)?
  kit.put(fp"{managed}/node", "#!/bin/sh\nexit 0\n", mode)?
  let seen = fp"{c.root}/seen"
  if xp.kind_at(seen) != "" { seen.unlink()? }
  Ok(managed)
}

proc path_run(c: xp.Case, mode: Int) -> Result[Path, Error] {
  fresh_home(c)?
  let managed = stage_managed_node(c, mode)?
  let outcomes = [run_tool(c, "zig")?, run_tool(c, "node-build")?]
  let paths = kit.lines_of(fp"{c.root}/seen".read_text()?)
  var observed: List[Any] = []
  observed = observed.push(maps(outcomes))
  observed = observed.push(paths)
  xp.check(c.fixture, observed)?
  xp.same_int("path lines", paths.len(), 4)?
  Ok(managed)
}

proc commands_run_with_the_managed_node_on_the_path(c: xp.Case) -> Result[Unit, Error] {
  let recorder = "#!/bin/sh\nprintf \"%s\\n\" \"$PATH\" >> \"$HOME/../seen\"\n"
  let script = ZIG.replace("#!/bin/sh\n", with: recorder)
  let _ = zig(c, zig_members(c, ZigShape(script: script))?)?
  let _ = node(c, [kit.file("node/bin/node", bytes_of(NODE.replace("#!/bin/sh\n", with: recorder)), 0o755)])?
  let managed = path_run(c, 0o755)?
  var paths = kit.lines_of(fp"{c.root}/seen".read_text()?)
  xp.expect([each for each in paths if each.starts_with(f"{managed}:")].len() == paths.len(), "a run did not put the managed node first")?
  let inert = path_run(c, 0o644)?
  paths = kit.lines_of(fp"{c.root}/seen".read_text()?)
  xp.expect([each for each in paths if inert.display() in each].len() == 0, "an inert node reached the path")
}

proc pin_tool(c: xp.Case, tool: Str, repository: Str, tag: Str, asset: Str, sha256: Str) -> Result[Unit, Error] {
  let location = fp"{c.root}/build.pin.json"
  var document: Map[Any] = {schema: 1, tools: {}}
  if xp.has_file(location) { document = json.read(location)?.require(Map[Any])? }
  var tools = document.get("tools")?.require(Map[Any])?
  var assets: Map[Any] = {}
  assets = assets.set(triple()?, {name: asset, sha256: sha256})
  tools = tools.set(tool, {repository: repository, tag: tag, assets: assets})
  json.write(location, document.set("tools", tools))?
  Ok()
}

proc node_build_and_uv_pins_ignore_newer_releases(c: xp.Case) -> Result[Unit, Error] {
  let held = node(c)?
  let newer_members = [kit.file("node/bin/node", bytes_of(NODE + "# newer\n"), 0o755), kit.file("node/LICENSE", bytes_of("license\n"))]
  let _ = release(c, "laputa-systems/node-build", "node", "20.1.0", packed(c, newer_members)?, Served(tag: OTHER_TAG))?
  node_feed(c, [OTHER_TAG, TAG])?
  pin_tool(c, "node-build", "laputa-systems/node-build", TAG, held.name, held.sha256)?
  fresh_home(c)?
  let installed = run_tool(c, "node-build")?
  xp.same_json("node-build state", states_of([installed])?, ["applied"])?
  xp.expect(xp.kind_at(home(c, f".local/share/node-build/{TAG}")) == "dir", "the pinned node-build release was not installed")?
  xp.expect(xp.kind_at(home(c, f".local/share/node-build/{OTHER_TAG}")) == "", "a newer node-build release was installed over the pin")?

  let old_bundle = uv(c)?
  let asset = f"uv-{uv_target()?}"
  let newer_pair = packed(c, uv_pair(asset, UV + "# newer\n"), "gz")?
  put(c, UV_FEED, atom("astral-sh/uv", ["0.9.1", "0.9.0"]))?
  put(c, uv_url("0.9.1")?, newer_pair, {ETag: "\"def456\""})?
  put(c, uv_url("0.9.1")? + ".sha256", bytes_of(f"{digest(newer_pair)}  {asset}.tar.gz\n"))?
  pin_tool(c, "uv", "astral-sh/uv", "0.9.0", f"{asset}.tar.gz", digest(old_bundle))?
  fresh_home(c)?
  let uv_installed = run_tool(c, "uv")?
  xp.same_json("uv state", states_of([uv_installed])?, ["applied"])?
  xp.expect(home(c, ".local/bin/uv").read_text()?.starts_with(UV), "a newer uv release was installed over the pin")?
  Ok()
}

proc zig_and_node_build_retain_two_releases(c: xp.Case) -> Result[Unit, Error] {
  let _ = zig(c)?
  let _ = node(c)?
  fresh_home(c)?
  let releases = home(c, ".local/share/zig/releases")
  var seeded: List[Path] = []
  for letter in ["a", "b", "d"] {
    let dir = fp"{releases}/release-{repeated(letter, 40)}-{triple()?}"
    dir.mkdir(parents: true)?
    seeded = seeded.push(dir)
  }
  let installed = run_tool(c, "zig")?
  xp.same_json("zig state", states_of([installed])?, ["applied"])?
  xp.expect(xp.kind_at(seeded[0]) == "", "the oldest zig release was not pruned")?
  xp.expect(xp.kind_at(seeded[1]) == "", "the second-oldest zig release was not pruned")?
  xp.expect(xp.kind_at(seeded[2]) == "dir", "the newest previous zig release was not kept")?
  let node_root = home(c, ".local/share/node-build")
  var old: List[Path] = []
  for letter in ["a", "b", "d"] {
    let dir = fp"{node_root}/release-{repeated(letter, 40)}"
    dir.mkdir(parents: true)?
    old = old.push(dir)
  }
  let built = run_tool(c, "node-build")?
  xp.same_json("node-build state", states_of([built])?, ["applied"])?
  xp.expect(xp.kind_at(old[0]) == "" and xp.kind_at(old[1]) == "", "old node-build releases were not pruned")?
  xp.expect(xp.kind_at(old[2]) == "dir", "the newest previous node-build release was not kept")
}

proc tool_children_do_not_inherit_provisioning_secrets(c: xp.Case) -> Result[Unit, Error] {
  let recorder = r"""#!/bin/sh
printf '%s/%s\n' "${TS_AUTHKEY-unset}" "${GH_TOKEN-unset}" >> "$HOME/../seen"
"""
  let _ = node(c, [kit.file("node/bin/node", bytes_of(NODE.replace("#!/bin/sh\n", with: recorder)), 0o755)])?
  kit.set_env(c, "TS_AUTHKEY", "ts-secret")?
  kit.set_env(c, "GH_TOKEN", "gh-secret")?
  fresh_home(c)?
  let outcome = run_tool(c, "node-build")?
  xp.same_json("state", states_of([outcome])?, ["applied"])?
  let seen = kit.lines_of(fp"{c.root}/seen".read_text()?)
  xp.expect(seen.len() > 0, "the installer child did not run")
  xp.same_json("child secrets", [each for each in seen if each != "unset/unset"], [])
}

proc uv_record_is_the_stripped_etag(c: xp.Case) -> Result[Unit, Error] {
  let _ = uv(c, null, UvShape(etag: "  \"padded\"  "))?
  let _ = single(c, "uv", 0)?
  xp.same("record", home(c, ".local/state/dl/uv").read_text()?, "\"padded\"\n")
}

proc replay(c: xp.Case, name: Str, document: Any, index: Int, observation: Any) -> Result[Unit, Error] {
  let directory = fp"{c.scratch}/corrupted-{index}"
  directory.mkdir(parents: true)?
  for host in ["darwin", "linux"] { fp"{directory}/{name}.{host}.json".write(json.encode([document])?)? }
  let fixture = xp.open_fixture(MODULE, name, c.root, fp"{c.scratch}/corrupted-{index}-observed", directory)?
  xp.check(fixture, observation)
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  let name = f"{CLASS}.test_uv_record_is_the_stripped_etag_like_python"
  let source = xp.open_fixture(MODULE, name, c.root, fp"{c.scratch}/source-observed")?
  let recorded = (source.recorded ?? []).require(List[Any])?
  let _ = uv(c, null, UvShape(etag: "  \"padded\"  "))?
  fresh_home(c)?
  let observation = as_map(run_tool(c, "uv")?)
  replay(c, name, recorded[0], 0, observation)?
  let changes = kit.corruptions(recorded[0])?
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

proc uv_identity_ignores_the_body_of_a_server_that_ignores_range(c: xp.Case) -> Result[Unit, Error] {
  let bundle = uv(c)?
  let url = uv_url("0.9.0")?
  fresh_home(c)?
  let fresh = run_tool(c, "uv")?
  var runs = [fresh]
  for size in [128 * 1024, 4 * 1024 * 1024 * 1024 + 1] {
    let body = fp"{c.scratch}/unranged-{size}"
    body.write("")?
    body.truncate(size)?
    kit.offer(c, with_header(url, body, {ETag: "\"abc123\""}))?
    runs = runs.push(run_tool(c, "uv")?)
  }
  put(c, url, bundle, {ETag: "\"abc123\""})?
  xp.check(c.fixture, maps(runs))?
  for repeat in runs[1..] { xp.same_json("repeat", repeat.stderr, ["· uv is current (0.9.0)"])? }
  Ok()
}

proc probe_reads_a_bounded_body_and_falls_back_to_head_past_it(c: xp.Case) -> Result[Unit, Error] {
  let directory = fp"{c.scratch}/probe"
  directory.mkdir(parents: true)?
  let names = ["short", "limit", "over", "large"]
  let sizes = [10, 65536, 65537, 4 * 1024 * 1024 * 1024 + 1]
  var served: Map[Any] = {}
  var index = 0
  for name in names {
    let body = fp"{directory}/probe-{name}"
    body.write("")?
    body.truncate(sizes[index])?
    served = served.set(f"https://example.test/{name}", {path: body.display(), etag: "\"served\""})
    index += 1
  }
  served = served.set("https://example.test/over-ranged-only", {path: fp"{directory}/probe-over".display(), etag: "\"served\"", status_unranged: 500})
  served = served.set("https://example.test/missing", {status: 404})
  json.write(fp"{directory}/offline-urls.json", served)?
  let urls = [f"https://example.test/{name}" for name in names] + ["https://example.test/over-ranged-only", "https://example.test/missing"]
  kit.private_cache()?
  let ran = xp.run_script(fp"{xp.source()?}/test_probe_driver.xsh", urls, xp.environment(directory, {})?, directory, limit: 60s)?
  xp.same_int("probe status", ran.code, 0)?
  xp.same_json("probes", kit.lines_of(ran.out), ["ok 200 10 \"served\"", "ok 200 65536 \"served\"", "ok 200 0 \"served\"", "ok 200 0 \"served\"", "ok 200 0 \"served\"", "err HTTP status 404"])
}

proc uv_keeps_an_installed_launcher(c: xp.Case) -> Result[Unit, Error] {
  fresh_home(c)?
  let _ = uv(c)?
  let fresh = run_tool(c, "uv")?
  home(c, ".local/bin/uvx").unlink()?
  put(c, UV_FEED, atom("astral-sh/uv", []))?
  let kept = run_tool(c, "uv")?
  xp.check(c.fixture, maps([fresh, kept]))?
  xp.same_json("stderr", kept.stderr, ["! Warning: keeping installed uv (no release found; will retry next run)"])?
  xp.same("state", state_of(kept)?, "current")
}

proc zig_node_build_and_uv_probe_reports(c: xp.Case) -> Result[Unit, Error] {
  let _ = zig(c)?
  let _ = node(c)?
  let _ = uv(c)?
  fresh_home(c)?
  let names = ["zig", "node-build", "uv"]
  var applied: List[Seen] = []
  for name in names { applied = applied.push(run_tool(c, name)?) }
  for name in names { home(c, f".local/bin/{name}").unlink()? }
  let ran = kit.sync_with(c, ["tools", "zig", "node-build", "uv", "--json"], 0)?
  let rows = kit.lines_of(ran.out)
  let reinstalled = json.decode(rows[rows.len() - 1])?.require(Map[Any])?.get("tasks")?.require(List[Any])?
  xp.check(c.fixture, [maps(applied), reinstalled])?
  xp.same_json("applied", states_of(applied)?, ["applied", "applied", "applied"])?
  var states: List[Str] = []
  for task in reinstalled { states = states.push(task.require(Map[Any])?.get("state")?.require(Str)?) }
  xp.same_json("reinstalled", states, ["applied", "applied", "applied"])
}

proc supported() -> Result[Bool, Error] {
  let name = triple()?
  Ok(name == "aarch64-apple-darwin" or name == "x86_64-unknown-linux-musl")
}

proc cases() -> Result[List[Str], Error] {
  let hosted = kit.on_linux()?
  let released = supported()?
  var found: List[Str] = []
  found = found.push("XshToolsBundlesTests.test_zig_install_cached_reuse_and_unverified_refusal_match_python")
  found = found.push("XshToolsBundlesTests.test_zig_reuse_reselects_a_stale_state_or_current_link_like_python")
  found = found.push("XshToolsBundlesTests.test_zig_reinstall_over_current_links_writes_a_fresh_receipt_like_python")
  found = found.push("XshToolsBundlesTests.test_zig_state_record_matches_python_metadata")
  found = found.push("XshToolsBundlesTests.test_zig_cached_reuse_requires_the_ownership_proof_like_python")
  found = found.push("XshToolsBundlesTests.test_zig_identity_and_smoke_failures_match_python")
  found = found.push("XshToolsBundlesTests.test_zig_release_listing_manifest_and_download_refusals_match_python")
  found = found.push("XshToolsBundlesTests.test_zig_keeps_an_installed_release_when_the_listing_is_missing_like_python")
  found = found.push("XshToolsBundlesTests.test_zig_managed_layout_refusals_match_python")
  found = found.push("XshToolsBundlesTests.test_zig_lock_problems_match_python")
  found = found.push("XshToolsBundlesTests.test_zig_lock_with_a_short_digest_is_unchecked_like_python")
  if released { found = found.push("XshToolsBundlesTests.test_node_build_install_and_reuse_match_python") }
  if released { found = found.push("XshToolsBundlesTests.test_node_build_picks_the_first_listed_candidate_like_python") }
  if released { found = found.push("XshToolsBundlesTests.test_node_build_release_discovery_refusals_match_python") }
  if released { found = found.push("XshToolsBundlesTests.test_node_build_tries_only_five_candidates_like_python") }
  if released { found = found.push("XshToolsBundlesTests.test_node_build_keeps_an_installed_launcher_when_unchecked_like_python") }
  if released { found = found.push("XshToolsBundlesTests.test_node_build_manifest_download_and_archive_refusals_match_python") }
  if released { found = found.push("XshToolsBundlesTests.test_node_build_existing_release_directory_matches_python") }
  found = found.push("XshToolsBundlesTests.test_uv_install_and_current_match_python")
  found = found.push("XshToolsBundlesTests.test_uv_partial_install_with_unusable_second_member")
  found = found.push("XshToolsBundlesTests.test_uv_repeated_member_keeps_the_last_match")
  found = found.push("XshToolsBundlesTests.test_uv_refuses_a_bad_gzip_trailer_despite_matching_release_digest")
  found = found.push("XshToolsBundlesTests.test_uv_unchecked_and_download_refusals_match_python")
  if !hosted { found = found.push("XshToolsBundlesTests.test_uv_codesign_failure_matches_python") }
  if released { found = found.push("XshToolsBundlesTests.test_commands_run_with_the_managed_node_on_the_path_like_python") }
  if released { found = found.push("XshToolsBundlesTests.test_tool_children_do_not_inherit_provisioning_secrets") }
  if released { found = found.push("XshToolsBundlesTests.test_zig_and_node_build_retain_two_releases") }
  if released { found = found.push("XshToolsBundlesTests.test_node_build_and_uv_pins_ignore_newer_releases") }
  found = found.push("XshToolsBundlesTests.test_uv_record_is_the_stripped_etag_like_python")
  found = found.push("XshToolsBundlesTests.test_uv_identity_ignores_the_body_of_a_server_that_ignores_range")
  found = found.push("XshToolsBundlesTests.test_probe_reads_a_bounded_body_and_falls_back_to_head_past_it")
  found = found.push("XshToolsBundlesTests.test_uv_keeps_an_installed_launcher_when_unchecked_like_python")
  if released { found = found.push("XshToolsBundlesTests.test_zig_node_build_and_uv_probe_reports_match_python") }
  Ok(found)
}

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  kit.setup(c)?
  kit.set_env(c, "SYNC_VERBOSE", "1")?
  if kit.on_linux()? { sync_ownership.set_directory_mode(c.root, 0o2700)? }
  match c.name {
    "XshToolsBundlesTests.test_zig_install_cached_reuse_and_unverified_refusal_match_python" => zig_install_cached_reuse_and_unverified_refusal(c)
    "XshToolsBundlesTests.test_zig_reuse_reselects_a_stale_state_or_current_link_like_python" => zig_reuse_reselects(c)
    "XshToolsBundlesTests.test_zig_reinstall_over_current_links_writes_a_fresh_receipt_like_python" => zig_reinstall_over_current_links(c)
    "XshToolsBundlesTests.test_zig_state_record_matches_python_metadata" => zig_state_record(c)
    "XshToolsBundlesTests.test_zig_cached_reuse_requires_the_ownership_proof_like_python" => zig_cached_reuse_requires_the_ownership_proof(c)
    "XshToolsBundlesTests.test_zig_identity_and_smoke_failures_match_python" => zig_identity_and_smoke_failures(c)
    "XshToolsBundlesTests.test_zig_release_listing_manifest_and_download_refusals_match_python" => zig_release_listing_manifest_and_download_refusals(c)
    "XshToolsBundlesTests.test_zig_keeps_an_installed_release_when_the_listing_is_missing_like_python" => zig_keeps_an_installed_release_when_the_listing_is_missing(c)
    "XshToolsBundlesTests.test_zig_managed_layout_refusals_match_python" => zig_managed_layout_refusals(c)
    "XshToolsBundlesTests.test_zig_lock_problems_match_python" => zig_lock_problems(c)
    "XshToolsBundlesTests.test_zig_lock_with_a_short_digest_is_unchecked_like_python" => zig_lock_with_a_short_digest_is_unchecked(c)
    "XshToolsBundlesTests.test_node_build_install_and_reuse_match_python" => node_build_install_and_reuse(c)
    "XshToolsBundlesTests.test_node_build_picks_the_first_listed_candidate_like_python" => node_build_picks_the_first_listed_candidate(c)
    "XshToolsBundlesTests.test_node_build_release_discovery_refusals_match_python" => node_build_release_discovery_refusals(c)
    "XshToolsBundlesTests.test_node_build_tries_only_five_candidates_like_python" => node_build_tries_only_five_candidates(c)
    "XshToolsBundlesTests.test_node_build_keeps_an_installed_launcher_when_unchecked_like_python" => node_build_keeps_an_installed_launcher(c)
    "XshToolsBundlesTests.test_node_build_manifest_download_and_archive_refusals_match_python" => node_build_manifest_download_and_archive_refusals(c)
    "XshToolsBundlesTests.test_node_build_existing_release_directory_matches_python" => node_build_existing_release_directory(c)
    "XshToolsBundlesTests.test_uv_install_and_current_match_python" => uv_install_and_current(c)
    "XshToolsBundlesTests.test_uv_partial_install_with_unusable_second_member" => uv_partial_install_with_unusable_second_member(c)
    "XshToolsBundlesTests.test_uv_repeated_member_keeps_the_last_match" => uv_repeated_member_keeps_the_last_match(c)
    "XshToolsBundlesTests.test_uv_refuses_a_bad_gzip_trailer_despite_matching_release_digest" => uv_refuses_a_bad_gzip_trailer(c)
    "XshToolsBundlesTests.test_uv_unchecked_and_download_refusals_match_python" => uv_unchecked_and_download_refusals(c)
    "XshToolsBundlesTests.test_uv_codesign_failure_matches_python" => uv_codesign_failure(c)
    "XshToolsBundlesTests.test_commands_run_with_the_managed_node_on_the_path_like_python" => commands_run_with_the_managed_node_on_the_path(c)
    "XshToolsBundlesTests.test_tool_children_do_not_inherit_provisioning_secrets" => tool_children_do_not_inherit_provisioning_secrets(c)
    "XshToolsBundlesTests.test_zig_and_node_build_retain_two_releases" => zig_and_node_build_retain_two_releases(c)
    "XshToolsBundlesTests.test_node_build_and_uv_pins_ignore_newer_releases" => node_build_and_uv_pins_ignore_newer_releases(c)
    "XshToolsBundlesTests.test_uv_record_is_the_stripped_etag_like_python" => uv_record_is_the_stripped_etag(c)
    "XshToolsBundlesTests.test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    "XshToolsBundlesTests.test_uv_identity_ignores_the_body_of_a_server_that_ignores_range" => uv_identity_ignores_the_body_of_a_server_that_ignores_range(c)
    "XshToolsBundlesTests.test_probe_reads_a_bounded_body_and_falls_back_to_head_past_it" => probe_reads_a_bounded_body_and_falls_back_to_head_past_it(c)
    "XshToolsBundlesTests.test_uv_keeps_an_installed_launcher_when_unchecked_like_python" => uv_keeps_an_installed_launcher(c)
    "XshToolsBundlesTests.test_zig_node_build_and_uv_probe_reports_match_python" => zig_node_build_and_uv_probe_reports(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

const REPLAY_CASES = ["XshToolsBundlesTests.test_a_corrupted_fixture_fails_the_replay"]

exit xp.suite(MODULE, [name for name in cases()? if name not in REPLAY_CASES], REPLAY_CASES, dispatch, args)
