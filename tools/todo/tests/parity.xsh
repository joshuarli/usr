error ParityError = Mismatch

type Entry = {dir: Bool?, text: Str?, link: Str?}
type Case = {argv: List[Str], cwd: Str, env: Map[Str], stdin: Str, before: Map[Entry], after: Map[Entry], exit: Int, stdout: Str, stderr: Str}
type Concurrent = {initial: Str, request: Str, stdout: List[Str], final: Str}
type Corpus = {cases: List[Case], files: Map[Str], concurrent: Concurrent}

proc restored(text: Str, sandbox: Path, scratch: Path) -> Str {
  text.replace("<root>", with: sandbox.display()).replace("<tmp>", with: scratch.display())
}

proc initialize(before: Map[Entry], files: Map[Str], sandbox: Path, scratch: Path) -> Result[Unit, Error] {
  for name in before.keys() |> sort() {
    let item = before.get(name)?
    let location = fp"{sandbox}/{name}"
    if item.dir == true {
      if location.basename() == ".git" {
        run git -c init.templateDir= init -q $location.dirname()
      } else {
        location.mkdir()?
      }
    } else if let link = item.link {
      location.symlink(to: Path(restored(link, sandbox, scratch)))?
    } else if let digest = item.text {
      location.write(files.get(digest)?)?
    }
  }
  Ok()
}

proc fixture_paths(directory: Path, root: Path) -> Result[List[Str], Error] {
  var names: List[Str] = []
  let children = fs.children(directory, stat: true)? |> collect()
  for child in children {
    let name = child.path.relative_to(root).display()
    names = names + [name]
    if child.kind != "dir" { continue }
    if child.name == ".git" {
      for git_file in ["config", "todo.lock"] {
        if fp"{child.path}/{git_file}".exists()? { names = names + [name + "/" + git_file] }
      }
    } else {
      names = names + fixture_paths(child.path, root)?
    }
  }
  Ok(names |> sort())
}

proc verify_files(expected: Map[Entry], files: Map[Str], sandbox: Path, scratch: Path) -> Result[Str, Error] {
  let actual = fixture_paths(sandbox, sandbox)?
  let names = expected.keys() |> sort()
  if actual != names {
    let missing = [name for name in names if !(name in actual)].join(separator: ", ")
    let extra = [name for name in actual if !(name in names)].join(separator: ", ")
    return Ok(f"files missing [{missing}], extra [{extra}]")
  }
  for name in names {
    let item = expected.get(name)?
    let location = fp"{sandbox}/{name}"
    if item.dir == true and !location.is_dir()? { return Ok(f"{name}: expected a directory") }
    if let link = item.link {
      if !location.is_symlink()? or location.readlink()?.display() != restored(link, sandbox, scratch) {
        return Ok(f"{name}: link target differs")
      }
    }
    if let digest = item.text {
      if !location.is_file()? or location.read_text()? != files.get(digest)? { return Ok(f"{name}: file bytes differ") }
    }
  }
  Ok("")
}

proc replay(case: Case, files: Map[Str], launcher: Path, scratch: Path) -> Result[Str, Error] {
  let temp = fs.tempdir_in(scratch)?
  let root = temp.host_path()?.resolve()?
  let sandbox = fp"{root}/repo"
  let input = fp"{root}/stdin"
  sandbox.mkdir()?
  input.write(case.stdin)?
  initialize(case.before, files, sandbox, scratch)?
  var variables: Map[Str] = {HOME: f"{sandbox}/home", REPOMOD_ROOT: f"{sandbox}/repos", GIT_CEILING_DIRECTORIES: root.display()}
  for name in case.env.keys() { variables = variables.set(name, restored(case.env.get(name)?, sandbox, scratch)) }
  let words = case.argv
  cd (fp"{sandbox}/{case.cwd}") {
    env (variables) {
      let result = run.capture --text $launcher @words < $input
      let stdout = result.stdout.replace(sandbox.display(), with: "<root>")
      let stderr = result.stderr.replace(sandbox.display(), with: "<root>")
      let status = result.status.exit_code() ?? -1
      if status != case.exit or stdout != case.stdout or stderr != case.stderr {
        let got = json.encode({exit: status, stdout: stdout.byte_slice(0, 300), stderr: stderr.byte_slice(0, 300)})?
        let wanted = json.encode({exit: case.exit, stdout: case.stdout.byte_slice(0, 300), stderr: case.stderr.byte_slice(0, 300)})?
        return Ok(f"expected {wanted}, got {got}")
      }
      return verify_files(case.after, files, sandbox, scratch)
    }
  }
  Err(ParityError.Mismatch("could not run fixture"))
}

proc concurrent(sample: Concurrent, launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let temp = fs.tempdir_in(scratch)?
  let root = temp.host_path()?.resolve()?
  let directory = fp"{root}/repo"
  let todo_file = fp"{directory}/TODO.md"
  let input = fp"{root}/stdin"
  directory.mkdir()?
  todo_file.write(sample.initial)?
  input.write(sample.request)?
  cd (directory) {
    env ({HOME: f"{root}/home", REPOMOD_ROOT: f"{root}/repos", GIT_CEILING_DIRECTORIES: root.display()}) {
      let outputs = range(0, sample.stdout.len()) |> par-map(jobs: 8) { |writer|
        let result = run.capture --text $launcher add --json - < $input
        if !result.status.exited_with(0) or result.stderr != "" {
          return Err(ParityError.Mismatch(f"concurrent writer {writer}: {result.stderr}"))
        }
        result.stdout
      } |> sort()
      if outputs != sample.stdout or todo_file.read_text()? != sample.final {
        return Err(ParityError.Mismatch("concurrent allocation changed the output or final backlog"))
      }
    }
  }
  print f"todo concurrency: {sample.stdout.len()} writers, matching allocations and final backlog"
  Ok()
}

proc attachment_ticket(id: Str, priority: Str, title: Str, acceptance: Bool = false) -> Str {
  f"### {id} · {priority} · {title}\n\n- **Area:** Test\n- **Where:** Fixture\n- **Problem:** Example\n- **Recommendation:** Preserve it\n" +
    (if acceptance { "- **Acceptance:** It passes.\n" } else { "" }) +
    "- **Fix with:** none\n- **Effort:** S\n"
}

proc check_attachment_change(launcher: Path, directory: Path, words: List[Str], request: Str, expected: Str) -> Result[Unit, Error] {
  let input = fp"{directory}/stdin"
  input.write(request)?
  cd (directory) {
    let result = run.capture --text $launcher @words < $input
    if !result.status.exited_with(0) { return Err(ParityError.Mismatch(f"attachment {words.join(separator: " ")}: {result.stderr}")) }
    let actual = fp"{directory}/TODO.md".read_text()?
    if actual != expected { return Err(ParityError.Mismatch(f"attachment {words.join(separator: " ")}: expected ticket bodies to retain their IDs\n{actual}")) }
    let check = run.capture --text $launcher check --json
    if !check.status.exited_with(0) { return Err(ParityError.Mismatch(f"attachment check: {check.stdout}{check.stderr}")) }
  }
  Ok()
}

proc attachments(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let temp = fs.tempdir_in(scratch)?
  let directory = temp.host_path()?.resolve()?
  let head = "Prefix: ABC\nNext: 3\n\nPreamble.\n\n"
  let next = head.replace("Next: 3", with: "Next: 4")
  let a = attachment_ticket("ABC-1", "P4", "First")
  let b = attachment_ticket("ABC-2", "P1", "Second")
  let c = attachment_ticket("ABC-3", "P0", "New", acceptance: true)
  let a_edited = attachment_ticket("ABC-1", "P0", "First")
  let a_gap = "\nProse for ABC-1.\n\n```text\n## Inside the example, not a section\nEXAMPLE_FOR_ABC_1\n```\n\n"
  let b_gap = "\nEXAMPLE_FOR_ABC_2\n\n"
  let footer = "## Footer\n\nFooter note.\n"
  fp"{directory}/TODO.md".write(head + a + a_gap + b + b_gap + footer)?
  let sorted = head + b + b_gap + a + a_gap + footer
  check_attachment_change(launcher, directory, ["fmt"], "", sorted)?
  check_attachment_change(launcher, directory, ["fmt"], "", sorted)?
  let added = next + c + "\n" + b + b_gap + a + a_gap + footer
  let request = json.encode({priority: "P0", title: "New", area: "Test", where: "Fixture", problem: "Example", recommendation: "Preserve it", acceptance: "It passes.", fix_with: "none", effort: "S"})?
  check_attachment_change(launcher, directory, ["add", "--json", "-"], request, added)?
  check_attachment_change(launcher, directory, ["edit", "ABC-1", "--json", "-"], "{\"priority\":\"P0\"}", next + a_edited + a_gap + c + "\n" + b + b_gap + footer)?
  check_attachment_change(launcher, directory, ["close", "ABC-3"], "", next + a_edited + a_gap + b + b_gap + footer)?
  check_attachment_change(launcher, directory, ["close", "ABC-1"], "", next + a_gap.byte_slice(1) + b + b_gap + footer)?
  print "todo attachments: exact sort, add, edit, close, footer and fenced-heading controls"
  Ok()
}

# A write keeps the text around ticket fields, down to the indentation after a blank line.
proc indentation(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let temp = fs.tempdir_in(scratch)?
  let directory = temp.host_path()?.resolve()?
  let head = "Prefix: ABC\nNext: 3\n\n- Preamble\n\n  still in the item\n\n"
  let a = attachment_ticket("ABC-1", "P1", "First")
  let a_gap = "\nExample:\n\n    four spaces\n\n\ta tab\n\n```sh\nif true; then\n\n  run\nfi\n```\n\n"
  let b = attachment_ticket("ABC-2", "P2", "Second")
  let footer = "\n## Footer\n\n1. step\n\n   more of the step\n"
  fp"{directory}/TODO.md".write(head + a + a_gap + b + footer)?
  check_attachment_change(launcher, directory, ["fmt"], "", head + a + a_gap + b + footer)?
  let edited = attachment_ticket("ABC-2", "P3", "Second")
  check_attachment_change(launcher, directory, ["edit", "ABC-2", "--json", "-"], "{\"priority\":\"P3\"}", head + a + a_gap + edited + footer)?
  fp"{directory}/TODO.md".write(head + a + "\n \n\t\n" + a_gap + edited + footer)?
  check_attachment_change(launcher, directory, ["fmt"], "", head + a + a_gap + edited + footer)?
  print "todo indentation: kept in the preamble, a ticket's text and the footer"
  Ok()
}

# A backlog that is a symlink is changed where it lives, and the link stays.
proc symlinked(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let temp = fs.tempdir_in(scratch)?
  let directory = temp.host_path()?.resolve()?
  let real = fp"{directory}/notes/backlog.md"
  let location = fp"{directory}/TODO.md"
  let head = "Prefix: ABC\nNext: 2\n\n"
  real.parent().mkdir()?
  real.write(head + attachment_ticket("ABC-1", "P2", "First"))?
  location.symlink(to: p"notes/backlog.md")?
  let edited = head + attachment_ticket("ABC-1", "P1", "First")
  check_attachment_change(launcher, directory, ["edit", "ABC-1", "--json", "-"], "{\"priority\":\"P1\"}", edited)?
  if !location.is_symlink()? or real.read_text()? != edited { return Err(ParityError.Mismatch("a write replaced the backlog's symlink")) }
  print "todo symlink: the linked backlog is changed and the link stays"
  Ok()
}

proc main() -> Result[Unit, Error] {
  let root = Path(args[0])
  let launcher = Path(args[1])
  let scratch = Path(env.get("TMPDIR")?).resolve()?
  attachments(launcher, scratch)?
  indentation(launcher, scratch)?
  symlinked(launcher, scratch)?
  let corpus = json.read(fp"{root}/tools/todo/tests/fixtures/replay.json")?.require(Corpus)?
  var failures = 0
  let results = corpus.cases |> par-map(jobs: 4) { |sample|
    replay(sample, corpus.files, launcher, scratch) ?? { |failure| failure.message }
  }
  for index in range(0, results.len()) {
    let result = results[index]
    let sample = corpus.cases[index]
    if result != "" {
      eprint f"case {index + 1} ({sample.argv.join(separator: " ")}): {result}"
      failures = failures + 1
    }
  }
  if failures != 0 { return Err(ParityError.Mismatch(f"{failures} of {corpus.cases.len()} todo cases differ")) }
  concurrent(corpus.concurrent, launcher, scratch)?
  print f"todo parity: {corpus.cases.len()} invocations, {corpus.files.keys().len()} file states"
  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint $failure.message
    exit 1
  }
}
