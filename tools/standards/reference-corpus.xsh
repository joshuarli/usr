const BASE = "a12914ec9a47b04aa0236191ebf562b29b19b017"
const GATE_HEAD = "50cd9f82629ab3464ce9358784164257fbffc0f5"
const LAUNCHER = "dotfiles/base/.local/bin/standards"
const EXPECTED_ERRORS: Map[Int] = {
  "check-invalid-frontmatter": 1,
  "select-conflicting-arguments": 2,
  "select-invalid-base": 2,
  "explain-missing": 2,
  "manifest-absent": 1,
  "gate-clean": 2,
  "gate-INT": -2,
  "gate-TERM": -15,
  "gate-existing": 2,
  "gate-no-base": 2,
  "gate-invalid": 2,
  "check-negative": 1,
  "check-example": 1,
  "select-exclusive": 2,
}

type Observation = {name: Str, status: Int, stdout: Str, stderr: Str, files: Map[Str]}
type Case = {name: Str, argv: List[Str], stdin: Str, outputs: List[Path]}

proc observe(scratch: Path, repo: Path, launcher: List[Str], case: Case) -> Result[Observation, Error] {
  let input = fp"{scratch}/stdin"
  let stdout = fp"{scratch}/stdout"
  let stderr = fp"{scratch}/stderr"
  input.write(case.stdin)?
  let result = process.run(process.command_argv(launcher[0], launcher + case.argv, cwd: repo,
                                                stdin: input, stdout: stdout, stderr: stderr, timeout: 30s))?
  let prefix = scratch.display()
  var files: Map[Str] = {}
  for directory in case.outputs {
    if !directory.exists()? { continue }
    for entry in fs.walk(directory, gitignore: false, hidden: true)? {
      if entry.kind == "file" {
        let name = entry.path.display().replace(prefix, with: "$SCRATCH")
        files = files.set(name, entry.path.read_text()?.replace(prefix, with: "$SCRATCH"))
      }
    }
  }
  let status = if result.signaled() { 0 - result.signal_number()? } else { result.exit_code()? }
  let stderr_text = stderr.read_text()?.replace(prefix, with: "$SCRATCH")
  let expected = EXPECTED_ERRORS.get(case.name) ?? 0
  assert status == expected, f"{case.name}: expected exit {expected}, got {status}: {stderr_text}"
  Ok(Observation(name: case.name, status: status, stdout: stdout.read_text()?.replace(prefix, with: "$SCRATCH"),
                 stderr: stderr_text, files: files))
}

proc measure(repo: Path, reference: List[Str], candidate: List[Str]) -> Result[Unit, Error] {
  let warm = cd (repo) { run.text --timeout=30s @(reference) select --base $BASE }?
  var samples: Map[List[Int]] = {Python: [], XSH: []}
  for round in range(21) {
    for label in ["Python", "XSH"] {
      let command = if label == "Python" { reference } else { candidate }
      let started = time.monotonic()?
      let actual = cd (repo) { run.text --timeout=30s @(command) select --base $BASE }?
      let elapsed = time.monotonic()? - started
      assert actual == warm, "select output changed during measurement"
      if round > 0 { samples = samples.set(label, samples[label].push(elapsed)) }
    }
  }
  for label in ["Python", "XSH"] {
    let ordered = samples[label] |> sort()
    print f"{label} select --base {BASE}: median {(ordered[9] + ordered[10]) / 2} ns (20 runs)"
  }
  Ok()
}

proc corpus(scratch: Path, repo: Path, source: Path, launcher: List[Str]) -> Result[List[Observation], Error] {
  let outputs = fp"{scratch}/outputs"
  outputs.mkdir()?
  let cache = fp"{scratch}/cache"
  let broken = fp"{scratch}/invalid"
  broken.mkdir()?
  fp"{broken}/invalid.md".write("# Invalid standard\n")?
  let hook = json.encode({hook_event_name: "PostToolUse", session_id: "corpus", tool_input: {file_path: "tools/standards/standards.py"}})?
  let unset_session = json.encode({hook_event_name: "PostToolUse", tool_input: {file_path: "tools/standards/standards.py"}})?
  let absent_manifest = fp"{outputs}/manifest.json"
  let negative = fp"{scratch}/negative"
  let example = fp"{scratch}/example"
  let standards = "dotfiles/base/.agents/standards"
  let listing = fp"{scratch}/listing"
  run cp -R ${repo}/$standards $listing
  let github_actions = fp"{source}/{standards}/github-actions.md".read_text()?
  fp"{listing}/github-actions.md".write(github_actions)?
  negative.mkdir()?
  example.mkdir()?
  let header = "+++\nname='t'\nsummary='Test'\n[[trigger]]\npaths=['*.x']\n[examples]\nmatch=['a.y']\nskip=['b.x']\n+++\n## Code\n"
  fp"{negative}/t.md".write(header.replace("*.x", with: "!*.x"))?
  fp"{example}/t.md".write(header)?
  let event = json.encode({hook_event_name: "PostToolUse", session_id: "corpus", agent_id: "worker",
                           tool_input: {command: "*** Update File: tools/standards/standards.py\n*** Add File: sync\n"}})?
  let cases = [
    Case(name: "check-negative", argv: ["--dir", negative.display(), "check"], stdin: "", outputs: []),
    Case(name: "check-example", argv: ["--dir", example.display(), "check"], stdin: "", outputs: []),
    Case(name: "select-exclusive", argv: ["select", "--tree", "--base", "HEAD"], stdin: "", outputs: []),
    Case(name: "gate-no-base", argv: ["gate"], stdin: "", outputs: []),
    Case(name: "gate-invalid", argv: ["gate", "--base", "missing-ref"], stdin: "", outputs: []),
    Case(name: "bare", argv: [], stdin: "", outputs: []),
    Case(name: "list-text", argv: ["--dir", listing.display(), "list"], stdin: "", outputs: []),
    Case(name: "list-json", argv: ["--dir", listing.display(), "list", "--json"], stdin: "", outputs: []),
    Case(name: "check-all-examples", argv: ["check"], stdin: "", outputs: []),
    Case(name: "check-invalid-frontmatter", argv: ["--dir", broken.display(), "check"], stdin: "", outputs: []),
    Case(name: "select-clean", argv: ["select"], stdin: "", outputs: []),
    Case(name: "select-clean-json", argv: ["select", "--json"], stdin: "", outputs: []),
    Case(name: "select-tree", argv: ["select", "--tree"], stdin: "", outputs: []),
    Case(name: "select-file-json", argv: ["select", "--json", "tools/standards/standards.py", "README.md"], stdin: "", outputs: []),
    Case(name: "select-conflicting-arguments", argv: ["select", "--tree", "README.md"], stdin: "", outputs: []),
    Case(name: "select-invalid-base", argv: ["select", "--base", "missing-standards-ref"], stdin: "", outputs: []),
    Case(name: "explain-real", argv: ["explain", "tools/standards/standards.py", "README.md"], stdin: "", outputs: []),
    Case(name: "explain-missing", argv: ["explain", "missing.fixture"], stdin: "", outputs: []),
    Case(name: "hook-malformed", argv: ["hook"], stdin: "{", outputs: [cache]),
    Case(name: "hook-no-session", argv: ["hook"], stdin: unset_session, outputs: [cache]),
    Case(name: "hook-first", argv: ["hook"], stdin: hook, outputs: [cache]),
    Case(name: "hook-repeat", argv: ["hook"], stdin: hook, outputs: [cache]),
    Case(name: "hook-patch", argv: ["hook"], stdin: event, outputs: [cache]),
    Case(name: "manifest-current", argv: ["manifest", "--check"], stdin: "", outputs: []),
    Case(name: "manifest-absent", argv: ["manifest", "--check", "--out", absent_manifest.display()], stdin: "", outputs: [outputs]),
    Case(name: "manifest-write", argv: ["manifest", "--out", absent_manifest.display()], stdin: "", outputs: [outputs]),
    Case(name: "manifest-written", argv: ["manifest", "--check", "--out", absent_manifest.display()], stdin: "", outputs: [outputs]),
    Case(name: "gate-clean", argv: ["gate", "--base", BASE, "--json"], stdin: "", outputs: []),
  ]
  var observations: List[Observation] = []
  for command in ["select", "explain", "gate", "list", "check", "manifest", "hook"] {
    let case = Case(name: f"help-{command}", argv: [command, "--help"], stdin: "", outputs: [])
    observations = observations + [observe(scratch, repo, launcher, case)?]
  }
  for case in cases {
    observations = observations + [observe(scratch, repo, launcher, case)?]
  }
  let revisions = cd (repo) { run.text git rev-list --first-parent --skip=1 --max-count=20 $BASE }?
  for revision in revisions.trim().split("\n") {
    let case = Case(name: f"select-base-{revision}", argv: ["select", "--base", revision], stdin: "", outputs: [])
    observations = observations + [observe(scratch, repo, launcher, case)?]
  }
  cd (repo) {
    run git update-ref HEAD $GATE_HEAD
    run git read-tree --reset -u $GATE_HEAD
  }?
  let brief = fp"{repo}/.work/wt/standards-gate-50cd9f82629a/.work/tmp/standards-gate"
  let review = Case(name: "gate-review", argv: ["gate", "--base", "HEAD^", "--json"], stdin: "", outputs: [brief])
  let bin = fp"{scratch}/bin"
  bin.mkdir()?
  let shim = fp"{bin}/git"
  shim.write(fp"{process.script_path()?.parent()}/interrupt-git.sh".read_text()?)?
  shim.chmod(493)?
  let search = env.get("PATH")?
  for signal in ["INT", "TERM"] {
    let interrupted = Case(name: f"gate-{signal}", argv: review.argv, stdin: "", outputs: review.outputs)
    let result = env ({PATH: f"{bin}:{search}", GATE_PATH: search, GATE_SIGNAL: signal}) {
      observe(scratch, repo, launcher, interrupted)?
    }?
    assert !brief.parent().parent().parent().exists()?, "interrupted gate left its worktree"
    observations = observations.push(result)
  }
  let existing = Case(name: "gate-existing", argv: review.argv, stdin: "", outputs: [])
  observations = observations.push(observe(scratch, repo, launcher, review)?)
  Ok(observations.push(observe(scratch, repo, launcher, existing)?))
}

proc main() -> Result[Unit, Error] {
  assert args in [["record"], ["check"], ["measure"]], "usage: reference-corpus.sh record|check|measure"
  let top = run.text git rev-parse --show-toplevel
  let source = Path(top.trim())
  if args == ["check"] {
    let shallow = cd (source) { run.text git rev-parse --is-shallow-repository }?
    if shallow.trim() == "true" {
      print "standards reference corpus: SKIP, the corpus replays recorded history and this clone is shallow"
      return Ok()
    }
  }
  let scratch_root = fs.tempdir_in(Path(env.get("TMPDIR")?))?
  defer { let _ = scratch_root.close() }
  let scratch = scratch_root.host_path()?
  let repo = fp"{scratch}/usr"
  let home = fp"{scratch}/home"
  let reference = ["python3", fp"{repo}/{LAUNCHER}".display()]
  let entry = fp"{scratch}/candidate/{LAUNCHER}"
  let candidate = [entry.display()]
  home.mkdir()?
  env ({
    HOME: home.display(),
    XDG_CACHE_HOME: fp"{scratch}/cache".display(),
    PYTHONDONTWRITEBYTECODE: "1",
    GIT_CONFIG_GLOBAL: "/dev/null",
    GIT_CONFIG_SYSTEM: "/dev/null",
    COLUMNS: "1024",
    LC_ALL: "C",
    PYTHON_COLORS: "0",
  }) {
    run git clone --quiet --shared --no-checkout -- $source $repo
    cd (repo) {
      run git config core.abbrev 8
      run git update-ref HEAD $BASE
      run git read-tree --reset -u $BASE
    }
    if args != ["record"] {
      entry.parent().mkdir(parents: true)?
      entry.write(fp"{source}/{LAUNCHER}".read_text()?)?
      entry.chmod(493)?
      run ln -s ${repo}/tools ${scratch}/candidate/tools
      run ln -s ${source}/bootstrap ${scratch}/candidate/bootstrap
      let exclude = fp"{repo}/.git/info/exclude"
      for name in ["standards.xsh", "help.xsh", "manifest.xsh", "xsht-config.ini"] {
        let relative = f"tools/standards/{name}"
        exclude.write(exclude.read_text()? + f"\n/{relative}\n")?
        fp"{repo}/{relative}".write(fp"{source}/{relative}".read_text()?)?
      }
    }
    if args == ["measure"] {
      measure(repo, reference, candidate)?
    } else {
      let observations = corpus(scratch, repo, source, if args == ["record"] { reference } else { candidate })?
      let fixture = fp"{source}/tools/standards/reference-corpus.jsonl"
      let lines = [json.encode(observation)? for observation in observations]
      assert observations.len() == 59, "expected 39 CLI cases and 20 history ranges"
      if args == ["record"] {
        fixture.write(lines.join(separator: "\n") + "\n")?
      } else {
        let expected = fixture.read_lines()?
        assert expected.len() == lines.len(), "reference corpus length changed"
        for index in range(lines.len()) {
          assert lines[index] == expected[index], f"reference mismatch: {observations[index].name}"
        }
      }
      print f"standards reference corpus: {observations.len()} cases (20 real history ranges)"
    }
  }?
  Ok()
}

main()?
