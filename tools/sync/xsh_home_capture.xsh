##! The portable listing of a test home that the recovery, rollback and concurrency tests record and replay.
##!
##! capture() lists a home in a form that does not depend on the test root, the host or what varies between runs, and restore() rebuilds that home under another test root: a replay hands a home a Python run left to XSH by restoring the recorded listing, and checks the home XSH leaves against the one recorded from the Python run that took it over.

use xsh_prepared as xp
use xsh_tools_rig as rig
use sync_json_text

## The name a link journal's device and inode take when neither the stage nor the destination has them.
export const GONE = "$GONE"
const STAGE_TOKEN = "$STAGE"
const PATH_TOKEN = "$PATH"
const DEAD_PID = "999999"
const SETGID = 0o2000

## A decoded listing: each entry as "dir MODE", "link TARGET" or "file MODE text:TEXT" (base64: for bytes that are not text), and the groups of names that share an inode.
export type Snapshot = {entries: Map[Str], hardlinks: List[List[Str]]}

type Patterns = {link: Regex, pending: Regex, hidden: Regex, temporary: Regex, claims: Regex}
type Portable = {prefix: Str, olds: List[Str], news: List[Str]}
type Deferred = {location: Path, mode: Int, text: Str}
type Journaled = {text: Str, name: Str}

proc patterns() -> Result[Patterns, Error] {
  Ok(Patterns(link: regex.compile(r"^\.sync-link-[0-9a-f]{32}$")?, pending: regex.compile(r"^\.(?:pending|dl-owned)-[a-z0-9_]{8}$")?,
              hidden: regex.compile(r"^\.[\w-]+\.[a-z0-9_]{8}$")?, temporary: regex.compile(r"^\.[\w.-]+\.[A-Za-z0-9]{6}\.tmp$")?,
              claims: regex.compile(r"^dl-owned\.[0-9]+\.claims$")?))
}

pure zeros(count: Int) -> Str {
  var found = ""
  for _ in range(count) { found += "0" }
  found
}

pure octal(value: Int) -> Str {
  return "0" when value == 0
  var rest = value
  var digits = ""
  while rest > 0 {
    digits = f"{rest % 8}" + digits
    rest = rest / 8
  }
  digits
}

proc octal_of(text: Str) -> Result[Int, Error] {
  var value = 0
  for each in text { value = value * 8 + each.parse_int()? }
  Ok(value)
}

proc steady(name: Str, found: Patterns) -> Str {
  let size = name.byte_len()
  if found.link.matches(name) { return name[0..size - 32] + zeros(32) }
  if found.pending.matches(name) or found.hidden.matches(name) { return name[0..size - 8] + zeros(8) }
  if found.temporary.matches(name) { return name[0..size - 10] + zeros(6) + ".tmp" }
  if found.claims.matches(name) { return "dl-owned." + DEAD_PID + ".claims" }
  name
}

proc journal_name(destination: Str) -> Str {
  hash.sha256(bytes.from_text(destination)).hex() + ".json"
}

proc portable(text: Str, found: Portable) -> Str {
  var shown = text.replace(found.prefix, with: xp.ROOT_TOKEN)
  for index in range(found.olds.len()) { shown = shown.replace(found.olds[index], with: found.news[index]) }
  shown
}

proc identity_of(location: Path) -> Result[Str?, Error] {
  match fs.stat(location, follow_symlinks: false) {
    Ok(found) => Ok(f"{found.dev}:{found.ino}")
    Err(failure) => if failure.errno == 2 { Ok(null) } else { Err(failure) }
  }
}

proc identified(journal: Map[Any]) -> Result[Map[Path], Error] {
  let destination = Path(journal.get("path")?.require(Str)?)
  let found: Map[Path] = {}
  Ok(found.set(STAGE_TOKEN, fp"{destination.parent()}/{journal.get("stage")?.require(Str)?}").set(PATH_TOKEN, destination))
}

proc journaled(location: Path, name: Str, data: Bytes, steadier: Patterns, shown: Portable) -> Result[Journaled, Error] {
  var journal = json.decode(data.utf8()?)?.require(Map[Any])?
  let destination = journal.get("path")?.require(Str)?
  let identity = f"{journal.get("device")?.require(Int)?}:{journal.get("inode")?.require(Int)?}"
  var token = GONE
  let places = identified(journal)?
  for each in [STAGE_TOKEN, PATH_TOKEN] {
    continue when token != GONE
    if identity_of(places.get(each)?)? == identity { token = each }
  }
  journal = journal.set("device", token).set("inode", token).set("stage", steady(journal.get("stage")?.require(Str)?, steadier))
  var renamed = name
  if location.name() == journal_name(destination) {
    let directory = name.split("/")
    renamed = directory[0..directory.len() - 1].join(separator: "/") + "/" + journal_name(portable(destination, shown))
  }
  Ok(Journaled(text: sync_json_text.render_flat(sync_json_text.tokens(json.encode(journal)?)?, true)?, name: renamed))
}

## A listing of home that restore() rebuilds under another test root: each entry in tree()'s form but with a file's whole content as text: or base64:, and the groups of names that share an inode.
##
## What varies between runs is made steady: the random part of a staged name (link stages, temporary records and journals, staged installs) becomes zeros and a claims file's pid 999999, in names, link targets and contents alike. A link journal's device and inode become the entry it identifies, "$STAGE" or "$PATH", or "$GONE" when neither has them, its stage name is made steady even when the stage is gone, and a journal named for its destination is named for the recorded one.
export proc capture(home: Path, root: Path) -> Result[Snapshot, Error] {
  let found = patterns()?
  var relatives: List[Str] = []
  for entry in fs.walk(home, hidden: true, gitignore: false)? {
    continue when entry.path == home
    relatives = relatives.push(entry.path.relative_to(home).display())
  }
  let ordered = relatives |> sort() |> collect()
  var names: Map[Str] = {}
  var steadied: Map[Str] = {}
  for relative in ordered {
    var renamed: List[Str] = []
    for part in relative.split("/") {
      let calm = steady(part, found)
      if calm != part { steadied = steadied.set(part, calm) }
      renamed = renamed.push(calm)
    }
    let name = renamed.join(separator: "/")
    xp.expect(name not in names, f"{home}/{relative} and {home}/{names.get(name) ?? ""} would both be recorded as {name}")?
    names = names.set(name, relative)
  }
  let longest = steadied.keys() |> sort-by { |each| 0 - each.byte_len() } |> collect()
  let shown = Portable(prefix: root.display(), olds: longest, news: [steadied.get(each) ?? each for each in longest])
  let inherited = fs.stat(home)?.mode.bit_and(SETGID)
  var entries: Map[Str] = {}
  var shared: Map[List[Str]] = {}
  for pair in names {
    let location = fp"{home}/{pair.value}"
    let found_stat = fs.stat(location, follow_symlinks: false)?
    let mode = found_stat.mode.bit_and(0o7777)
    var name = pair.key
    if found_stat.kind == "symlink" {
      entries = entries.set(name, "link " + portable(location.readlink()?.display(), shown))
    } else if found_stat.kind == "dir" {
      entries = entries.set(name, f"dir {octal(mode.clear_bits(inherited))}")
    } else if found_stat.kind == "file" {
      var data = location.read_bytes()?
      if ".verified.json" in location.name() {
        data = bytes.from_text(xp.verdicts(data.utf8()?)?)
      } else if location.parent().name().ends_with(".pending-links") {
        let described = journaled(location, name, data, found, shown)?
        data = bytes.from_text(described.text)
        name = described.name
      }
      match data.utf8() {
        Ok(text) => { entries = entries.set(name, f"file {octal(mode)} text:" + portable(text, shown)) }
        Err(_) => {
          xp.expect(bytes.from_text(shown.prefix) not in data, f"{location} holds the test root in bytes that are not text")?
          entries = entries.set(name, f"file {octal(mode)} base64:" + data.base64())
        }
      }
    } else {
      return Err(xp.TestError.Failed(f"cannot record the special file {location}"))
    }
    if found_stat.kind != "dir" and found_stat.nlink > 1 {
      let key = f"{found_stat.dev}:{found_stat.ino}"
      shared = shared.set(key, (shared.get(key) ?? []).push(name))
    }
  }
  var groups: List[List[Str]] = []
  for pair in shared {
    if pair.value.len() > 1 { groups = groups.push(pair.value |> sort() |> collect()) }
  }
  Ok(Snapshot(entries: entries, hardlinks: groups |> sort-by { |each| each[0] } |> collect()))
}

## The listing as a Snapshot, or an error unless it has entries and hardlinks of the right shapes.
export proc snapshot_of(listing: Any) -> Result[Snapshot, Error] {
  let reason = "expected a home snapshot with entries and hardlinks"
  match listing.require(Snapshot) {
    Ok(found) => {
      for linked in found.hardlinks { xp.expect(linked.len() > 0, reason)? }
      Ok(found)
    }
    Err(_) => Err(xp.TestError.Failed(reason))
  }
}

proc write_entry(location: Path, mode: Int, content: Str, prefix: Str) -> Result[Unit, Error] {
  if content.starts_with("text:") {
    location.write(content["text:".byte_len()..content.byte_len()].replace(xp.ROOT_TOKEN, with: prefix))?
  } else {
    let data = content["base64:".byte_len()..content.byte_len()].base64_decode()?
    xp.expect(bytes.from_text(xp.ROOT_TOKEN) not in data, f"{location} holds the root token in bytes that are not text")?
    location.write(data)?
  }
  location.chmod(mode)
}

proc text_of(content: Str, prefix: Str) -> Str {
  content.replace("text:", with: "").replace(xp.ROOT_TOKEN, with: prefix)
}

proc restore_journal(item: Deferred, prefix: Str) -> Result[Unit, Error] {
  var journal = json.decode(item.text)?.require(Map[Any])?
  let token = journal.get("device")?.require(Str)?
  let places = identified(journal)?
  var device = 0
  var inode = 0
  if token in places {
    match fs.stat(places.get(token)?, follow_symlinks: false) {
      Ok(found) => {
        device = found.dev
        inode = found.ino
      }
      Err(failure) => { xp.expect(failure.errno == 2, f"{failure.message}")? }
    }
  }
  journal = journal.set("device", device).set("inode", inode)
  let destination = journal.get("path")?.require(Str)?
  var location = item.location
  if location.name() == journal_name(destination.replace(prefix, with: xp.ROOT_TOKEN)) { location = fp"{location.parent()}/{journal_name(destination)}" }
  location.write(sync_json_text.render_flat(sync_json_text.tokens(json.encode(journal)?)?, true)? + "\n")?
  location.chmod(item.mode)
}

proc restore_manifest(item: Deferred) -> Result[Unit, Error] {
  var manifest = json.decode(item.text)?.require(Map[Any])?
  var proofs: Map[Any] = {}
  for pair in manifest.get("entries")?.require(Map[Map[Any]])? {
    let kind = pair.value.get("kind")?.require(xp.ClaimKind)?
    let current = pair.value.get("fingerprint")?.require(Str)? == "current"
    let sum: Any = if current { xp.fingerprint(Path(pair.key), kind)? } else { "stale" }
    proofs = proofs.set(pair.key, pair.value.set("fingerprint", sum))
  }
  manifest = manifest.set("entries", proofs)
  item.location.write(json.encode(manifest)?)?
  item.location.chmod(item.mode)
}

## Replaces home with the one listing, a decoded capture() taken under any test root, describes, rebuilt under root.
##
## Hard-linked names share an inode again; a link journal holds the device and inode of the entry it identifies, or zeros, and one named for its destination is named for the destination under root; a verified manifest holds the fingerprint of each entry recorded current and "stale" for the others. A directory keeps the set-group-ID bit home passes down. Modification times are not kept. A listing that is not a snapshot leaves home as it was.
export proc restore(listing: Any, home: Path, root: Path) -> Result[Unit, Error] {
  let snapshot = snapshot_of(listing)?
  let prefix = root.display()
  var linked: Map[Str] = {}
  for together in snapshot.hardlinks {
    for name in together[1..together.len()] { linked = linked.set(name, together[0]) }
  }
  home.remove()?
  home.mkdir()?
  let inherited = fs.stat(home)?.mode.bit_and(SETGID)
  var modes: Map[Int] = {}
  var journals: List[Deferred] = []
  var manifests: List[Deferred] = []
  for pair in snapshot.entries {
    let location = fp"{home}/{pair.key}"
    continue when pair.key in linked
    let kind = pair.value.split(" ", maxsplit: 1)
    let rest = kind[1]
    if kind[0] == "dir" {
      location.mkdir()?
      modes = modes.set(location.display(), octal_of(rest)?.bit_or(inherited))
    } else if kind[0] == "link" {
      location.symlink(to: Path(rest.replace(xp.ROOT_TOKEN, with: prefix)))?
    } else {
      let fields = rest.split(" ", maxsplit: 1)
      let mode = octal_of(fields[0])?
      if location.name().ends_with(".verified.json") {
        manifests = manifests.push(Deferred(location: location, mode: mode, text: text_of(fields[1], prefix)))
      } else if location.parent().name().ends_with(".pending-links") {
        journals = journals.push(Deferred(location: location, mode: mode, text: text_of(fields[1], prefix)))
      } else {
        write_entry(location, mode, fields[1], prefix)?
      }
    }
  }
  for pair in linked { fs.link(fp"{home}/{pair.value}", fp"{home}/{pair.key}")? }
  for item in journals { restore_journal(item, prefix)? }
  let places = modes.keys() |> sort() |> collect()
  for index in range(places.len()) {
    let place = places[places.len() - 1 - index]
    Path(place).chmod(modes.get(place)?)?
  }
  for item in manifests { restore_manifest(item)? }
  Ok()
}
