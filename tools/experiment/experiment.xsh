##! experiment: run candidate-versus-accepted experiments with durable evidence.

use contract
use definition
use gitops
use help
use owned
use records
use report
use state
use value

on SIGINT [process, io, error, time] { owned.die_by("INT") }
on SIGTERM [process, io, error, time] { owned.die_by("TERM") }
on SIGHUP [process, io, error, time] { owned.die_by("HUP") }
on SIGQUIT [process, io, error, time] { owned.die_by("QUIT") }

const COMMANDS = ["init", "run", "baseline", "status", "context", "report"]

## One option of a command: its long name and whether it takes a value.
type Option = {name: Str, takes: Bool}

type Options = {command: Str, path: Str?, id: Str?, hypothesis: Str?, definition: Str?, revision: Str, as_json: Bool}

## What the command line asks for: text to show, a usage error (usage, program, message), or a request to run.
enum Parsed { Show(Str), Usage(Str, Str, Str), Run(Options) }

proc usage_of(command: Str) -> Str {
  match command {
    "init" => help.INIT_USAGE
    "run" => help.RUN_USAGE
    "baseline" => help.BASELINE_USAGE
    "status" => help.STATUS_USAGE
    "context" => help.CONTEXT_USAGE
    "report" => help.REPORT_USAGE
    else => help.MAIN_USAGE
  }
}

proc help_of(command: Str) -> Str {
  match command {
    "init" => help.INIT_HELP
    "run" => help.RUN_HELP
    "baseline" => help.BASELINE_HELP
    "status" => help.STATUS_HELP
    "context" => help.CONTEXT_HELP
    "report" => help.REPORT_HELP
    else => help.MAIN_HELP
  }
}

proc options_of(command: Str) -> List[Option] {
  match command {
    "init" => [Option(name: "--id", takes: true)]
    "run" => [Option(name: "--hypothesis", takes: true), Option(name: "--definition", takes: true), Option(name: "--json", takes: false)]
    "baseline" => [Option(name: "--definition", takes: true), Option(name: "--revision", takes: true)]
    "status" => [Option(name: "--definition", takes: true), Option(name: "--json", takes: false)]
    "context" => [Option(name: "--definition", takes: true)]
    "report" => [Option(name: "--definition", takes: true), Option(name: "--json", takes: false)]
    else => []
  }
}

## Whether argparse would read the word as an option rather than a value.
pure option_like(word: Str) -> Bool {
  word.starts_with("-") and word.byte_len() > 1 and !(" " in word) and !(word.parse_float() is Ok(_))
}

proc lookup(values: Map[Str], name: Str) -> Str? {
  match values.get(name) {
    Ok(found) => found
    Err(_) => null
  }
}

proc fail(command: Str, message: Str) -> Parsed {
  Usage(usage_of(command), if command == "" { "experiment" } else { "experiment " + command }, message)
}

proc parse_command(command: Str, words: List[Str]) -> Parsed {
  let specs = options_of(command)
  var values: Map[Str] = {}
  var flags: List[Str] = []
  var positional: Str? = null
  var extras: List[Str] = []
  var index = 0
  while index < words.len() {
    let word = words[index]
    if word == "-h" or (word.starts_with("--h") and "--help".starts_with(word) and !([spec for spec in specs if spec.name.starts_with(word)].len() > 0)) {
      return Show(help_of(command))
    }
    if word.starts_with("--") and word.byte_len() > 2 {
      let equals = word.find("=") ?? -1
      let name = if equals > 0 { word.byte_slice(0, equals) } else { word }
      let attached: Str? = if equals > 0 { word.byte_slice(equals + 1) } else { null }
      let exact = [spec for spec in specs if spec.name == name]
      let near = [spec for spec in specs if spec.name.starts_with(name)]
      let chosen = if !exact.is_empty() { exact } else { near }
      if chosen.len() > 1 {
        return fail(command, f"ambiguous option: {name} could match " + [spec.name for spec in chosen].join(separator: ", "))
      }
      if chosen.is_empty() {
        extras = extras + [word]
        index += 1
        continue
      }
      let spec = chosen[0]
      if spec.takes {
        if let given = attached {
          values = values.set(spec.name, given)
        } else if index + 1 < words.len() and !option_like(words[index + 1]) {
          values = values.set(spec.name, words[index + 1])
          index += 1
        } else {
          return fail(command, f"argument {spec.name}: expected one argument")
        }
      } else {
        if attached != null { return fail(command, f"argument {spec.name}: ignored explicit argument '" + (attached ?? "") + "'") }
        flags = flags + [spec.name]
      }
      index += 1
      continue
    }
    if option_like(word) {
      extras = extras + [word]
    } else if command == "init" and positional == null {
      positional = word
    } else {
      extras = extras + [word]
    }
    index += 1
  }
  if command == "run" and !("--hypothesis" in values) {
    return fail(command, "the following arguments are required: --hypothesis")
  }
  if !extras.is_empty() { return fail("", "unrecognized arguments: " + extras.join(separator: " ")) }
  Run(Options(command: command, path: positional, id: lookup(values, "--id"), hypothesis: lookup(values, "--hypothesis"),
              definition: lookup(values, "--definition"), revision: lookup(values, "--revision") ?? "HEAD", as_json: "--json" in flags))
}

proc parse(words: List[Str]) -> Parsed {
  if words.is_empty() { return Show(help.MAIN_HELP) }
  var index = 0
  while index < words.len() {
    let word = words[index]
    if word == "-h" or (word.starts_with("--h") and "--help".starts_with(word)) { return Show(help.MAIN_HELP) }
    if word.starts_with("--v") and "--version".starts_with(word) { return Show(help.VERSION) }
    if word.starts_with("-") and word != "-" { index += 1; continue }
    if !(word in COMMANDS) {
      return fail("", f"argument command: invalid choice: '{word}' (choose from " + [f"'{name}'" for name in COMMANDS].join(separator: ", ") + ")")
    }
    return parse_command(word, words[index + 1..words.len()])
  }
  fail("", "the following arguments are required: command")
}

proc definition_path(given: Str?) -> Result[Path, Error] {
  value.resolved(Path(given ?? "experiment.json"))
}

type Found = {file: Path, spec: definition.Definition, root: Path}

proc find_definition(given: Str?) -> Result[Found, Error] {
  let file = definition_path(given)?
  let spec = definition.load(file)?
  let root = gitops.repo_root(value.resolved(Path("."))?)?
  Ok(Found(file: file, spec: spec, root: root))
}

proc say(text: Str) -> Result[Int, Error] {
  io.write_stdout(text + "\n")?
  Ok(0)
}

proc command_init(options: Options) -> Result[Int, Error] {
  let file = definition_path(options.path)?
  if state.kind_of(file) == null {
    file.parent().mkdir(true)?
    var raw: Map[Any] = value.fields(definition.blank(file)) ?? {}
    if let given = options.id { raw = raw.set("id", given) }
    definition.validate(raw)?
    let normalized = definition.normalize(raw)?
    value.write_text_plain(file, value.ascii(json.encode(normalized, pretty: true)?) + "\n")?
    io.write_stdout(f"Created {file.display()}\n")?
    io.write_stdout("Write the evaluator named by contract.paths, commit it with the definition, then run:\n")?
    io.write_stdout("  experiment init " + report.quoted(file.display()) + "\n")?
    return Ok(0)
  }
  let spec = definition.load(file)?
  let root = gitops.repo_root(value.resolved(Path("."))?)?
  let state_dir = state.state_dir_of(root, spec)?
  value.private_dir(state_dir)?
  let operation = state.acquire(fp"{state_dir}/operation.lock")?
  let _ = state.initialize(root, spec, file)?
  say(f"Using {file.display()} and initialized {state_dir.display()}")
}

proc command_run(options: Options) -> Result[Int, Error] {
  let found = find_definition(options.definition)?
  let result = records.perform(found.root, found.spec, found.file, options.hypothesis ?? "")?
  if options.as_json {
    io.write_stdout(json.encode(result)? + "\n")?
  } else {
    let brief: Any = {run: result.run, attempt: result.attempt, result: result.result, accepted_after: result.accepted_after,
                      candidate: result.candidate?.ref, metric: result.metric, constraints: result.constraint_violations, error: result.error,
                      evidence: result.evidence}
    io.write_stdout(json.encode(brief, pretty: true)? + "\n")?
  }
  let settled = ["better", "worse", "equivalent", "inconclusive"]
  Ok(if result.result in settled { 0 } else { 1 })
}

proc command_baseline(options: Options) -> Result[Int, Error] {
  let found = find_definition(options.definition)?
  let state_dir = state.state_dir_of(found.root, found.spec)?
  let operation = state.acquire(fp"{state_dir}/operation.lock")?
  let revision = gitops.git(found.root, ["rev-parse", "--verify", options.revision + "^{commit}"])?
  state.ensure_definition_matches(found.root, revision, found.file)?
  let frozen = contract.at_revision(found.root, revision, found.spec)?
  var current = state.load_state(state_dir)?
  current = records.reconcile(found.root, found.spec, current, state_dir)?
  value.ensure(current.pending == null, "a pending operation must be reconciled before baselining")?
  let reference = current.accepted.ref
  let existing = gitops.git(found.root, ["rev-parse", reference])?
  if existing != revision {
    let _ = gitops.git(found.root, ["update-ref", reference, revision, existing])?
  }
  current = {...current, accepted: {...current.accepted, revision: revision}}
  if frozen.digest != current.contract_digest {
    let change: Any = {at: value.now(), from: current.contract_digest, to: frozen.digest, run: null, reason: "baseline"}
    current = {...current, contract_changes: current.contract_changes + [change], contract_digest: frozen.digest}
  }
  let _ = state.save_state(state_dir, current)?
  say(f"Experiment {found.spec.id} baseline is {revision} with contract {frozen.digest}")
}

proc command_status(options: Options) -> Result[Int, Error] {
  let found = find_definition(options.definition)?
  let current = state.load_state(state.state_dir_of(found.root, found.spec)?)?
  if options.as_json { return say(json.encode(report.summary(current))?) }
  io.write_stdout(f"experiment {current.experiment}\naccepted {current.accepted.revision}\nattempts {current.attempts.len()}\n")?
  say("pending " + (current.pending?.run ?? "none"))
}

proc command_context(options: Options) -> Result[Int, Error] {
  let found = find_definition(options.definition)?
  let current = state.load_state(state.state_dir_of(found.root, found.spec)?)?
  io.write_stdout(report.context_text(current))?
  Ok(0)
}

proc command_report(options: Options) -> Result[Int, Error] {
  let found = find_definition(options.definition)?
  let current = state.load_state(state.state_dir_of(found.root, found.spec)?)?
  if options.as_json { return say(json.encode(report.summary(current), pretty: true)?) }
  io.write_stdout(report.report_markdown(current)?)?
  Ok(0)
}

proc dispatch(options: Options) -> Result[Int, Error] {
  match options.command {
    "init" => command_init(options)
    "run" => command_run(options)
    "baseline" => command_baseline(options)
    "status" => command_status(options)
    "context" => command_context(options)
    else => command_report(options)
  }
}

match parse(args) {
  Show(text) => {
    let _ = io.write_stdout(text)
    exit 0
  }
  Usage(usage, program, message) => {
    let _ = io.write_stderr(usage + f"{program}: error: {message}\n")
    exit 2
  }
  Run(options) => {
    let code = match dispatch(options) {
      Ok(status) => status
      Err(error) => {
        let _ = io.write_stderr(f"experiment: {error.message}\n")
        2
      }
    }
    exit code
  }
}
