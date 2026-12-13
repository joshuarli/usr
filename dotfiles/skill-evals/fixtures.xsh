use skill_fixtures

let root = p".".resolve()?
let usage = "usage: fixtures prepare CASE [--version baseline|candidate]\n       fixtures score-unchanged FIXTURE BASELINE_HEAD\n"

proc prepare_command() -> Result[Int, Error] {
  var fixture = ""
  var version = "candidate"
  var skip = false
  for index in range(1, args.len()) {
    if skip {
      skip = false
    } else if args[index] == "--version" {
      if index + 1 >= args.len() {
        eprint "fixtures: --version needs a value"
        return Ok(2)
      }
      version = args[index + 1]
      skip = true
    } else if args[index].starts_with("--version=") {
      version = args[index][10..args[index].byte_len()]
    } else if args[index].starts_with("-") or !fixture.is_empty() {
      eprint f"fixtures: unrecognized argument {args[index]}"
      return Ok(2)
    } else {
      fixture = args[index]
    }
  }
  if fixture.is_empty() {
    eprint "fixtures: prepare needs a case"
    return Ok(2)
  }
  if fixture not in skill_fixtures.cases() or (version != "baseline" and version != "candidate") {
    eprint f"fixtures: invalid choice for the case or --version: {fixture} {version}; cases are {skill_fixtures.cases().join(", ")}"
    return Ok(2)
  }
  let made = skill_fixtures.prepare(root, fixture, version)?
  print $made
  Ok(0)
}

proc score_command() -> Result[Int, Error] {
  if args.len() != 3 {
    eprint "fixtures: score-unchanged needs FIXTURE and BASELINE_HEAD"
    return Ok(2)
  }
  skill_fixtures.score_unchanged(Path(args[1]), args[2])?
  Ok(0)
}

proc dispatch() -> Result[Int, Error] {
  if args.len() == 0 or args[0] == "-h" or args[0] == "--help" {
    print $usage
    return Ok(0) when args.len() > 0
    return Ok(2)
  }
  match args[0] {
    "prepare" => prepare_command()
    "score-unchanged" => score_command()
    else => {
      eprint f"fixtures: unknown action {args[0]}"
      Ok(2)
    }
  }
}

match dispatch() {
  Ok(code) => { exit code when code != 0 }
  Err(failure) => {
    eprint $failure.message
    exit 1
  }
}
