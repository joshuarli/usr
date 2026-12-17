##! Single command declaration and rendered help for agent mail.

## One command option: its spelling, optional value name, help text and required flag.
export type OptionSpec = {
  flag: Str,
  value_name: Str?,
  help: Str,
  required: Bool
}

## One positional argument: its name, help text and optional closed choices.
export type PositionalSpec = {
  name: Str,
  help: Str,
  choices: List[Str]?
}

## One subcommand declared once for parsing and help rendering.
export type CommandSpec = {
  name: Str,
  description: Str,
  example: Str,
  options: List[OptionSpec],
  positionals: List[PositionalSpec]
}

## The complete agent-mail command-line contract.
export type CliSpec = {
  description: Str,
  epilog: Str,
  version: Str,
  footer: Str,
  commands: List[CommandSpec]
}

type HelpRow = {label: Str, help: Str}

## The single source of truth for agent-mail commands, help and version text.
export const CLI = CliSpec(
  description: "Durable mail for agent sessions.",
  epilog: "Ctrl-C stops after the current operation; a second signal forces exit. Signal termination exits 128 plus the signal number.",
  version: "agent-mail 1 (source tree)",
  footer: """Maintained by Joshua Li: https://github.com/joshuarli/usr
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
""",
  commands: [
    CommandSpec(
      name: "hub",
      description: "Serve the mailbox hub.",
      example: "agent-mail hub --listen 127.0.0.1:47831 --state /var/lib/agent-mail",
      options: [
        OptionSpec(flag: "--listen", value_name: "LISTEN", help: "Listen address and port.", required: true),
        OptionSpec(flag: "--state", value_name: "STATE", help: "Private hub state directory.", required: true)
      ],
      positionals: []
    ),
    CommandSpec(
      name: "enroll",
      description: "Enroll a host on the hub machine.",
      example: "agent-mail enroll --host mac --state /var/lib/agent-mail --url http://100.100.100.11:47831",
      options: [
        OptionSpec(flag: "--host", value_name: "HOST", help: "Unique host name.", required: true),
        OptionSpec(flag: "--state", value_name: "STATE", help: "Private hub state directory.", required: true),
        OptionSpec(flag: "--url", value_name: "URL", help: "Hub HTTP origin for the client.", required: true)
      ],
      positionals: []
    ),
    CommandSpec(
      name: "send",
      description: "Run the send operation.",
      example: "agent-mail send mac/editor hello",
      options: [
        OptionSpec(flag: "--json", value_name: null, help: "Emit compact JSON.", required: false)
      ],
      positionals: [
        PositionalSpec(name: "to", help: "Recipient HOST/SESSION or HOST/ALIAS.", choices: null),
        PositionalSpec(name: "text", help: "Message text.", choices: null)
      ]
    ),
    CommandSpec(
      name: "ask",
      description: "Run the ask operation.",
      example: "agent-mail ask mac/editor review",
      options: [
        OptionSpec(flag: "--json", value_name: null, help: "Emit compact JSON.", required: false)
      ],
      positionals: [
        PositionalSpec(name: "to", help: "Recipient HOST/SESSION or HOST/ALIAS.", choices: null),
        PositionalSpec(name: "text", help: "Message text.", choices: null)
      ]
    ),
    CommandSpec(
      name: "reply",
      description: "Run the reply operation.",
      example: "agent-mail reply ASK_ID done",
      options: [
        OptionSpec(flag: "--json", value_name: null, help: "Emit compact JSON.", required: false)
      ],
      positionals: [
        PositionalSpec(name: "id", help: "Open ask ID.", choices: null),
        PositionalSpec(name: "text", help: "Reply text.", choices: null)
      ]
    ),
    CommandSpec(
      name: "cancel",
      description: "Run the cancel operation.",
      example: "agent-mail cancel ASK_ID",
      options: [
        OptionSpec(flag: "--json", value_name: null, help: "Emit compact JSON.", required: false)
      ],
      positionals: [
        PositionalSpec(name: "id", help: "Open ask ID.", choices: null)
      ]
    ),
    CommandSpec(
      name: "pending",
      description: "Run the pending operation.",
      example: "agent-mail pending --ack",
      options: [
        OptionSpec(flag: "--ack", value_name: null, help: "Acknowledge the returned messages.", required: false),
        OptionSpec(flag: "--json", value_name: null, help: "Emit compact JSON.", required: false)
      ],
      positionals: []
    ),
    CommandSpec(
      name: "list",
      description: "Run the list operation.",
      example: "agent-mail list",
      options: [
        OptionSpec(flag: "--json", value_name: null, help: "Emit compact JSON.", required: false)
      ],
      positionals: []
    ),
    CommandSpec(
      name: "whoami",
      description: "Run the whoami operation.",
      example: "agent-mail whoami",
      options: [
        OptionSpec(flag: "--json", value_name: null, help: "Emit compact JSON.", required: false)
      ],
      positionals: []
    ),
    CommandSpec(
      name: "name",
      description: "Run the name operation.",
      example: "agent-mail name editor",
      options: [
        OptionSpec(flag: "--json", value_name: null, help: "Emit compact JSON.", required: false)
      ],
      positionals: [
        PositionalSpec(name: "alias", help: "Unique alias on this host.", choices: null)
      ]
    ),
    CommandSpec(
      name: "mcp",
      description: "Run the stdio MCP server.",
      example: "agent-mail mcp",
      options: [],
      positionals: []
    ),
    CommandSpec(
      name: "hook",
      description: "Run a Claude hook.",
      example: "agent-mail hook PostToolUse",
      options: [],
      positionals: [
        PositionalSpec(name: "event", help: "Claude hook event.", choices: ["PostToolUse", "UserPromptSubmit", "Stop"])
      ]
    )
  ]
)

proc spaces(count: Int) -> Str {
  var out = ""
  var index = 0
  while index < count {
    out += " "
    index += 1
  }
  out
}

proc word_wrap(text: Str, width: Int) -> List[Str] {
  var lines: List[Str] = []
  var current = ""
  for word in text.split(" ") {
    if current == "" {
      current = word
    } else if current.count_chars() + 1 + word.count_chars() <= width {
      current += " " + word
    } else {
      lines = lines.push(current)
      current = word
    }
  }
  if current != "" {
    lines = lines.push(current)
  }
  lines
}

proc wrap_text(text: Str, width: Int) -> Str {
  word_wrap(text, width).join(separator: "\n")
}

## Find a command by name, returning -1 when it is not declared.
export proc command_index(name: Str) -> Int {
  var index = 0
  while index < CLI.commands.len() {
    if CLI.commands[index].name == name {
      return index
    }
    index += 1
  }
  -1
}

## Render command names as argparse-style quoted choices for errors.
export proc command_choices_text() -> Str {
  var choices: List[Str] = []
  for command in CLI.commands {
    choices = choices.push("'" + command.name + "'")
  }
  choices.join(separator: ", ")
}

proc braced_commands() -> Str {
  var names: List[Str] = []
  for command in CLI.commands {
    names = names.push(command.name)
  }
  "{" + names.join(separator: ",") + "}"
}

proc braced_choices(choices: List[Str]) -> Str {
  "{" + choices.join(separator: ",") + "}"
}

proc positional_label(positional: PositionalSpec) -> Str {
  match positional.choices {
    null => positional.name
    choices => {
      let items = choices ?? []
      braced_choices(items)
    }
  }
}

proc option_usage(option: OptionSpec) -> Str {
  let text = match option.value_name {
    null => option.flag
    value => option.flag + " " + (value ?? "")
  }
  if option.required {
    text
  } else {
    "[" + text + "]"
  }
}

proc pack_usage(parts: List[Str], indent: Str, with_prefix: Bool) -> List[Str] {
  var lines: List[Str] = []
  var line: List[Str] = []
  let indent_len = indent.count_chars()
  var line_len = if with_prefix {
    6
  } else {
    indent_len - 1
  }
  for part in parts {
    let part_len = part.count_chars()
    if line_len + 1 + part_len > 80 and line.len() > 0 {
      lines = lines.push(indent + line.join(separator: " "))
      line = []
      line_len = indent_len - 1
    }
    line = line.push(part)
    line_len += part_len + 1
  }
  if line.len() > 0 {
    lines = lines.push(indent + line.join(separator: " "))
  }
  if with_prefix and lines.len() > 0 {
    lines[0] = lines[0][indent_len..]
  }
  lines
}

proc usage_text(prog: Str, option_parts: List[Str], positional_parts: List[Str]) -> Str {
  var single = prog
  for part in option_parts {
    single += " " + part
  }
  for part in positional_parts {
    single += " " + part
  }
  let prefix = "usage: "
  if prefix.count_chars() + single.count_chars() <= 80 {
    return prefix + single + "\n"
  }
  let indent = spaces(prefix.count_chars() + prog.count_chars() + 1)
  var first_parts: List[Str] = [prog]
  var lines: List[Str] = []
  if option_parts.len() > 0 {
    for part in option_parts {
      first_parts = first_parts.push(part)
    }
    lines = pack_usage(first_parts, indent, true)
    for line in pack_usage(positional_parts, indent, false) {
      lines = lines.push(line)
    }
  } else {
    for part in positional_parts {
      first_parts = first_parts.push(part)
    }
    lines = pack_usage(first_parts, indent, true)
  }
  prefix + lines.join(separator: "\n") + "\n"
}

proc command_option_parts(command: CommandSpec) -> List[Str] {
  var parts: List[Str] = ["[-h]"]
  for option in command.options {
    parts = parts.push(option_usage(option))
  }
  parts
}

proc command_positional_parts(command: CommandSpec) -> List[Str] {
  var parts: List[Str] = []
  for positional in command.positionals {
    parts = parts.push(positional_label(positional))
  }
  parts
}

proc command_usage_text(command: CommandSpec) -> Str {
  usage_text("agent-mail " + command.name, command_option_parts(command), command_positional_parts(command))
}

proc help_position(rows: List[HelpRow]) -> Int {
  var max_len = 10
  for row in rows {
    let length = row.label.count_chars()
    if length > max_len {
      max_len = length
    }
  }
  let candidate = max_len + 4
  if candidate > 24 {
    24
  } else {
    candidate
  }
}

proc format_row(row: HelpRow, position: Int) -> Str {
  if row.help == "" {
    return "  " + row.label + "\n"
  }
  let action_width = position - 4
  let help_width = if 80 - position > 11 {
    80 - position
  } else {
    11
  }
  let lines = word_wrap(row.help, help_width)
  var out = ""
  if row.label.count_chars() <= action_width {
    out = "  " + row.label + spaces(action_width - row.label.count_chars()) + "  " + lines[0] + "\n"
    var index = 1
    while index < lines.len() {
      out += spaces(position) + lines[index] + "\n"
      index += 1
    }
  } else {
    out = "  " + row.label + "\n"
    for line in lines {
      out += spaces(position) + line + "\n"
    }
  }
  out
}

proc format_rows(rows: List[HelpRow], position: Int) -> Str {
  var out = ""
  for row in rows {
    out += format_row(row, position)
  }
  out
}

proc options_rows(command: CommandSpec) -> List[HelpRow] {
  var rows: List[HelpRow] = [HelpRow(label: "-h, --help", help: "show this help message and exit")]
  for option in command.options {
    let label = match option.value_name {
      null => option.flag
      value => option.flag + " " + (value ?? "")
    }
    rows = rows.push(HelpRow(label: label, help: option.help))
  }
  rows
}

proc positionals_rows(command: CommandSpec) -> List[HelpRow] {
  var rows: List[HelpRow] = []
  for positional in command.positionals {
    rows = rows.push(HelpRow(label: positional_label(positional), help: positional.help))
  }
  rows
}

proc concat_rows(first: List[HelpRow], second: List[HelpRow]) -> List[HelpRow] {
  var rows: List[HelpRow] = []
  for row in first {
    rows = rows.push(row)
  }
  for row in second {
    rows = rows.push(row)
  }
  rows
}

proc command_help_text(command: CommandSpec) -> Str {
  let option_rows = options_rows(command)
  let positional_rows = positionals_rows(command)
  let position = help_position(concat_rows(positional_rows, option_rows))
  var text = command_usage_text(command) + "\n"
  text += wrap_text(command.description, 80) + "\n\n"
  if positional_rows.len() > 0 {
    text += "positional arguments:\n" + format_rows(positional_rows, position) + "\n"
  }
  text += "options:\n" + format_rows(option_rows, position) + "\n"
  text += wrap_text(command.example, 80) + "\n"
  text
}

## Render the top-level usage block.
export proc top_usage() -> Str {
  usage_text("agent-mail", ["[-h]", "[--version]"], [braced_commands() + " ..."])
}

## Render one subcommand usage block, or null when unknown.
export proc command_usage(name: Str) -> Str? {
  let index = command_index(name)
  if index < 0 {
    return null
  }
  command_usage_text(CLI.commands[index])
}

## Render one subcommand help page, or null when unknown.
export proc command_help(name: Str) -> Str? {
  let index = command_index(name)
  if index < 0 {
    return null
  }
  command_help_text(CLI.commands[index])
}

## Render top-level help with every subcommand summary and the owned footer.
export proc top_help() -> Str {
  let positional_rows: List[HelpRow] = [HelpRow(label: braced_commands(), help: "")]
  let option_rows: List[HelpRow] = [
    HelpRow(label: "-h, --help", help: "show this help message and exit"),
    HelpRow(label: "--version", help: "show program's version number and exit")
  ]
  let position = help_position(concat_rows(positional_rows, option_rows))
  var text = top_usage() + "\n"
  text += wrap_text(CLI.description, 80) + "\n\n"
  text += "positional arguments:\n" + format_rows(positional_rows, position) + "\n"
  text += "options:\n" + format_rows(option_rows, position) + "\n"
  text += wrap_text(CLI.epilog, 80) + "\n"
  for command in CLI.commands {
    text += "\n" + command_usage_text(command) + command.description + "\n"
    for positional in command.positionals {
      text += "  " + positional.name + ": " + positional.help + "\n"
    }
    for option in command.options {
      text += "  " + option.flag + ": " + option.help + "\n"
    }
    text += "  Example: " + command.example + "\n"
  }
  text += "\n" + CLI.footer
  text
}
