##! Fail when a TypeScript or JavaScript file is missing from the allowlist, has no reason or outgrew its limit there, or an allowlisted path no
##! longer exists; and when a JavaScript package manifest, a script for a JavaScript runtime or JavaScript inside a shell or XSH file appears.
##! An allowlist line is a path and the most bytes it may have. One that starts with # is the reason for the paths below it, up to the next blank line.

error AllowlistError = Violations | Unavailable

const ALLOWLIST = "tools/js-allowlist/allowlist.txt"
const PATTERNS = ["*.ts", "*.tsx", "*.mts", "*.cts", "*.js", "*.jsx", "*.mjs", "*.cjs"]

const MANIFESTS = ["package.json", "package-lock.json", "npm-shrinkwrap.json", "pnpm-lock.yaml", "yarn.lock", "bun.lock", "bun.lockb", "deno.json", "deno.jsonc", "tsconfig*.json"]
const SHEBANG = r"""^#!.*[/ ](node|nodejs|bun|deno|tsx|ts-node|tsrs)( |$)"""
const EMBEDDED = r"""(^|[^[:alnum:]_.-])(node|nodejs|bun|deno|tsx|ts-node|tsrs)([", ]+-[-[:alnum:]=]+)*[", ]+(-[a-z]*e|--eval|--input-type)(["', =]|$)"""
const NO_MATCH = 1

enum Limit { AtMost(Int), Unreadable(Str) }
type Entry = {path: Str, limit: Limit, explained: Bool}

proc script_files(root: Path) -> Result[List[Str], Error] {
  let listing = cd (root) {
    run.text git -c core.quotePath=false ls-files -z --cached --others --exclude-standard -- @PATTERNS
  }?
  Ok([name for name in listing.split("\0") if name != "" and fp"{root}/{name}".exists()?])
}

pure parse(lines: List[Str]) -> List[Entry] {
  var entries: List[Entry] = []
  var explained = false
  for line in lines {
    if line == "" {
      explained = false
    } else if line.starts_with("#") {
      explained = true
    } else {
      let words = line.split(" ")
      let given = words[1..].join(" ")
      let limit = match given.parse_int() {
        Ok(size) => AtMost(size)
        Err(_) => Unreadable(given)
      }
      entries += [Entry(path: words[0], limit:, explained:)]
    }
  }
  entries
}

proc faults(root: Path, entry: Entry) -> Result[List[Str], Error] {
  let file = root / entry.path
  if !entry.explained { return Ok([f"{entry.path} has no reason above it in {ALLOWLIST}"]) }
  if !file.exists()? { return Ok([f"{entry.path} no longer exists; remove it from {ALLOWLIST}"]) }
  let limit = match entry.limit {
    AtMost(size) => size
    Unreadable("") => { return Ok([f"{entry.path} has no size limit in {ALLOWLIST}"]) }
    Unreadable(given) => { return Ok([f"{entry.path} has the size limit '{given}' in {ALLOWLIST}, which is no number of bytes"]) }
  }
  let size = fs.stat(file)?.size
  Ok(if size > limit { [f"{entry.path} has {size} bytes and may have {limit}; put what needs no JavaScript in XSH"] } else { [] })
}

# The places in tracked files where a line matches.
proc places(root: Path, pattern: Str, paths: List[Str]) -> Result[List[Str], Error] {
  let argv = ["git", "-c", "core.quotePath=false", "grep", "-IonE", "--untracked", "-e", pattern, "--", @paths]
  let ran = process.capture(process.command_argv("git", argv, cwd: root))?
  let code = ran.status.exit_code()?
  if code > NO_MATCH { return Err(AllowlistError.Unavailable(f"git grep: {ran.stderr.decode_lossy().trim()}")) }
  Ok([line.split(":")[..2].join(":") for line in ran.stdout.decode_lossy().lines() if line != ""])
}

proc manifests(root: Path) -> Result[List[Str], Error] {
  let listing = cd (root) {
    run.text git -c core.quotePath=false ls-files -z --cached --others --exclude-standard -- @([f":(glob)**/{name}" for name in MANIFESTS])
  }?
  Ok([name for name in listing.split("\0") if name != "" and fp"{root}/{name}".exists()?])
}

proc violations(root: Path) -> Result[List[Str], Error] {
  let allowed = parse(fp"{root}/{ALLOWLIST}".read_lines()?)
  let paths = [entry.path for entry in allowed]
  let unlisted = [f"{name} is not in {ALLOWLIST}; new automation is XSH" for name in script_files(root)? if name not in paths]
  let listed = [text for entry in allowed for text in faults(root, entry)?]
  let packages = [f"{name} is a JavaScript package manifest; usr has no JavaScript build or dependencies" for name in manifests(root)?]
  let programs = [f"{place} runs its file in a JavaScript runtime" for place in places(root, SHEBANG, ["."])? if place.ends_with(":1")]
  let embedded = [f"{place} has JavaScript inside another script" for place in places(root, EMBEDDED, ["*.sh", "*.xsh", "dotfiles/*/.local/bin/*", "Makefile", "lint", "sync"])?]
  Ok([@unlisted, @listed, @packages, @programs, @embedded])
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
