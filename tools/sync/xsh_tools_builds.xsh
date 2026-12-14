##! Servers and archive builders for the archive-bundle tools tests: ssh and oxish build releases, ffmpeg runtimes, bctl behind a fake gh, and the single-binary fastermod release.
##!
##! Every server writes under the case root through xsh_tools_rig, so a test's served URLs, fake commands and platform live in files that survive between the procs of one case.

use xsh_prepared as xp
use xsh_tools_rig as rig

## The source revision the first served build release names.
export const SHA = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
## The source revision of a second served build release.
export const OTHER = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
## The repository that publishes ssh and oxish build releases.
export const BUILD = "laputa-systems/ssh-build"
## The repository that publishes ffmpeg runtime releases.
export const FFMPEG = "laputa-systems/ffmpeg-build"
## The first ffmpeg runtime release tag.
export const R1 = "release-1111111111111111111111111111111111111111"
## The second ffmpeg runtime release tag.
export const R2 = "release-2222222222222222222222222222222222222222"
## The third ffmpeg runtime release tag.
export const R3 = "release-3333333333333333333333333333333333333333"
## A digest of sixty-four zeros.
export const ZEROS = "0000000000000000000000000000000000000000000000000000000000000000"
## A digest of sixty-four ones.
export const ONES = "1111111111111111111111111111111111111111111111111111111111111111"
## The commands an ssh build archive holds.
export const SSH_COMMANDS = ["ssh", "ssh-keygen", "ssh-agent", "ssh-add", "sftp", "scp"]
## The commands an oxish build archive holds, below bin/.
export const OXISH_COMMANDS = ["oxish-server", "oxish-session"]
const LIBRARIES = ["libavcodec", "libavdevice", "libavfilter", "libavformat", "libavutil", "libswresample", "libswscale"]
const MAJORS: Map[Int] = {libavcodec: 63, libavdevice: 63, libavfilter: 12, libavformat: 63, libavutil: 61, libswresample: 7, libswscale: 10}

## The UTF-8 bytes of text.
export proc bytes_of(text: Str) -> Bytes {
  bytes.from_text(text)
}

## The SHA-256 of data in hex.
export proc digest(data: Bytes) -> Str {
  hash.sha256(data).hex()
}

## A shell script that prints the tool and version it stands for.
export proc program(tool: Str, version: Str) -> Bytes {
  bytes_of("#!/bin/sh\nprintf '%s\\n' '" + tool + " " + version + "'\n")
}

## text repeated count times.
export proc repeated(text: Str, count: Int) -> Str {
  var found = ""
  for _ in range(count) { found += text }
  found
}

proc le(value: Int, width: Int) -> Result[Bytes, Error] {
  bytes.pack_le(value, width)
}

proc elf_library(soname: Str) -> Result[Bytes, Error] {
  let strtab = bytes.concat([bytes.zero(1)?, bytes_of(soname), bytes.zero(1)?])
  let dynamic_offset = 64 + 2 * 56
  let strtab_offset = dynamic_offset + 64
  let total = strtab_offset + strtab.len()
  let header = bytes.concat([rig.octets([127, 69, 76, 70, 2, 1, 1, 0])?, bytes.zero(8)?, le(3, 2)?, le(183, 2)?, le(1, 4)?, le(0, 8)?, le(64, 8)?, le(0, 8)?,
                             le(0, 4)?, le(64, 2)?, le(56, 2)?, le(2, 2)?, le(0, 2)?, le(0, 2)?, le(0, 2)?])
  let load = bytes.concat([le(1, 4)?, le(5, 4)?, le(0, 8)?, le(0, 8)?, le(0, 8)?, le(total, 8)?, le(total, 8)?, le(4096, 8)?])
  let dynamic = bytes.concat([le(2, 4)?, le(6, 4)?, le(dynamic_offset, 8)?, le(dynamic_offset, 8)?, le(dynamic_offset, 8)?, le(64, 8)?, le(64, 8)?, le(8, 8)?])
  let entries = bytes.concat([le(5, 8)?, le(strtab_offset, 8)?, le(10, 8)?, le(strtab.len(), 8)?, le(14, 8)?, le(1, 8)?, le(0, 8)?, le(0, 8)?])
  Ok(bytes.concat([header, load, dynamic, entries, strtab]))
}

proc macho_library(install_name: Str) -> Result[Bytes, Error] {
  let raw = bytes.concat([bytes_of(install_name), bytes.zero(1)?])
  let name = bytes.concat([raw, bytes.zero((8 - raw.len() % 8) % 8)?])
  let command = bytes.concat([le(13, 4)?, le(24 + name.len(), 4)?, le(24, 4)?, le(0, 4)?, le(0, 4)?, le(0, 4)?, name])
  Ok(bytes.concat([le(4277009103, 4)?, le(16777228, 4)?, le(0, 4)?, le(6, 4)?, le(1, 4)?, le(command.len(), 4)?, le(0, 4)?, le(0, 4)?, command]))
}

## One extra member of a runtime archive: kind is "file", "link", "hardlink", "fifo" or "raw"; raw members keep their name as written.
export type Extra = {name: Str, kind: Str, text: Str}

## An ffmpeg runtime release as the build repository publishes it, and what a test changes about it.
export type Runtime = {os: Str, tag: Str, upstream: Str, release_overrides: Map[Any] = {}, overrides: Map[Any] = {}, programs: Map[Str] = {}, identity: Map[Str] = {},
                       manifest_sha: Map[Str] = {}, omit: List[Str] = [], extra: List[Extra] = [], bundled: List[Str] = [], corrupt: List[Str] = []}

## The platform triple a platform name installs for; "linux-aarch64" names the Linux arm64 host.
export proc triple_of(os_name: Str) -> Str {
  if os_name == "darwin" { return "aarch64-apple-darwin" }
  if os_name == "linux-aarch64" { return "aarch64-unknown-linux-musl" }
  "x86_64-unknown-linux-musl"
}

## The default ffmpeg runtime spec for a platform, release tag and upstream version.
export proc runtime(os_name: Str, tag: Str, upstream: Str) -> Runtime {
  var programs: Map[Str] = {}
  for name in ["ffmpeg", "ffprobe"] {
    programs = programs.set(name, "#!/bin/sh\nprintf '" + name + " %s\\n' \"$*\" >> \"$HOME/../commands.log\"\nexit 0\n")
  }
  Runtime(os: os_name, tag: tag, upstream: upstream, programs: programs)
}

## Whether the runtime ships as a build-repository release (tag release-COMMIT) rather than a dated one.
export proc build_tag(spec: Runtime) -> Bool {
  spec.tag.starts_with("release-")
}

## The directory name a runtime archive holds its files in.
export proc top_of(spec: Runtime) -> Str {
  if build_tag(spec) { f"ffmpeg-runtime-{spec.upstream}-{triple_of(spec.os)}" } else { f"ffmpeg-{spec.upstream}+{spec.tag}-{triple_of(spec.os)}-runtime" }
}

## The runtime archive file name.
export proc asset_of(spec: Runtime) -> Str {
  if build_tag(spec) { top_of(spec) + ".tar.xz" } else { top_of(spec) + ".tar.gz" }
}

## The release manifest file name of a runtime.
export proc manifest_name(spec: Runtime) -> Str {
  f"ffmpeg-runtime-{spec.upstream}-{triple_of(spec.os)}.manifest.json"
}

proc quoted(text: Str) -> Result[Str, Error] {
  Ok(json.encode(text)?)
}

## Python's json.dumps of a value: ", " and ": " separators, map keys sorted.
export proc dumps(value: Any) -> Result[Str, Error] {
  match value.require(Map[Any]) {
    Ok(found) => {
      var parts: List[Str] = []
      let ordered = found.keys() |> sort() |> collect()
      for key in ordered { parts = parts.push(quoted(key)? + ": " + dumps(found.get(key)?)?) }
      return Ok("{" + parts.join(separator: ", ") + "}")
    }
    Err(_) => {}
  }
  match value.require(List[Any]) {
    Ok(items) => {
      var parts: List[Str] = []
      for item in items { parts = parts.push(dumps(item)?) }
      return Ok("[" + parts.join(separator: ", ") + "]")
    }
    Err(_) => {}
  }
  Ok(json.encode(value)?)
}

proc library_files(spec: Runtime, name: Str) -> Result[List[Any], Error] {
  let major = MAJORS.get(name)?
  if spec.os == "darwin" {
    let links: List[Str] = [f"lib/{name}.{major}.dylib", f"lib/{name}.dylib"]
    return Ok([f"lib/{name}.{major}.1.102.dylib", links, f"@rpath/{name}.{major}.dylib"])
  }
  let links: List[Str] = [f"lib/{name}.so.{major}", f"lib/{name}.so"]
  Ok([f"lib/{name}.so.{major}.1.102", links, f"{name}.so.{major}"])
}

pure basename(location: Str) -> Str {
  let parts = location.split("/")
  parts[parts.len() - 1]
}

proc list_json(items: List[Str]) -> Result[Str, Error] {
  let quoted_items = [quoted(item)? for item in items]
  Ok("[" + quoted_items.join(separator: ", ") + "]")
}

## The runtime archive bytes and the manifest text it carries, as Python's builder wrote them.
export proc runtime_members(spec: Runtime) -> Result[List[rig.Member], Error] {
  let key = if spec.os == "darwin" { "install_name" } else { "soname" }
  let top = top_of(spec)
  var members: List[rig.Member] = [rig.dir(top, 0o755)]
  var libraries: List[Str] = []
  var shown: List[Str] = []
  for name in LIBRARIES {
    let found = library_files(spec, name)?
    let file = found[0].require(Str)?
    let links = found[1].require(List[Str])?
    let expected = found[2].require(Str)?
    let identity = spec.identity.get(name) ?? expected
    let data = if spec.os == "darwin" { macho_library(identity)? } else { elf_library(identity)? }
    let sum = spec.manifest_sha.get(name) ?? digest(data)
    libraries = libraries.push(quoted(name)? + ": {\"file\": " + quoted(file)? + ", \"links\": " + list_json(links)? + ", \"" + key + "\": " + quoted(expected)? + ", \"sha256\": " + quoted(sum)? + "}")
    shown = shown.push(name)
    if name in spec.omit { continue }
    let payload = if name in spec.corrupt { bytes.concat([data, bytes_of("x")]) } else { data }
    members = members.push(rig.file(f"{top}/{file}", payload, 0o755))
    for link in links { members = members.push(rig.sym(f"{top}/{link}", basename(file), 0o755)) }
  }
  for name in spec.bundled {
    let file = f"lib/{name}.so.2"
    let data = elf_library(f"{name}.so.2")?
    libraries = libraries.push(quoted(name)? + ": {\"file\": " + quoted(file)? + ", \"links\": [], \"" + key + "\": " + quoted(f"{name}.so.2")? + ", \"sha256\": " + quoted(digest(data))? + "}")
    members = members.push(rig.file(f"{top}/{file}", data, 0o755))
  }
  let triple = triple_of(spec.os)
  var fields: Map[Str] = {
    libraries: "{" + libraries.join(separator: ", ") + "}",
    profile: "\"runtime\"",
    target: quoted(triple)?,
    sources: "{\"ffmpeg\": {\"version\": " + quoted(spec.upstream)? + "}}",
    producer: "{\"commit\": " + quoted(spec.tag.replace("release-", with: ""))? + ", \"repository\": " + quoted(FFMPEG)? + "}",
    release: "{\"archive\": " + quoted(asset_of(spec))? + "}",
  }
  for pair in spec.overrides { fields = fields.set(pair.key, dumps(pair.value)?) }
  var text: List[Str] = []
  for key_name in ["libraries", "profile", "target", "sources", "producer", "release"] { text = text.push(quoted(key_name)? + ": " + fields.get(key_name)?) }
  members = members.push(rig.file(f"{top}/share/ffmpeg-build/manifest.json", bytes_of("{" + text.join(separator: ", ") + "}"), 0o755))
  for pair in spec.programs { members = members.push(rig.file(f"{top}/bin/{pair.key}", bytes_of(pair.value), 0o755)) }
  for item in spec.extra {
    let full = if item.name.starts_with("/") or item.name.starts_with("..") or item.kind == "raw" { item.name } else { f"{top}/{item.name}" }
    match item.kind {
      "link" => { members = members.push(rig.sym(full, item.text, 0o755)) }
      "hardlink" => { members = members.push(rig.hard(full, item.text, 0o755)) }
      "fifo" => { members = members.push(rig.fifo(full)) }
      else => { members = members.push(rig.file(full, bytes_of(item.text), 0o755)) }
    }
  }
  Ok(members)
}

## The release manifest the build repository publishes beside the runtime archive.
export proc release_manifest_text(spec: Runtime) -> Result[Str, Error] {
  var found: Map[Any] = {schema_version: 1, product: "ffmpeg-runtime", version: spec.upstream, target: triple_of(spec.os), source_revision: spec.tag.replace("release-", with: "")}
  for pair in spec.release_overrides { found = found.set(pair.key, pair.value) }
  dumps(found)
}

## The compressed bytes of the runtime archive.
export proc runtime_archive(c: xp.Case, spec: Runtime) -> Result[Bytes, Error] {
  rig.packed(c, runtime_members(spec)?, if build_tag(spec) { .Xz } else { .Gzip })
}

## The platform last set, as "darwin" or "linux".
export proc platform_name(c: xp.Case) -> Result[Str, Error] {
  Ok(if rig.platform_of(c)? == .Darwin { "darwin" } else { "linux" })
}

## The case's platform triple.
export proc triple(c: xp.Case) -> Result[Str, Error] {
  Ok(triple_of(platform_name(c)?))
}

## The case's architecture name.
export proc arch(c: xp.Case) -> Result[Str, Error] {
  Ok(if platform_name(c)? == "darwin" { "aarch64" } else { "x86_64" })
}

## What a test changes about a served build release.
export type Build = {product: Str = "ssh", tag: Str = "release-" + SHA, version: Str = "1.2.3", etag: Str = "\"one\"", members: List[rig.Member]? = null, extension: Str = "tar.xz",
                     listed: Bool = true, sums_digest: Str = "", manifest: Str = "default", manifest_changes: Map[Any] = {}, manifest_raw: Str = "", feed: Bool = true,
                     tags: List[List[Str]]? = null, body: Bytes? = null, extra_sums: Map[Str] = {}, status_unranged: Int = 0}

## The member list Python's archived() builds for a build archive: the commands, below bin/ for oxish.
export proc commands_of(product: Str, version: Str) -> List[rig.Member] {
  let names = if product == "ssh" { SSH_COMMANDS } else { OXISH_COMMANDS }
  let prefix = if product == "ssh" { "" } else { "bin/" }
  [rig.file(prefix + name, program(name, version), 0o755) for name in names]
}

proc zip_member(each: rig.Member) -> rig.Member {
  if each.kind == .File { return {...each, mode: each.mode.bit_or(0o100000)} }
  if each.kind == .Dir { return {...each, mode: each.mode.bit_or(0o40000)} }
  each
}

## The members as a tar.xz or a zip.
export proc archived(c: xp.Case, members: List[rig.Member], extension: Str) -> Result[Bytes, Error] {
  if extension == "zip" { return rig.zip_pack([zip_member(each) for each in members]) }
  rig.packed(c, members, .Xz)
}

## Adds lines to the served SHA256SUMS of a release, keeping what it already lists.
export proc merge_sums(c: xp.Case, base: Str, lines: Map[Str]) -> Result[Unit, Error] {
  var known: Map[Str] = {}
  if let text = rig.served_text(c, f"{base}/SHA256SUMS")? {
    for line in rig.lines_of(text) {
      let parts = line.split("  ", maxsplit: 1)
      known = known.set(parts[1], parts[0])
    }
  }
  for pair in lines { known = known.set(pair.key, pair.value) }
  rig.sums(c, base, known)
}

## Serves a release of the ssh-build repository with its archive, manifest and SHA256SUMS; returns the archive name.
export proc build(c: xp.Case, options: Build = Build()) -> Result[Str, Error] {
  let host = triple(c)?
  if options.feed { rig.feed(c, BUILD, options.tags ?? [[options.tag, "2026-01-02T00:00:00Z"]])? }
  let stem = f"{options.product}-{options.version}-{host}"
  let asset = f"{stem}.{options.extension}"
  let content = options.members ?? commands_of(options.product, options.version)
  let packed = options.body ?? archived(c, content, options.extension)?
  let base = f"https://github.com/{BUILD}/releases/download/{options.tag}"
  var extra: Map[Any] = {etag: options.etag}
  if options.status_unranged != 0 { extra = extra.set("status_unranged", options.status_unranged) }
  rig.put(c, f"{base}/{asset}", packed, extra)?
  var described: Map[Any] = {schema_version: 1, product: options.product, version: options.version, target: host, source_revision: options.tag[8..options.tag.byte_len()]}
  for pair in options.manifest_changes { described = described.set(pair.key, pair.value) }
  let manifest_body = if options.manifest == "raw" { bytes_of(options.manifest_raw) } else { bytes_of(dumps(described)?) }
  var lines: Map[Str] = {}
  if options.listed { lines = lines.set(asset, if options.sums_digest != "" { options.sums_digest } else { digest(packed) }) }
  if options.manifest != "omit" {
    rig.put(c, f"{base}/{stem}.manifest.json", manifest_body)?
    lines = lines.set(f"{stem}.manifest.json", digest(manifest_body))
  }
  for pair in options.extra_sums { lines = lines.set(pair.key, pair.value) }
  merge_sums(c, base, lines)?
  Ok(asset)
}

## What a test changes about a served ffmpeg runtime release.
export type Ffmpeg = {tag: Str = R1, tags: List[List[Str]]? = null, feed: Bool = true, body: Bytes? = null, sums_digest: Str = "", sums: Bool = true, status: Int = 0,
                      version: Str = "9.0.2", listed: Bool = true, manifest: Str? = null, etag: Str = "\"one\"", extra_sums: Map[Str] = {}}

## Serves an ffmpeg-build runtime release: feed, archive, SHA256SUMS and release manifest; spec is the archive spec, already changed.
export proc ffmpeg_with(c: xp.Case, spec: Runtime, options: Ffmpeg = Ffmpeg()) -> Result[Runtime, Error] {
  let base = f"https://github.com/{FFMPEG}/releases/download/{options.tag}"
  if options.feed { rig.feed(c, FFMPEG, options.tags ?? [[options.tag, "2026-01-02T00:00:00Z"]])? }
  let packed = options.body ?? runtime_archive(c, spec)?
  let location = f"{base}/" + asset_of(spec).replace("+", with: "%2B")
  if options.status != 0 { rig.refuse(c, location, options.status)? } else { rig.put(c, location, packed, {etag: options.etag})? }
  let document = bytes_of(options.manifest ?? release_manifest_text(spec)?)
  rig.put(c, f"{base}/{manifest_name(spec)}", document)?
  if options.sums {
    var lines: Map[Str] = {}
    if build_tag(spec) { lines = lines.set(manifest_name(spec), digest(document)) }
    if options.listed { lines = lines.set(asset_of(spec), if options.sums_digest != "" { options.sums_digest } else { digest(packed) }) }
    for pair in options.extra_sums { lines = lines.set(pair.key, pair.value) }
    rig.sums(c, base, lines)?
  }
  Ok(spec)
}

## Serves a runtime of the default shape for the case's platform.
export proc ffmpeg_release(c: xp.Case, options: Ffmpeg = Ffmpeg()) -> Result[Runtime, Error] {
  ffmpeg_with(c, runtime(platform_name(c)?, options.tag, options.version), options)
}

## The installed release directory of a runtime tag.
export proc ffmpeg_files(c: xp.Case, tag: Str = R1) -> Result[Path, Error] {
  Ok(fp"{c.root}/home/.local/share/ffmpeg/releases/{tag}-{triple(c)?}-runtime")
}

## Puts a gh on PATH that logs its arguments, lists tags and serves files from gh-served/TAG/NAME.
export proc fake_gh(c: xp.Case, tags: List[Str], listing: Bool = true) -> Result[Unit, Error] {
  let served = fp"{c.root}/gh-served"
  served.mkdir(parents: true)?
  var lines = ""
  for tag in tags { lines += tag + "\n" }
  fp"{c.root}/gh-tags".write(lines)?
  fp"{c.root}/gh-list-fail".remove()?
  if !listing { fp"{c.root}/gh-list-fail".write("")? }
  let log = fp"{c.root}/commands.log"
  rig.script(c, "bin/gh", "#!/bin/sh\nprintf 'gh %s\\n' \"$*\" >> '" + log.display() + "'\ncase \"$1 $2\" in\n  \"release list\") [ ! -f '" + c.root.display()
             + "/gh-list-fail' ] || exit 1; cat '" + c.root.display() + "/gh-tags'; exit 0 ;;\n  \"release download\") [ -f '" + served.display()
             + "'/\"$3\"/\"$7\" ] || exit 1; cp '" + served.display() + "'/\"$3\"/\"$7\" \"$9\"/\"$7\"; exit 0 ;;\nesac\nexit 2\n")
}

## Makes the fake gh serve (or, for null, stop serving) a release file.
export proc gh_serve(c: xp.Case, tag: Str, name: Str, body: Bytes?) -> Result[Unit, Error] {
  let directory = fp"{c.root}/gh-served/{tag}"
  directory.mkdir(parents: true)?
  if let data = body { fp"{directory}/{name}".write(data)? } else { fp"{directory}/{name}".remove()? }
  Ok()
}

## What a test changes about a served bctl release.
export type Bctl = {tag: Str = "release-" + SHA, version: Str = "1.0.0", tags: List[Str]? = null, members: List[rig.Member]? = null, sums_lines: Map[Str]? = null,
                    sums_digest: Str = "", image: Str = "image", image_fail: Bool = false, doctor_fail: Bool = false, archive: Bytes? = null, serve_image: Bool = true}

## Serves a bctl release through the fake gh: its archive, image zip and SHA256SUMS.
export proc bctl_release(c: xp.Case, options: Bctl = Bctl()) -> Result[Unit, Error] {
  fake_gh(c, options.tags ?? [options.tag])?
  let host = triple(c)?
  let top = f"bctl-{options.version}-{host}"
  let log = fp"{c.root}/commands.log".display()
  let script = "#!/bin/sh\nprintf 'bctl %s\\n' \"$*\" >> '" + log + "'\n[ \"$1 $2\" != 'image pull' ] || { cksum \"$5\" >> '" + log + "'; [ ! -f '" + c.root.display()
               + "/image-fail' ] || exit 3; }\n[ \"$1\" != doctor ] || [ ! -f '" + c.root.display() + "/doctor-fail' ] || exit 4\n"
  let content = options.members ?? [rig.file(f"{top}/bin/bctl", bytes_of(script), 0o755), rig.file(f"{top}/share/note", bytes_of("note"), 0o644)]
  let packed = options.archive ?? rig.packed(c, content, .Xz)?
  let image_name = f"base-image-{host}.zip"
  let image = bytes_of(options.image)
  var listed: Map[Str] = {}
  if let given = options.sums_lines {
    listed = given
  } else {
    listed = listed.set(f"{top}.tar.xz", if options.sums_digest != "" { options.sums_digest } else { digest(packed) })
    listed = listed.set(image_name, digest(image))
  }
  var text = ""
  for pair in listed { text += pair.value + "  " + pair.key + "\n" }
  gh_serve(c, options.tag, f"SHA256SUMS-{host}", bytes_of(text))?
  gh_serve(c, options.tag, f"{top}.tar.xz", packed)?
  gh_serve(c, options.tag, image_name, if options.serve_image { image } else { null })?
  fp"{c.root}/image-fail".remove()?
  fp"{c.root}/doctor-fail".remove()?
  if options.image_fail { fp"{c.root}/image-fail".write("")? }
  if options.doctor_fail { fp"{c.root}/doctor-fail".write("")? }
  Ok()
}

## Serves the fastermod release v1 (or tag) for the case's platform: its feed and tar.xz.
export proc fastermod_release(c: xp.Case, tag: Str = "v1", etag: Str = "\"one\"", tags: List[List[Str]]? = null) -> Result[Unit, Error] {
  rig.feed(c, "laputa-systems/fastermod", tags ?? [[tag, "2026-01-02T00:00:00Z"]])?
  let stem = f"fastermod-{triple(c)?}"
  let body = rig.packed(c, [rig.file(stem, program("fastermod", tag), 0o644)], .Xz)?
  rig.put(c, f"https://github.com/laputa-systems/fastermod/releases/download/{tag}/{stem}.tar.xz", body, {etag: etag})
}
