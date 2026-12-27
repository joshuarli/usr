##! The command line of the durable XD lane: `subagent-bridge xd-run` and `subagent-bridge xd-drive`.

use json_record as records
use policy_data as data
use session_record
use xd_lane

error CliError = Usage | Invalid

const RUN_USAGE = "usage: subagent-bridge xd-run CWD TITLE TIER SCOPE_JSON_FILE BRIEF_FILE [--store PATH] [--xfx-src DIR] [--xd-src DIR]"
const DRIVE_USAGE = "usage: subagent-bridge xd-drive CWD SESSION_ID [--store PATH] [--xfx-src DIR] [--xd-src DIR]"
const FLAGS = ["--store", "--xfx-src", "--xd-src"]

type Parsed = {positional: List[Str], flags: Map[Str]}

pure invalid(message: Str) -> Error {
  CliError.Invalid(message)
}

proc parse(argv: List[Str], usage: Str, operands: Int) -> Result[Parsed, Error] {
  var positional: List[Str] = []
  var flags: Map[Str] = {}
  var index = 0
  while index < argv.len() {
    let word = argv[index]
    if word.starts_with("--") {
      return Err(invalid(f"Unknown flag: {word}\n{usage}")) when word not in FLAGS
      return Err(invalid(f"{word} requires a value\n{usage}")) when index + 1 >= argv.len()
      return Err(invalid(f"Duplicate flag: {word}")) when word in flags
      flags[word] = argv[index + 1]
      index += 2
    } else {
      positional += [word]
      index += 1
    }
  }
  return Err(invalid(usage)) when positional.len() != operands
  Ok(Parsed(positional:, flags:))
}

pure flag(flags: Map[Str], name: Str) -> Str? {
  if name in flags { flags[name] } else { null }
}

proc readable(path_word: Str, label: Str) -> Result[Str, Error] {
  match records.read_file(fp"{path_word}") {
    Ok(text) => Ok(text)
    Err(_) => Err(invalid(f"{label} must be a path to a readable file; got {json.encode(records.head(path_word, 80))?}"))
  }
}

proc scope_of(text: Str, tier: Str) -> Result[Map[Any], Error] {
  let given = json.decode(text) ?? { |failure| return Err(invalid(f"SCOPE_JSON_FILE is not valid JSON: {failure.message}")) }
  let scope = session_record.scope_of(given, tier)?
  let record = given.require(Map[Any])?
  Ok({
    base_revision: scope.base_revision, writable_paths: scope.writable_paths, acceptance_proof: record["acceptance_proof"],
    attempt_limit: record["attempt_limit"], stop_on: scope.stop_on,
  })
}

## Runs `xd-run` or `xd-drive` with WORDS[0] naming the command, printing one JSON answer.
export proc dispatch(words: List[Str]) -> Result[Int, Error] {
  if words == [] { return Err(CliError.Usage(f"{RUN_USAGE}\n{DRIVE_USAGE}")) }
  let command = words[0]
  if command == "xd-run" {
    let parsed = parse(words[1..], RUN_USAGE, 5)?
    let positional = parsed.positional
    let title = session_record.required(positional[1], "title", limit: 100)?
    let tier = positional[2]
    return Err(invalid("Unknown bridge tier")) when tier not in data.TIERS
    let scope = scope_of(readable(positional[3], "SCOPE_JSON_FILE")?, tier)?
    let brief = session_record.required(readable(positional[4], "BRIEF_FILE")?, "task brief", limit: 32000)?
    let request = xd_lane.Start(cwd: positional[0], title:, tier:, scope:, brief:, store: flag(parsed.flags, "--store"),
                                xfx_src: flag(parsed.flags, "--xfx-src"), xd_src: flag(parsed.flags, "--xd-src"))
    let answer = xd_lane.start(request)?
    io.write_stdout(json.encode(answer)? + "\n")?
    return Ok(0)
  }
  if command == "xd-drive" {
    let parsed = parse(words[1..], DRIVE_USAGE, 2)?
    let request = xd_lane.Drive(cwd: parsed.positional[0], id: parsed.positional[1], store: flag(parsed.flags, "--store"),
                                xfx_src: flag(parsed.flags, "--xfx-src"), xd_src: flag(parsed.flags, "--xd-src"))
    let answer = xd_lane.drive(request)?
    io.write_stdout(json.encode(answer)? + "\n")?
    return Ok(0)
  }
  Err(CliError.Usage(f"{RUN_USAGE}\n{DRIVE_USAGE}"))
}
