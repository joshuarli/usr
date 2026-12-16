##! Read tracked and sparse paths without reading their content.

error InventoryError = Invalid(message: Str)

## The tracked path set below an existing checkout directory, or null for a non-Git tree.
export proc tracked(base: Path) -> Result[List[Str]?, Error> {
  let repo = run.capture --text git -c core.fsmonitor=false -C $base rev-parse --is-inside-work-tree
  if !repo.status.ok or repo.stdout.trim() != "true" { return Ok(null) }
  let listing = run.capture --text git -c core.fsmonitor=false -C $base ls-files --cached -t -z
  if !listing.status.ok { return Err(InventoryError.Invalid(listing.stderr.trim())) }
  Ok([row.byte_slice(2) for row in listing.stdout.split("\0") if row.byte_len() > 2 and !row.starts_with("S ")])
}
