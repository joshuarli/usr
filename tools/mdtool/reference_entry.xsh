##! Feed the refs planner from the shared mdtool scope and checked source inputs.

use markdown_links as links
use metadata
use site_routes
use git_history
use repository_scope as scope
use source
use reference_spans as spans
use reference_commands as commands
use reference_paths as paths
use reference_audit as audit

type Flags = Map[Bool]
type Text = Map[Str]

## A current or prior tree as seen by the caller's one shared reader.
export type Batch = {names: List[Str], selected: List[Str], contents: Text, sites: List[metadata.Site], origin: Str?, records: List[Str]}
type Inventory = {path_index: paths.Inventory, commands: commands.Inventory, skill_roots: Flags}
const DOC = rx"(?i)(?:^|/)[^/]+\.(?:md|markdown|mdx|rst)$|(?:^|/)llms(?:-full)?\.txt$"
const HISTORY = rx"(?iu)(?:^|/)(?:CHANGELOG|CHANGES|HISTORY|NEWS|RELEASES?|RELEASE[-_]NOTES)(?:[-_.][^/]*)?\.(?:mdx?|rst|txt)$|(?:^|/)(?:changelogs?|release[-_]notes)/"
const PHONY = rx"(?u)^\s*\.PHONY\s*:\s*(.*)"
const MAKE_RULE = rx"(?u)^([^\s:=#$][^:=#]*?)\s*::?(?![=])"
const CARGO = rx"""(?mu)^\s*name\s*=\s*['"]([^'"]+)"""
const ROOT_PAGES = rx"(?iu)^(?:README|CONTRIBUTING|AGENTS|CLAUDE|SECURITY)\b"
const KNOWN_BINS = "tsc tsserver tsx ts-node vitest jest eslint prettier biome oxlint oxfmt playwright changeset next vite turbo nx lerna nitro nuxt wrangler vercel esbuild rollup webpack tailwindcss postcss knip astro svelte-kit drizzle-kit prisma husky lint-staged concurrently rimraf cross-env tsup storybook cypress mocha ava c8 nyc"
const DEP_FIELDS = ["dependencies", "devDependencies", "peerDependencies", "optionalDependencies"]

pure filename(entry: Str) -> Str { entry.split("/")[-1] }

pure make_input(entry: Str) -> Bool {
  filename(entry) in ["Makefile", "makefile", "GNUmakefile"] or entry.ends_with(".mk")
}

pure context_input(entry: Str) -> Bool {
  make_input(entry) or filename(entry) in ["Cargo.toml", "package.json"]
}

## Select once through the shared scope, then add only legacy refs context files.
## The caller reads these once and records unreadable entries for the shared reporter.
export proc read_names(repo: scope.Scope, selected: List[Str]) -> List[Str] {
  var seen: Flags = {}
  var out = []
  for entry in selected + [name for name in repo.names if context_input(name)] {
    if entry in repo.sparse or entry in seen { continue }
    seen = seen.set(entry, true)
    out += [entry]
  }
  out
}

pure make_targets(text: Str) -> List[Str] {
  var found = []
  for line in spans.lines_of(text) {
    let phony = PHONY.captures(line)
    if phony.len() == 2 {
      found += phony[1].fields()
    } else if !line.starts_with("\t") {
      let rule = MAKE_RULE.captures(line)
      if rule.len() == 2 { found += [target for target in rule[1].fields() if "%" not in target] }
    }
  }
  found
}

pure obj_names(value: Record, field: Str) -> List[Str] {
  let child = json.get(value, [field]) ?? { |_error| return [] }
  let object = child.require(Record) ?? { |_error| return [] }
  [item for item in object.keys()]
}

proc known(batch: Batch) -> Inventory {
  var make: Flags = {}
  var packages: Flags = {}
  var scripts: Flags = {}
  var runnable: Flags = {}
  var deps: Flags = {}
  var skills: Flags = {}
  var has_make = false
  var has_package = false
  for name in KNOWN_BINS.split(" ") {
    runnable = runnable.set(name, true)
  }
  for name in batch.names {
    if filename(name) == "SKILL.md" and "/" in name { skills = skills.set(name.split("/")[..-1].join("/"), true) }
  }
  for entry in batch.contents.keys() {
    let body = batch.contents[entry]
    let name = filename(entry)
    if make_input(entry) {
      has_make = true
      for target in make_targets(body) { make = make.set(target, true) }
    }
    if entry.ends_with("Cargo.toml") {
      let parts = CARGO.captures(body.split("[dependencies]")[0])
      if parts.len() == 2 { packages = packages.set(parts[1], true) }
    }
    if name != "package.json" { continue }
    let parsed = json.decode(body) ?? { |_error| continue }
    let manifest = parsed.require(Record) ?? { |_error| continue }
    has_package = true
    for script in obj_names(manifest, "scripts") { scripts = scripts.set(script, true) }
    for field in DEP_FIELDS {
      for dep in obj_names(manifest, field) {
        deps = deps.set(dep, true)
        runnable = runnable.set(dep, true).set(filename(dep), true)
      }
    }
    for bin in obj_names(manifest, "bin") { runnable = runnable.set(bin, true) }
    if let Ok(bin) = json.get(manifest, ["bin"]) {
      if let Ok(_mapped) = bin.require(Str) {
        if let Ok(package_name) = json.get(manifest, ["name"]) {
          if let Ok(name_text) = package_name.require(Str) {
            runnable = runnable.set(filename(name_text), true)
          }
        }
      }
    }
  }
  Inventory(path_index: paths.index(batch.names, deps.keys()), commands: commands.Inventory(
    has_makefile: has_make, make_targets: make, has_package:, scripts:, runnable:, cargo_packages: packages,
  ), skill_roots: skills)
}

pure shipped_skill(file: Str, roots: Flags) -> Bool {
  let bits = file.split("/")
  for segment in bits[..-1] {
    if segment.starts_with(".") { return false }
  }
  for i in range(1, bits.len()) {
    if bits[..i].join("/") in roots { return true }
  }
  false
}

pure site_subdirs(kind: Str) -> List[Str] {
  match kind {
    "docusaurus" => ["docs", "blog", "src/pages", ""],
    "astro" => ["src/content/docs", "src/pages", "src/content"],
    "mkdocs" => ["docs"],
    "mdbook" => ["src"],
    else => [],
  }
}

pure reader_page(file: Str, sites: List[metadata.Site]) -> Bool {
  if file.lower().ends_with(".mdx") { return true }
  if ROOT_PAGES.matches(filename(file)) { return false }
  guard let site = site_routes.containing(sites, file) else { return false }
  if site.kind in ["vitepress", "vuepress"] { return true }
  let prefix = if site.root == "." { "" } else { site.root + "/" }
  for base in site_subdirs(site.kind) {
    let start = if base == "" { prefix } else { prefix + base + "/" }
    if start != "" and file.starts_with(start) { return true }
  }
  false
}

proc plans(batch: Batch) -> List[audit.Plan] {
  let inv = known(batch)
  var found = []
  for entry in batch.selected {
    if !DOC.matches(entry) or HISTORY.matches(entry) { continue }
    let body = batch.contents.get(entry) ?? { |_error| continue }
    let context = audit.Context(paths: inv.path_index, commands: inv.commands, foreign_skill: shipped_skill(entry, inv.skill_roots), reader_page: reader_page(entry, batch.sites), own_origin: batch.origin)
    found += [audit.prepare(entry, body, context)]
  }
  found
}

pure recorded(file: Str, records: List[Str]) -> Bool {
  for entry in records {
    if file == entry or file.starts_with(entry + "/") { return true }
  }
  false
}

# A finding demoted to a note describes another place, except when its path starts with this repository's own name.
pure retired(row: links.Finding, own: Str?, gone: Flags) -> Str? {
  let target = if row.target.starts_with("./") { row.target.byte_slice(2) } else { row.target }
  let prefix = if let origin = own { filename(origin) + "/" } else { "" }
  if prefix != "" and target.starts_with(prefix) {
    let inside = target.byte_slice(prefix.byte_len())
    if inside in gone { return inside }
  }
  if row.severity == "note" { return null }
  for name in [target, links.normalized(row.file, target) ?? ""] {
    if name in gone { return name }
  }
  null
}

proc mark_retired(repo: scope.Scope, batch: Batch, rows: List[links.Finding]) -> Result[List[links.Finding], Error] {
  if !repo.git or rows.is_empty() { return Ok(rows) }
  let gone = git_history.deleted(repo.base)?
  var out = []
  for row in rows {
    let name = if row.code not in ["R001", "R004", "R005"] or recorded(row.file, batch.records) { null } else { retired(row, batch.origin, gone) }
    if name == null { out += [row]; continue }
    out += [links.Finding(file: row.file, line: row.line, col: row.col, code: "R007", severity: "error",
      message: "repo path was deleted; name its replacement", target: row.target)]
  }
  Ok(out)
}

## Evaluate a live or historical batch without walking or reading any input twice.
## Legacy historical path-existence checks intentionally fall back to the live checked root.
export proc findings(repo: scope.Scope, batch: Batch) -> Result[List[links.Finding], Error] {
  let planned = plans(batch)
  var exists: Flags = {}
  for plan in planned {
    for name in plan.disk_candidates {
      if name in exists { continue }
      let entry = Path(name).require(RelPath) ?? { |_error| continue }
      let kind = source.kind(repo.root, repo.base, entry) ?? ""
      exists = exists.set(name, kind != "" and kind != "missing")
    }
  }
  var found = []
  for plan in planned { found += audit.finish(plan, exists) }
  mark_retired(repo, batch, found)
}
