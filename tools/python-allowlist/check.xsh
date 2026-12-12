##! Fail when a Python file is missing from the allowlist, or an allowlisted path no longer exists.

error AllowlistError = Violations | Unavailable

const ALLOWLIST = "tools/python-allowlist/allowlist.txt"

proc python_files(root: Path) -> Result[List[Str], Error] {
  let listing = cd (root) {
    run.text git -c core.quotePath=false ls-files -z --cached --others --exclude-standard -- "*.py"
  }?
  Ok([name for name in listing.split("\0") if name != "" and fp"{root}/{name}".exists()?])
}

proc violations(root: Path) -> Result[List[Str], Error] {
  let allowed = [line for line in fp"{root}/{ALLOWLIST}".read_lines()? if line != ""]
  let unlisted = [f"{name} is not in {ALLOWLIST}; new automation is XSH" for name in python_files(root)? if !(name in allowed)]
  let stale = [f"{name} no longer exists; remove it from {ALLOWLIST}" for name in allowed if !fp"{root}/{name}".exists()?]
  Ok(unlisted + stale)
}

proc main() -> Result[Unit, Error] {
  return Err(AllowlistError.Unavailable("usage: check.xsh REPOSITORY_ROOT")) when args.len() != 1
  let found = violations(Path(args[0])) ?? {
    return Err(AllowlistError.Unavailable(.message))
  }
  return Err(AllowlistError.Violations(found.join(separator: "\n"))) when !found.is_empty()
  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"python-allowlist: {failure.message}"
    exit if failure is AllowlistError.Violations { 1 } else { 2 }
  }
}
