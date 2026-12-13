error RunnerError = Failed

const GROUPS = ["surface", "record", "decide", "fetch", "policy", "compare", "collect"]

proc scratch_base(root: Str) -> Result[Path, Error] {
  let base = Path(env.get("TMPDIR") ?? root + "/.work/tmp")
  base.mkdir(parents: true)?
  Ok(base.resolve()?)
}

proc warm(exe: Path, root: Str, modules: Str) -> Result[Unit, Error] {
  env ({XSH_MODULE_PATH: modules}) {
    let res = run.capture --text $exe $root/tools/ci-campaign/src/ci_campaign.xsh version
    if res.status.exit_code()? != 0 { return Err(RunnerError.Failed("ci-campaign does not start: " + res.stderr)) }
    return Ok()
  }
  Err(RunnerError.Failed("warm-up did not run"))
}

proc main_runner(argv: List[Str]) -> Result[Int, Error] {
  if argv.len() != 1 { return Err(RunnerError.Failed("usage: test.xsh ROOT")) }
  let root = argv[0]
  let exe = applet.current_exe()?
  let modules = f"{root}/tools/sync:{root}/tools/ci-campaign/src:{root}/tools/ci-campaign/tests"
  warm(exe, root, modules)?
  let base = scratch_base(root)?
  let work = fp"{base}/ci-campaign-tests"
  let cleared = run.capture --text rm -rf $work
  if cleared.status.exit_code()? != 0 { return Err(RunnerError.Failed("cannot clear " + work.display())) }
  work.mkdir(parents: true)?
  defer { let _ = run.capture --text rm -rf $work }
  var children = [spawn process.command_argv("/bin/sh", ["sh", "-c", "exit 0"], stdin: p"/dev/null")?]
  children = []
  for name in GROUPS {
    let scratch = fp"{work}/{name}"
    scratch.mkdir(parents: true)?
    let out = fp"{work}/{name}.out"
    let err = fp"{work}/{name}.err"
    let environment: Map[Bytes] = {
      XSH_MODULE_PATH: bytes.from_text(modules),
      TMPDIR: bytes.from_text(scratch.display()),
    }
    let command = process.command_argv(exe, [exe, f"{root}/tools/ci-campaign/tests/{name}.xsh", root, exe], env: environment, stdin: p"/dev/null", stdout: out, stderr: err)
    let child = spawn command?
    children = children.push(child)
  }
  var failed = 0
  var index = 0
  for child in children {
    let name = GROUPS[index]
    index += 1
    let status = wait child?
    for line in fp"{work}/{name}.out".read_text()?.lines() { print f"{name}: {line}" }
    for line in fp"{work}/{name}.err".read_text()?.lines() { eprint f"{name}: {line}" }
    if status.exit_code()? != 0 {
      failed += 1
      eprint f"{name}: failed with exit {status.exit_code()?}"
    }
  }
  Ok(if failed == 0 { 0 } else { 1 })
}

match main_runner(args) {
  Ok(code) => { exit code }
  Err(failure) => {
    eprint f"ci-campaign tests: {failure.message}"
    exit 1
  }
}
