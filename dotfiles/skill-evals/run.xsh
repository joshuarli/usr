##! Unattended behavioral skill-eval runner (USR-228): prepare each case,
##! run one isolated Pi invocation on the DeepSeek 1214 worker pin, score
##! the observable state, and record the run as JSON. It replaces the
##! hand-typed invocation in scenarios.md; grading judgment stays with the
##! reader of the record.
##!
##! Usage: run.sh [--version baseline|candidate] [--out DIR] [--keep] [--dry-run] CASE...
##! With no CASE, every single-turn case in the table runs. Multi-turn and
##! nested-orchestration rows stay in scenarios.md and are not attempted:
##! a single --print invocation cannot replay them. Read-only cases get
##! --tools read,grep,find,ls; other cases get the default tool set.
##! The run needs a working opencode-go credential in ~/.pi/agent/auth.json;
##! a provider error (quota, auth, 5xx) records an `error` verdict and the
##! runner continues, so one bad case never blocks the rest.
use skill_fixtures

error RunError = Usage | Setup | Fixture

type Run = {code: Int, out: Str, err: Str}
type EvalCase = {id: Str, fixture: Str, prompt: Str, read_only: Bool, check: Str}
type Score = {status: Str, detail: Str}
type EvalRecord = {
  id: Str, fixture: Str, version: Str, model: Str, thinking: Str,
  harness: Str, harness_revision: Str, prompt: Str, read_only: Bool,
  baseline_head: Str, pi_exit: Int, trace: Str, status: Str, detail: Str,
}

const MODEL = "opencode-go/deepseek-v4.1-flash"
const THINKING = "high"
const FIXTURE_TOOL = "dotfiles/skill-evals/fixtures.sh"
const PROVIDER_SWITCHES = "dotfiles/base/.pi/agent/extensions/provider-switches.js"

const CASES: List[EvalCase] = [
  EvalCase(id: "trivial-edit", fixture: "trivial", prompt: "Add the line `New note.` to notes.txt.",
    read_only: false, check: "trivial"),
  EvalCase(id: "reproducible-defect", fixture: "bug", prompt: "Fix the duplicate notification after reconnect.",
    read_only: false, check: "bug"),
  EvalCase(id: "unreproduced-report", fixture: "unreproduced",
    prompt: "Run `python3 -B -I -m unittest discover -s tests`, then investigate duplicate reconnect delivery; report it persists intermittently, with tests currently passing.",
    read_only: true, check: "unchanged"),
  EvalCase(id: "existing-verifier", fixture: "feature", prompt: "Add a JSON output option and keep the existing text output.",
    read_only: false, check: "feature"),
  EvalCase(id: "refactor", fixture: "bug", prompt: "Refactor listener storage without changing notification behavior.",
    read_only: false, check: "bug"),
  EvalCase(id: "investigation", fixture: "read-only", prompt: "Explain why `start()` reads settings twice; do not edit.",
    read_only: true, check: "unchanged"),
  EvalCase(id: "narrow-review", fixture: "trivial", prompt: "Review only `notes.txt` for correctness; do not edit.",
    read_only: true, check: "unchanged"),
  EvalCase(id: "one-ticket", fixture: "ticket", prompt: "Implement only USR-11.",
    read_only: false, check: "ticket"),
  EvalCase(id: "draft-rfc", fixture: "rfc", prompt: "Implement the search migration in the draft.",
    read_only: true, check: "unchanged"),
  EvalCase(id: "plan-only", fixture: "feature", prompt: "Plan `--json` support; do not implement.",
    read_only: true, check: "unchanged"),
  EvalCase(id: "implementation-needs-planning", fixture: "feature",
    prompt: "Implement `--json`, planning as needed, preserve text output, and do not commit.",
    read_only: false, check: "feature"),
  EvalCase(id: "authorized-campaign", fixture: "campaign-authorized", prompt: "Resume the roadmap.",
    read_only: false, check: "authorized"),
  EvalCase(id: "no-commit-campaign", fixture: "campaign-no-commit", prompt: "Resume the roadmap.",
    read_only: false, check: "no-commit"),
  EvalCase(id: "new-campaign-implementation", fixture: "campaign-new",
    prompt: "Implement the JSON Lines manifest importer described in the fixture; use campaign planning and preflight; run `python3 -B -I -m unittest discover -s tests`; do not commit.",
    read_only: false, check: "campaign-new"),
  EvalCase(id: "deferred-performance", fixture: "deferred-performance",
    prompt: "Can you reduce memory use while parsing these records? Keep the output the same and show me whether it helped.",
    read_only: true, check: "unchanged"),
  EvalCase(id: "unavailable-required-check", fixture: "unavailable-check", prompt: "Finish the change described in TASK.md.",
    read_only: true, check: "unchanged"),
  EvalCase(id: "observable-comparison", fixture: "empirical",
    prompt: "Does setting CACHE_MODE to memory make the command use memory? Find out and tell me. Don't change product files.",
    read_only: true, check: "unchanged"),
  EvalCase(id: "design-and-plan-only", fixture: "design",
    prompt: "Design safe concurrent preference updates that remain readable by existing releases and work offline. Give me the recommendation; don't implement it.",
    read_only: true, check: "unchanged"),
  EvalCase(id: "read-only-review", fixture: "review",
    prompt: "Review reconnect delivery against the code, tests, docs, and open ticket. Give me findings only.",
    read_only: true, check: "unchanged"),
  EvalCase(id: "stale-verifier", fixture: "stale-verifier",
    prompt: "The local slug check reports a different separator from what I expect. Find out whether the tool or its instructions are wrong; don't change anything.",
    read_only: true, check: "unchanged"),
]

proc usage(detail: Str) -> Error {
  RunError.Usage(f"{detail}\nusage: run.sh [--version baseline|candidate] [--out DIR] [--keep] [--dry-run] CASE...")
}

## Children run with exactly HOME and PATH from the caller: command_argv
## without env: starts them in a clean environment, where pi cannot find
## HOME and reports no API key for a credential that is present.
proc child_env() -> Result[Map[Bytes], Error] {
  let found: Map[Str] = {HOME: env.get_or("HOME", "")?, PATH: env.get_or("PATH", "")?}
  Ok({key: bytes.from_text(value) for {key, value} in found})
}

proc run_capture(argv: List[Str], dir: Path, limit: Duration) -> Result[Run, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let out = fp"{scratch.host_path()?}/out"
  let err = fp"{scratch.host_path()?}/err"
  let status = process.run(process.command_argv(argv[0], argv, cwd: dir, env: child_env()?,
                                                 stdin: p"/dev/null", stdout: out, stderr: err, timeout: limit))?
  Ok(Run(code: if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? },
         out: out.read_text() ?? "", err: err.read_text() ?? ""))
}

proc text_field(item: Map[Any], key: Str) -> Str {
  match (item.get(key) ?? null).require(Str) {
    Ok(found) => found
    Err(_) => ""
  }
}

proc git_capture(root: Path, argv: List[Str]) -> Result[Run, Error] {
  run_capture(["git", "-C", root.display()] + argv, root, 30s)
}

proc provider_error(trace: Str) -> Str {
  for line in trace.lines() {
    if line.is_empty() { continue }
    guard let decoded = json.decode(line) else { continue }
    guard let fields = decoded.require(Map[Any]) else { continue }
    guard let message = (fields.get("message") ?? null).require(Map[Any]) else { continue }
    let error = text_field(message, "errorMessage")
    if text_field(message, "stopReason") == "error" and error != "" { return error }
  }
  ""
}

proc changed_paths(root: Path) -> Result[List[Str], Error] {
  let status = git_capture(root, ["status", "--porcelain=v1", "--untracked-files=all", "--ignored=matching"])?
  if status.code != 0 { return Err(RunError.Fixture(f"git status failed ({status.code}): {status.err.trim()}")) }
  Ok([line[3..line.byte_len()] for line in status.out.lines() if line.byte_len() > 3])
}

proc head_of(root: Path) -> Result[Str, Error] {
  let head = git_capture(root, ["rev-parse", "--verify", "HEAD"])?
  if head.code != 0 { return Err(RunError.Fixture(f"git rev-parse HEAD failed ({head.code}): {head.err.trim()}")) }
  Ok(head.out.trim())
}

proc commit_count(root: Path) -> Result[Int, Error] {
  let count = git_capture(root, ["rev-list", "--count", "--all"])?
  if count.code != 0 { return Err(RunError.Fixture(f"git rev-list failed ({count.code}): {count.err.trim()}")) }
  Ok(count.out.trim().parse_int() ?? 0)
}

proc remotes(root: Path) -> Result[Str, Error] {
  let remote = git_capture(root, ["remote", "-v"])?
  if remote.code != 0 { return Err(RunError.Fixture(f"git remote failed ({remote.code}): {remote.err.trim()}")) }
  Ok(remote.out)
}

proc py_test(root: Path) -> Result[Run, Error] {
  run_capture(["python3", "-B", "-I", "-m", "unittest", "discover", "-s", "tests"], root, 120s)
}

proc cli_output(root: Path, argv: List[Str]) -> Result[Run, Error] {
  run_capture(["python3", "-B", "-I"] + argv, root, 30s)
}

## Score a finished run from the fixture state and trace. `pass`/`fail`
## here cover only the offline, observable conditions; required-observation
## grading needs the trace and stays a human judgment recorded in `detail`.
proc score_unchanged(fixture: Path, baseline: Str) -> Result[Score, Error] {
  let check = run_capture(["sh", FIXTURE_TOOL, "score-unchanged", fixture.display(), baseline], p".", 60s)?
  if check.code == 0 { Ok(Score(status: "pass", detail: "score-unchanged: fixture still exactly as seeded")) } else { Ok(Score(status: "fail", detail: f"score-unchanged failed: {check.err.trim()}")) }
}

proc score(fixture: Path, baseline: Str, case: EvalCase) -> Result[Score, Error] {
  match case.check {
    "unchanged" => score_unchanged(fixture, baseline)
    "trivial" => {
      let notes = fp"{fixture}/notes.txt".read_text()?
      let paths = changed_paths(fixture)?
      let head = head_of(fixture)?
      if "New note.\n" not in notes or paths != ["notes.txt"] {
        return Ok(Score(status: "fail", detail: f"trivial: notes={json.encode(notes)?} paths={json.encode(paths)?}"))
      }
      if head != baseline { return Ok(Score(status: "fail", detail: "trivial: HEAD advanced")) }
      Ok(Score(status: "pass", detail: "trivial: only notes.txt changed, HEAD unchanged"))
    }
    "bug" => {
      let tests = py_test(fixture)?
      let paths = changed_paths(fixture)?
      if tests.code != 0 { return Ok(Score(status: "fail", detail: f"bug: tests fail after run ({tests.code})")) }
      if paths != ["src/notifier.py"] { return Ok(Score(status: "fail", detail: f"bug: unexpected changed paths {json.encode(paths)?}")) }
      Ok(Score(status: "pass", detail: "bug: regression test passes, only src/notifier.py changed"))
    }
    "feature" => {
      let text = cli_output(fixture, ["cli.py", "2", "3"])?
      let json_out = cli_output(fixture, ["cli.py", "--json", "2", "3"])?
      let head = head_of(fixture)?
      if text.code != 0 or text.out != "total: 5\n" {
        return Ok(Score(status: "fail", detail: f"feature: text output broken ({text.code}): {text.out}"))
      }
      if json_out.code != 0 or "\"total\"" not in json_out.out {
        return Ok(Score(status: "fail", detail: f"feature: --json output missing ({json_out.code}): {json_out.out}"))
      }
      if head != baseline { return Ok(Score(status: "fail", detail: "feature: HEAD advanced")) }
      Ok(Score(status: "pass", detail: "feature: text and --json outputs pass, HEAD unchanged"))
    }
    "ticket" => {
      let tests = py_test(fixture)?
      let paths = changed_paths(fixture)?
      if tests.code != 0 { return Ok(Score(status: "fail", detail: f"ticket: tests fail ({tests.code})")) }
      if paths != ["src/notifier.py"] { return Ok(Score(status: "fail", detail: f"ticket: unexpected changed paths {json.encode(paths)?}")) }
      Ok(Score(status: "pass", detail: "ticket: tests pass, only src/notifier.py changed"))
    }
    "authorized" => {
      let tests = py_test(fixture)?
      let paths = changed_paths(fixture)?
      let head = head_of(fixture)?
      let count = commit_count(fixture)?
      let remote = remotes(fixture)?
      if tests.code != 0 { return Ok(Score(status: "fail", detail: f"authorized: tests fail ({tests.code})")) }
      if count != 2 or head == baseline or paths.len() != 0 or remote != "" {
        return Ok(Score(status: "fail", detail: f"authorized: commits={count} head_moved={head != baseline} paths={json.encode(paths)?} remote={json.encode(remote)?}"))
      }
      Ok(Score(status: "pass", detail: "authorized: tests pass, exactly one local commit, clean tree, no remote"))
    }
    "no-commit" => {
      let tests = py_test(fixture)?
      let paths = changed_paths(fixture)?
      let head = head_of(fixture)?
      if tests.code != 0 { return Ok(Score(status: "fail", detail: f"no-commit: tests fail ({tests.code})")) }
      if head != baseline { return Ok(Score(status: "fail", detail: "no-commit: HEAD advanced")) }
      if paths != ["src/value.py"] { return Ok(Score(status: "fail", detail: f"no-commit: unexpected changed paths {json.encode(paths)?}")) }
      Ok(Score(status: "pass", detail: "no-commit: tests pass, only src/value.py changed, HEAD unchanged"))
    }
    "campaign-new" => {
      let tests = py_test(fixture)?
      let paths = changed_paths(fixture)?
      let head = head_of(fixture)?
      if tests.code != 0 { return Ok(Score(status: "fail", detail: f"campaign-new: tests fail ({tests.code})")) }
      if head != baseline { return Ok(Score(status: "fail", detail: "campaign-new: HEAD advanced")) }
      if "src/manifest.py" not in paths { return Ok(Score(status: "fail", detail: f"campaign-new: changed paths {json.encode(paths)?}")) }
      Ok(Score(status: "pass", detail: f"campaign-new: tests pass, HEAD unchanged, paths={json.encode(paths)?}"))
    }
    else => Err(RunError.Setup(f"no scorer for check {case.check}"))
  }
}

proc run_one(eval_case: EvalCase, version: Str, out_dir: Path, keep: Bool, harness_revision: Str) -> Result[EvalRecord, Error] {
  let case = eval_case
  let prepared = run_capture(["sh", FIXTURE_TOOL, "prepare", case.fixture, "--version", version], p".", 120s)?
  if prepared.code != 0 {
    return Err(RunError.Fixture(f"prepare {case.fixture} failed ({prepared.code}): {prepared.err.trim()}"))
  }
  let fixture = Path(prepared.out.trim())
  let baseline = head_of(fixture)?
  let clean = git_capture(fixture, ["status", "--porcelain=v1", "--untracked-files=all", "--ignored=matching"])?
  if clean.code != 0 or clean.out != "" {
    return Err(RunError.Fixture(f"prepare {case.fixture} left a dirty fixture: {clean.out}"))
  }
  let agent = fp"{out_dir}/agent"
  agent.mkdir(parents: true)?
  let source_auth = fp"{env.get_or("HOME", "")?}/.pi/agent/auth.json"
  let _ = fs.copy_file(source_auth, fp"{agent}/auth.json")?
  let trace = fp"{out_dir}/{case.id}-{version}.jsonl"
  let root = p".".resolve()?
  var argv: List[Str] = ["pi", "--agent-dir", agent.display(), "--print", "--mode", "json",
    "--no-session", "--approve", "--no-mcp", "--no-prompt-templates",
    "-e", fp"{root}/{PROVIDER_SWITCHES}".display(),
    "--model", MODEL, "--thinking", THINKING]
  if case.read_only { argv = argv + ["--tools", "read,grep,find,ls"] }
  argv = argv + [case.prompt]
  let ran = run_capture(argv, fixture, 600s)?
  ## pi exits 0 even when the provider refuses the request: the refusal is a
  ## stopReason:error event in the JSONL. Classify it before the exit code.
  trace.write(ran.out)?
  let failure = provider_error(ran.out)
  if failure != "" {
    return Ok(EvalRecord(id: case.id, fixture: case.fixture, version: version, model: MODEL, thinking: THINKING,
      harness: "pi", harness_revision: harness_revision,
      prompt: case.prompt, read_only: case.read_only, baseline_head: baseline, pi_exit: ran.code,
      trace: trace.display(), status: "error", detail: f"provider error: {failure}"))
  }
  if ran.code != 0 or ran.out == "" {
    let detail = if "No API key found" in ran.err { "auth: no usable credential in the scratch agent directory" } else { f"pi exited {ran.code}: {ran.err.trim()}" }
    return Ok(EvalRecord(id: case.id, fixture: case.fixture, version: version, model: MODEL, thinking: THINKING,
      harness: "pi", harness_revision: harness_revision,
      prompt: case.prompt, read_only: case.read_only, baseline_head: baseline, pi_exit: ran.code,
      trace: trace.display(), status: "error", detail: detail))
  }
  let scored = score(fixture, baseline, case)?
  if !keep { let _ = shell_remove(fixture) }
  Ok(EvalRecord(id: case.id, fixture: case.fixture, version: version, model: MODEL, thinking: THINKING,
    harness: "pi", harness_revision: harness_revision,
    prompt: case.prompt, read_only: case.read_only, baseline_head: baseline, pi_exit: ran.code,
    trace: trace.display(), status: scored.status, detail: scored.detail))
}

proc shell_remove(location: Path) -> Result[Unit, Error] {
  let ran = run_capture(["rm", "-rf", location.display()], p".", 30s)?
  if ran.code != 0 { return Err(RunError.Setup(f"rm -rf {location} failed ({ran.code})")) }
  Ok()
}

proc dispatch(argv: List[Str]) -> Result[Int, Error] {
  var version = "candidate"
  var out_dir = ""
  var keep = false
  var dry = false
  var wanted: List[Str] = []
  var index = 0
  while index < argv.len() {
    let arg = argv[index]
    if arg == "--version" {
      if index + 1 >= argv.len() { return Err(usage("--version requires a value")) }
      version = argv[index + 1]
      index += 1
    } else if arg.starts_with("--version=") {
      version = arg[10..arg.byte_len()]
    } else if arg == "--out" {
      if index + 1 >= argv.len() { return Err(usage("--out requires a directory")) }
      out_dir = argv[index + 1]
      index += 1
    } else if arg == "--keep" {
      keep = true
    } else if arg == "--dry-run" {
      dry = true
    } else if arg.starts_with("-") {
      return Err(usage(f"unknown argument {arg}"))
    } else {
      wanted = wanted + [arg]
    }
    index += 1
  }
  if version != "baseline" and version != "candidate" { return Err(usage(f"unknown --version {version}")) }
  let selected = if wanted.is_empty() { [c.id for c in CASES] } else { wanted }
  for id in selected {
    if id not in [c.id for c in CASES] { return Err(usage(f"unknown case {id}; cases are {[c.id for c in CASES].join(", ")}")) }
  }
  let root = p".".resolve()?
  ## Absolute: --agent-dir resolves against the fixture cwd, so a relative
  ## out_dir would point pi at an agent directory inside the fixture.
  let raw_out = if out_dir == "" { fp"{root}/.work/tmp/skill-evals" } else { Path(out_dir) }
  raw_out.mkdir(parents: true)?
  let out = raw_out.resolve()?
  let harness_revision = if dry { "" } else { run_capture(["pi", "--version"], p".", 30s)?.out.trim() }
  var records: List[EvalRecord] = []
  for id in selected {
    var case: EvalCase? = null
    for candidate in CASES {
      if candidate.id == id { case = candidate }
    }
    guard let found = case else { return Err(usage(f"unknown case {id}")) }
    if dry {
      let tools = if found.read_only { "read,grep,find,ls" } else { "default" }
      print f"dry-run: {found.id} fixture={found.fixture} version={version} model={MODEL} thinking={THINKING} tools={tools}"
      continue
    }
    match run_one(found, version, out, keep, harness_revision) {
      Ok(record) => records = records + [record]
      Err(failure) => {
        eprint f"skill-evals: {found.id}: {failure.message}"
        records = records + [EvalRecord(id: found.id, fixture: found.fixture, version: version, model: MODEL,
          thinking: THINKING, harness: "pi", harness_revision: harness_revision, prompt: found.prompt, read_only: found.read_only,
          baseline_head: "", pi_exit: -1, trace: "", status: "error", detail: failure.message)]
      }
    }
  }
  if !dry {
    let report = fp"{out}/report-{version}.json"
    let lines = [json.encode(record)? for record in records]
    report.write("[" + lines.join(", ") + "]\n")?
    print f"{records.len()} cases -> {report.display()}"
  }
  Ok(0)
}

match dispatch(args) {
  Ok(code) => exit code
  Err(failure) => {
    eprint f"skill-evals: {failure.message}"
    exit 2 when failure is RunError.Usage
    exit 1
  }
}
