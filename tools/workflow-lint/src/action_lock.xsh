##! Read coverage from the v0.0.3 GitHub Actions dependency lockfile.

enum Version: Str { V003 = "v0.0.3" }
enum LockField: Str { VersionKey = "version", Workflows = "workflows", Dependencies = "dependencies" }
enum DependencyField: Str {
  Ref = "ref",
  Commit = "commit",
  OwnerId = "owner_id",
  RepoId = "repo_id",
  Hostname = "hostname",
  Uses = "uses",
}
type Dependency = {ref: Str, commit: Str, owner_id: Int, repo_id: Int}
## Canonical dependency pins for one repository-relative workflow path.
export type Workflow = {path: Path, pins: List[Str]}

## Failures that prevent the CLI from using the lock.
export error LockError =
  InvalidLock(file: Path, cause: Error) |
  InvalidWorkflow(name: Str, cause: Error) |
  MissingDependency(workflow: Path, pin: Str) |
  InvalidDependency(pin: Str)

pure decode(source: Str) -> Result[List[Workflow], Error] {
  let fields = yaml.decode(source)?.require(Map[Any])?
  for entry in fields { let _ = entry.key.require(LockField)? }
  let _ = fields.get("version")?.require(Version)?
  let dependencies = if "dependencies" in fields { fields.get("dependencies")?.require(Map[Any])? } else { {} }
  for entry in dependencies {
    let pin = entry.key
    let attributes = entry.value.require(Map[Any])?
    for field in attributes { let _ = field.key.require(DependencyField)? }
    let dependency = entry.value.require(Dependency)?
    if !rx"\A[^/@:]+/[^/@:]+@[^:@]+\z".matches(pin) or dependency.ref.is_empty() or
      dependency.owner_id < 1 or dependency.repo_id < 1 {
      return Err(LockError.InvalidDependency(pin))
    }
    if "hostname" in attributes {
      let host = attributes.get("hostname")?.require(Str)?
      if !rx"\A(github\.com|[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.ghe\.com)\z".matches(host) {
        return Err(LockError.InvalidDependency(pin))
      }
    }
    if "uses" in attributes {
      let children = attributes.get("uses")?.require(List[Str])?
      for child in children {
        if !(child in dependencies) { return Err(LockError.InvalidDependency(pin)) }
      }
    }
  }
  let workflows = if "workflows" in fields { fields.get("workflows")?.require(Map[List[Str]])? } else { {} }
  var covered: List[Workflow] = []
  for entry in workflows {
    let location = Path(entry.key)
    let _ = location.require(RelPath) ?? { |cause| return Err(LockError.InvalidWorkflow(entry.key, cause: cause)) }
    for pin in entry.value {
      if !(pin in dependencies) { return Err(LockError.MissingDependency(workflow: location, pin: pin)) }
    }
    covered = covered.push(Workflow(path: location, pins: entry.value))
  }
  Ok(covered)
}

proc read_regular(root: Path, relative: RelPath) -> Result[List[Workflow], Error] {
  let records = with directory = fs.open_root(root)? {
    match directory.read_regular(relative, max_bytes: 16 * 1024 * 1024) {
      Ok(input) => decode(input.data.utf8()?)?
      Err(is NotFound) => []
      Err(problem) => return Err(problem)
    }
  }?
  Ok(records)
}

## Read a regular lockfile below root. A missing file provides no coverage.
export proc read(root: Path) -> Result[List[Workflow], Error] {
  let relative = p".github/workflows/actions.lock".require(RelPath)?
  match read_regular(root, relative) {
    Ok(records) => Ok(records)
    Err(cause) => Err(LockError.InvalidLock(fp"{root}/{relative}", cause: cause))
  }
}

pure detail(problem: Error) -> Str {
  match problem {
    LockError.InvalidWorkflow {name, cause} => f"invalid workflow path {name} ({cause.message})"
    LockError.MissingDependency {workflow, pin} => f"{workflow}: missing dependency {pin}"
    LockError.InvalidDependency {pin} => f"invalid dependency {pin}"
    else => problem.message
  }
}

## Render a lock read or decode failure for the CLI.
export pure describe(problem: Error) -> Str {
  match problem {
    LockError.InvalidLock {file, cause} => f"{file}: invalid actions.lock ({detail(cause)})"
    else => problem.message
  }
}
