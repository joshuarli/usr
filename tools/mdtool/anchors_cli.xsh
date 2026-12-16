##! Draft native anchors command. The installed mdtool launcher remains unchanged.

use cli_options
use markdown_anchors as markdown
use rst_anchors as rst
use source
use metadata
use site_routes
use repository_scope

const VITEPRESS = rx"(?:^|/)\.vitepress/config\.[cm]?[jt]s$"
const VUEPRESS = rx"(?:^|/)\.vuepress/config\.[cm]?[jt]s$"
const DOCUSAURUS = rx"(?:^|/)docusaurus\.config\.[cm]?[jt]s$"
const ASTRO = rx"(?:^|/)astro\.config\.[cm]?[jt]s$"
const MKDOCS = rx"(?:^|/)mkdocs\.ya?ml$"
const MDBOOK = rx"(?:^|/)book\.toml$"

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

## Run native anchors on its validated repository scope.
export proc execute(opts: cli_options.Options) -> Result[Unit, Error] {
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
