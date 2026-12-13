use sync_ownership

enum ClaimKind: Str { File = "F", Directory = "D" }

proc fingerprints(input: Path) -> Result[Map[Str?], Error] {
  let records = json.read(input)?.require(Map[ClaimKind])?
  var values: Map[Str?] = {}
  for record in records {
    let digest = sync_ownership.fingerprint(Path(record.key), f"{record.value}")?
    values = values.set(record.key, digest)
  }
  Ok(values)
}

print (json.encode(fingerprints(Path(args[0]))?)?)
