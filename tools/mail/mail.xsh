##! Command line entry point for durable agent mail.

use mail_lib
use mail_json
use mail_client
use mail_store
use mail_hub
use mail_mcp
use mail_help

type Parsed = {
  command: Str,
  as_json: Bool,
  ack: Bool,
  listen: Str,
  state: Str,
  host: Str,
  url: Str,
  to: Str,
  text: Str,
  id: Str,
  alias: Str,
  event: Str
}

type ListenAddress = {host: Str, port: Int}

proc sub_usage(command: Str) -> Str {
  match mail_help.command_usage(command) {
    null => mail_help.top_usage()
    text => text ?? ""
  }
}

proc fail_top(message: Str) {
  let _ = io.write_stderr(mail_help.top_usage())
  let _ = io.write_stderr(f"agent-mail: error: {message}\n")
  exit 2
}

proc fail_sub(command: Str, message: Str) {
  let _ = io.write_stderr(sub_usage(command))
  let _ = io.write_stderr(f"agent-mail {command}: error: {message}\n")
  exit 2
}

proc print_help(text: Str) {
  let _ = io.write_stdout(text)
  let _ = io.flush_stdout()
  exit 0
}

proc has_help_token(rest: List[Str]) -> Bool {
  var index = 0
  var literal = false
  while index < rest.len() {
    let token = rest[index]
    if literal {
      index += 1
      continue
    }
    if token == "--" {
      literal = true
      index += 1
      continue
    }
    if token == "-h" or token == "--help" {
      return true
    }
    index += 1
  }
  false
}

proc is_option_like(token: Str) -> Bool {
  token.starts_with("-") and token != "-"
}

proc lookup_text(values: Map[Str], key: Str) -> Str {
  match values.get(key) {
    Ok(value) => value
    Err(_) => ""
  }
}

proc parse_cli(argv: List[Str]) -> Parsed {
  var command = ""
  var rest: List[Str] = []
  var top_unknown: List[Str] = []
  var index = 0
  while index < argv.len() {
    let token = argv[index]
    if token == "-h" or token == "--help" {
      print_help(mail_help.top_help())
    }
    if token == "--version" {
      print_help(mail_help.CLI.version + "\n")
    }
    if token == "--" {
      index += 1
      if index < argv.len() {
        command = argv[index]
        rest = argv[index + 1..argv.len()]
      }
      break
    }
    if is_option_like(token) {
      top_unknown = top_unknown.push(token)
      index += 1
      continue
    }
    command = token
    let next_index = index + 1
    rest = if next_index < argv.len() { argv[next_index..argv.len()] } else { [] }
    break
  }
  if command == "" {
    fail_top("the following arguments are required: command")
  }
  let spec_index = mail_help.command_index(command)
  if spec_index < 0 {
    fail_top(f"argument command: invalid choice: '{command}' (choose from {mail_help.command_choices_text()})")
  }
  let spec = mail_help.CLI.commands[spec_index]
  if has_help_token(rest) {
    match mail_help.command_help(command) {
      null => {}
      text => { print_help(text ?? "") }
    }
  }
  var option_values: Map[Str] = {}
  var enabled_flags: List[Str] = []
  var positionals: List[Str] = []
  var unrecognized: List[Str] = top_unknown
  var j = 0
  var literal = false
  while j < rest.len() {
    let token = rest[j]
    if literal {
      positionals = positionals.push(token)
      j += 1
      continue
    }
    if token == "--" {
      literal = true
      j += 1
      continue
    }
    if is_option_like(token) {
      var option_at = -1
      var inline_value = ""
      var has_inline = false
      var k = 0
      while k < spec.options.len() {
        let option = spec.options[k]
        if option.value_name == null {
          if token == option.flag {
            option_at = k
          }
        } else if token == option.flag {
          option_at = k
        } else if token.starts_with(option.flag + "=") {
          option_at = k
          has_inline = true
          inline_value = token[option.flag.count_chars() + 1..]
        }
        k += 1
      }
      if option_at >= 0 {
        let option = spec.options[option_at]
        if option.value_name == null {
          enabled_flags = enabled_flags.push(option.flag)
          j += 1
        } else if has_inline {
          option_values[option.flag] = inline_value
          j += 1
        } else if j + 1 >= rest.len() or is_option_like(rest[j + 1]) {
          fail_sub(command, f"argument {option.flag}: expected one argument")
          j += 1
        } else {
          option_values[option.flag] = rest[j + 1]
          j += 2
        }
      } else {
        unrecognized = unrecognized.push(token)
        j += 1
      }
      continue
    }
    positionals = positionals.push(token)
    j += 1
  }
  var missing_options: List[Str] = []
  for option in spec.options {
    if option.required and lookup_text(option_values, option.flag) == "" {
      missing_options = missing_options.push(option.flag)
    }
  }
  if missing_options.len() > 0 {
    fail_sub(command, "the following arguments are required: " + missing_options.join(separator: ", "))
  }
  let expected = spec.positionals.len()
  if positionals.len() < expected {
    var missing: List[Str] = []
    var k = positionals.len()
    while k < expected {
      missing = missing.push(spec.positionals[k].name)
      k += 1
    }
    fail_sub(command, "the following arguments are required: " + missing.join(separator: ", "))
  }
  if positionals.len() > expected {
    var k = expected
    while k < positionals.len() {
      unrecognized = unrecognized.push(positionals[k])
      k += 1
    }
  }
  var positional_values: Map[Str] = {}
  var p = 0
  while p < expected and p < positionals.len() {
    let positional = spec.positionals[p]
    let value = positionals[p]
    positional_values[positional.name] = value
    match positional.choices {
      null => {}
      choices => {
        let allowed = choices ?? []
        if !(value in allowed) {
          var quoted: List[Str] = []
          for choice in allowed {
            quoted = quoted.push("'" + choice + "'")
          }
          fail_sub(command, f"argument {positional.name}: invalid choice: '{value}' (choose from {quoted.join(separator: ", ")})")
        }
      }
    }
    p += 1
  }
  if unrecognized.len() > 0 {
    fail_top("unrecognized arguments: " + unrecognized.join(separator: " "))
  }
  let to = lookup_text(positional_values, "to")
  let text = lookup_text(positional_values, "text")
  let id = lookup_text(positional_values, "id")
  let alias = lookup_text(positional_values, "alias")
  let event = lookup_text(positional_values, "event")
  let listen = lookup_text(option_values, "--listen")
  let state = lookup_text(option_values, "--state")
  let host = lookup_text(option_values, "--host")
  let url = lookup_text(option_values, "--url")
  let as_json = "--json" in enabled_flags
  let ack = "--ack" in enabled_flags
  Parsed(command: command, as_json: as_json, ack: ack, listen: listen, state: state, host: host, url: url, to: to, text: text, id: id, alias: alias, event: event)
}

proc parse_decimal(text: Str) -> Result[Int, Error] {
  var trimmed = text.trim()
  if trimmed == "" {
    return Err(mail_lib.MailError.Invalid(f"invalid literal for int() with base 10: '{text}'"))
  }
  match trimmed.parse_int() {
    Ok(value) => Ok(value)
    Err(_) => Err(mail_lib.MailError.Invalid(f"invalid literal for int() with base 10: '{text}'"))
  }
}

proc parse_listen(value: Str) -> Result[ListenAddress, Error] {
  var colon: Int? = null
  var index = 0
  while index < value.count_chars() {
    if value[index..index + 1] == ":" {
      colon = index
    }
    index += 1
  }
  if colon == null {
    return Err(mail_lib.MailError.Invalid("not enough values to unpack (expected 2, got 1)"))
  }
  let at = colon ?? 0
  var address = value[0..at]
  let port_text = value[at + 1..]
  while address.starts_with("[") or address.starts_with("]") {
    if address.starts_with("[") {
      address = address[1..address.count_chars()]
    } else {
      address = address[0..address.count_chars() - 1]
    }
  }
  while address.ends_with("[") or address.ends_with("]") {
    if address.ends_with("]") {
      address = address[0..address.count_chars() - 1]
    } else {
      address = address[1..address.count_chars()]
    }
  }
  let port = parse_decimal(port_text)?
  Ok(ListenAddress(host: address, port: port))
}

proc parsed_field(parsed: Parsed, name: Str) -> Str {
  if name == "to" { return parsed.to }
  if name == "text" { return parsed.text }
  if name == "id" { return parsed.id }
  if name == "alias" { return parsed.alias }
  if name == "event" { return parsed.event }
  ""
}

proc client_fields(parsed: Parsed) -> List[mail_lib.Field] {
  let spec_index = mail_help.command_index(parsed.command)
  if spec_index < 0 {
    return []
  }
  let spec = mail_help.CLI.commands[spec_index]
  var fields: List[mail_lib.Field] = []
  for option in spec.options {
    if option.flag == "--ack" {
      fields = fields.push(mail_lib.Field(key: "ack", value: parsed.ack))
    }
  }
  for positional in spec.positionals {
    fields = fields.push(mail_lib.Field(key: positional.name, value: parsed_field(parsed, positional.name)))
  }
  fields
}

proc check_interrupted() -> Result[Unit, Error] {
  let signals = unix.take_signals()?
  if signals.len() > 0 {
    mail_lib.exit_interrupted(signals[0])
  }
  Ok()
}

proc run_cli() -> Result[Int, Error] {
  if args.len() == 0 {
    io.write_stdout(mail_help.top_help())?
    return Ok(0)
  }
  check_interrupted()?
  let parsed = parse_cli(args)
  if parsed.command == "enroll" {
    let path = mail_client.enroll(parsed.state, parsed.host, parsed.url)?
    io.write_stdout(f"{path}\n")?
    check_interrupted()?
    return Ok(0)
  }
  if parsed.command == "hub" {
    let listen = parse_listen(parsed.listen)?
    mail_hub.serve_hub(listen.host, listen.port, Path(parsed.state))?
    return Ok(0)
  }
  if parsed.command == "hook" {
    let config = mail_lib.config_path()?
    let exists = match config.exists() {
      Ok(found) => found
      Err(_) => false
    }
    if !exists {
      return Ok(0)
    }
  }
  let client = mail_client.client_new()?
  if parsed.command == "hook" {
    mail_client.hook_event(client, parsed.event)?
    check_interrupted()?
    return Ok(0)
  }
  if parsed.command == "mcp" {
    mail_mcp.run_mcp(client)?
    return Ok(0)
  }
  let fields = client_fields(parsed)
  let result = mail_client.client_call(client, parsed.command, fields)?
  check_interrupted()?
  let text = if parsed.as_json {
    mail_json.spaced(result)?
  } else {
    mail_json.pretty(result)?
  }
  io.write_stdout(text + "\n")?
  Ok(0)
}

proc entry() -> Int {
  match unix.signal_setup(["INT", "TERM", "HUP", "QUIT"]) {
    Ok(_) => {}
    Err(failure) => {
      let _ = io.write_stderr(f"agent-mail: {failure.message}\n")
      let _ = io.flush_stderr()
      return 1
    }
  }
  let outcome = run_cli()
  let _ = io.flush_stdout()
  match outcome {
    Ok(code) => code
    Err(failure) => {
      let _ = io.write_stderr(f"agent-mail: {failure.message}\n")
      let _ = io.flush_stderr()
      1
    }
  }
}

exit entry()
