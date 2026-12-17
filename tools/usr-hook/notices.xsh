##! Write or check THIRD-PARTY-NOTICES.txt, the license notices shipped in every usr-hook release archive.
##!
##! The notices cover what the release binary links: every crate on a normal dependency edge of
##! Cargo.lock for any target, the Rust standard library, and musl for the static Linux builds.
##! Each crate must offer MIT and ship a LICENSE-MIT file; anything else fails instead of being skipped.
##!
##!     xsh tools/usr-hook/notices.xsh          # rewrite the notices file
##!     xsh tools/usr-hook/notices.xsh --check  # exit 1 when it differs from Cargo.lock

## One crate on a normal dependency edge for any target.
export type Crate = {name: Str, version: Str, license: Str, directory: Path}

const RULE = "========================================================================"
const MIT_PERMISSION = """
Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
"""
const INTRO = "usr-hook includes the following third-party software. Each crate is used\nunder its MIT license option; the full license text follows each name."
const RUST_STDLIB = "Rust standard library (Apache-2.0 OR MIT, used under MIT)\nCopyright: The Rust Project Developers (see https://thanks.rust-lang.org)\n\n" + MIT_PERMISSION
const MIT_SPLIT = rx"(?u)\s+OR\s+"
const USAGE = "usage: notices.xsh [--check]"

type Package = {name: Str, version: Str, license: Str?, source: Str?, manifest_path: Str}
type Metadata = {packages: List[Package]}

pure expr_part(text: Str) -> Str {
  var start = 0
  var end = text.byte_len()
  while start < end {
    let byte = text.byte_at(start) ?? -1
    if byte == 40 or byte == 41 or byte == 32 { start += 1 } else { break }
  }
  while end > start {
    let byte = text.byte_at(end - 1) ?? -1
    if byte == 40 or byte == 41 or byte == 32 { end -= 1 } else { break }
  }
  text.byte_slice(start, end - start)
}

## True when MIT alone satisfies the SPDX expression: a top-level OR alternative, or the whole expression.
export pure offers_mit(expression: Str) -> Bool {
  return false when " AND " in expression
  var start = 0
  for hit in MIT_SPLIT.find(expression) {
    return true when expr_part(expression.byte_slice(start, hit.start - start)) == "MIT"
    start = hit.end
  }
  expr_part(expression.byte_slice(start, expression.byte_len() - start)) == "MIT"
}

pure rstrip_newlines(text: Str) -> Str {
  var end = text.byte_len()
  while end > 0 and (text.byte_at(end - 1) ?? 0) == 10 {
    end -= 1
  }
  text.byte_slice(0, end)
}

pure strerror(code: Int) -> Str {
  match code {
    1 => "Operation not permitted"
    2 => "No such file or directory"
    13 => "Permission denied"
    17 => "File exists"
    20 => "Not a directory"
    21 => "Is a directory"
    else => "Unknown error"
  }
}

pure python_os_error(failure: Error, location: Path) -> Str {
  let code = failure.errno ?? 0
  return failure.message when code == 0
  f"[Errno {code}] {strerror(code)}: '{location}'"
}

proc read_normalized(location: Path) -> Result[Str, Error] {
  match location.read_text() {
    Ok(text) => Ok(text.replace("\r\n", with: "\n").replace("\r", with: "\n"))
    Err(failure) => Err(failure)
  }
}

## Renders the complete notices text, rejecting a crate that does not offer MIT alone or has no readable LICENSE-MIT.
export proc render(crates: List[Crate], musl: Str) -> Result[Str, Error] {
  var sections: List[Str] = [INTRO, RUST_STDLIB]
  for crate in crates |> sort-by { {name: .name, version: .version} } {
    guard offers_mit(crate.license) else {
      return Err(error.failure(f"{crate.name} {crate.version} does not offer MIT alone: {crate.license}"))
    }
    let location = fp"{crate.directory}/LICENSE-MIT"
    let text = read_normalized(location) ?? { |failure|
      return Err(error.failure(f"{crate.name} {crate.version} has no readable LICENSE-MIT: {python_os_error(failure, location)}"))
    }
    sections += [f"{crate.name} {crate.version} ({crate.license}, used under MIT)\n\n{text.trim()}\n"]
  }
  sections += [f"musl libc (MIT), statically linked into the Linux builds\n\n{musl.trim()}\n"]
  let parts = [rstrip_newlines(section) + "\n" for section in sections]
  Ok(parts.join(separator: "\n" + RULE + "\n\n"))
}

pure quoted_list(words: List[Str]) -> Str {
  "[" + [f"'{word}'" for word in words].join(", ") + "]"
}

proc cargo(args: List[Str], manifest: Path) -> Result[Str, Error] {
  let words: NonEmpty[Str] = ["cargo", @args, "--locked", "--manifest-path", manifest.display()]
  let captured = (try run.capture --text @words) ?? { |failure|
    if failure is NotFound {
      return Err(error.failure("[Errno 2] No such file or directory: 'cargo'"))
    }
    return Err(error.failure(failure.message))
  }
  if !captured.status.success {
    let code = captured.status.exit_code() ?? -1
    return Err(error.failure(f"Command {quoted_list(words)} returned non-zero exit status {code}."))
  }
  Ok(captured.stdout)
}

proc linked_crates(manifest: Path) -> Result[List[Crate], Error] {
  let tree = cargo(["tree", "--target", "all", "-e", "normal,no-proc-macro", "--prefix", "none", "--format", "{p}"], manifest)?
  var linked: Set[Str] = set.from([])
  for line in tree.lines() {
    let words = line.words()
    if words.len() >= 2 {
      linked = linked.add(f"{words[0]} {words[1]}")
    }
  }
  let raw_metadata = cargo(["metadata", "--format-version", "1"], manifest)?
  let decoded = json.decode(raw_metadata) ?? { |failure| return Err(error.failure(failure.message)) }
  let metadata = decoded.require(Metadata) ?? { |failure| return Err(failure) }
  let crates: List[Crate] = collect {
    for package in metadata.packages {
      guard package.source != null else { continue }
      continue unless f"{package.name} v{package.version}" in linked
      yield Crate(name: package.name, version: package.version, license: package.license ?? "",
                  directory: fp"{package.manifest_path}".parent())
    }
  }
  Ok(crates)
}

proc script_root() -> Result[Path, Error] {
  let script = process.script_path()?
  let resolved = script.resolve()?
  Ok(resolved.parent())
}

proc notify_error(message: Str) -> Int {
  match io.write_stderr(f"notices: {message}\n") {
    Ok(_) | Err(_) => 1
  }
}

proc run_from(root: Path, argv: List[Str]) -> Int {
  let manifest = fp"{root}/Cargo.toml"
  let notices = fp"{root}/THIRD-PARTY-NOTICES.txt"
  let musl_location = fp"{root}/notices/musl-COPYRIGHT"
  let musl = read_normalized(musl_location) ?? { |failure|
    return python_os_error(failure, musl_location) |> notify_error(_)
  }
  let crates = linked_crates(manifest) ?? { return notify_error(.message) }
  let text = render(crates, musl) ?? { return notify_error(.message) }
  if argv == ["--check"] {
    let current: Str? = if notices.exists() ?? false {
      read_normalized(notices) ?? { |failure|
        return python_os_error(failure, notices) |> notify_error(_)
      }
    } else { null }
    let stale = match current {
      null => true
      some => some != text
    }
    if stale {
      eprint f"notices: {notices.name()} is stale; run xsh tools/usr-hook/notices.xsh"
      return 1
    }
    return 0
  }
  let staged = fs.temp_sibling(notices) ?? { |failure|
    return python_os_error(failure, notices) |> notify_error(_)
  }
  defer { if staged.exists() ?? false { let _ = staged.remove() } }
  staged.write(text, mode: 0o600) ?? { |failure|
    return python_os_error(failure, staged) |> notify_error(_)
  }
  match staged.rename(to: notices, overwrite: true) {
    Ok(_) => 0
    Err(failure) => python_os_error(failure, notices) |> notify_error(_)
  }
}

proc run_cli(argv: List[Str]) -> Int {
  guard argv == [] or argv == ["--check"] else {
    eprint $USAGE
    return 2
  }
  match script_root() {
    Ok(root) => run_from(root, argv)
    Err(failure) => notify_error(failure.message)
  }
}

proc main(...argv: List[Str]) -> Int {
  run_cli(argv)
}
