const BLOCK = "{\"decision\": \"block\", \"reason\": \"Devin sessions delegate only through native run_subagent subagents; pi-subagent-bridge is banned by policy.\"}\n"
const ASSIGNMENT = rx"^[A-Za-z_][A-Za-z0-9_]*="
const SEPARATORS = ";|&()`\n"
const WHITESPACE = " \t\r"
const KEYWORDS = ["if", "then", "do", "else", "!", "{"]
const SHELLS = ["sh", "bash", "zsh", "dash", "ash"]
const WRAPPERS = ["sudo", "doas", "env", "command", "exec", "nohup", "time", "nice", "ionice", "stdbuf", "xargs", "builtin"]
const LETTERS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
const MCP_BRIDGE = rx"(?:^|__)pi[-_]subagent[-_]bridge(?:__|\n?\z)"
const MCP_FIELDS = ["server", "server_name", "name", "tool", "tool_name"]
const COMMAND_FIELDS = ["command", "text_input", "bytes_input"]

error GuardError = Failure(message: Str)

pure basename(word: Str) -> Str {
  let parts = word.split("/")
  parts[parts.len() - 1]
}

pure is_invocation(word: Str) -> Bool {
  basename(word) in ["pi-subagent-bridge", "subagent-bridge"]
}

pure shell_command_option(argument: Str) -> Bool {
  if !argument.starts_with("-") { return false }
  let rest = argument[1..]
  if rest.is_empty() { return false }
  var found_c = false
  for character in rest {
    if character == "c" {
      found_c = true
    } else if !(character in LETTERS) {
      return false
    }
  }
  found_c
}

pure option_takes_value(executable: Str, option: Str) -> Bool {
  if executable == "sudo" { return option in ["-u", "--user", "-g", "--group", "-C", "--close-from"] }
  if executable == "doas" { return option in ["-u", "-C"] }
  if executable == "env" { return option in ["-u", "--unset", "-C", "--chdir"] }
  if executable == "nice" { return option in ["-n", "--adjustment"] }
  if executable == "ionice" { return option in ["-c", "-n", "-p"] }
  if executable == "stdbuf" { return option in ["-i", "-o", "-e"] }
  if executable == "xargs" { return option in ["-I", "-n", "-P", "-s"] }
  false
}

pure check_words(words: List[Str], depth: Int) -> Result[Bool, Error] {
  var index = 0
  while index < words.len() {
    let word = words[index]
    let base = basename(word)
    if ASSIGNMENT.matches(word) or word in KEYWORDS {
      index += 1
      continue
    }
    if is_invocation(word) { return Ok(true) }
    if base == "eval" {
      return check(words[index + 1..].join(separator: " "), depth + 1)
    }
    if base in SHELLS {
      var next = index + 1
      while next < words.len() {
        let argument = words[next]
        if shell_command_option(argument) {
          if next + 1 < words.len() {
            return check(words[next + 1], depth + 1)
          }
          return Ok(false)
        }
        if !argument.starts_with("-") {
          return Ok(is_invocation(argument))
        }
        next += 1
      }
      return Ok(false)
    }
    if !(base in WRAPPERS) { return Ok(false) }
    index += 1
    while index < words.len() and words[index].starts_with("-") {
      let option = words[index]
      index += 1
      if option == "--" { break }
      if base == "env" and (option.starts_with("-S") or option == "--split-string" or option.starts_with("--split-string=")) {
        var split = ""
        if option == "-S" or option == "--split-string" {
          if index >= words.len() { return Ok(false) }
          split = words[index]
          index += 1
        } else if option.starts_with("-S") {
          split = option[2..]
        } else {
          split = option[15..]
        }
        let quoted = [shlex.quote(argument) for argument in words[index..]]
        return check("env " + split + " " + quoted.join(separator: " "), depth + 1)
      }
      if option_takes_value(base, option) {
        index += 1
      }
    }
  }
  Ok(false)
}

pure check(command: Str, depth: Int) -> Result[Bool, Error] {
  if depth > 4 { return Ok(false) }
  let characters = [character for character in command]
  var position = 0
  var pending: Str? = null
  var state = "space"
  var words: List[Str] = []
  while state != "done" {
    var token = ""
    var quoted = false
    var escaped_state = "space"
    while true {
      var character = ""
      var at_end = false
      if pending != null {
        character = pending ?? ""
        pending = null
      } else if position < characters.len() {
        character = characters[position]
        position += 1
      } else {
        at_end = true
      }
      if state == "space" {
        if at_end {
          state = "done"
          break
        } else if character in WHITESPACE {
          if token != "" or quoted { break }
          continue
        } else if character == "#" {
          while position < characters.len() {
            let skipped = characters[position]
            position += 1
            if skipped == "\n" { break }
          }
        } else if character == "\\" {
          escaped_state = "word"
          state = "escape"
        } else if character in SEPARATORS {
          token = character
          state = "punct"
        } else if character == "'" or character == "\"" {
          state = character
        } else {
          token = character
          state = "word"
        }
      } else if state == "'" or state == "\"" {
        quoted = true
        if at_end {
          return Err(GuardError.Failure("No closing quotation"))
        } else if character == state {
          state = "word"
        } else if character == "\\" and state == "\"" {
          escaped_state = state
          state = "escape"
        } else {
          token += character
        }
      } else if state == "escape" {
        if at_end {
          return Err(GuardError.Failure("No escaped character"))
        } else {
          if (escaped_state == "'" or escaped_state == "\"") and character != "\\" and character != escaped_state {
            token += "\\"
          }
          token += character
          state = escaped_state
        }
      } else {
        if at_end {
          state = "done"
          break
        } else if character in WHITESPACE {
          state = "space"
          if token != "" or quoted { break }
          continue
        } else if character == "#" {
          while position < characters.len() {
            let skipped = characters[position]
            position += 1
            if skipped == "\n" { break }
          }
          state = "space"
          if token != "" or quoted { break }
          continue
        } else if state == "punct" {
          if character in SEPARATORS {
            token += character
          } else {
            if !(character in WHITESPACE) { pending = character }
            state = "space"
            break
          }
        } else if character == "'" or character == "\"" {
          state = character
        } else if character == "\\" {
          escaped_state = "word"
          state = "escape"
        } else if character in SEPARATORS {
          if !(character in WHITESPACE) { pending = character }
          state = "space"
          if token != "" or quoted { break }
          continue
        } else {
          token += character
        }
      }
    }
    if token != "" or quoted {
      var only_separators = true
      for character in token {
        if !(character in SEPARATORS) {
          only_separators = false
          break
        }
      }
      if only_separators {
        match check_words(words, depth) {
          Ok(true) => { return Ok(true) }
          Ok(false) => {}
          Err(error) => { return Err(error) }
        }
        words = []
      } else {
        words += [token]
      }
    }
  }
  match check_words(words, depth) {
    Ok(true) => { return Ok(true) }
    Ok(false) => {}
    Err(error) => { return Err(error) }
  }
  Ok(false)
}

pure truthy(value: Any) -> Bool {
  if value == null { return false }
  if value is Bool { return value == true }
  if value is Str {
    match value.require(Str) {
      Ok(text) => return text.byte_len() > 0
      Err(_) => return false
    }
  }
  if value is Int {
    match value.require(Int) {
      Ok(number) => return number != 0
      Err(_) => return false
    }
  }
  if value is Float {
    match value.require(Float) {
      Ok(number) => return number != 0.0
      Err(_) => return false
    }
  }
  if value is List[Any] {
    match value.require(List[Any]) {
      Ok(items) => return items.len() > 0
      Err(_) => return false
    }
  }
  if value is Map[Any] {
    match value.require(Map[Any]) {
      Ok(fields) => return fields.len() > 0
      Err(_) => return false
    }
  }
  true
}

proc decide() -> Result[Bool, Error] {
  let input = match io.stdin_text() {
    Ok(text) => text
    Err(_) => { return Err(GuardError.Failure("stdin")) }
  }
  let decoded = match json.decode(input) {
    Ok(value) => value
    Err(_) => { return Err(GuardError.Failure("json")) }
  }
  let data = match decoded.require(Map[Any]) {
    Ok(fields) => fields
    Err(_) => { return Err(GuardError.Failure("event")) }
  }
  var tool_name = ""
  if "tool_name" in data {
    let value = data.get("tool_name") ?? null
    match value {
      text is Str => {
        match text.require(Str) {
          Ok(found) => { tool_name = found }
          Err(_) => { return Err(GuardError.Failure("tool_name")) }
        }
      }
      else => { return Err(GuardError.Failure("tool_name")) }
    }
  }
  if MCP_BRIDGE.matches(tool_name) { return Ok(true) }
  let raw_input = data.get("tool_input") ?? null
  var tool_input: Map[Any] = {}
  if truthy(raw_input) {
    if !(raw_input is Map[Any]) { return Err(GuardError.Failure("tool_input")) }
    match raw_input.require(Map[Any]) {
      Ok(fields) => { tool_input = fields }
      Err(_) => { return Err(GuardError.Failure("tool_input")) }
    }
  }
  if tool_name == "mcp_call_tool" {
    for field in MCP_FIELDS {
      let value = tool_input.get(field) ?? null
      if value is Str {
        match value.require(Str) {
          Ok(text) => { if MCP_BRIDGE.matches(text) { return Ok(true) } }
          Err(_) => {}
        }
      }
    }
  }
  for field in COMMAND_FIELDS {
    let value = tool_input.get(field) ?? null
    if value is Str {
      match value.require(Str) {
        Ok(text) => {
          match check(text, 0) {
            Ok(true) => { return Ok(true) }
            Ok(false) => {}
            Err(failure) => { return Err(failure) }
          }
        }
        Err(_) => {}
      }
    }
  }
  Ok(false)
}

match decide() {
  Ok(true) => {
    match io.write_stdout(BLOCK) {
      Ok(_) => {}
      Err(_) => {}
    }
  }
  Ok(false) => {}
  Err(_) => {}
}
exit 0
