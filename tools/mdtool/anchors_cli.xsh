##! Draft native anchors command. The installed mdtool launcher remains unchanged.

use markdown_anchors as markdown
use rst_anchors as rst
use source

error UsageError = Invalid(message: Str)
type Options = {root: Str?, untracked: Bool, paths: List[Str]}

const VITEPRESS = rx"(?:^|/)\.vitepress/config\.[cm]?[jt]s$"
const VUEPRESS = rx"(?:^|/)\.vuepress/config\.[cm]?[jt]s$"
const DOCUSAURUS = rx"(?:^|/)docusaurus\.config\.[cm]?[jt]s$"
const ASTRO = rx"(?:^|/)astro\.config\.[cm]?[jt]s$"
const MKDOCS = rx"(?:^|/)mkdocs\.ya?ml$"
const MDBOOK = rx"(?:^|/)book\.toml$"

pure scope(raw: Str) -> Result[Str, Error] {
  var segments: List[Str] = []
  if raw.starts_with("/") { return Err(UsageError.Invalid(f"scope must be repo-relative and stay inside the root: {raw}")) }
  for component in raw.split("/") {
    if component in [".", ""] { continue }
    if component == ".." {
      if segments.is_empty() {
        return Err(UsageError.Invalid(f"scope must be repo-relative and stay inside the root: {raw}"))
      }
      segments = segments[..-1]
    } else {
      segments = segments + [component]
    }
  }
  Ok(if segments.is_empty() { "." } else { segments.join("/") })
}

pure options(words: List[Str]) -> Result[Options, Error] {
  var home: Str? = null
  var untracked = false
  var positional_only = false
  var names: List[Str] = []
  var i = 0
  while i < words.len() {
    let word = words[i]
    i += 1
    if !positional_only and word == "--" {
      positional_only = true
    } else if !positional_only and word == "--untracked" {
      untracked = true
    } else if !positional_only and word == "--quiet" {
      # The anchors format has no summary.
      continue
    } else if !positional_only and word == "--root" {
      if i >= words.len() { return Err(UsageError.Invalid("--root requires a value")) }
      home = words[i]
      i += 1
    } else if !positional_only and word.starts_with("--root=") {
      home = word.byte_slice(7)
    } else if !positional_only and word.starts_with("-") {
      return Err(UsageError.Invalid(f"unsupported anchors option: {word}"))
    } else {
      names = names + [scope(word)?]
    }
  }
  if names.is_empty() { return Err(UsageError.Invalid("anchors requires at least one path")) }
  Ok(Options(root: home, untracked: untracked, paths: names))
}

pure in_scope(file: Str, selection: Str) -> Bool {
  selection == "." or selection == file or file.starts_with(selection + "/")
}

proc git_list(dir: Path, mode: List[Str]) -> Result[List[Str], Error] {
  let ran = run.capture --text git -c core.fsmonitor=false -C $dir ls-files -z @mode
  if !ran.status.ok { return Err(UsageError.Invalid(ran.stderr.trim())) }
  Ok([item for item in ran.stdout.split("\0") if item != ""])
}

proc tree_names(root: FsRoot, directory: RelPath) -> Result[List[Str], Error] {
  let listing = root.children(directory)?
  if !listing.enumeration_succeeded or listing.state != "complete" {
    return Err(UsageError.Invalid(f"cannot list complete directory: {directory}"))
  }
  var found: List[Str] = []
  for entry in listing.children {
    let kind = root.stat(entry, follow_symlinks: false)?.kind
    if kind == "dir" {
      let name = entry.name()
      if !name.starts_with(".") and !(name in ["target", "node_modules"]) {
        found = found + tree_names(root, entry)?
      }
    } else {
      found = found + [entry.display()]
    }
  }
  Ok(found)
}

pure sites(names: List[Str]) -> Map[Str] {
  var result: Map[Str] = {}
  for name in names {
    for marker in [
      {kind: "vitepress", pattern: VITEPRESS}, {kind: "vuepress", pattern: VUEPRESS},
      {kind: "docusaurus", pattern: DOCUSAURUS}, {kind: "astro", pattern: ASTRO},
      {kind: "mkdocs", pattern: MKDOCS}, {kind: "mdbook", pattern: MDBOOK},
    ] {
      if !marker.pattern.matches(name) { continue }
      let root = marker.pattern.replace(name, with: "")
      if !("node_modules" in root.split("/")) { result = result.set(root, marker.kind) }
    }
  }
  result
}

pure site_style(file: Str, choices: Map[Str]) -> Str {
  var parts = file.split("/")[..-1]
  while true {
    let path = parts.join("/")
    if let Ok(found) = choices.get(path) { return found }
    if parts.is_empty() { return "" }
    parts = parts[..-1]
  }
  ""
}

proc execute(opts: Options) -> Result[Unit, Error] {
  let cwd = Path(opts.root ?? ".").resolve()?
  let check = run.capture --text git -c core.fsmonitor=false -C $cwd rev-parse --show-toplevel
  let base = if check.status.ok and opts.root == null { Path(check.stdout.trim()).resolve()? } else { cwd }
  let root = fs.open_root(base)?
  let names = if check.status.ok {
    let tracked = git_list(base, ["--cached"])?
    if opts.untracked { tracked + git_list(base, ["--others", "--exclude-standard"])? } else { tracked }
  } else { tree_names(root, p".")? }
  let sparse = if check.status.ok {
    [item.byte_slice(2) for item in git_list(base, ["-t"]) ?? [] if item.starts_with("S ")]
  } else { [] }
  var unique: Map[Bool] = {}
  let ordered = names |> sort()
  var selected: List[Str] = []
  for name in ordered {
    if name in unique or name in sparse { continue }
    if ![choice for choice in opts.paths if in_scope(name, choice)].is_empty() {
      unique = unique.set(name, true)
      selected = selected + [name]
    }
  }
  for choice in opts.paths {
    if choice in unique or choice in sparse { continue }
    let path = fp"{base}/{choice}"
    if let Ok(info) = fs.stat(path, follow_symlinks: true) {
      if info.kind != "file" { continue }
      selected = selected + [choice]
      unique = unique.set(choice, true)
    }
  }
  let styles = sites(ordered)
  for name in selected {
    let rel = Path(name).require(RelPath)?
    let read = source.read(root, base, rel) ?? {
      |_error|
      eprint f"{name}:1:1: note IO01 file is missing or unreadable: {name}"
      continue
    }
    if let content = read {
      let text = content.utf8() ?? {
        |_error|
        eprint f"{name}:1:1: note IO01 file is missing or unreadable: {name}"
        continue
      }
      let suffix = name.lower()
      let found = if suffix.ends_with(".rst") {
        rst.headings(text)
      } else { markdown.scan(text, suffix.ends_with(".mdx"), site_style(name, styles)) }
      for row in found.headings {
        print f"{name}:{row.line}\t{row.level}\t{row.slug}\t{row.title}"
      }
    }
  }
  Ok()
}

proc main() -> Result[Unit, Error] {
  execute(options(args)?)
}

match main() {
  Ok(_) => exit 0
  Err(error) => {
    eprint f"mdtool: {error.message}"
    exit 2
  }
}
