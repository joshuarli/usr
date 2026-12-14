##! Check the current checkout's harness switches before a client starts; the entry of the harness-enabled launcher.

use harnesses

const USAGE = """
usage: harness-enabled [-h] [--version] [--auth-export | --launch ...]
                       [HARNESS]
"""
const HELP = """
usage: harness-enabled [-h] [--version] [--auth-export | --launch ...]
                       [HARNESS]

Check the current usr checkout's harness switches without starting or probing clients.

positional arguments:
  HARNESS        switch ID: antigravity, claude, codex, command-code, copilot,
                 deepseek, devin, devin-free, fx, muse, opencode, opencode-go,
                 pi, pi-subagent-bridge; aliases listed below

options:
  -h, --help     show this help message and exit
  --version      show program's version number and exit
  --auth-export  for opencode: also permit the enabled Pi/OpenCode Go
                 credential dependency
  --launch ...   for pi/devin: check launch policy; devin also prints its
                 selected model

Aliases:
  cmd = command-code; agy = antigravity; dsh = deepseek.

Inputs:
  The current checkout's harnesses.json is the only enable/disable source.
  Pi launch checks read its tracked defaults, HOME/.pi/agent/settings.json
  (or PI_CODING_AGENT_DIR/settings.json), and the current directory's
  .pi/settings.json. Environment variables cannot enable a disabled harness.
  Devin launch checks enforce devin-free and print the selected native model
  for its shim to export as DEVIN_MODEL. No client or account is probed.

Exit status:
  0  Enabled, permitted credential dependency, help or version.
  1  Disabled harness/provider or blocked launch.
  2  Invalid arguments or malformed/unreadable configuration.

Examples:
  harness-enabled cmd
  harness-enabled opencode --auth-export
  harness-enabled pi --launch --provider devin --model MODEL
  harness-enabled pi --launch -- --literal-prompt
  harness-enabled devin --launch --print "repair this"

Bare invocation prints this help. After --launch, all arguments belong to the
selected harness, including --help and --; they are not rewritten.
"""

type Parsed = {harness: Str?, auth_export: Bool, launch: List[Str]?, remaining: List[Str]}

error Usage = Invalid(message: Str)

pure choices() -> List[Str] {
  var names: List[Str] = [name for name in harnesses.SWITCH_IDS]
  for pair in harnesses.CLI_HARNESSES {
    if pair[0] not in names { names = names.push(pair[0]) }
  }
  names |> sort()
}

pure number_like(token: Str) -> Bool {
  let digits = if token.starts_with("-") { token.byte_slice(1) } else { "" }
  if digits == "" { return false }
  let parts = digits.split(".")
  if parts.len() > 2 { return false }
  for part in parts {
    for index in range(part.byte_len()) {
      let digit = part.byte_slice(index, length: 1)
      if digit < "0" or digit > "9" { return false }
    }
  }
  if parts.len() == 1 { parts[0] != "" } else { parts[1] != "" }
}

pure positional(token: Str) -> Bool {
  !token.starts_with("-") or token == "-" or number_like(token) or " " in token
}

pure quoted(names: List[Str]) -> Str {
  [f"'{name}'" for name in names].join(", ")
}

proc parse(argv: List[Str]) -> Result[Parsed, Error] {
  var harness: Str? = null
  var auth_export = false
  var launch: List[Str]? = null
  var remaining: List[Str] = []
  var literal = false
  var chunk_harness = false
  var index = 0
  while index < argv.len() {
    let token = argv[index]
    index += 1
    if !literal and token == "--" {
      if harness != null and !chunk_harness { remaining = remaining.push(token) }
      literal = true
      continue
    }
    if literal or positional(token) {
      if harness == null {
        if token not in choices() {
          return Err(Usage.Invalid(f"argument HARNESS: invalid choice: '{token}' (choose from {quoted(choices())})"))
        }
        harness = token
        chunk_harness = true
      } else {
        remaining = remaining.push(token)
      }
      continue
    }
    chunk_harness = false
    let short_help = token.starts_with("-h") and !token.starts_with("--")
    let split = token.split("=", 1)
    let option = if short_help { "-h" } else { split[0] }
    let explicit: Str? = if short_help {
      if token.starts_with("-h=") { token.byte_slice(3) } else { null }
    } else if split.len() > 1 {
      split[1]
    } else {
      null
    }
    if option == "--help" or option == "-h" {
      if let given = explicit { return Err(Usage.Invalid(f"argument -h/--help: ignored explicit argument '{given}'")) }
      print $HELP
      exit 0
    } else if option == "--version" {
      if let given = explicit { return Err(Usage.Invalid(f"argument --version: ignored explicit argument '{given}'")) }
      print "harness-enabled 1.0"
      exit 0
    } else if option == "--auth-export" {
      if let given = explicit { return Err(Usage.Invalid(f"argument --auth-export: ignored explicit argument '{given}'")) }
      if launch != null { return Err(Usage.Invalid("argument --auth-export: not allowed with argument --launch")) }
      auth_export = true
    } else if option == "--launch" {
      if auth_export { return Err(Usage.Invalid("argument --launch: not allowed with argument --auth-export")) }
      if let given = explicit {
        launch = [given]
      } else {
        launch = argv[index..]
        index = argv.len()
      }
    } else {
      remaining = remaining.push(token)
    }
  }
  Ok(Parsed(harness: harness, auth_export: auth_export, launch: launch, remaining: remaining))
}

proc refuse(message: Str) -> Result[Int, Error] {
  eprint $USAGE
  eprint f"harness-enabled: error: {message}"
  Ok(2)
}

proc check(argv: List[Str]) -> Result[Int, Error] {
  if argv.is_empty() {
    print $HELP
    return Ok(0)
  }
  let parsed = match parse(argv) {
    Ok(value) => value
    Err(failure) => { return refuse(failure.message) }
  }
  guard let given = parsed.harness else { return refuse("HARNESS is required") }
  if !parsed.remaining.is_empty() and (parsed.launch == null or parsed.remaining[0] != "--") {
    return refuse("unrecognized arguments: " + parsed.remaining.join(" "))
  }
  let name = harnesses.canonical(given)
  if parsed.auth_export and name != "opencode" { return refuse("--auth-export requires opencode") }
  if parsed.launch != null and name not in ["pi", "devin"] { return refuse("--launch requires pi or devin") }
  let root = process.script_path()?.resolve()?.parent().parent().parent()
  let switches = match harnesses.read_switches(root) {
    Ok(value) => value
    Err(failure) => {
      eprint f"harness-enabled: {failure.message}"
      return Ok(2)
    }
  }
  let on = harnesses.enabled(switches, name) or (parsed.auth_export and harnesses.enabled(switches, "pi") and harnesses.enabled(switches, "opencode-go"))
  if on {
    if let given_launch = parsed.launch {
      let words = given_launch + parsed.remaining
      let reason: Str? = if name == "pi" {
        match harnesses.pi_launch_error(root, words, switches) {
          Ok(found) => found
          Err(failure) => {
            eprint f"harness-enabled: {failure.message}"
            return Ok(2)
          }
        }
      } else {
        harnesses.devin_launch_error(words, switches)
      }
      if let text = reason {
        eprint $text
        return Ok(1)
      }
    }
  }
  if !on {
    eprint f"{given} is disabled in {root}/harnesses.json; enable '{name}' and run make generate"
    return Ok(1)
  }
  if name == "devin" and parsed.launch != null {
    print (if harnesses.enabled(switches, "devin-free") { harnesses.DEVIN_FREE_MODEL } else { harnesses.DEVIN_FUSION_MODEL })
  }
  Ok(0)
}

let code = check(args) ?? { |failure|
  eprint f"harness-enabled: {failure.message}"
  2
}
exit code
