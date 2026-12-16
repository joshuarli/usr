##! Draft native anchors command. The installed mdtool launcher remains unchanged.

use markdown_anchors as markdown
use rst_anchors as rst
use source
use metadata
use site_routes
use repository_scope

error UsageError = Invalid(message: Str)
type Options = {root: Str?, untracked: Bool, paths: List[Str]}

const VITEPRESS = rx"(?:^|/)\.vitepress/config\.[cm]?[jt]s$"
const VUEPRESS = rx"(?:^|/)\.vuepress/config\.[cm]?[jt]s$"
const DOCUSAURUS = rx"(?:^|/)docusaurus\.config\.[cm]?[jt]s$"
const ASTRO = rx"(?:^|/)astro\.config\.[cm]?[jt]s$"
const MKDOCS = rx"(?:^|/)mkdocs\.ya?ml$"
const MDBOOK = rx"(?:^|/)book\.toml$"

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
      names = names + [word]
    }
  }
  if names.is_empty() { return Err(UsageError.Invalid("anchors requires at least one path")) }
  Ok(Options(root: home, untracked: untracked, paths: names))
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
  let context = repository_scope.open(opts.root, opts.untracked)?
  let base = context.base
  let root = context.root
  let selected = repository_scope.select(context, opts.paths, true, false)?
  let styles = sites(context.names)
  let declared_sites = metadata.load(root)?.sites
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
      } else {
        let explicit_site = site_routes.containing(declared_sites, name)
        let style = if let own = explicit_site { own.kind } else { site_style(name, styles) }
        markdown.scan(text, suffix.ends_with(".mdx"), style)
      }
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
