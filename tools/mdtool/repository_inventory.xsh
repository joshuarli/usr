##! Read tracked and sparse paths without reading their content.

error InventoryError = Invalid(message: Str)

## Git path inventory. Sparse records remain for selection validation only.
export type Listing = {names: List[Str], sparse: List[Str]}

proc git(base: Path, args: List[Str]) -> Result[Str, Error] {
  let output = run.capture --text git -c core.fsmonitor=false -C $base @args
  if !output.status.ok { return Err(InventoryError.Invalid(output.stderr.trim())) }
  Ok(output.stdout)
}

## Whether a directory is below a Git checkout.
export proc is_checkout(base: Path) -> Bool {
  let repo = run.capture --text git -c core.fsmonitor=false -C $base rev-parse --is-inside-work-tree
  repo.status.ok and repo.stdout.trim() == "true"
}

## Resolve the Git top-level directory when auditing from a nested CWD.
export proc top_level(base: Path) -> Result[Path, Error] {
  Path(git(base, ["rev-parse", "--show-toplevel"])?.trim()).resolve()
}

## List tracked paths with optional non-ignored untracked paths and sparse exclusions.
export proc listing(base: Path, untracked: Bool) -> Result[Listing, Error] {
  let tagged = git(base, ["ls-files", "--cached", "-t", "-z"])?.split("\0")
  let names = [row.byte_slice(2) for row in tagged if row.byte_len() > 2]
  let sparse = [row.byte_slice(2) for row in tagged if row.byte_len() > 2 and row.starts_with("S ")]
  let fresh = if untracked {
    [path_name for path_name in git(base, ["ls-files", "--others", "--exclude-standard", "-z"])?.split("\0") if path_name != ""]
  } else { [] }
  var unique: Map[Bool] = {}
  for name in names + fresh { unique = unique.set(name, true) }
  Ok(Listing(names: unique.keys() |> sort(), sparse:))
}

## The non-sparse tracked path set, or null for a non-Git tree.
export proc tracked(base: Path) -> Result[List[Str]?, Error] {
  if !is_checkout(base) { return Ok(null) }
  let index = listing(base, false)?
  Ok([name for name in index.names if name not in index.sparse])
}
