use plan
use score
use stdlib.git

const MAIN = "refs/heads/main"
const STATE = "refs/hillclimb/state"
const OID = rx"^[0-9a-f]{40}$"

enum Action { Init, ShowStatus, Next, Brief, Claim, Recover, Run, Replay, Blockers, Accept, Land, Sweep, Qualify }
type State = {version: Int, controller: Str, base: Str, claims: Map[plan.Lease]}
type Review = {base: Str, head: Str, controller: Str, approved: Bool, reviewer: Str, evidence: Str}
type Args = {action: Action, unit: Str, head: Str, lease: Str, focus: Str}

proc action(name: Str) -> Result[Action] {
  match name {
    "init" => Ok(Init)
    "status" => Ok(ShowStatus)
    "next" => Ok(Next)
    "brief" => Ok(Brief)
    "claim" => Ok(Claim)
    "recover" => Ok(Recover)
    "run" => Ok(Run)
    "replay" => Ok(Replay)
    "blockers" => Ok(Blockers)
    "accept" => Ok(Accept)
    "land" => Ok(Land)
    "sweep" => Ok(Sweep)
    "qualify" => Ok(Qualify)
    else => fail f"unknown operation {name}"
  }
}

proc blob(store: Path, content: Str) -> Result[Str] {
  Ok(git.text(store, ["hash-object", "-w", "--stdin"], input: bytes.from_text(content))?.trim())
}

proc publish(store: Path, prior: Str, base: Str, state: State, report: Str, review: Str) {
  let saved = blob(store, json.encode(state)?)?
  var changes = if prior.is_empty() { f"create {STATE} {saved}\n" } else { f"update {STATE} {saved} {prior}\n" }
  if state.base != base {
    changes += f"update {MAIN} {state.base} {base}\n"
  } else {
    changes += f"verify {MAIN} {base}\n"
  }
  if !report.is_empty() {
    let evidence = blob(store, report)?
    changes += f"create refs/hillclimb/reports/{state.base} {evidence}\n"
  }
  if !review.is_empty() {
    let receipt = blob(store, review)?
    changes += f"create refs/hillclimb/reviews/{state.base} {receipt}\n"
  }
  let _ = git.text(store, ["update-ref", "--stdin"], input: bytes.from_text(changes))?
}

proc verify(store: Path, trust: Path, target: Str, focus: Str, temp: Path) -> Result[Path] {
  let tree = temp / "candidate"
  run git -C $store worktree add --quiet --detach $tree $target
  defer { run git -C $store worktree remove --force $tree }
  let verifier = trust / "verify.xsh"
  let xsh = applet.current_exe()?
  let output = run.text --timeout=300s $xsh $verifier -- $tree $target $focus
  fail "candidate changed during evaluation" unless git.text(tree, ["rev-parse", "HEAD"])?.trim() == target and git.text(tree, ["status", "--porcelain", "--ignored", "--untracked-files=all"])?.is_empty()
  let file = temp / "observed.json"
  file.write(output)
  Ok(file)
}

proc check_scope(store: Path, base: Str, head: Str, paths: List[Str]) {
  fail "need a full candidate commit" unless OID.matches(head) and head != base
  run git -C $store merge-base --is-ancestor $base $head
  let commits = git.text(store, ["rev-list", "--merges", base + ".." + head])?
  fail "submit a linear candidate" unless commits.is_empty()
  let changes = git.text(store, ["log", "--format=", "--no-renames", "--name-only", "-z", base + ".." + head, "--"])?
  fail "empty candidate" when changes.is_empty()
  for file in changes.split("\x00") {
    continue if file.is_empty()
    fail f"outside unit scope: {file}" unless paths |> any { |p| file == p or file.starts_with(p + "/") }
  }
}

proc require_review(store: Path, trust: Path, state: State, head: Str) -> Result[Str] {
  let reviewer = trust / "review.xsh"
  let xsh = applet.current_exe()?
  let {base, controller, ..} = state
  let text = run.text --timeout=60s $xsh $reviewer -- $store $base $head $controller
  let receipt = json.decode(text)?.require(Review)?
  fail "missing independent review" unless receipt.approved and !receipt.reviewer.trim().is_empty() and !receipt.evidence.trim().is_empty()
  fail "stale review" unless receipt.head == head and receipt.base == base and receipt.controller == controller
  Ok(json.encode(receipt)?)
}

proc execute(store: Path, trust: Path, request: Args, temp: Path) {
  let {action: op, unit, ..} = request
  fail "use a dedicated bare integration store" unless git.text(store, ["rev-parse", "--is-bare-repository"])?.trim() == "true"
  fail "integration requires atomic reftable publication" unless git.text(store, ["rev-parse", "--show-ref-format"])?.trim() == "reftable"
  let worktrees = git.worktrees(store)?
  fail "main is checked out" if worktrees |> any { .branch == MAIN }
  let base = git.text(store, ["rev-parse", MAIN])?.trim()
  let controller = git.text(trust, ["rev-parse", "HEAD"])?.trim()
  fail "invalid revision" unless OID.matches(base) and OID.matches(controller)
  let previous = if op == Init { "" } else { git.text(store, ["rev-parse", STATE])?.trim() }
  let state = if op == Init {
    State(version: 1, controller:, base:, claims: {})
  } else {
    json.decode(git.text(store, ["cat-file", "blob", previous])?)?.require(State)?
  }
  fail "controller, version or main has changed" unless state.version == 1 and state.controller == controller and state.base == base
  let archive_file = temp / "trusted.tar"
  run git -C $trust archive -o $archive_file $controller
  let trusted = temp / "trusted"
  archive.extract(archive_file, trusted, .Tar)
  let spec = json.read(trusted / "plan.json")?.require(plan.Plan)?
  let accepted = temp / "accepted.json"
  if op == Init {
    let initial = verify(store, trusted, base, "", temp)?
    accepted.write(initial.read_text()?)
  } else {
    accepted.write(git.text(store, ["cat-file", "blob", f"refs/hillclimb/reports/{base}"])?)
  }
  let delta = score.compare(accepted, base, accepted, base)?
  let inventory = score.inventory(accepted, base)?
  plan.validate(spec, inventory.ids)
  if op == Init {
    publish(store, previous, base, state, accepted.read_text()?, "")
    return
  }
  let ready = plan.ready(spec, base, delta.remaining, inventory.incorrect, state.claims)?
  if op == ShowStatus {
    print (json.encode({base, controller, claims: state.claims, delta, ready})?)
    return
  }
  if op == Blockers {
    print (json.encode(inventory.blockers)?)
    return
  }
  if op == Next {
    fail "no ready unit" when ready.is_empty()
    print (json.encode(ready[0])?)
    return
  }
  if op == Claim or op == Brief {
    let selected = [item for item in ready if item.unit == unit]
    fail "unit unavailable" when selected.is_empty()
    if op == Brief {
      print (json.encode(selected[0])?)
      return
    }
    var claims = state.claims
    let nonce = random.secure_bytes(16)?.hex()
    claims[unit] = plan.Lease(base:, nonce:)
    publish(store, previous, base, State(version: 1, controller:, base:, claims:), "", "")
    print (json.encode({brief: selected[0], nonce})?)
    return
  }
  if op == Recover or op == Accept or op == Land {
    guard let held = state.claims.get(unit) else { fail "no claim" }
    fail "wrong claim token" unless held.nonce == request.lease
    if op == Recover {
      publish(store, previous, base, State(version: 1, controller:, base:, claims: state.claims.remove(unit)), "", "")
      return
    }
    fail "stale claim" unless held.base == base
    check_scope(store, base, request.head, spec.units[unit].paths)
  }
  let target = if request.head.is_empty() { base } else { request.head }
  fail "invalid target" unless OID.matches(target)
  fail "replay needs one known case" if op == Replay and request.focus not in inventory.ids
  let focus = if op == Replay { request.focus } else { "" }
  let observed = verify(store, trusted, target, focus, temp)?
  let change = score.compare(accepted, base, observed, target)?
  if op == Qualify {
    fail "incomplete qualification" unless target == base and state.claims.is_empty() and change.remaining.is_empty() and delta.remaining.is_empty()
    let _ = require_review(store, trusted, state, target)?
  }
  if op == Accept or op == Land {
    fail "no unit gain" unless change.gained |> any { |id| id in spec.units[unit].cases }
    let receipt = require_review(store, trusted, state, target)?
    if op == Land {
      let next = State(version: 1, controller:, base: target, claims: state.claims.remove(unit))
      publish(store, previous, base, next, observed.read_text()?, receipt)
    }
  }
  print (json.encode(change)?)
}

cli main(store: Path, trust: Path, operation: Str, unit = "", head = "", lease = "", focus = "") {
  tempdir temp {
    execute(store.resolve()?, trust.resolve()?, Args(action: action(operation)?, unit:, head:, lease:, focus:), temp)
  }
}
