##! Fail when a TypeScript or JavaScript file is missing from the allowlist, has no reason there, or an allowlisted path no longer exists.
##! An allowlist line that starts with # is the reason for the paths below it, up to the next blank line.

error AllowlistError = Violations | Unavailable

const ALLOWLIST = "tools/js-allowlist/allowlist.txt"
const PATTERNS = ["*.ts", "*.tsx", "*.mts", "*.cts", "*.js", "*.jsx", "*.mjs", "*.cjs"]

type Listing = {paths: List[Str], unexplained: List[Str]}

proc script_files(root: Path) -> Result[List[Str], Error] {
  let listing = cd (root) {
    run.text git -c core.quotePath=false ls-files -z --cached --others --exclude-standard -- @PATTERNS
  }?
  Ok([name for name in listing.split("\0") if name != "" and fp"{root}/{name}".exists()?])
}

pure parse(lines: List[Str]) -> Listing {
  var paths = []
  var unexplained = []
  var explained = false
  for line in lines {
    if line == "" {
      explained = false
    } else if line.starts_with("#") {
      explained = true
    } else {
      paths += [line]
      unexplained += [line] when !explained
    }
  }
  Listing(paths:, unexplained:)
}

proc violations(root: Path) -> Result[List[Str], Error] {
  let allowed = parse(fp"{root}/{ALLOWLIST}".read_lines()?)
  let unlisted = [f"{name} is not in {ALLOWLIST}; new automation is XSH" for name in script_files(root)? if name not in allowed.paths]
  let unexplained = [f"{name} has no reason above it in {ALLOWLIST}" for name in allowed.unexplained]
  let stale = [f"{name} no longer exists; remove it from {ALLOWLIST}" for name in allowed.paths if !fp"{root}/{name}".exists()?]
  Ok([@unlisted, @unexplained, @stale])
}

proc main() -> Result[Unit, Error] {
  return Err(AllowlistError.Unavailable("usage: check.xsh REPOSITORY_ROOT")) when args.len() != 1
  let found = violations(fp"{args[0]}") ?? {
    return Err(AllowlistError.Unavailable(.message))
  }
  return Err(AllowlistError.Violations(found.join(separator: "\n"))) when !found.is_empty()
  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"js-allowlist: {failure.message}"
    exit if failure is AllowlistError.Violations { 1 } else { 2 }
  }
}
