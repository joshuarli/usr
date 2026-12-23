##! The pinned xsht launcher runs the checker of the XSH revision that runs usr's scripts.

use xsh_test

let source = p".".resolve()?
let launcher = fp"{source}/dotfiles/base/.local/bin/xsht"

proc xsht(argv: List[Str], input: Str = "") -> Result[xsh_test.Run, Error] {
  xsh_test.exec([launcher.display()] + argv, source, input: input, limit: 180s)
}

proc pins(lock: Str) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  for line in fp"{source}/bootstrap/{lock}".read_text()?.lines() {
    let fields = line.fields()
    found[fields[0]] = fields[4]
  }
  Ok(found)
}

proc the_checker_and_the_runtime_are_one_revision() -> Result[Unit, Error] {
  let runtime = pins("xsh-runtime.lock")?
  let checker = pins("xsh-checker.lock")?
  xsh_test.expect(runtime.len() == 3, f"runtime targets: {json.encode(runtime.keys())?}")?
  xsh_test.same("pinned revisions", json.encode(checker)?, json.encode(runtime)?)?
  let version = xsht(["--version"])?
  xsh_test.same_int("--version exit", version.code, 0)?
  for revision in runtime.values() { xsh_test.has("--version", version.out, revision)? }
  Ok()
}

proc arguments_and_exit_codes_pass_through() -> Result[Unit, Error] {
  let bare = xsht([])?
  xsh_test.same_int("bare exit", bare.code, 0)?
  xsh_test.has("bare", bare.out, "xsht <COMMAND> [OPTIONS]")?
  let guide = xsht(["guide", "processes"])?
  xsh_test.same_int("guide exit", guide.code, 0)?
  xsh_test.has("guide", guide.out, "Processes")?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let script = fp"{scratch.host_path()?}/two words.xsh"
  script.write("let total = missing_name + 1\n")?
  let refused = xsht(["check", script.display()])?
  xsh_test.expect(refused.code != 0, "a script with an unknown name passed the check")?
  xsh_test.has("check", refused.err, "missing_name")
}

proc the_written_repair_command_runs() -> Result[Unit, Error] {
  let text = fp"{source}/dotfiles/base/.agents/instructions/xsh.md".read_text()?
  let groups = regex.compile("--only ([a-z.,-]+) FILE")?.captures(text)
  xsh_test.same_int("repair commands in xsh.md", groups.len(), 2)?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let script = fp"{scratch.host_path()?}/repair.xsh"
  script.write("let ready = false\nif not ready { print \"wait\" }\n")?
  let fixed = xsht(["lint", "--fix", "--only", groups[1], script.display()])?
  xsh_test.same_int(f"lint exit: {fixed.err}", fixed.code, 0)?
  xsh_test.has("repaired script", script.read_text()?, "if !ready")
}

var passed = true
passed = xsh_test.report("the checker and the runtime are one revision", the_checker_and_the_runtime_are_one_revision()) and passed
passed = xsh_test.report("arguments and exit codes pass through", arguments_and_exit_codes_pass_through()) and passed
passed = xsh_test.report("the repair command in xsh.md runs", the_written_repair_command_runs()) and passed
exit 1 unless passed
