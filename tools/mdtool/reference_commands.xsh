##! Check documented Make, package-manager and Cargo command references.

use markdown_links as links
use reference_spans as spans

## Names already resolved by the caller's repository inventory.
export type Inventory = {
  has_makefile: Bool,
  make_targets: Map[Str, Bool],
  has_package: Bool,
  scripts: Map[Str, Bool],
  runnable: Map[Str, Bool],
  cargo_packages: Map[Str, Bool],
}

## A prepared span's original command words and quote-stripped command words.
export type Words = {raw: List[Str], bare: List[Str]}

type Script = {tool: Str, name: Str, explicit: Bool}
const PLACEHOLDER = rx"""(?u)<[^>]+>|\bNN\b|\{[^}]*\}|\*|\$[A-Za-z_]|\.\.\.|\bpath/to\b|\b(?:owner|org|user)/repo\b|(?:^|[/\s])(?:foo|bar|baz|qux|foobar|xxx|example|your[-_][\w-]*|my[-_][\w-]*|some[-_][\w-]*|[\w-]+-name)(?=[./\s]|$)"""
const SHELL_COMMENT = rx"(?u)(?:^|\s)#.*$"
const TOKEN_EDGES = rx"""^['"()\[\]{},;]+|['"()\[\]{},;]+$"""
const DOT_TAIL = rx"\.+$"
const QUOTE_EDGES = rx"""^['"]+|['"]+$"""
const ASSIGN = rx"^[A-Za-z_][A-Za-z0-9_]*="
const NAME = rx"^[A-Za-z0-9_.-]+$"
const SCRIPT = rx"^[A-Za-z0-9_:.@/-]+$"
const CARGO = rx"^[A-Za-z0-9_-]+$"
const DIGITS = rx"(?u)^\d+$"
const SHELL_SEP = ["&&", "||", ";", "|", "&", "(", ")", "then", "do"]
const WRAPPERS = ["sudo", "env", "time", "exec", "command"]
const TOOLS = ["npm", "pnpm", "yarn", "bun"]
const VALUES = ["--filter", "-F", "-C", "--dir", "--prefix", "--cwd", "--workspace", "-w"]
const PNPM = "add install i update up upgrade remove rm uninstall un link ln unlink import rebuild rb prune fetch install-test it patch patch-commit patch-remove audit list ls ll la outdated why licenses exec dlx create publish pack recursive server store root bin setup init deploy doctor config c get set env help self-update dedupe cache approve-builds ignored-builds sbom login logout whoami version view info owner dist-tag docs home repo search unpublish deprecate completion x catalog node"
const YARN = "add audit autoclean bin cache check config constraints create dedupe dlx exec explain generate-lock-entry global help import info init install licenses link list login logout node npm outdated owner pack patch patch-commit plugin policies publish rebuild remove search sdks set stage tag team unlink unplug up upgrade upgrade-interactive version versions why workspace workspaces"

pure commands(words: List[Str]) -> List[List[Str]] {
  var answer = []
  var pending = []
  for word in words {
    if word in SHELL_SEP {
      if ! pending.is_empty() { answer += [pending] }
      pending = []
    } else {
      pending += [word]
    }
  }
  if ! pending.is_empty() { answer += [pending] }
  answer
}

pure command_head(words: List[Str]) -> List[Str] {
  var index = 0
  while index < words.len() and (ASSIGN.matches(words[index]) or words[index] in WRAPPERS) {
    index += 1
  }
  words[index..]
}

pure package_command(cmd: List[Str]) -> Script? {
  let tool = cmd[0]
  return null when tool not in TOOLS
  var i = 1
  while true {
    while i < cmd.len() and cmd[i].starts_with("-") {
      let arg = cmd[i]
      return null when arg == "--if-present"
      i += if arg in VALUES and !(tool == "pnpm" and arg == "-w") { 2 } else { 1 }
    }
    return null when i >= cmd.len()
    if tool != "yarn" or cmd[i] != "workspace" { break }
    i += 2
  }
  let sub = cmd[i]
  if sub in ["run", "run-script"] {
    i += 1
    while i < cmd.len() and cmd[i].starts_with("-") {
      return null when cmd[i] == "--if-present"
      i += 1
    }
    return null when i >= cmd.len()
    return Script(tool:, name: cmd[i], explicit: true)
  }
  let test_alias = sub in ["test", "t", "tst"]
  if tool == "npm" and !test_alias { return null }
  return null when tool == "bun"
  if test_alias { return Script(tool:, name: "test", explicit: true) }
  return null when sub == "start" or sub in (if tool == "pnpm" { PNPM } else { YARN }).split(" ")
  Script(tool:, name: sub, explicit: false)
}

pure key(name: Str) -> Str { name }

pure add(file: Str, span: spans.Span, foreign: Bool, code: Str, detail: Str, target: Str) -> links.Finding {
  let hint = if foreign { "; the skill may run in another repo" } else { "" }
  links.Finding(file:, line: span.line, col: span.col + 1, code:, severity: if foreign { "note" } else { "warn" }, message: detail + hint, target:)
}

pure make_refs(file: Str, span: spans.Span, foreign: Bool, cmd: List[Str], inventory: Inventory) -> List[links.Finding] {
  var out = []
  var i = 1
  while i < cmd.len() {
    let arg = cmd[i]
    if arg in ["-C", "-f", "--file", "--directory"] { break }
    if arg in ["-j", "-I"] {
      i += if i + 1 < cmd.len() and DIGITS.matches(cmd[i + 1]) { 2 } else { 1 }
      continue
    }
    i += 1
    if arg.starts_with("-") or "=" in arg { continue }
    if ! NAME.matches(arg) or PLACEHOLDER.matches(arg) { break }
    if arg not in inventory.make_targets {
      out += [add(file, span, foreign, "R002", "make target is not declared", arg)]
    }
  }
  out
}

## Normalize a code span exactly once for both path and command rules.
export pure words_for(span: spans.Span) -> Words? {
  let token = if span.shell {
    SHELL_COMMENT.replace(span.text, with: "").trim()
  } else {
    DOT_TAIL.replace(TOKEN_EDGES.replace(span.text, with: ""), with: "")
  }
  return null when token == "" or (!span.shell and PLACEHOLDER.matches(token))
  let raw = [piece.text for piece in rx"(?u)[^\s\u{1c}-\u{1f}]+".find(token)]
  let bare = [QUOTE_EDGES.replace(word, with: "") for word in raw]
  Words(raw:, bare:)
}

## Apply the shared placeholder rejection used by both command and path rules.
export pure placeholder(token: Str) -> Bool { PLACEHOLDER.matches(token) }

## Find invoked script arguments without re-tokenizing the span.
export pure script_targets(lexed: Words, shell: Bool) -> List[Str] {
  if !shell and lexed.raw.len() == 1 {
    let one = lexed.raw[0]
    if one.starts_with("'") or one.starts_with("\"") or rx"(?u)^\./[\w.-]+$".matches(one) { return [] }
  }
  var out = []
  for group in commands(lexed.bare) {
    let cmd = command_head(group)
    if cmd.is_empty() { continue }
    if cmd[0].starts_with("./") or cmd[0].starts_with("scripts/") {
      out += [cmd[0]]
    } else if cmd[0] in ["sh", "bash", "zsh", "source", "."] and cmd.len() > 1 and !cmd[1].starts_with("-") {
      out += [cmd[1]]
    }
  }
  out
}

## Produce command-name findings. The caller still owns path refs and contextual demotions.
export proc findings(file: Str, span: spans.Span, foreign: Bool, inventory: Inventory) -> List[links.Finding] {
  guard let lexed = words_for(span) else { return [] }
  findings_for(file, span, foreign, inventory, lexed)
}

## Apply command rules to the same prepared span used by path rules.
export proc findings_for(file: Str, span: spans.Span, foreign: Bool, inventory: Inventory, lexed: Words) -> List[links.Finding] {
  let words = lexed.raw
  let bare = lexed.bare
  var out = []
  for group in commands(bare) {
    let cmd = command_head(group)
    if cmd.is_empty() { continue }
    if cmd[0] == "make" and inventory.has_makefile {
      out += make_refs(file, span, foreign, cmd, inventory)
    }
    if inventory.has_package {
      if let call = package_command(cmd) {
        if SCRIPT.matches(call.name) and ! PLACEHOLDER.matches(call.name) and call.name not in inventory.scripts and (call.explicit or call.name not in inventory.runnable) and !(call.tool == "bun" and ("/" in call.name or "." in call.name)) {
          let names = inventory.scripts.keys() |> sort-by(key) |> collect()
          let matches = call.name.close_matches(names)
          let hint = if matches.is_empty() { "" } else { f"; did you mean {matches[0]}?" }
          out += [add(file, span, foreign, "R006", "package.json script is not declared" + hint, f"{call.tool} {call.name}")]
        }
      }
    }
  }
  for group in commands(words) {
    let cmd = command_head(group)
    if cmd.len() < 2 or cmd[0] != "cargo" { continue }
    for i in range(0, cmd.len() - 1) {
      let name = cmd[i + 1]
      if cmd[i] in ["-p", "--package"] and CARGO.matches(name) and name not in inventory.cargo_packages {
        out += [add(file, span, foreign, "R003", "cargo package is not declared", name)]
      }
    }
  }
  out
}

