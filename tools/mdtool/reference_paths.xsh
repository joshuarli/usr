##! Plan Markdown reference path findings using only supplied repository facts.

use markdown_links as links
use reference_spans as spans
use reference_commands as commands

type Names = Map[Str, Bool]

## Tracked-path lookup tables. No filesystem is read here.
export type Inventory = {files: Names, dirs: Names, suffixes: Names, deps: Names}

## One finding guarded by optional checked on-disk lookup candidates.
export type Candidate = {finding: links.Finding, probe: List[Str]}

const EXT = rx"""(?i)\.(?:mdx?|markdown|rst|txt|rs|toml|ya?ml|json|py|pyi|sh|bash|c|h|cc|cpp|hpp|go|ts|tsx|js|jsx|mjs|cjs|rb|java|kt|swift|sql|cfg|ini|proto|tf|lua)$"""
const NOT_PATH = rx"""(?u)[\s:@?#\\|<>()\[\]{}=,;'\"`!%^&+]"""
const HOST = rx"""(?i)^(?:[a-z0-9-]+\.)+(?:com|org|net|io|dev|sh|app|ai|co|so|cloud|run|page|site|xyz)/"""
const URL = rx"""^[A-Za-z][A-Za-z0-9+.-]*:"""
const GENERATED = ["runs", "target", ".venv", "venv", "node_modules", ".tox", "dist", "build", "_build", ".next", ".output", "out", "output", "htmlcov", "coverage", "__pycache__", ".nuxt", ".svelte-kit", ".astro", ".docusaurus", ".turbo", ".cache", ".parcel-cache", ".vercel"]
const WORD_EDGES = rx"""^['"()\[\]{},;]+|['"()\[\]{},;]+$"""
const LOC = rx"(?u):\d+(?:-\d+)?$"
const DOTS = rx"\.+$"
const SLASHES = rx"/+$"
const STEM = rx"\.[A-Za-z0-9]+$"
const SCREAMING = rx"^[A-Z][A-Z_]*$"

pure parts_of(name: Str) -> List[Str] {
  [piece for piece in name.split("/") if piece != "" and piece != "."]
}

pure absolute(name: Str) -> Bool { name.starts_with("/") }

pure norm(name: Str) -> Str {
  var stack: List[Str] = []
  for part in parts_of(name) {
    if part == ".." and ! stack.is_empty() and stack[-1] != ".." {
      stack = stack[..-1]
    } else if part != ".." or ! absolute(name) {
      stack += [part]
    }
  }
  if absolute(name) { return "/" + stack.join("/") }
  if stack.is_empty() { "." } else { stack.join("/") }
}

pure join(base: Str, name: Str) -> Str {
  if base == "" or absolute(name) { name } else { base + "/" + name }
}

pure beside(file: Str, name: Str) -> Str {
  norm(join(file.split("/")[..-1].join("/"), name)).replace("\\", with: "/")
}

pure list_names(names: List[Str]) -> Names {
  var result: Names = {}
  for name in names {
    result = result.set(name, true)
  }
  result
}

## Build the legacy parent/suffix index from the caller's tracked paths and dependency names.
export pure index(tracked: List[Str], dependencies: List[Str]) -> Inventory {
  let files = list_names(tracked)
  var dirs: Names = {".": true}
  var suffixes: Names = {}
  for name in tracked {
    let bits = parts_of(name)
    for keep in range(1, bits.len()) {
      dirs = dirs.set(bits[..keep].join("/"), true)
    }
    let stem = STEM.replace(name, with: "")
    if stem != name {
      let names = stem.split("/")
      for i in range(0, names.len()) {
        suffixes = suffixes.set(names[i..].join("/"), true)
      }
    }
  }
  for name in tracked + dirs.keys() {
    let bits = name.split("/")
    for i in range(1, bits.len()) {
      suffixes = suffixes.set(bits[i..].join("/"), true)
    }
  }
  Inventory(files:, dirs:, suffixes:, deps: list_names(dependencies))
}

pure tracked_path(inv: Inventory, file: Str, name: Str) -> Bool {
  let nearby = beside(file, name)
  if name in inv.files or name in inv.dirs or name in inv.suffixes or (!nearby.starts_with("../") and (nearby in inv.files or nearby in inv.dirs)) {
    return true
  }
  let bits = parts_of(name)
  let file_bits = parts_of(file)
  for length in range(1, file_bits.len()) {
    let ancestor = file_bits[length - 1]
    if ! ((bits.len() > 1 and bits[1] == ancestor) or (bits.len() > 2 and bits[2] == ancestor)) { continue }
    for i in range(0, bits.len() - 1) {
      if bits[i] == ancestor {
        let candidate = join(file_bits[..length].join("/"), bits[i + 1..].join("/"))
        if candidate in inv.files or candidate in inv.dirs { return true }
        break
      }
    }
  }
  false
}

pure safe_candidate(name: Str) -> Bool {
  name != "" and !absolute(name) and "\0" not in name and norm(name) != ".." and !norm(name).starts_with("../")
}

pure candidate(file: Str, span: spans.Span, name: Str, code: Str, severity: Str, message: Str, target: Str) -> Candidate {
  let finding = links.Finding(file:, line: span.line, col: span.col + 1, code:, severity:, message:, target:)
  let nearby = beside(file, name)
  let paths = if name == nearby { [name] } else { [name, nearby] }
  Candidate(finding:, probe: [item for item in paths if safe_candidate(item)])
}

pure prefixless(name: Str) -> Str {
  if name.starts_with("./") { name.byte_slice(2) } else { name }
}

## Check path-like words first, before any command-name findings.
export pure words(file: Str, span: spans.Span, inv: Inventory, lexed: commands.Words, invoked: List[Str]) -> List[Candidate] {
  var out = []
  for i in range(0, lexed.raw.len()) {
    if lexed.bare[i] in invoked { continue }
    let original = lexed.raw[i]
    if !("=" in original) and original.starts_with("-") { continue }
    let value = if "=" in original { original.split("=")[1..].join("=") } else { original }
    let token = LOC.replace(DOTS.replace(WORD_EDGES.replace(value, with: ""), with: ""), with: "")
    let name = SLASHES.replace(prefixless(token), with: "")
    if "/" not in name or NOT_PATH.matches(token) or token.starts_with("~") or token.starts_with("/") or token.starts_with("$") or URL.matches(token) or commands.placeholder(token) { continue }
    let nearby = beside(file, name)
    if nearby == ".." or nearby.starts_with("../") or norm(name).starts_with("..") or HOST.matches(name) { continue }
    let parts = name.split("/")
    let first = parts[0]
    let local_top = first in inv.dirs or beside(file, first) in inv.dirs
    let file_like = EXT.matches(name)
    if !file_like and !local_top { continue }
    if first in GENERATED and first not in inv.dirs { continue }
    let scoped = parts[..2].join("/")
    if (first in inv.deps or scoped in inv.deps) and !(local_top and file_like) { continue }
    if tracked_path(inv, file, name) { continue }
    if local_top {
      out += [candidate(file, span, name, "R001", "warn", "repo path is not tracked", token)]
    } else {
      out += [candidate(file, span, name, "R005", "note", "path is not in this repo; another repo?", token)]
    }
  }
  out
}

## Check invoked scripts after command-name findings.
export pure scripts(file: Str, span: spans.Span, inv: Inventory, invoked: List[Str]) -> List[Candidate] {
  var out = []
  for invocation in invoked {
    let name = prefixless(invocation)
    if name.starts_with("-") or NOT_PATH.matches(name) or commands.placeholder(name) or SCREAMING.matches(name) { continue }
    let first = name.split("/")[0]
    if name.ends_with("/") or (first in GENERATED and first not in inv.dirs) or tracked_path(inv, file, name) { continue }
    if "/" not in name {
      out += [candidate(file, span, name, "R005", "note", "invoked script is not in this repo; one the reader creates?", name)]
    } else {
      out += [candidate(file, span, name, "R004", "warn", "invoked script is not tracked", name)]
    }
  }
  out
}

