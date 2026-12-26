##! Resolve the documented Baskingspot API page layout.

use git_history

type Config = {base_url: Str, theme: Str, api: Bool}
type Index = {title: Str?}
type Page = {title: Str?, template: Str}

proc regular(root: FsRoot, file: Path, snapshot: git_history.Tree?) -> Result[Str?, Error] {
  let path = file.require(RelPath)?
  if let tree = snapshot { return git_history.regular_blob_text(tree, path) }
  let data = root.read_regular(path, max_bytes: 2 * 1024 * 1024) ?? { |_error| return Ok(null) }
  if bytes.from_text("\0") in data.data.slice(0, length: 8192) { return Ok(null) }
  Ok(data.data.utf8() ?? null)
}

pure frontmatter(text: Str) -> Str? {
  let lines = text.lines()
  return null when lines.is_empty() or lines[0] != "+++"
  var body: List[Str] = []
  for line in lines[1..] {
    if line == "+++" {
      return body.join("\n")
    }
    body += [line]
  }
  null
}

pure config(text: Str) -> Config? {
  guard let raw = toml.decode(text) else { return null }
  guard let fields = raw.require(Map[Str, Any]) else { return null }
  let allowed = ["base_url", "theme", "title", "description", "generate_feeds", "build_search_index", "markdown", "extra"]
  return null unless [key for key in fields.keys() if key not in allowed].is_empty()
  let base_url = (fields.get("base_url") ?? null).require(Str) ?? ""
  let theme = (fields.get("theme") ?? null).require(Str) ?? ""
  let extra = (fields.get("extra") ?? null).require(Map[Str, Any]) ?? {}
  let api = (extra.get("api") ?? null).require(Bool) ?? false
  Config(base_url:, theme:, api:)
}

pure default_index(text: Str) -> Bool {
  guard let body = frontmatter(text) else { return false }
  guard let raw = toml.decode(body) else { return false }
  raw.require_exact(Index) is Ok(_)
}

pure default_page(text: Str) -> Bool {
  guard let body = frontmatter(text) else { return false }
  guard let raw = toml.decode(body) else { return false }
  guard let page = raw.require_exact(Page) else { return false }
  page.template == "api.html"
}

proc children(root: FsRoot, directory: Path) -> Result[List[Str]?, Error] {
  let path = directory.require(RelPath)?
  guard let listing = root.children(path) else { return Ok(null) }
  return Ok(null) unless listing.enumeration_succeeded and listing.state == "complete"
  Ok([entry.name() for entry in listing.children])
}

proc no_live_collision(root: FsRoot, directory: Path) -> Result[Bool, Error] {
  guard let docs = children(root, directory)? else { return Ok(false) }
  guard let content = children(root, directory / "content")? else { return Ok(false) }
  return Ok(false) when "api" in content
  return Ok(true) unless "static" in docs
  guard let assets = children(root, directory / "static")? else { return Ok(false) }
  Ok("api" not in assets)
}

## Infer only a default API route backed by unambiguous, bounded source files.
export proc target(root: FsRoot, file: Str, text: Str, path: Str, snapshot: git_history.Tree?, known: Map[Bool]) -> Result[Str?, Error] {
  let suffix = "docs/content/_index.md"
  return Ok(null) unless path == "api/" and (file == suffix or file.ends_with("/" + suffix))
  let directory = Path(file).parent().parent()
  let config_path = directory / "config.toml"
  let page = directory / "content/api.md"
  return Ok(null) unless config_path.display() in known and page.display() in known and file in known
  for path in [directory / "content/api", directory / "static/api"] {
    let candidate = path.display()
    return Ok(null) unless [name for name in known.keys() if name == candidate or name.starts_with(candidate + "/")].is_empty()
  }
  return Ok(null) when snapshot == null and !no_live_collision(root, directory)?
  let source = regular(root, Path(file), snapshot)?
  return Ok(null) unless source == text
  guard let config_text = regular(root, config_path, snapshot)? else { return Ok(null) }
  guard let settings = config(config_text) else { return Ok(null) }
  return Ok(null) unless rx"^https://baskingspot\.dev/[A-Za-z0-9_-]+/?$".matches(settings.base_url) and settings.theme == "baskingspot" and settings.api
  return Ok(null) unless default_index(text)
  guard let page_text = regular(root, page, snapshot)? else { return Ok(null) }
  return Ok(null) unless default_page(page_text)
  Ok(page.display())
}
