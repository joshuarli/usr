##! Read-only inventory of the basic setup for org Secrets and sandbox config copies.
##!
##! Prints JSON with names, places and sizes only; credential values never leave the scan.

use lib

const ASSIGN_RX = rx"""^\s*(?:export\s+|declare\s+-x\s+|typeset\s+-x\s+)?([A-Za-z_][A-Za-z0-9_]*)=(.*)$"""
const ACCOUNT_RX = rx"""account (\S+)"""
const NVIM_KEEP_RX = rx"""\.(?:lua|vim)$"""
const INIT_RX = rx"""^\.config/nvim/init\.(?:lua|vim)$"""
const NVIM_SKIP = [".git", "node_modules", "pack", "plugged", "bundle", "site", "undo", "backup", "swap", "sessions", "spell", ".repro"]
const NVIM_MAX_FILES = 40
const NVIM_MAX_BYTES = 128 * 1024

type ShellAssignment = {name: Str, line: Int, secret_value: Bool, keychain: Bool}
type TokenState = {items: List[lib.J], names: List[Str]}
type ManualState = {entries: List[lib.J], names: List[Str]}
type TokenScan = {items: List[lib.J], manual: List[lib.J]}

proc shell_assignments(text: Str) -> List[ShellAssignment] {
  var out: List[ShellAssignment] = []
  let lines = text.split("\n")
  for index in range(lines.len()) {
    let caps = ASSIGN_RX.captures(lines[index])
    if caps.len() <= 2 { continue }
    let value = caps[2]
    out += [ShellAssignment(name: caps[1], line: index + 1, secret_value: lib.secret_value(value), keychain: lib.macos_only(value))]
  }
  out
}

proc source_json(source: lib.Source) -> lib.J {
  match source {
    lib.SrcEnv(name) => { lib.jobj([lib.field("type", lib.jstr("env")), lib.field("name", lib.jstr(name))]) }
    lib.SrcRc(file, name) => {
      lib.jobj([lib.field("type", lib.jstr("rc")), lib.field("file", lib.jstr(file)), lib.field("name", lib.jstr(name))])
    }
    lib.SrcCmd(argv) => {
      lib.jobj([lib.field("type", lib.jstr("cmd")), lib.field("argv", lib.jarr([lib.jstr(word) for word in argv]))])
    }
  }
}

proc token_item(name: Str, source: lib.Source, from: Str, checked: Bool, reason: Str?, note: Str?) -> lib.J {
  var members: List[lib.JMember] = [lib.field("id", lib.jstr(f"env:{name}")), lib.field("section", lib.jstr("tokens")),
                                    lib.field("kind", lib.jstr("env")), lib.field("name", lib.jstr(name)),
                                    lib.field("source", source_json(source)), lib.field("from", lib.jstr(from)),
                                    lib.field("checked", lib.jbool(checked))]
  if reason != null { members += [lib.field("reason", lib.jstr(reason))] }
  if note != null { members += [lib.field("note", lib.jstr(note))] }
  lib.jobj(members)
}

proc add_token(state: TokenState, name: Str, source: lib.Source, from: Str, checked: Bool = true, reason: Str? = null,
               note: Str? = null) -> TokenState {
  if name in state.names { return state }
  TokenState(items: state.items + [token_item(name, source, from, checked, reason, note)], names: state.names + [name])
}

proc add_manual(state: ManualState, name: Str, place: Str, why: Str, todo: Str) -> ManualState {
  if name in state.names { return state }
  let entry = lib.jobj([lib.field("what", lib.jstr(f"{name} ({place})")), lib.field("why", lib.jstr(why)), lib.field("todo", lib.jstr(todo))])
  ManualState(entries: state.entries + [entry], names: state.names + [name])
}

proc manual_entry(what: Str, why: Str, todo: Str) -> lib.J {
  lib.jobj([lib.field("what", lib.jstr(what)), lib.field("why", lib.jstr(why)), lib.field("todo", lib.jstr(todo))])
}

proc scan_tokens(home: Path, platform: Str) -> TokenScan {
  var tokens = TokenState(items: [], names: [])
  var manuals = ManualState(entries: [], names: [])
  let home_text = home.display()

  if lib.has_command("gh") {
    let status = lib.run_command(["gh", "auth", "status", "--hostname", "github.com"])
    if status.ok {
      var who: Str? = null
      let found = ACCOUNT_RX.find(status.stdout + status.stderr)
      if found.len() > 0 {
        let caps = ACCOUNT_RX.captures(found[0].text)
        if caps.len() > 1 { who = caps[1] }
      }
      let prefix = if who != null { f"GitHub account {who}; " } else { "" }
      tokens = add_token(tokens, "GH_TOKEN", lib.SrcCmd(["gh", "auth", "token", "--hostname", "github.com"]), "`gh auth token`",
                         true, null, prefix + "gh uses it on the box; git over HTTPS needs its own sign-in")
    }
  }

  for name in lib.SHELL_RC {
    let path = lib.join_path(home_text, name)
    let text = lib.read_text_or_null(path)
    if text == null { continue }
    let contents = text
    for assignment in shell_assignments(contents) {
      if !lib.has_token_host(assignment.name) and !lib.is_secret_name(assignment.name) and !assignment.secret_value { continue }
      let place = f"~/{name}:{assignment.line}"
      if !lib.secret_name_ok(assignment.name) {
        manuals = add_manual(manuals, assignment.name, place, "Secrets reserve this variable name for sandbox or trust configuration",
                             "if a box needs it, set it there by hand")
        continue
      }
      if !lib.has_token_host(assignment.name) {
        manuals = add_manual(manuals, assignment.name, place, "this skill does not know which HTTPS API hosts it is for",
                             f"if its client sends it in an HTTPS header, `instabox secrets set {assignment.name} --org <org> --host <api-host>` and select it on the box; other credentials need their own setup there")
        continue
      }
      let checked = !assignment.keychain
      let reason = if assignment.keychain {
        "your shell reads it from the macOS keychain: checking it runs that lookup once, at push time"
      } else {
        null
      }
      tokens = add_token(tokens, assignment.name, lib.SrcRc(path.display(), assignment.name), place, checked, reason, null)
    }
  }

  for name in lib.token_host_names() {
    let value = env.get(name) ?? ""
    if value.is_empty() { continue }
    tokens = add_token(tokens, name, lib.SrcEnv(name), "this shell’s environment")
  }

  if !("GH_TOKEN" in tokens.names) {
    let why = if lib.has_command("gh") { "gh is not signed in on this machine" } else { "gh is not installed on this machine" }
    manuals.entries += [manual_entry("GitHub token (GH_TOKEN)", why,
                                     "sign in here with `gh auth login` and run this again; or put a token in yourself: `instabox secrets set GH_TOKEN --org <org> --host api.github.com --host github.com` (it prompts without echo)")]
  }
  let claude_why = if platform == "darwin" {
    "the sign-in on this machine is in the macOS keychain, and is never read"
  } else {
    "the sign-in on this machine is never read"
  }
  let claude_todo = if "ANTHROPIC_API_KEY" in tokens.names {
    "skip it: ANTHROPIC_API_KEY is in the plan, and Claude Code uses that; or run `claude`, then /login, on each box"
  } else {
    "run `claude`, then /login, on each box"
  }
  manuals.entries += [manual_entry("Claude Code sign-in", claude_why, claude_todo)]
  if !("OPENAI_API_KEY" in tokens.names)
    and (lib.has_command("codex") or lib.stat_or_null(lib.join_path(home_text, ".codex")) != null) {
    manuals.entries += [manual_entry("Codex sign-in",
                                     "no OPENAI_API_KEY in your shell files; a ChatGPT sign-in cannot be copied (its refresh token rotates)",
                                     "on each box: `codex login --device-auth`; or `instabox secrets set OPENAI_API_KEY --org <org> --host api.openai.com`, then select it on each box")]
  }
  TokenScan(items: tokens.items, manual: manuals.entries)
}

proc file_entry(home: Path, section: Str, rel: Str, transform: Str, note: Str?) -> lib.J? {
  let source = lib.join_path(home.display(), rel)
  let info = lib.stat_or_null(source)
  guard let stat = info else { return null }
  if stat.kind != "file" { return null }
  let file = lib.jobj([lib.field("path", lib.jstr(rel)), lib.field("src", lib.jstr(source.display())),
                       lib.field("transform", lib.jstr(transform)), lib.field("bytes", lib.jint(stat.size))])
  let oversized = stat.size > lib.FILE_MAX_VALUE
  var members: List[lib.JMember] = [lib.field("id", lib.jstr(f"file:{rel}")), lib.field("section", lib.jstr(section)),
                                    lib.field("kind", lib.jstr("file")), lib.field("path", lib.jstr(rel)),
                                    lib.field("files", lib.jarr([file])), lib.field("bytes", lib.jint(stat.size)),
                                    lib.field("checked", lib.jbool(!oversized))]
  if note != null { members += [lib.field("note", lib.jstr(note))] }
  if oversized { members += [lib.field("reason", lib.jstr(f"{stat.size} bytes: over the config-copy limit of 64 KiB per file"))] }
  lib.jobj(members)
}

proc scan_git(home: Path) -> List[lib.J] {
  var out: List[lib.J] = []
  let main = file_entry(home, "git", ".gitconfig", "gitconfig",
                        "osxkeychain and other macOS-only lines, credentials and commit signing left out")
  if main != null {
    let entry = main
    out += [entry]
  }
  let xdg = file_entry(home, "git", ".config/git/config", "gitconfig", "macOS-only lines and credentials left out")
  if xdg != null {
    let entry = xdg
    out += [entry]
  }
  var ignore: Str? = null
  let result = lib.run_command(["git", "config", "--global", "--get", "core.excludesfile"], home: home.display())
  let value = if result.ok { result.stdout.trim() } else { "" }
  if !value.is_empty() {
    let expanded = if value.starts_with("~/") {
      lib.join_path(home.display(), value[2..value.count_chars()]).display()
    } else if value.starts_with("$HOME/") {
      home.display() + value[5..value.count_chars()]
    } else {
      value
    }
    if expanded.starts_with("/") {
      let relative = lib.home_relative(home, Path(expanded).normalize())
      if relative != null { ignore = relative }
    }
  }
  if ignore == null {
    if lib.stat_or_null(lib.join_path(home.display(), ".config/git/ignore")) != null { ignore = ".config/git/ignore" }
  }
  if let relative = ignore {
    let entry = file_entry(home, "git", relative, "text", "your global gitignore")
    if entry != null {
      let present = entry
      out += [present]
    }
  }
  out
}

proc scan_editor(home: Path) -> List[lib.J] {
  var out: List[lib.J] = []
  for relative in [".vimrc", ".tmux.conf", ".config/tmux/tmux.conf"] {
    let entry = file_entry(home, "editor", relative, "text", null)
    if entry != null {
      let present = entry
      out += [present]
    }
  }
  let nvim_dir = lib.join_path(home.display(), ".config/nvim")
  let real = match nvim_dir.resolve() {
    Ok(resolved) => resolved
    Err(_) => nvim_dir
  }
  let info = lib.stat_or_null(real)
  if info != null and info?.kind == "dir" {
    var files: List[lib.J] = []
    var left: List[Str] = []
    var total_bytes = 0
    var has_init = false
    for relative in lib.list_files(real, NVIM_SKIP) {
      let top = !("/" in relative)
      let keep = NVIM_KEEP_RX.matches(relative) or (top and relative == "lazy-lock.json")
      if !keep { continue }
      let path = f".config/nvim/{relative}"
      let source = lib.join_path(real.display(), relative)
      let stat = lib.stat_or_null(source)
      if stat == null or !lib.config_path_ok(path) { continue }
      let present = stat
      if present.kind != "file" { continue }
      if present.size > lib.FILE_MAX_VALUE {
        left += [f"{relative} ({present.size} bytes)"]
        continue
      }
      let transform = if relative.ends_with(".json") { "raw" } else { "text" }
      files += [lib.jobj([lib.field("path", lib.jstr(path)), lib.field("src", lib.jstr(source.display())),
                          lib.field("transform", lib.jstr(transform)), lib.field("bytes", lib.jint(present.size))])]
      total_bytes += present.size
      if INIT_RX.matches(path) { has_init = true }
    }
    if has_init {
      let over = files.len() > NVIM_MAX_FILES or total_bytes > NVIM_MAX_BYTES
      var notes = ["plugins are not copied: your plugin manager installs them on the box"]
      if left.len() > 0 {
        let omitted = left.join(separator: ", ")
        notes += [f"left out, over 64 KiB: {omitted}"]
      }
      var members: List[lib.JMember] = [lib.field("id", lib.jstr("files:.config/nvim")), lib.field("section", lib.jstr("editor")),
                                        lib.field("kind", lib.jstr("file")), lib.field("path", lib.jstr(".config/nvim")),
                                        lib.field("files", lib.jarr(files)), lib.field("bytes", lib.jint(total_bytes)),
                                        lib.field("checked", lib.jbool(!over)), lib.field("note", lib.jstr(notes.join(separator: "; ")))]
      if over { members += [lib.field("reason", lib.jstr(f"{files.len()} files: over the suggested config-copy size; review before selecting"))] }
      out += [lib.jobj(members)]
    }
  }
  out
}

proc platform_name() -> Str {
  match system.uname() {
    Ok(info) => {
      if info.sysname == "Darwin" { return "darwin" }
      if info.sysname == "Linux" { return "linux" }
      info.sysname.lower()
    }
    Err(_) => "linux"
  }
}

## Scans the current home for token names and config copies.
export proc scan() -> Result[lib.J, Error] {
  let home_spelling = env.get("HOME") ?? ""
  let home = lib.absolute_path(home_spelling)?
  let platform = platform_name()
  let tokens = scan_tokens(home, platform)
  let items = tokens.items + scan_git(home) + scan_editor(home)
  Ok(lib.jobj([lib.field("version", lib.jint(lib.FORMAT)), lib.field("home", lib.jstr(home.display())),
               lib.field("platform", lib.jstr(platform)), lib.field("items", lib.jarr(items)),
               lib.field("manual", lib.jarr(tokens.manual))]))
}

proc main() -> Int {
  if args.len() > 0 {
    eprint "usage: scan.xsh > scan.json"
    return 2
  }
  match scan() {
    Ok(inventory) => {
      print (lib.render_pretty(inventory))
      0
    }
    Err(failure) => {
      eprint $failure.message
      1
    }
  }
}

if lib.is_main(module.path()) { exit main() }
