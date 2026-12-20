##! A directory of downloaded files named by their SHA-256, and the lists that say which file stands for which path on Alpine's mirror.

## Why a list or a stored file cannot be used.
export error StoreError = Invalid(message: Str) | Missing(message: Str)

## Whether PATH is a plain path below the mirror's address: no empty, hidden or parent component, and no character with a meaning in a URL or a list.
export pure valid_path(path: Str) -> Bool {
  rx"^[A-Za-z0-9][A-Za-z0-9._+~-]*(/[A-Za-z0-9][A-Za-z0-9._+~-]*)*$".matches(path)
}

## Read a list: one "PATH SHA256" on each line.
export pure parse(text: Str) -> Result[Map[Str], Error] {
  var entries: Map[Str] = {}
  for line in text.lines() {
    let fields = line.split(" ")
    if fields.len() != 2 or !valid_path(fields[0]) or !rx"^[0-9a-f]{64}$".matches(fields[1]) {
      return Err(StoreError.Invalid(f"not a path and a SHA-256: {line}"))
    }
    if fields[0] in entries { return Err(StoreError.Invalid(f"listed twice: {fields[0]}")) }
    entries[fields[0]] = fields[1]
  }
  Ok(entries)
}

pure ordered(entries: Map[Str]) -> List[Str] {
  entries.keys() |> sort
}

## Write a list in the order of its paths.
export pure render(entries: Map[Str]) -> Str {
  let lines = [f"{path} {entries.get(path) ?? ""}\n" for path in ordered(entries)]
  lines.join("")
}

## What changed between two lists, as lines that start with "-" or "+".
export pure difference(old: Map[Str], new: Map[Str]) -> List[Str] {
  let gone = [f"- {path}" for path in ordered(old) if path not in new]
  let added = [f"+ {path}" for path in ordered(new) if path not in old]
  let changed = [f"+ {path} (new content)" for path in ordered(new) if path in old and (old.get(path) ?? "") != (new.get(path) ?? "")]
  gone + added + changed
}

## The stored file with this digest, checked against it.
export proc checked(store: Path, sha256: Str) -> Result[Path, Error] {
  let found = fp"{store}/{sha256}"
  if !found.exists()? { return Err(StoreError.Missing(f"{store} does not hold {sha256}")) }
  if hash.digest_file(found, "sha256")?.hex() != sha256 { return Err(StoreError.Invalid(f"{found} does not match its name")) }
  Ok(found)
}

## Download ADDRESS into the store and return its digest.
export proc fetch(store: Path, address: Str) -> Result[Str, Error] {
  store.mkdir(parents: true)?
  let part = fp"{store}/.part-{process.current_pid()?}"
  defer { let _ = part.remove() }
  let got = run.capture --text curl -sS --fail --location --retry 3 --connect-timeout 10 --max-time 600 --proto "=https" --proto-redir "=https" -o $part $address?
  if !got.status.ok { return Err(StoreError.Missing(f"{address}: {got.stderr.trim()}")) }
  let sha256 = hash.digest_file(part, "sha256")?.hex()
  let kept = fp"{store}/{sha256}"
  if !kept.exists()? { part.rename(to: kept)? }
  Ok(sha256)
}
