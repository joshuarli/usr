use sync_ownership

enum ClaimKind: Str { File = "F", Directory = "D" }

proc fingerprints(input: Path) -> Result[Map[Str?], Error] {
  let records = json.read(input)?.require(Map[ClaimKind])?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let directory = scratch.host_path()?
  var values: Map[Str?] = {}
  for record in records {
    let digest = sync_ownership.fingerprint(Path(record.key), f"{record.value}", directory)?
    values = values.set(record.key, digest)
  }
  Ok(values)
}

print (json.encode(fingerprints(Path(args[0]))?)?)
