##! Fail when a Python file or Python-shebang script is missing from the allowlist, or an allowlisted path no longer exists.
##! Allowlist lines that start with # are comments.

error AllowlistError = Violations | Unavailable

const ALLOWLIST = "tools/python-allowlist/allowlist.txt"
const SHEBANG = "^#!.*python"

type Listed = {name: Str, reason: Str}

# The files whose own name is a Python source name.
proc python_files(root: Path) -> Result[List[Listed], Error] {
  let listing = cd (root) {
    run.text git -c core.quotePath=false ls-files -z --cached --others --exclude-standard -- "*.py"
  }?
  Ok([Listed(name: name, reason: "a Python file") for name in listing.split("\0") if name != "" and fp"{root}/{name}".exists()?])
}

# The text files whose first line is a Python shebang. git grep exits 1 when none match.
proc shebang_files(root: Path) -> Result[List[Listed], Error] {
  let found = cd (root) {
    run.capture --text git -c core.quotePath=false grep --untracked -I -n -z -E $SHEBANG
  }?
  if !found.status.ok and found.status.shell_code()? != 1 {
    return Err(AllowlistError.Unavailable(f"git grep failed: {found.stderr.trim()}"))
  }
  var listed: List[Listed] = []
  for record in found.stdout.split("\n") {
    let fields = record.split("\0")
    if fields.len() >= 2 and fields[1] == "1" { listed += [Listed(name: fields[0], reason: "a Python-shebang script")] }
  }
  Ok(listed)
}

proc violations(root: Path) -> Result[List[Str], Error] {
  let allowed = [line for line in fp"{root}/{ALLOWLIST}".read_lines()? if line != "" and !line.starts_with("#")]
  let unlisted = [f"{item.name} is {item.reason} and is not in {ALLOWLIST}; new automation is XSH"
                  for item in python_files(root)? + shebang_files(root)? if !(item.name in allowed)]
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
