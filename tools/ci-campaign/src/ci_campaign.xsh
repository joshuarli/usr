use cmdline
use collect
use commands
use errors

proc terminal_width() -> Int {
  let columns = (env.get("COLUMNS") ?? "").parse_int() ?? 0
  let total = if columns > 0 { columns } else { 80 }
  total - 2
}

const RECORD_WRITERS = ["init", "add-experiment", "set-branch", "propose", "record-run", "decide", "register-confirmation", "combine", "resolve-combination"]

# These commands read the record, change it and replace the file. Two at the same moment would each keep only their own change,
# so each holds a lock on the record's directory meanwhile. The file itself can't hold it: its replacement is another file.
proc run_command(command: Str, opts: cmdline.Opts) -> Result[Int, Error] {
  if command not in RECORD_WRITERS { return dispatch(command, opts) }
  let parent = path.absolute(fp"{cmdline.text(opts, "record") ?? ""}")?.parent()
  if command == "init" { parent.mkdir(parents: true)? }
  # A record in a missing directory gets the command's own message.
  if !(parent.is_dir() ?? false) { return dispatch(command, opts) }
  let held = fs.lock(parent.resolve()?)?
  let ran = dispatch(command, opts)
  fs.unlock(held)?
  ran
}

proc dispatch(command: Str, opts: cmdline.Opts) -> Result[Int, Error] {
  match command {
    "init" => commands.init(opts)
    "add-experiment" => commands.add_experiment(opts)
    "set-branch" => commands.set_branch(opts)
    "propose" => commands.propose(opts)
    "record-run" => commands.record_run(opts)
    "decide" => commands.decide(opts)
    "register-confirmation" => commands.register_confirmation(opts)
    "combine" => commands.combine(opts)
    "resolve-combination" => commands.resolve_combination(opts)
    "status" => commands.status(opts)
    "context" => commands.context(opts)
    "compare" => commands.compare(opts)
    "collect" => collect.collect(opts)
    "fetch" => collect.fetch(opts)
    "inspect" => collect.inspect(opts)
    "version" => {
      io.write_stdout(cmdline.version_text(unix.isatty(1)))?
      Ok(0)
    }
    else => Err(errors.CampaignError.Usage("unknown command: " + command))
  }
}

proc execute(argv: List[Str]) -> Result[Int, Error] {
  let parsed = cmdline.parse(argv, terminal_width())?
  match parsed.outcome {
    cmdline.PrintOut => {
      io.write_stdout(parsed.text)?
      Ok(0)
    }
    cmdline.Reject => {
      io.write_stderr(parsed.text)?
      Ok(2)
    }
    cmdline.PrintVersion => {
      io.write_stdout(cmdline.version_text(unix.isatty(1)))?
      Ok(0)
    }
    cmdline.Dispatch => run_command(parsed.command, parsed.opts)
  }
}

proc failure_code(failure: Error) -> Int {
  match failure {
    errors.CampaignError.Invalid {..} => 2
    errors.CampaignError.Usage {..} => 2
    else => 1
  }
}

proc main() -> Int {
  match execute(args) {
    Ok(code) => code
    Err(failure) => {
      eprint f"ci-campaign: {failure.message}"
      failure_code(failure)
    }
  }
}

let signals = fs.tempdir()?
let marker = fp"{signals.host_path()?}/signal"
defer {
  let caught = marker.read_text() ?? ""
  signals.close()?
  if caught != "" {
    process.set_signal_action(caught, "default")?
    unix.exec(process.command_argv("/bin/kill", ["kill", "-s", caught, f"{process.current_pid()?}"]))?
  }
}
on SIGINT [io, fs, error] {
  marker.write("INT")?
  eprint "ci-campaign: interrupted; files keep their last completed write"
}
on SIGTERM [io, fs, error] {
  marker.write("TERM")?
  eprint "ci-campaign: interrupted; files keep their last completed write"
}
on SIGHUP [io, fs, error] {
  marker.write("HUP")?
  eprint "ci-campaign: interrupted; files keep their last completed write"
}
on SIGQUIT [io, fs, error] {
  marker.write("QUIT")?
  eprint "ci-campaign: interrupted; files keep their last completed write"
}

exit main()
