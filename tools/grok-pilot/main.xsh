##! The Grok Build pilot command: `qualify`, `run` and `lab`. Start it through pilot.sh.
use grok_lab
use grok_qualify
use grok_run

const USAGE = """usage: pilot.sh qualify [--model ID --effort LEVEL] [--bin PATH] [--out DIR] [--timeout SECONDS]
       pilot.sh run --prompt TEXT --cwd DIR [--model ID] [--effort LEVEL] [--resume SESSION] [--sandbox PROFILE]
                    [--timeout SECONDS] [--max-turns N] [--bin PATH]
       pilot.sh lab prepare --out DIR
       pilot.sh lab score --out DIR

qualify without --model spends nothing: it checks the binary and login and prints the models and plan limit."""

proc dispatch(words: List[Str]) -> Result[Int, Error] {
  if words.len() >= 1 and words[0] == "qualify" { return grok_qualify.command(words[1..]) }
  if words.len() >= 1 and words[0] == "run" {
    let given = grok_run.flags(words[1..], ["bin", "cwd", "prompt", "model", "effort", "resume", "sandbox", "timeout", "max-turns"])?
    let prompt = grok_run.flag(given, "prompt") ?? ""
    let cwd = grok_run.flag(given, "cwd") ?? ""
    return Err(grok_run.refuse("run needs --prompt and --cwd")) when prompt == "" or cwd == ""
    let outcome = grok_run.run_once(grok_run.Options(bin: grok_qualify.binary(given)?, cwd: Path(cwd), prompt: prompt, model: grok_run.flag(given, "model"),
      effort: grok_run.flag(given, "effort"), resume: grok_run.flag(given, "resume"), sandbox: (grok_run.flag(given, "sandbox") ?? "strict").require(grok_run.Sandbox)?,
      timeout: grok_run.positive(given, "timeout", 600)?, max_turns: grok_run.positive(given, "max-turns", 50)?))?
    print (json.encode(outcome)?)
    return Ok(if outcome.ok { 0 } else { 1 })
  }
  if words.len() >= 2 and words[0] == "lab" and words[1] in ["prepare", "score"] {
    let out = grok_run.flag(grok_run.flags(words[2..], ["out"])?, "out") ?? ""
    return Err(grok_run.refuse(f"lab {words[1]} needs --out")) when out == ""
    let tasks = grok_lab.read_cohort(p"tools/grok-pilot/lab.json")?
    if words[1] == "prepare" { grok_lab.prepare(tasks, Path(out))? } else { grok_lab.score(tasks, Path(out))? }
    return Ok(0)
  }
  Err(grok_run.refuse(USAGE))
}

match dispatch(args) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"grok-pilot: {failure.message}"
    exit 2
  }
}
