##! Explicit static-site route candidates. Never cross to another site root.

use metadata

const TRAIL = rx"/+$"
const OUTER = rx"^/+|/+$"
const GENERATED = rx"\.html?$"

## True when a given checkout-relative path belongs below this site root.
export pure contains(site: metadata.Site, file_path: Str) -> Bool {
  site.root == "." or site.root == file_path or file_path.starts_with(site.root + "/")
}

## Choose the most specific declared site by directory, not by textual prefix.
export pure containing(sites: List[metadata.Site], file_path: Str) -> metadata.Site? {
  var chosen: metadata.Site? = null
  var depth = -1
  for site in sites {
    if !contains(site, file_path) { continue }
    let size = if site.root == "." { 0 } else { site.root.byte_len() }
    if size > depth {
      chosen = site
      depth = size
    }
  }
  chosen
}

pure join(root: Str, inside: Str) -> Str {
  if root == "." or root == "" { inside } else if inside == "" { root } else { root + "/" + inside }
}

pure page(stem: Str, known: Map[Bool]) -> Str? {
  let clean = GENERATED.replace(TRAIL.replace(stem, with: ""), with: "")
  for candidate in [clean, clean + ".md", clean + ".mdx", clean + "/index.md", clean + "/index.mdx", clean + "/README.md"] {
    let key = OUTER.replace(candidate, with: "")
    if key != "" and key in known { return key }
  }
  null
}

pure bases(kind: Str) -> List[Str] {
  match kind {
    "vitepress" => ["", "public"]
    "vuepress" => ["", ".vuepress/public"]
    "docusaurus" => ["docs", "blog", "src/pages", "", "static"]
    "astro" => ["src/content/docs", "src/pages", "src/content", "public"]
    "mkdocs" => ["docs"]
    "mdbook" => ["src"]
    else => []
  }
}

## A generated route must stay in the same nearest declared site.
export pure owns(site: metadata.Site, sites: List[metadata.Site], file_path: Str) -> Bool {
  if let owner = containing(sites, file_path) { return owner.root == site.root }
  false
}

## Resolve an already normalized destination by the nearest site's framework
## bases. Only inventory members are considered for inferred routes.
export pure target(site: metadata.Site, normalized: Str, absolute: Bool, known: Map[Bool], sites: List[metadata.Site]) -> Str? {
  if absolute {
    let route = if normalized == "." { "" } else { normalized }
    for base in bases(site.kind) {
      if let found = page(join(join(site.root, base), route), known) {
        if owns(site, sites, found) { return found }
      }
    }
  } else if site.kind != "mkdocs" and contains(site, normalized) {
    if let found = page(normalized, known) {
      if owns(site, sites, found) { return found }
    }
  }
  null
}

## Detect a legacy marker only to decline an undeclared historical site; never read it.
export pure legacy_marker(site: metadata.Site, file_path: Str) -> Bool {
  if !contains(site, file_path) { return false }
  let prefix = if site.root == "." { "" } else { site.root + "/" }
  let entry = file_path.byte_slice(prefix.byte_len())
  let pattern = match site.kind {
    "vitepress" => rx"^\.vitepress/config\.[cm]?[jt]s$"
    "vuepress" => rx"^\.vuepress/config\.[cm]?[jt]s$"
    "docusaurus" => rx"^docusaurus\.config\.[cm]?[jt]s$"
    "astro" => rx"^astro\.config\.[cm]?[jt]s$"
    "mkdocs" => rx"^mkdocs\.ya?ml$"
    "mdbook" => rx"^book\.toml$"
    else => rx"^$"
  }
  pattern.matches(entry)
}
