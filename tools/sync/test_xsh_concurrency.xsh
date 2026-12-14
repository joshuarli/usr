##! Run two real sync processes on one home through the public launcher, offline: they serialize on the writer lease.
##!
##! A replay never runs Python: only XSH runs contend, and a pair with Python hands the home between its two runs through xsh_tools_recovery.hand_over, restored from or checked against the recorded fixture.

use xsh_prepared as xp
use xsh_tools_builds as b
use xsh_tools_rig as rig
use xsh_tools_recovery as rc

const MODULE = "test_xsh_concurrency"
const CASES = ["XshConcurrencyTests.test_links_runs_serialize", "XshConcurrencyTests.test_tools_runs_with_overlapping_selections_serialize",
               "XshConcurrencyTests.test_a_killed_links_holder_is_recovered_by_the_waiter", "XshConcurrencyTests.test_a_killed_tools_holder_is_recovered_by_the_waiter"]
const REPLAY_CASES = ["XshConcurrencyTests.test_a_corrupted_recording_fails_the_replay"]

## The executor pairs with a run to start: a replay leaves out Python's own pairing.
proc pairs() -> List[List[rc.Executor]] {
  [[.Python, .Xsh], [.Xsh, .Python], [.Xsh, .Xsh]]
}

## The first holder, the waiter that contends with it, and the gate the holder stalls at.
type Contended = {name: Str, holder: rc.Running, waiter: rc.Running}

proc first_command(scene: Str) -> List[Str] {
  match scene {
    "tools_runs_with_overlapping_selections_serialize" => ["tools", "fd", "bctl"]
    "a_killed_tools_holder_is_recovered_by_the_waiter" => ["tools", "fastermod"]
    else => ["links"]
  }
}

proc second_command(scene: Str) -> List[Str] {
  if scene == "tools_runs_with_overlapping_selections_serialize" { ["tools", "git", "fd"] } else { first_command(scene) }
}

proc killed_task(scene: Str) -> Str {
  if scene == "a_killed_tools_holder_is_recovered_by_the_waiter" { "tool:fastermod" } else { "links" }
}

proc expected_states(scene: Str, index: Int) -> Map[Str] {
  let found: Map[Str] = {}
  if scene == "links_runs_serialize" { return found.set("links", if index == 0 { "applied" } else { "current" }) }
  if index == 0 { found.set("tool:fd", "applied").set("tool:bctl", "applied") } else { found.set("tool:fd", "current").set("tool:git", "applied") }
}

proc prepare_killed_tools(c: xp.Case) -> Result[Unit, Error] {
  b.fastermod_release(c)?
  let _ = rc.complete(c, .Xsh, ["plan"])?
  Ok()
}

proc prepare(c: xp.Case, scene: Str) -> Result[Unit, Error] {
  match scene {
    "tools_runs_with_overlapping_selections_serialize" => b.bctl_release(c)
    "a_killed_tools_holder_is_recovered_by_the_waiter" => prepare_killed_tools(c)
    else => Ok()
  }
}

proc hold_link_transaction(c: xp.Case) -> Result[Str, Error] {
  let _ = rc.gate(c, "link")?
  rc.inject(c, "sync_links.xsh", "owner = own(owner, \"F\", action.path)?", "link", before: true)?
  Ok("link")
}

proc hold_download(c: xp.Case) -> Result[Str, Error] {
  let command = rc.gate(c, "download")?
  let anchor = "case \"$1 $2\" in"
  let text = fp"{c.root}/bin/gh".read_text()?
  xp.same_int("gh case statements", text.split(anchor).len() - 1, 1)?
  rig.script(c, "bin/gh", text.replace(anchor, with: "case \"$1 $2 $7\" in \"release download \"*.tar.xz) " + command + " ;; esac\n" + anchor))?
  Ok("download")
}

proc hold_staged(c: xp.Case) -> Result[Str, Error] {
  let _ = rc.gate(c, "staged")?
  rc.inject(c, "sync_release_tools.xsh", "let launcher = fp\"{site.dest}/{name}\"", "staged", before: true)?
  Ok("staged")
}

proc arm(c: xp.Case, scene: Str) -> Result[Str, Error] {
  match scene {
    "tools_runs_with_overlapping_selections_serialize" => hold_download(c)
    "a_killed_tools_holder_is_recovered_by_the_waiter" => hold_staged(c)
    else => hold_link_transaction(c)
  }
}

## Starts the first run, waits until it holds the lease at its gate, then starts the second and waits until it waits on the lease.
proc contend(c: xp.Case, scene: Str, first: List[Str], second: List[Str], executors: List[rc.Executor]) -> Result[Contended, Error] {
  rc.reset_home(c)?
  prepare(c, scene)?
  let name = arm(c, scene)?
  let holder = rc.start(c, executors[0], first + ["--json"])?
  rc.reached(c, holder, name)?
  let waiter = rc.start(c, executors[1], second + ["--json"])?
  rc.waiting_on_lease(c, waiter)?
  let alive = rc.exit_code(c, holder)?
  xp.expect(alive == null, f"the holder exited {alive ?? 0} while the waiter waited")?
  Ok(Contended(name: name, holder: holder, waiter: waiter))
}

proc check_states(scene: Str, index: Int, report: rc.Report) -> Result[Unit, Error] {
  var found: Map[Str] = {}
  for pair in report { found = found.set(pair.key, rc.state_of(report, pair.key)?) }
  xp.same_json(f"states of run {index + 1}", found, expected_states(scene, index))
}

## The home and the reports of the two runs one after the other, on the executors the replay runs.
proc sequential(c: xp.Case, scene: Str, pair: List[rc.Executor]) -> Result[Map[List[Any]], Error] {
  rc.reset_home(c)?
  prepare(c, scene)?
  rc.hand_over(c, null, pair[0])?
  if rc.runnable(pair[0]) { check_states(scene, 0, rc.tasks(c, pair[0], first_command(scene))?)? }
  rc.hand_over(c, pair[0], pair[1])?
  if rc.runnable(pair[1]) { check_states(scene, 1, rc.tasks(c, pair[1], second_command(scene))?)? }
  rc.snapshot(c)
}

proc serialized_pair(c: xp.Case, scene: Str, pair: List[rc.Executor]) -> Result[Unit, Error] {
  let reference = sequential(c, scene, pair)?
  if rc.runnable(pair[0]) and rc.runnable(pair[1]) {
    let held = contend(c, scene, first_command(scene), second_command(scene), pair)?
    rc.release_gate(c, held.name)?
    check_states(scene, 0, rc.task_lines(rc.finish(c, held.holder)?)?)?
    check_states(scene, 1, rc.task_lines(rc.finish(c, held.waiter)?)?)?
    rc.disarm(c, held.name)?
    rc.same_home("the contended home", rc.snapshot(c)?, reference)?
  }
  xp.same_json("leftovers", rc.leftovers(c)?, [])?
  xp.same_json("unverified", rc.unverified(c)?, [])
}

proc serialized(c: xp.Case, scene: Str) -> Result[Unit, Error] {
  for pair in pairs() { serialized_pair(c, scene, pair)? }
  Ok()
}

proc took_over(c: xp.Case, executor: rc.Executor, task: Str, reference: Map[List[Any]]) -> Result[Unit, Error] {
  rc.same_home("the taken over home", rc.snapshot(c)?, reference)?
  xp.same_json("leftovers", rc.leftovers(c)?, [])?
  xp.same_json("unverified", rc.unverified(c)?, [])?
  rc.settled(c, executor, [task])
}

proc take_over(c: xp.Case, scene: Str, executor: rc.Executor, killed: rc.Executor, reference: Map[List[Any]]) -> Result[Unit, Error] {
  let lost = rc.unrecorded(c, rc.snapshot(c)?, reference, ["E"])?
  if killed == .Xsh { xp.same_json("claims a killed XSH run created and never recorded", lost, [])? }
  xp.same("the state after taking over", rc.state_of(rc.tasks(c, executor, first_command(scene))?, killed_task(scene))?, "applied")?
  took_over(c, executor, killed_task(scene), rc.without_claims(c, reference, lost)?)
}

proc interrupt(c: xp.Case, scene: Str, executor: rc.Executor) -> Result[Unit, Error] {
  let name = arm(c, scene)?
  let running = rc.start(c, executor, first_command(scene))?
  rc.reached(c, running, name)?
  rc.kill(c, running)?
  rc.disarm(c, name)?
  rc.restore_sources(c)
}

proc killed_pair(c: xp.Case, scene: Str, pair: List[rc.Executor]) -> Result[Unit, Error] {
  let command = first_command(scene)
  let task = killed_task(scene)
  var reference: Map[List[Any]] = {}
  if rc.runnable(pair[1]) {
    rc.reset_home(c)?
    prepare(c, scene)?
    reference = rc.reference(c, pair[1], [command])?
  }
  if rc.runnable(pair[0]) and rc.runnable(pair[1]) {
    let held = contend(c, scene, command, command, pair)?
    rc.kill(c, held.holder)?
    xp.same("the waiter's task", rc.state_of(rc.task_lines(rc.finish(c, held.waiter)?)?, task)?, "applied")?
    rc.disarm(c, held.name)?
    rc.restore_sources(c)?
    took_over(c, pair[1], task, reference)?
  }
  if pair[0] == .Python or pair[1] == .Python {
    rc.reset_home(c)?
    prepare(c, scene)?
    rc.hand_over(c, null, pair[0])?
    if rc.runnable(pair[0]) { interrupt(c, scene, pair[0])? }
    rc.hand_over(c, pair[0], pair[1])?
    if rc.runnable(pair[1]) { take_over(c, scene, pair[1], pair[0], reference)? }
  }
  Ok()
}

proc killed_holder(c: xp.Case, scene: Str) -> Result[Unit, Error] {
  for pair in pairs() { killed_pair(c, scene, pair)? }
  Ok()
}

proc contended_links_after_a_corrupted_recording(c: xp.Case) -> Result[Unit, Error] {
  rc.reset_home(c)?
  rc.hand_over(c, null, .Python)?
  rc.hand_over(c, .Python, .Xsh)?
  xp.same("links", rc.state_of(rc.tasks(c, .Xsh, ["links"])?, "links")?, "current")
}

proc corrupted_recording(c: xp.Case) -> Result[Unit, Error] {
  let recorded = json.read(fp"{xp.fixtures()?}/{MODULE}/XshConcurrencyTests.test_links_runs_serialize.json")?.require(List[Map[Any]])?
  let held = recorded[0].get("entries")?.require(Map[Str])?
  xp.same(".bashrc", held.get(".bashrc")?, "link ../dotfiles/base/.bashrc")?
  let changed = recorded[0].set("entries", held.set(".bashrc", "link ../dotfiles/base/.profile"))
  let directory = fp"{c.root}/corrupted"
  directory.mkdir()?
  fp"{directory}/{c.name}.json".write(json.encode([changed])?)?
  let fixture = xp.open_fixture(MODULE, c.name, c.root, fp"{c.scratch}/observed-corrupted", directory)?
  xp.refused("corrupted recording", contended_links_after_a_corrupted_recording(xp.Case(name: c.name, scratch: c.scratch, root: c.root, fixture: fixture)))
}

proc body(c: xp.Case, scene: Str) -> Result[Unit, Error] {
  match scene {
    "links_runs_serialize" => serialized(c, scene)
    "tools_runs_with_overlapping_selections_serialize" => serialized(c, scene)
    "a_killed_links_holder_is_recovered_by_the_waiter" => killed_holder(c, scene)
    "a_killed_tools_holder_is_recovered_by_the_waiter" => killed_holder(c, scene)
    "a_corrupted_recording_fails_the_replay" => corrupted_recording(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  rc.open(c)?
  let outcome = body(c, c.name.replace("XshConcurrencyTests.test_", with: ""))
  let reaped = rc.reap(c)
  outcome?
  reaped
}

exit xp.suite(MODULE, CASES, REPLAY_CASES, dispatch, args)
