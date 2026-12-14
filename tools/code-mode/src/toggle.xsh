##! Turn Claude Code's experimental Code Mode on or off for new sessions by editing one line of the tracked Claude user settings.

## Why the toggle refuses to read or change the Claude settings.
export error ToggleError = NotJson | NoEnv | Override | NoBlock | NoLine | Unstaged | Collateral

## The tracked Claude user settings the toggle edits.
export const SETTINGS = "dotfiles/base/.claude/settings.json"
## The environment variable that opts a session into Code Mode.
export const VARIABLE = "CLAUDE_CODE_EXPERIMENTAL_CODE_MODE"

type Block = {body_start: Int, body_end: Int, indent: Str}

type Flipped = {turn_on: Bool, content: Str}

const OPENER = rx"""\n[ \t]*"env"\s*:\s*\{"""
const TRAILING = rx"\s+$"

proc undecorated(text: Str) -> Result[Map[Any], Error] {
  let decoded = match json.decode(text) {
    Ok(value) => value
    Err(failure) => { return Err(ToggleError.NotJson(f"{SETTINGS} is not JSON: {failure.message}")) }
  }
  let top = match decoded.require(Map[Any]) {
    Ok(value) => value
    Err(_) => { return Err(ToggleError.NoEnv(f"{SETTINGS} needs an env object")) }
  }
  Ok(top)
}

## The env object of the settings text.
export proc env_of(text: Str) -> Result[Map[Any], Error] {
  let top = undecorated(text)?
  let section: Any = top.get("env") ?? null
  match section.require(Map[Any]) {
    Ok(value) => Ok(value)
    Err(_) => Err(ToggleError.NoEnv(f"{SETTINGS} needs an env object"))
  }
}

## Whether the settings text turns Code Mode on; an explicit value other than "1" is refused.
export proc enabled(text: Str) -> Result[Bool, Error] {
  let variables = env_of(text)?
  let value: Any = variables.get(VARIABLE) ?? null
  if value == null { return Ok(false) }
  if value == "1" { return Ok(true) }
  Err(ToggleError.Override(f"{SETTINGS} sets {VARIABLE} to {json.encode(value)?}; only an absent value or \"1\" is the toggle's, so edit it by hand"))
}

pure rstrip(text: Str) -> Str {
  TRAILING.replace(text, with: "")
}

pure is_blank(line: Str) -> Bool {
  line.trim() == ""
}

proc last_nonblank(lines: List[Str]) -> Int? {
  var found: Int? = null
  for index in range(lines.len()) {
    if !is_blank(lines[index]) { found = index }
  }
  found
}

proc env_blocks(text: Str) -> List[Block] {
  var blocks: List[Block] = []
  for opener in OPENER.find(text) {
    let inner = opener.text.byte_slice(1, length: opener.text.byte_len() - 1)
    let indent = inner.byte_slice(0, length: inner.find("\"env\"") ?? 0)
    let after = text.byte_slice(opener.end)
    let brace = regex.compile("[{}]")?.find(after)
    if brace.len() == 0 { continue }
    if brace[0].text != "}" { continue }
    let wanted = "\n" + indent
    let close_at = opener.end + brace[0].start
    let body_end = close_at - wanted.byte_len()
    if body_end < opener.end { continue }
    if text.byte_slice(body_end, length: wanted.byte_len()) != wanted { continue }
    blocks = blocks.push(Block(body_start: opener.end, body_end: body_end, indent: indent))
  }
  blocks
}

proc without_variable(variables: Map[Any]) -> Map[Any] {
  var kept: Map[Any] = {}
  for {key, value} in variables {
    if key != VARIABLE { kept[key] = value }
  }
  kept
}

proc same_json(left: Any, right: Any) -> Result[Bool, Error] {
  Ok(json.encode(left)? == json.encode(right)?)
}

proc without_env(top: Map[Any]) -> Map[Any] {
  var kept: Map[Any] = {}
  for {key, value} in top {
    if key != "env" { kept[key] = value }
  }
  kept
}

## The settings text with Code Mode flipped, changing only the variable's line.
export proc flipped(text: Str) -> Result[Flipped, Error] {
  let turn_on = !enabled(text)?
  let blocks = env_blocks(text)
  if blocks.len() != 1 {
    return Err(ToggleError.NoBlock(f"{SETTINGS} must have one top-level env block without nested objects"))
  }
  let block = blocks[0]
  var lines = text.byte_slice(block.body_start, length: block.body_end - block.body_start).split("\n")
  let entry = regex.compile("^[ \\t]*\"" + VARIABLE + "\"\\s*:")?
  if turn_on {
    let last = last_nonblank(lines)
    let indent = block.indent + "  "
    let added = f"{indent}\"{VARIABLE}\": \"1\""
    if last == null {
      lines = ["", added]
    } else {
      let at = last ?? 0
      lines = lines[0..at] + [rstrip(lines[at]) + ","] + [added] + lines[at + 1..]
    }
  } else {
    let matches = [index for index in range(lines.len()) if entry.matches(lines[index])]
    if matches.len() != 1 { return Err(ToggleError.NoLine(f"{SETTINGS} must have {VARIABLE} on a line of its own")) }
    let removed = lines[matches[0]]
    lines = lines[0..matches[0]] + lines[matches[0] + 1..]
    if !rstrip(removed).ends_with(",") {
      let previous = last_nonblank(lines)
      if previous != null {
        let at = previous ?? 0
        let tidy = rstrip(lines[at])
        let unmarked = if tidy.ends_with(",") { tidy.byte_slice(0, length: tidy.byte_len() - 1) } else { tidy }
        lines = lines[0..at] + [unmarked] + lines[at + 1..]
      }
    }
  }
  let tail_start = block.body_end
  let content = text.byte_slice(0, length: block.body_start) + lines.join("\n") + text.byte_slice(tail_start)
  let before = undecorated(text)?
  let after = undecorated(content)?
  let before_env = env_of(text)?
  var expected = before_env
  if turn_on { expected[VARIABLE] = "1" } else { expected = without_variable(before_env) }
  let changed_env = !same_json(env_of(content)?, expected)?
  let changed_rest = !same_json(without_env(after), without_env(before))?
  if changed_env or changed_rest {
    return Err(ToggleError.Collateral(f"toggling {VARIABLE} would change more than that one setting"))
  }
  Ok(Flipped(turn_on: turn_on, content: content))
}

proc git(root: Path, words: List[Str]) -> Result[Str, Error] {
  let argv = ["--literal-pathspecs", "-C", root.display()] + words
  let out = run.text --timeout=10s git @argv
  Ok(out)
}

## Flips Code Mode in the checkout's settings and stages only that file; true when it is now on.
export proc apply(root: Path) -> Result[Bool, Error] {
  let target = fp"{root}/{SETTINGS}"
  let unstaged = git(root, ["diff", "--name-only", "--", SETTINGS])?
  if unstaged != "" {
    return Err(ToggleError.Unstaged(f"stage or stash the unstaged changes to {SETTINGS} first"))
  }
  let flip = flipped(target.read_text()?)?
  let mode = target.metadata()?.mode.bit_and(0o777)
  target.write_atomic(flip.content)?
  target.chmod(mode)?
  let staged = git(root, ["add", "--", SETTINGS])?
  Ok(flip.turn_on)
}

## "on" or "off" for the checkout's settings.
export proc status(root: Path) -> Result[Str, Error] {
  let on = enabled(fp"{root}/{SETTINGS}".read_text()?)?
  Ok(if on { "on" } else { "off" })
}

## Runs the toggle command line and returns its exit status.
export proc run_cli(argv: List[Str], root: Path) -> Int {
  if argv == ["--status"] {
    match status(root) {
      Ok(word) => {
        print $word
        return 0
      }
      Err(failure) => {
        eprint f"code-mode toggle: {failure.message}"
        return 1
      }
    }
  }
  if argv.len() > 0 {
    eprint "usage: toggle [--status]"
    return 2
  }
  match apply(root) {
    Ok(turned_on) => {
      if turned_on {
        print f"Code Mode on for new interactive Claude sessions; staged {SETTINGS}. The first session asks to confirm, and Code Mode sessions resume only with it on."
      } else {
        print f"Code Mode off for new sessions; staged {SETTINGS}. Resume a Code Mode session with {VARIABLE}=1 claude --resume."
      }
      0
    }
    Err(failure) => {
      eprint f"code-mode toggle: {failure.message}"
      1
    }
  }
}
