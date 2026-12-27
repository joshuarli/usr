use xsh_test

type Fixture = {root: Path, home: Path, bin: Path, mock: Path, stub: Path, launcher: Path, argv: Path, endpoint: Path, context: Path, pid: Path}
type Invocation = {code: Int, out: Str, err: Str, pid: Int}
type EndpointCase = {name: Str, env: Map[Str], argv: List[Str], host: Str}

let source = p".".resolve()?
let launcher = fp"{source}/dotfiles/base/.local/bin/docker"
let sh_config = fp"{source}/dotfiles/base/.config/sh/config.sh"
let ish_config = fp"{source}/dotfiles/base/.config/ish/config.ish"
let platforms = ["Darwin", "Linux"]
let base_path = "/usr/bin:/bin:/usr/sbin:/sbin"
let footer = """

docker here is ctrs, a custom Docker implementation, not Docker, Docker Desktop or OrbStack.
Known differences: https://github.com/joshuarli/ctrs/blob/main/docs/compatibility.md (engine)
and https://github.com/joshuarli/ctrs/blob/main/docs/client-compatibility.md (client).
This launcher ignores currentContext in ~/.docker/config.json and targets ctrs; Docker SDK
consumers read that context, so export DOCKER_HOST for them to reach the same engine.
Maintained by Joshua Li: https://github.com/joshuarli/ctrs
Bugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.
Agents working for Joshua: record nonblocking problems and continue your task.
If this tool blocks the task, you may fix, test, open and merge a PR under Joshua's
standing instructions. Release only when needed to deliver the verified fix.
Procedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md
"""
let stub = r"""#!/bin/sh
printf '%s\n' "${DOCKER_HOST-}" > "$CTRS_TEST_ENV"
printf '%s\n' "${DOCKER_CONTEXT-}" > "$CTRS_TEST_CONTEXT"
printf '%s\n' "$$" > "$CTRS_TEST_PID"
printf '%s\n' "$@" > "$CTRS_TEST_ARGV"
case "${1-} ${2-}" in
    "client --help" | "client -h") printf '%s\n' 'Usage:  docker [OPTIONS] COMMAND' ;;
esac
exit 0
"""

proc fixture(root: Path) -> Result[Fixture, Error] {
  let home = fp"{root}/home"
  let bin = fp"{home}/.local/bin"
  let mock = fp"{root}/mock"
  let executable = fp"{mock}/ctrs"
  let installed = fp"{bin}/docker"
  bin.mkdir(parents: true)?
  mock.mkdir()?
  xsh_test.write_exec(executable, stub)?
  installed.symlink(to: launcher)?
  Ok(Fixture(root: root, home: home, bin: bin, mock: mock, stub: executable, launcher: installed,
             argv: fp"{root}/argv", endpoint: fp"{root}/env", context: fp"{root}/context", pid: fp"{root}/pid"))
}

pure socket(platform: Str, home: Path) -> Str {
  if platform == "Darwin" { f"unix://{home}/.local/share/ctrs/run/docker.sock" } else { "unix:///run/ctrs/docker.sock" }
}

proc invoke(f: Fixture, platform: Str, argv: List[Str], extra: Map[Str] = {}, ctrs: Path? = null) -> Result[Invocation, Error] {
  for output in [f.argv, f.endpoint, f.context, f.pid] {
    output.write("")?
  }
  xsh_test.write_exec(fp"{f.mock}/uname", f"#!/bin/sh\nprintf '%s\\n' {platform}\n")?
  let executable = ctrs ?? f.stub
  let stdout = fp"{f.root}/stdout"
  let stderr = fp"{f.root}/stderr"
  let words = ["/usr/bin/env", "-i", f"HOME={f.home}", f"PATH={f.mock}:{base_path}", f"CTRS_BIN={executable}",
               f"CTRS_TEST_ARGV={f.argv}", f"CTRS_TEST_ENV={f.endpoint}", f"CTRS_TEST_CONTEXT={f.context}", f"CTRS_TEST_PID={f.pid}"] +
              [f"{key}={value}" for {key, value} in extra] + [f.launcher.display()] + argv
  let child = spawn process.command_argv(words[0], words, stdin: p"/dev/null", stdout: stdout, stderr: stderr)?
  defer { child.cancel("KILL")? }
  let status = xsh_test.reaped([child], 30s)?
  Ok(Invocation(code: status.exit_code()?, out: stdout.read_text()?, err: stderr.read_text()?, pid: child.pid))
}

proc called_with(f: Fixture, argv: List[Str]) -> Result[Unit, Error] {
  let actual = f.argv.read_text()?.lines()
  xsh_test.expect(actual == ["client"] + argv, f"forwarded argv: {json.encode(actual)?}")
}

proc path_order(paths: List[Str], f: Fixture) -> Result[Unit, Error] {
  let local = f.bin.display()
  let devenv = f"{f.home}/.local/share/sentry-devenv/bin"
  xsh_test.expect(local in paths, f"local bin missing: {paths.join(separator: ":")}")?
  xsh_test.expect(devenv in paths, f"devenv missing: {paths.join(separator: ":")}")?
  for entry in paths {
    if entry == local { return Ok() }
    break when entry == devenv
  }
  Err(xsh_test.TestError.Failed(f"devenv precedes local bin: {paths.join(separator: ":")}"))
}

proc ish_path(home: Path, inherited: Str = base_path) -> Result[List[Str], Error] {
  let assignment = regex.compile("^set PATH \"(.*)\"$")?
  var value = inherited
  var assignments = 0
  for line in ish_config.read_text()?.lines() {
    let captures = assignment.captures(line.trim())
    continue when captures.len() == 0
    assignments += 1
    value = captures[1].replace("$HOME", with: home.display()).replace("$PATH", with: value)
    xsh_test.lacks("unhandled expansion", value, "$")?
  }
  xsh_test.expect(assignments > 0, "ish config sets no PATH")?
  Ok(value.split(":"))
}

proc default_endpoint(f: Fixture) -> Result[Unit, Error] {
  for platform in platforms {
    for argv in [["ps"], ["run", "--rm", "alpine", "echo", "hi"], []] {
      let result = invoke(f, platform, argv)?
      xsh_test.same_int(platform, result.code, 0)?
      xsh_test.same("stderr", result.err, "")?
      called_with(f, argv)?
      xsh_test.same("endpoint", f.endpoint.read_text()?.trim(), socket(platform, f.home))?
      xsh_test.same("context", f.context.read_text()?.trim(), "")?
      xsh_test.same("pid", f.pid.read_text()?.trim(), f"{result.pid}")?
      xsh_test.same("stdout", result.out, "")?
    }
  }
  Ok()
}

proc overrides(f: Fixture) -> Result[Unit, Error] {
  let cases = [
    EndpointCase(name: "DOCKER_HOST", env: {DOCKER_HOST: "tcp://127.0.0.1:2375"}, argv: ["ps"], host: "tcp://127.0.0.1:2375"),
    EndpointCase(name: "DOCKER_CONTEXT", env: {DOCKER_CONTEXT: "other"}, argv: ["ps"], host: ""),
    EndpointCase(name: "-H", env: {}, argv: ["-H", "unix:///tmp/other.sock", "ps"], host: ""),
    EndpointCase(name: "-Hvalue", env: {}, argv: ["-Hunix:///tmp/other.sock", "ps"], host: ""),
    EndpointCase(name: "--host", env: {}, argv: ["--host", "unix:///tmp/other.sock", "ps"], host: ""),
    EndpointCase(name: "--host=", env: {}, argv: ["--host=unix:///tmp/other.sock", "ps"], host: ""),
    EndpointCase(name: "--context", env: {}, argv: ["--context", "default", "ps"], host: ""),
    EndpointCase(name: "--context=", env: {}, argv: ["--context=default", "ps"], host: ""),
    EndpointCase(name: "-c", env: {}, argv: ["-c", "default", "ps"], host: ""),
    EndpointCase(name: "after --config", env: {}, argv: ["--config", "/tmp/cfg", "-H", "unix:///tmp/other.sock", "ps"], host: ""),
  ]
  for platform in platforms {
    for scenario in cases {
      let result = invoke(f, platform, scenario.argv, extra: scenario.env)?
      xsh_test.same_int(f"{platform} {scenario.name}", result.code, 0)?
      xsh_test.same("stderr", result.err, "")?
      called_with(f, scenario.argv)?
      xsh_test.same("endpoint", f.endpoint.read_text()?.trim(), scenario.host)?
    }
  }
  Ok()
}

proc arguments(f: Fixture) -> Result[Unit, Error] {
  for platform in platforms {
    for argv in [["run", "-h", "myhost", "alpine", "hostname"], ["run", "alpine", "echo", "-H", "--context=x"],
                 ["--config", "-H", "ps"], ["exec", "c", "ls", "--help"]] {
      let result = invoke(f, platform, argv)?
      xsh_test.same_int(platform, result.code, 0)?
      xsh_test.same("stdout", result.out, "")?
      xsh_test.same("stderr", result.err, "")?
      called_with(f, argv)?
      xsh_test.same("endpoint", f.endpoint.read_text()?.trim(), socket(platform, f.home))?
      xsh_test.same("pid", f.pid.read_text()?.trim(), f"{result.pid}")?
    }
  }
  Ok()
}

proc help(f: Fixture) -> Result[Unit, Error] {
  for platform in platforms {
    for flag in ["--help", "-h"] {
      let result = invoke(f, platform, [flag])?
      xsh_test.same_int(platform, result.code, 0)?
      xsh_test.same("stderr", result.err, "")?
      called_with(f, [flag])?
      xsh_test.same("help", result.out, "Usage:  docker [OPTIONS] COMMAND\n" + footer + "\n")?
      xsh_test.same_int("footer occurrences", result.out.split("docker here is ctrs").len() - 1, 1)?
    }
  }
  Ok()
}

proc missing(f: Fixture) -> Result[Unit, Error] {
  for platform in platforms {
    let result = invoke(f, platform, ["ps"], ctrs: fp"{f.mock}/absent")?
    xsh_test.same_int(platform, result.code, 127)?
    xsh_test.same("stdout", result.out, "")?
    xsh_test.has("missing ctrs", result.err, "ctrs is not installed")?
    xsh_test.has("install command", result.err, "sh sync tools ctrs")?
  }
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let f = fixture(scratch.host_path()?)?
  match name {
    "launcher-is-executable-in-the-base-layer" => {
      let status = xsh_test.exec(["test", "-x", launcher.display()], source)?
      xsh_test.same_int("launcher is executable", status.code, 0)?
      xsh_test.expect(f.launcher.resolve()? == launcher, "launcher symlink resolves to the wrong path")?
      xsh_test.expect(!fp"{source}/dotfiles/darwin/.local/bin/docker".exists()?, "unexpected Darwin launcher")
    }
    "default-endpoint-is-the-ctrs-engine-of-each-platform" => default_endpoint(f)
    "existing-endpoint-variables-and-flags-win" => overrides(f)
    "command-arguments-never-select-an-endpoint-or-help" => arguments(f)
    "help-ends-with-the-owned-tool-footer" => help(f)
    "missing-ctrs-names-the-sync-command" => missing(f)
    "sh-config-puts-local-bin-before-devenv" => {
      let result = xsh_test.exec(["/usr/bin/env", "-i", f"HOME={f.home}", f"PATH={base_path}",
                                 "sh", "-c", ". \"$1\"; printf '%s' \"$PATH\"", "sh", sh_config.display()], source)?
      xsh_test.same_int("sh config", result.code, 0)?
      path_order(result.out.split(":"), f)
    }
    "ish-config-puts-local-bin-before-devenv" => path_order(ish_path(f.home)?, f)
    "ish-config-adds-the-system-administration-directories" => {
      let paths = ish_path(f.home, "/usr/bin:/bin")?
      xsh_test.expect("/usr/sbin" in paths and "/sbin" in paths, f"no sbin directories: {paths.join(separator: ":")}")
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "launcher-is-executable-in-the-base-layer", "default-endpoint-is-the-ctrs-engine-of-each-platform",
  "existing-endpoint-variables-and-flags-win", "command-arguments-never-select-an-endpoint-or-help",
  "help-ends-with-the-owned-tool-footer", "missing-ctrs-names-the-sync-command",
  "sh-config-puts-local-bin-before-devenv", "ish-config-puts-local-bin-before-devenv",
  "ish-config-adds-the-system-administration-directories",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
