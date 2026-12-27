use src.rules as rules

type SyntaxFinding = {filepath: Str, id: rules.Rule, severity: rules.Severity}
enum Compared { Syntax(SyntaxFinding), Full(rules.Finding) }
type Snapshot = {filepath: Str, finding: Compared}

enum Mode: Str { Default = "default", Parity = "parity" }
enum DivergenceKind: Str {
  AnchorSpan = "anchor-span",
  DuplicateAnchor = "duplicate-anchor",
  RecursiveAlias = "recursive-alias",
  TagSpan = "tag-span",
  YamlDirective = "yaml-directive",
}
enum CliCase: Str {
  Discovery = "tracked and untracked discovery",
  Subdirectory = "discovery from a subdirectory",
  ProfileSelection = "profile filtering",
  TextOutput = "text output and finding exit status",
  Help = "help and maintainer footer",
  UnknownRule = "unknown rule exit status",
  UnknownProfile = "unknown profile exit status",
  UnknownFormat = "unknown format exit status",
  MissingFile = "missing file exit status",
  NotUtf8 = "a file that is not UTF-8 is named",
  Symlink = "symlink exit status",
  CoveredUse = "lock covers a workflow reference",
  UncoveredUse = "lock coverage is specific to a reference",
  OtherWorkflow = "lock coverage is specific to a workflow",
  ReusableWorkflow = "reusable workflow calls require inline pins",
  SameRepositoryUse = "$/ same-repository actions need no pin",
  InvalidSameRepositoryUse = "$/ paths reject empty, . and .. segments",
  MalformedLock = "malformed lock exit status",
}

enum InjectionCase: Str {
  WorkflowRunBranch = "workflow_run head_branch in run",
  WorkflowRunMessage = "workflow_run head_commit message in run",
  GithubScript = "interpolation in github-script script",
  SafeControls = "workflow_run ids and github-script env reads stay clean",
}

type MatrixFinding = {id: rules.Rule, line: Int}

error CheckError =
  Usage |
  DuplicateSource(file: Str) |
  InvalidDivergence(row: Str) |
  UnknownDivergenceKind(value: Str) |
  DuplicateDivergence(file: Str) |
  UnknownDivergence(file: Str) |
  ExcessDivergences(count: Int, total: Int) |
  StaleDivergence(file: Str) |
  UnknownFindingFile(file: Str) |
  LinterExited(code: Int, stderr: Str) |
  InconsistentStatus |
  UnexpectedFixable(file: Str) |
  InvalidSyntaxFinding(file: Str) |
  FindingMismatch(comparison: Str, file: Str, expected: List[Snapshot], actual: List[Snapshot]) |
  FindingOrder(comparison: Str) |
  DefaultFailed(code: Int, stdout: Str, stderr: Str) |
  NegativeControl(actual: List[rules.Finding]) |
  CliContract(case: CliCase) |
  Injection(case: InjectionCase, observed: List[Str]) |
  MatrixContract(observed: List[MatrixFinding])

type Source = {filepath: Str, source: Str}
type InjectionSample = {case: InjectionCase, name: Str, source: Str, expected: Int}
type Divergence = {filepath: Str, kind: DivergenceKind}

proc snapshots(file: Path) -> Result[List[Snapshot], Error] {
  var entries: List[Snapshot] = []
  for row in file.read_lines()? {
    let decoded = json.decode(row)?
    let entry = decoded.require(SyntaxFinding)?
    let finding = if entry.id == .YamlSyntax { Syntax(entry) } else { Full(decoded.require(rules.Finding)?) }
    entries = entries.push(Snapshot(filepath: entry.filepath, finding: finding))
  }
  Ok(entries)
}

proc cases(folder: FsRoot, fixtures: Path) -> Result[List[Str], Error] {
  var files: List[Str] = []
  for row in fp"{fixtures}/sources.jsonl".read_lines()? {
    let entry = json.decode(row)?.require(Source)?
    if entry.filepath in files { return Err(CheckError.DuplicateSource(entry.filepath)) }
    let name = Path(entry.filepath).require(RelPath)?
    folder.mkdir(Path(entry.filepath).parent().require(RelPath)?, parents: true)?
    folder.write(name, entry.source)?
    files = files.push(entry.filepath)
  }
  Ok(files)
}

proc divergences(fixtures: Path, files: List[Str]) -> Result[List[Divergence], Error] {
  var found: List[Divergence] = []
  for row in fp"{fixtures}/divergences".read_lines()? {
    let fields = row.split(" ", maxsplit: 2)
    if fields.len() != 3 or fields[2] == "" {
      return Err(CheckError.InvalidDivergence(row))
    }
    let file = fields[0]
    if !(file in files) { return Err(CheckError.UnknownDivergence(file)) }
    if file in [entry.filepath for entry in found] { return Err(CheckError.DuplicateDivergence(file)) }
    let kind = fields[1].require(DivergenceKind) ?? { |error|
      return Err(CheckError.UnknownDivergenceKind(fields[1]))
    }
    found = found.push(Divergence(filepath: file, kind: kind))
  }
  if found.len() * 10 > files.len() { return Err(CheckError.ExcessDivergences(count: found.len(), total: files.len())) }
  Ok(found)
}

pure compare(name: Str, actual: List[Snapshot], expected: List[Snapshot]) -> Result[Unit, Error] {
  if actual == expected { return Ok() }
  let inputs = [row.filepath for row in actual] + [row.filepath for row in expected]
  for file in inputs |> unique-by . {
    let observed = [row for row in actual if row.filepath == file]
    let wanted = [row for row in expected if row.filepath == file]
    if observed != wanted {
      return Err(CheckError.FindingMismatch(comparison: name, file: file, expected: wanted, actual: observed))
    }
  }
  Err(CheckError.FindingOrder(name))
}

pure normalize(rows: List[rules.Finding]) -> Result[List[Snapshot], CheckError] {
  var found: List[Snapshot] = []
  for row in rows {
    let finding = if row.id == .YamlSyntax {
      if row.line < 1 or row.column < 1 or [other for other in rows if other.filepath == row.filepath].len() != 1 {
        return Err(CheckError.InvalidSyntaxFinding(row.filepath))
      }
      Syntax(SyntaxFinding(filepath: row.filepath, id: row.id, severity: row.severity))
    } else {
      Full(row)
    }
    found = found.push(Snapshot(filepath: row.filepath, finding: finding))
  }
  Ok(found)
}

proc findings(root: Path, cwd: Path, files: List[Str], profile: rules.Profile) -> Result[List[rules.Finding], Error] {
  let launcher = fp"{root}/dotfiles/base/.local/bin/workflow-lint"
  let argv = [f"--profile={profile}", "--format=json", "--"] + files
  let result = cd (cwd) { run.capture --text $launcher @(argv) }?
  let code = result.status.exit_code()?
  if !(code in [0, 1]) { return Err(CheckError.LinterExited(code, stderr: result.stderr)) }
  let output = json.decode(result.stdout)?.require(List[rules.Finding])?
  if code == 0 != output.is_empty() { return Err(CheckError.InconsistentStatus()) }
  for row in output {
    if row.fixable { return Err(CheckError.UnexpectedFixable(row.filepath)) }
  }
  Ok(output)
}

proc verify_usr(root: Path) -> Result[Unit, Error] {
  let launcher = fp"{root}/dotfiles/base/.local/bin/workflow-lint"
  let result = cd (root) { run.capture --text $launcher --profile=default }?
  if !result.status.ok {
    return Err(CheckError.DefaultFailed(result.status.exit_code()?, stdout: result.stdout, stderr: result.stderr))
  }
  print "workflow-lint default: 0 findings"
  Ok()
}

proc negative_control(root: Path, cwd: Path) -> Result[Unit, Error] {
  let fixture = "tools/workflow-lint/fixtures/corpus/zizmor/template-injection.yml"
  let result = findings(root, cwd, [fixture], .Strict)?
  let injection = [row for row in result if row.id == .TemplateInjection]
  if injection.len() != 1 or injection[0].line != 8 or injection[0].column != 14 {
    return Err(CheckError.NegativeControl(injection))
  }
  print "negative control: template-injection 8:14"
  Ok()
}

proc cli_contract(root: Path, folder: FsRoot) -> Result[Unit, Error] {
  let cwd = fp"{folder.host_path()?}/discovery"
  let launcher = fp"{root}/dotfiles/base/.local/bin/workflow-lint"
  fp"{cwd}/.github/workflows/nested".mkdir(parents: true)?
  fp"{cwd}/local".mkdir()?
  let workflow = "on: typo\npermissions: {}\njobs: {}\n"
  fp"{cwd}/.github/workflows/tracked.yml".write(workflow)?
  fp"{cwd}/.github/workflows/ignored.yml".write(workflow)?
  fp"{cwd}/.github/workflows/.yml".write(workflow)?
  fp"{cwd}/.github/workflows/nested/workflow.yml".write(workflow)?
  fp"{cwd}/.gitignore".write("/.github/workflows/ignored.yml\n")?
  fp"{cwd}/local/action.yaml".write("bogus: x\nruns: {using: composite, steps: []}\n")?
  cd (cwd) {
    run git -c init.defaultBranch=main init --quiet
    run git add -- .github/workflows/tracked.yml
  }?
  let discovered = findings(root, cwd, [], .Default)?
  let expected_rules: List[rules.Rule] = [.InvalidEvent, .UnknownKey]
  if [row.filepath for row in discovered] != [".github/workflows/tracked.yml", "local/action.yaml"] or
    [row.id for row in discovered] != expected_rules {
    return Err(CheckError.CliContract(.Discovery))
  }
  let below = findings(root, fp"{cwd}/local", [], .Default)?
  if [row.filepath for row in below] != ["../.github/workflows/tracked.yml", "../local/action.yaml"] or
    [row.id for row in below] != expected_rules {
    return Err(CheckError.CliContract(.Subdirectory))
  }
  let selected = cd (cwd) { run.capture --text $launcher --profile correctness --select=invalid-event -- .github/workflows/tracked.yml }?
  if selected.status.exit_code()? != 0 or selected.stdout != "" or selected.stderr != "" {
    return Err(CheckError.CliContract(.ProfileSelection))
  }
  let shown = cd (cwd) { run.capture --text $launcher --profile=default --select invalid-event -- .github/workflows/tracked.yml }?
  if shown.status.exit_code()? != 1 or shown.stderr != "" or
    shown.stdout != ".github/workflows/tracked.yml:1:5: invalid-event [error] unknown trigger event 'typo'\n" {
    return Err(CheckError.CliContract(.TextOutput))
  }
  let help = run.capture --text $launcher -h
  if !help.status.ok or help.stderr != "" or !("Maintained by Joshua Li: https://github.com/joshuarli/usr" in help.stdout) {
    return Err(CheckError.CliContract(.Help))
  }
  let unknown = run.capture --text $launcher --select=unapproved-pin
  if unknown.status.exit_code()? != 2 or unknown.stdout != "" or !("unknown rule ID(s)" in unknown.stderr) {
    return Err(CheckError.CliContract(.UnknownRule))
  }
  let profile = run.capture --text $launcher --profile=other
  if profile.status.exit_code()? != 2 or profile.stdout != "" or !("unknown profile" in profile.stderr) {
    return Err(CheckError.CliContract(.UnknownProfile))
  }
  let format = run.capture --text $launcher --format=other
  if format.status.exit_code()? != 2 or format.stdout != "" or !("unknown output format" in format.stderr) {
    return Err(CheckError.CliContract(.UnknownFormat))
  }
  let missing = cd (cwd) { run.capture --text $launcher -- .github/workflows/tracked.yml missing.yml }?
  if missing.status.exit_code()? != 2 or missing.stdout != "" or !("cannot read file" in missing.stderr) {
    return Err(CheckError.CliContract(.MissingFile))
  }
  fp"{cwd}/latin.yml".write(b"name: caf\xe9\n")?
  let latin = cd (cwd) { run.capture --text $launcher -- latin.yml }?
  if latin.status.exit_code()? != 2 or latin.stdout != "" or !latin.stderr.starts_with("workflow-lint: latin.yml: ") {
    return Err(CheckError.CliContract(.NotUtf8))
  }
  fp"{cwd}/linked.yml".symlink(to: p".github/workflows/tracked.yml")?
  let linked = cd (cwd) { run.capture --text $launcher -- linked.yml }?
  if linked.status.exit_code()? != 2 or linked.stdout != "" or !("refusing to read a symlink" in linked.stderr) {
    return Err(CheckError.CliContract(.Symlink))
  }
  print "workflow-lint CLI: discovery, profiles, select, help, text, and exits 0/1/2"
  Ok()
}

proc lock_contract(root: Path, folder: FsRoot) -> Result[Unit, Error] {
  let cwd = fp"{folder.host_path()?}/lock-contract"
  let launcher = fp"{root}/dotfiles/base/.local/bin/workflow-lint"
  let covered = ".github/workflows/covered.yml"
  let other = ".github/workflows/other.yml"
  let lock = fp"{cwd}/.github/workflows/actions.lock"
  fp"{cwd}/.github/workflows".mkdir(parents: true)?
  cd (cwd) { run git init --quiet }?
  let workflow = "on: push\npermissions: {}\njobs:\n  test:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: example/action@v1\n"
  fp"{cwd}/{covered}".write(workflow)?
  fp"{cwd}/{other}".write(workflow)?
  let same_repository = "on: push\npermissions: {}\njobs:\n  test:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: $/.github/actions/build\n"
  let local_action = ".github/workflows/local.yml"
  fp"{cwd}/{local_action}".write(same_repository)?
  if !(findings(root, cwd, [local_action], .Default)?).is_empty() {
    return Err(CheckError.CliContract(.SameRepositoryUse))
  }
  let document = """
version: 'v0.0.3'
workflows:
  .github/workflows/covered.yml:
    - example/action@v1
dependencies:
  example/action@v1:
    ref: v1
    commit: sha1-0123456789abcdef0123456789abcdef01234567
    owner_id: 1
    repo_id: 2
"""
  lock.write(document)?
  if !(findings(root, cwd, [local_action], .Default)?).is_empty() {
    return Err(CheckError.CliContract(.SameRepositoryUse))
  }
  for reference in ["$/../outside", "$/.github//build", "$/./build"] {
    fp"{cwd}/{local_action}".write(same_repository.replace("$/.github/actions/build", with: reference))?
    let rejected = findings(root, cwd, [local_action], .Default)?
    if [row.id for row in rejected] != [rules.InvalidUses] or [row.line for row in rejected] != [7] {
      return Err(CheckError.CliContract(.InvalidSameRepositoryUse))
    }
  }
  let subdirectory = fp"{cwd}/.github/workflows"
  if !(findings(root, cwd, [covered], .Default)?).is_empty() or
    !(findings(root, subdirectory, ["covered.yml", f"{cwd}/{covered}"], .Default)?).is_empty() {
    return Err(CheckError.CliContract(.CoveredUse))
  }
  fp"{cwd}/{covered}".write(workflow + "      - uses: example/action@v2\n")?
  let uncovered = findings(root, cwd, [covered], .Default)?
  if [row.id for row in uncovered] != [rules.UnpinnedUses] or [row.line for row in uncovered] != [8] {
    return Err(CheckError.CliContract(.UncoveredUse))
  }
  let elsewhere = findings(root, cwd, [other], .Default)?
  if [row.id for row in elsewhere] != [rules.UnpinnedUses] or [row.line for row in elsewhere] != [7] {
    return Err(CheckError.CliContract(.OtherWorkflow))
  }
  fp"{cwd}/{covered}".write(workflow + "  reusable:\n    uses: example/action/.github/workflows/build.yml@v1\n")?
  let reusable = findings(root, cwd, [covered], .Default)?
  if [row.id for row in reusable] != [rules.UnpinnedUses] or [row.line for row in reusable] != [9] {
    return Err(CheckError.CliContract(.ReusableWorkflow))
  }
  for malformed in ["workflows: [", document.replace("    - example/action@v1", with: "    wrong"),
    document.replace("    - example/action@v1", with: "    - example/action@missing"),
    document.replace("v0.0.3", with: "v0.0.9"), document.replace("workflows:", with: "workflow:")] {
    lock.write(malformed)?
    let result = cd (cwd) { run.capture --text $launcher --format=json -- $covered }?
    if result.status.exit_code()? != 2 or result.stdout != "" {
      return Err(CheckError.CliContract(.MalformedLock))
    }
  }
  print "workflow-lint actions.lock: covered 0, uncovered 1, other workflow 1, reusable workflow 1, $/ action 0, invalid $/ path 1, malformed 2"
  Ok()
}

proc injection_contract(root: Path, folder: FsRoot) -> Result[Unit, Error] {
  let cwd = fp"{folder.host_path()?}/injection-contract"
  let workflows = ".github/workflows"
  fp"{cwd}/{workflows}".mkdir(parents: true)?
  cd (cwd) { run git init --quiet }?
  let run_head = "on:\n  workflow_run:\n    workflows: [ci]\n    types: [completed]\npermissions: {}\njobs:\n  report:\n    runs-on: ubuntu-latest\n    steps:\n      - run: |\n          echo "
  let script_head = "on:\n  issues:\n    types: [opened]\npermissions: {}\njobs:\n  report:\n    runs-on: ubuntu-latest\n    steps:\n      - uses: actions/github-script@0123456789abcdef0123456789abcdef01234567\n        with:\n          script: |\n            "
  let samples = [
    InjectionSample(case: .WorkflowRunBranch, name: "run-head-branch", expected: 1,
      source: run_head + r"""${{ github.event.workflow_run.head_branch }}""" + "\n"),
    InjectionSample(case: .WorkflowRunMessage, name: "run-head-message", expected: 1,
      source: run_head + r"""${{ github.event.workflow_run.head_commit.message }}""" + "\n"),
    InjectionSample(case: .GithubScript, name: "github-script", expected: 1,
      source: script_head + r"""console.log(`${{ github.event.issue.title }}`)""" + "\n"),
    InjectionSample(case: .SafeControls, name: "safe-workflow-run-id", expected: 0,
      source: run_head + r"""${{ github.event.workflow_run.id }}""" + "\n"),
    InjectionSample(case: .SafeControls, name: "safe-github-script-env", expected: 0,
      source: script_head + r"""console.log(process.env.TITLE)""" + "\n"),
  ]
  for sample in samples {
    let target = f"{workflows}/{sample.name}.yml"
    fp"{cwd}/{target}".write(sample.source)?
    let found = [f"{row.line}:{row.column}" for row in findings(root, cwd, [target], .Default)? if row.id == .TemplateInjection]
    if found.len() != sample.expected { return Err(CheckError.Injection(sample.case, found)) }
  }
  print "workflow-lint template-injection: workflow_run head fields 2, github-script 1, safe controls 0"
  Ok()
}

proc matrix_contract(root: Path, folder: FsRoot) -> Result[Unit, Error] {
  let cwd = fp"{folder.host_path()?}/matrix-contract"
  cwd.mkdir()?
  let source = r"""on: push
jobs:
  hosts:
    runs-on: ubuntu-latest
    steps: [{run: echo hosts}]
  dynamic:
    needs: hosts
    strategy:
      matrix:
        os: [linux]
        include: ${{ fromJSON(needs.hosts.outputs.include) }}
    runs-on: ${{ matrix.unknown }}
    steps:
      - run: echo ${{ fromJSON() }}
  static:
    strategy:
      matrix:
        os: [linux]
        include: [{arch: arm}]
    runs-on: ${{ matrix.typo }}
    steps: [{run: 'echo ${{ matrix.arch }}'}]
  bad-list:
    strategy:
      matrix:
        include: wrong
        exclude: [wrong]
    runs-on: ubuntu-latest
    steps: [{run: echo bad}]
  bad-expression:
    strategy:
      matrix:
        include: ${{ fromJSON( }}
    runs-on: ubuntu-latest
    steps: [{run: echo bad}]
"""
  fp"{cwd}/workflow.yml".write(source)?
  let found = findings(root, cwd, ["workflow.yml"], .Default)?
  let observed = [MatrixFinding(id: row.id, line: row.line) for row in found]
  let expected = [MatrixFinding(id: .InvalidExpression, line: 14), MatrixFinding(id: .UndefinedProperty, line: 20),
    MatrixFinding(id: .InvalidMatrix, line: 25), MatrixFinding(id: .InvalidMatrix, line: 26),
    MatrixFinding(id: .ExpressionSyntax, line: 32)]
  if observed != expected { return Err(CheckError.MatrixContract(observed)) }
  print "workflow-lint matrix: dynamic include, static keys, invalid lists and expressions"
  Ok()
}

proc parity(root: Path) -> Result[Unit, Error] {
  let fixtures = fp"{root}/tools/workflow-lint"
  let folder = fs.tempdir()?
  defer { folder.close()? }
  let cwd = folder.host_path()?
  cd (cwd) { run git init --quiet }?
  let files = cases(folder, fixtures)?
  let exceptions = divergences(fixtures, files)?
  let paths = [item.filepath for item in exceptions]
  let baseline = snapshots(fp"{fixtures}/pinact-findings.jsonl")?
  let composer = snapshots(fp"{fixtures}/composer-findings.jsonl")?
  let actual = normalize(findings(root, cwd, files, .Strict)?)?
  for row in baseline {
    if !(row.filepath in files) { return Err(CheckError.UnknownFindingFile(row.filepath)) }
  }
  for row in composer {
    if !(row.filepath in paths) { return Err(CheckError.UnknownFindingFile(row.filepath)) }
  }
  for file in paths {
    let expected = [row for row in baseline if row.filepath == file]
    let observed = [row for row in composer if row.filepath == file]
    if expected == observed {
      return Err(CheckError.StaleDivergence(file))
    }
  }
  compare("corpus", [row for row in actual if !(row.filepath in paths)], [row for row in baseline if !(row.filepath in paths)])?
  compare("composer divergences", [row for row in actual if row.filepath in paths], composer)?
  negative_control(root, cwd)?
  cli_contract(root, folder)?
  lock_contract(root, folder)?
  injection_contract(root, folder)?
  matrix_contract(root, folder)?
  let kinds = [entry.kind for entry in exceptions] |> sort-by { f"{.}" } |> unique-by .
  let counts = [f"{kind}={[entry for entry in exceptions if entry.kind == kind].len()}" for kind in kinds].join(separator: ", ")
  print f"workflow-lint strict corpus parity: {files.len()} files, {baseline.len()} frozen findings, {actual.len()} workflow-lint findings, {paths.len()} divergences ({counts})"
  Ok()
}

proc check() -> Result[Unit, Error] {
  if args.len() != 2 { return Err(CheckError.Usage()) }
  let root = Path(args[0])
  let mode = args[1].require(Mode) ?? { |_| return Err(CheckError.Usage()) }
  match mode {
    Default => verify_usr(root)
    Parity => parity(root)
  }
}

pure dump(rows: List[Snapshot]) -> Result[Str, Error] {
  var lines: List[Str] = []
  for row in rows {
    let encoded = match row.finding {
      Syntax(item) => json.encode(item)?
      Full(item) => json.encode(item)?
    }
    lines = lines.push(encoded)
  }
  Ok(lines.join(separator: "\n"))
}

pure describe_finding(row: rules.Finding) -> Str {
  f"{row.filepath}:{row.line}:{row.column}: {row.id} [{row.severity}] {row.message}"
}

pure describe_error(problem: Error) -> Str {
  match problem {
    CheckError.Usage => "usage: check.sh parity|default"
    CheckError.DuplicateSource {file} => f"duplicate corpus input: {file}"
    CheckError.InvalidDivergence {row} => f"invalid divergence entry: {row}"
    CheckError.UnknownDivergenceKind {value} => f"unknown divergence kind: {value}"
    CheckError.DuplicateDivergence {file} => f"duplicate divergence path: {file}"
    CheckError.UnknownDivergence {file} => f"unknown divergence path: {file}"
    CheckError.ExcessDivergences {count, total} => f"{count} composer divergences exceed 10% of the {total}-file corpus"
    CheckError.StaleDivergence {file} => f"stale divergence entry: {file}"
    CheckError.UnknownFindingFile {file} => f"finding for an unknown fixture or composer divergence: {file}"
    CheckError.LinterExited {code, stderr} => f"workflow-lint exited {code}: {stderr}"
    CheckError.InconsistentStatus => "workflow-lint exit status does not match its findings"
    CheckError.UnexpectedFixable {file} => f"{file}: workflow-lint reported a fixable finding"
    CheckError.InvalidSyntaxFinding {file} => f"{file}: expected a single positioned yaml-syntax finding"
    CheckError.FindingMismatch {comparison, file, expected, actual} => {
      let wanted = dump(expected) ?? { .message }
      let observed = dump(actual) ?? { .message }
      f"{comparison} mismatch in {file}\nexpected {wanted}\nobserved {observed}"
    }
    CheckError.FindingOrder {comparison} => f"{comparison} finding order differs"
    CheckError.DefaultFailed {code, stdout, stderr} => f"workflow-lint --profile=default exited {code}: {stdout}{stderr}"
    CheckError.NegativeControl {actual} => {
      let found = [describe_finding(row) for row in actual].join(separator: "\n")
      f"negative control: expected template-injection at 8:14; observed {found}"
    }
    CheckError.CliContract {case} => f"workflow-lint CLI test failed: {case}"
    CheckError.Injection {case, observed} => {
      let seen = observed.join(separator: ", ")
      f"template-injection: {case}: observed [{seen}]"
    }
    CheckError.MatrixContract {observed} => f"matrix contract: observed {(json.encode(observed) ?? "encoding failed")}"
    else => problem.message
  }
}

match check() {
  Ok(_) => exit 0
  Err(problem) => {
    eprint f"workflow-lint checks: {describe_error(problem)}"
    exit 1
  }
}
