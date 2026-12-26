##! Resolve the documented Baskingspot API page layout.

use git_history

type Object = Map[Str, Any]

proc regular(root: FsRoot, file: Str, snapshot: git_history.Tree?) -> Result[Str?, Error] {
  let path = Path(file).require(RelPath)?
  if let tree = snapshot { return git_history.regular_blob_text(tree, path) }
  let data = root.read_regular(path, max_bytes: 2 * 1024 * 1024) ?? { |_error| return Ok(null) }
  if bytes.from_text("\0") in data.data.slice(0, length: 8192) { return Ok(null) }
  Ok(data.data.utf8() ?? null)
}

pure frontmatter(text: Str) -> Object? {
  let lines = text.lines()
  return null when lines.is_empty() or lines[0] != "+++"
  var body: List[Str] = []
  for line in lines[1..] {
    if line == "+++" {
      guard let raw = toml.decode(body.join("\n")) else { return null }
      return raw.require(Object) ?? null
    }
    body += [line]
  }
  null
}

proc children(root: FsRoot, directory: Str) -> Result[List[Str]?, Error] {
  let path = Path(directory).require(RelPath)?
  guard let listing = root.children(path) else { return Ok(null) }
  return Ok(null) unless listing.enumeration_succeeded and listing.state == "complete"
  Ok([entry.name() for entry in listing.children])
}

proc no_live_collision(root: FsRoot, prefix: Str) -> Result[Bool, Error] {
  guard let docs = children(root, prefix + "docs")? else { return Ok(false) }
  guard let content = children(root, prefix + "docs/content")? else { return Ok(false) }
  return Ok(false) when "api" in content
  return Ok(true) unless "static" in docs
  guard let assets = children(root, prefix + "docs/static")? else { return Ok(false) }
  Ok("api" not in assets)
}

## Infer only a default API route backed by unambiguous, bounded source files.
export proc target(root: FsRoot, file: Str, text: Str, path: Str, snapshot: git_history.Tree?, known: Map[Bool]) -> Result[Str?, Error] {
  let suffix = "docs/content/_index.md"
  return Ok(null) unless path == "api/" and (file == suffix or file.ends_with("/" + suffix))
  let prefix = file[..file.count_chars() - suffix.count_chars()]
  let config = prefix + "docs/config.toml"
  let page = prefix + "docs/content/api.md"
  return Ok(null) unless config in known and page in known and file in known
  for candidate in [prefix + "docs/content/api", prefix + "docs/static/api"] {
    return Ok(null) unless [name for name in known.keys() if name == candidate or name.starts_with(candidate + "/")].is_empty()
  }
  return Ok(null) when snapshot == null and !no_live_collision(root, prefix)?
  let source = regular(root, file, snapshot)?
  return Ok(null) unless source == text
  guard let config_text = regular(root, config, snapshot)? else { return Ok(null) }
  guard let raw = toml.decode(config_text) else { return Ok(null) }
  guard let conf = raw.require(Object) else { return Ok(null) }
  let allowed = ["base_url", "theme", "title", "description", "generate_feeds", "build_search_index", "markdown", "extra"]
  return Ok(null) unless [key for key in conf.keys() if key not in allowed].is_empty()
  let url = (conf.get("base_url") ?? null).require(Str) ?? ""
  let theme = (conf.get("theme") ?? null).require(Str) ?? ""
  return Ok(null) unless rx"^https://baskingspot\.dev/[A-Za-z0-9_-]+/?$".matches(url) and theme == "baskingspot"
  let extra = (conf.get("extra") ?? null).require(Object) ?? {}
  return Ok(null) unless (extra.get("api") ?? null).require(Bool) ?? false
  guard let index = frontmatter(text) else { return Ok(null) }
  return Ok(null) unless [key for key in index.keys() if key != "title"].is_empty()
  guard let page_text = regular(root, page, snapshot)? else { return Ok(null) }
  guard let meta = frontmatter(page_text) else { return Ok(null) }
  return Ok(null) unless [key for key in meta.keys() if key not in ["title", "template"]].is_empty()
  return Ok(null) unless ((meta.get("template") ?? null).require(Str) ?? "") == "api.html"
  Ok(page)
}
