##! Fail when a tools/sync XSH file has more bare file predicates, chmod calls or direct HTTP calls than its baseline records, or a count fell without the baseline following.

error LintError = Violations | Unavailable

const BASELINE = "tools/xsh-fs-lint/baseline.txt"
const SYNC_DIRECTORY = "tools/sync/"

type Rule = {name: Str, needles: List[Str], owner: Str, instead: Str}

proc rules() -> List[Rule] {
  [
    Rule(
      name: "predicate",
      needles: [".is_dir(", ".is_file(", ".exists("],
      owner: "tools/sync/sync_locked.xsh",
      instead: "sync_locked.followed_dir, followed_file or lexists, which say whether a final symlink is followed",
    ),
    Rule(
      name: "chmod",
      needles: [".chmod("],
      owner: "tools/sync/sync_ownership.xsh",
      instead: "sync_ownership.set_directory_mode or make_private for a directory, which keep an inherited set-group-ID bit and refuse a symlink",
    ),
    Rule(
      name: "net",
      needles: ["net.request(", "net.download("],
      owner: "tools/sync/sync_net.xsh",
      instead: "sync_net.request or download, because the runtime's HTTP client, plain HTTP included, fails on a CPU older than x86-64-v3",
    ),
  ]
}

proc occurrences(text: Str, needles: List[Str]) -> Int {
  var total = 0
  for needle in needles { total = total + text.split(needle).len() - 1 }
  total
}

proc sync_file(name: Str) -> Bool {
  let parts = name.split("/")
  parts.len() == 3 and parts[0] + "/" + parts[1] + "/" == SYNC_DIRECTORY and !(parts[2].starts_with("test_") and parts[2].ends_with("_driver.xsh"))
}

proc checked_files(root: Path) -> Result[List[Str], Error] {
  let listing = cd (root) {
    run.text git -c core.quotePath=false ls-files -z --cached --others --exclude-standard -- "tools/sync/*.xsh"
  }?
  Ok([name for name in listing.split("\0") if sync_file(name) and fp"{root}/{name}".exists()?])
}

proc load_baseline(root: Path) -> Result[Map[Int], Error] {
  let names = [rule.name for rule in rules()]
  var found: Map[Int] = {}
  for line in fp"{root}/{BASELINE}".read_lines()? {
    if line == "" { continue }
    let parts = line.split(" ")
    let key = if parts.len() == 3 { f"{parts[0]} {parts[1]}" } else { "" }
    return Err(LintError.Unavailable(f"{BASELINE}: expected RULE PATH COUNT, got {line}")) when key == "" or !(parts[0] in names)
    return Err(LintError.Unavailable(f"{BASELINE}: {key} is listed twice")) when key in found.keys()
    found = found.set(key, parts[2].parse_int()?)
  }
  Ok(found)
}

proc violations(root: Path) -> Result[List[Str], Error] {
  let baseline = load_baseline(root)?
  let files = checked_files(root)?
  var found: List[Str] = []
  for name in files {
    let text = fp"{root}/{name}".read_text()?.replace("sync_net.", with: "")
    for rule in rules() {
      let key = f"{rule.name} {name}"
      if name == rule.owner {
        if key in baseline.keys() { found = found + [f"{key} is listed, but {name} may hold any number of {rule.name} calls; remove the line from {BASELINE}"] }
        continue
      }
      let have = occurrences(text, rule.needles)
      let allowed = if key in baseline.keys() { baseline.get(key)? } else { 0 }
      if have > allowed {
        found = found + [f"{name} has {have} {rule.name} calls, baseline {allowed}; use {rule.instead}, or justify the call by raising the baseline"]
      } else if have < allowed {
        let update = if have == 0 { f"remove the line {key} {allowed}" } else { f"change the line to {key} {have}" }
        found = found + [f"{name} has {have} {rule.name} calls, baseline {allowed}; lower the baseline in the same change: {update} in {BASELINE}"]
      }
    }
  }
  for key in baseline.keys() {
    let name = key.split(" ")[1]
    if !(name in files) { found = found + [f"{name} is not a checked tools/sync XSH file; remove its lines from {BASELINE}"] }
  }
  Ok(found)
}

proc main() -> Result[Unit, Error] {
  return Err(LintError.Unavailable("usage: check.xsh REPOSITORY_ROOT")) when args.len() != 1
  let found = violations(Path(args[0])) ?? {
    return Err(LintError.Unavailable(.message))
  }
  return Err(LintError.Violations(found.join(separator: "\n"))) when !found.is_empty()
  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"xsh-fs-lint: {failure.message}"
    exit if failure is LintError.Violations { 1 } else { 2 }
  }
}
