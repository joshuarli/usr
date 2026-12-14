##! Hand a home one executor produced to the other: it must find everything current and change nothing.
##!
##! A replay never runs Python: XSH adopts the Python home restored from the recorded fixture, and the home XSH produces is checked against the one the recorded Python run adopted (xsh_tools_recovery.hand_over).

use xsh_prepared as xp
use xsh_tools_builds as b
use xsh_tools_recovery as rc

const MODULE = "test_xsh_rollback"
const CLASS = "XshRollbackTests"
const TOOLS = ["fd", "git", "fastermod", "bctl", "ffmpeg"]
const CASES = ["XshRollbackTests.test_python_adopts_an_xsh_home", "XshRollbackTests.test_xsh_adopts_a_python_home"]
const REPLAY_CASES = ["XshRollbackTests.test_a_corrupted_recording_fails_the_replay"]

proc goals() -> List[Str] {
  ["links"] + [f"tool:{tool}" for tool in TOOLS]
}

proc produce(c: xp.Case, executor: rc.Executor) -> Result[Unit, Error] {
  let _ = rc.complete(c, executor, ["links"])?
  let _ = rc.complete(c, executor, ["tools"] + TOOLS)?
  Ok()
}

## plan, doctor, links and tools report no work and leave the home byte for byte, and uninstall's checks accept every record.
proc adopt(c: xp.Case, executor: rc.Executor) -> Result[Unit, Error] {
  let produced = rc.snapshot(c)?
  rc.settled(c, executor, goals())?
  let links: Map[Any] = {links: {name: "links", state: "current", detail: "links match"}}
  xp.same_json("links", rc.tasks(c, executor, ["links"])?, links)?
  let tools = rc.tasks(c, executor, ["tools"] + TOOLS)?
  var states: Map[Str] = {}
  var wanted: Map[Str] = {}
  for pair in tools { states = states.set(pair.key, rc.state_of(tools, pair.key)?) }
  for tool in TOOLS { wanted = wanted.set(f"tool:{tool}", "current") }
  xp.same_json("tools", states, wanted)?
  rc.same_home("adopted home", rc.snapshot(c)?, produced)?
  xp.same_json("leftovers", rc.leftovers(c)?, [])?
  xp.same_json("unverified", rc.unverified(c)?, [])
}

proc adopted(c: xp.Case, producer: rc.Executor, adopter: rc.Executor) -> Result[Unit, Error] {
  rc.reset_home(c)?
  b.fastermod_release(c)?
  b.bctl_release(c)?
  let _ = b.ffmpeg_release(c)?
  rc.hand_over(c, null, producer)?
  if rc.runnable(producer) { produce(c, producer)? }
  rc.hand_over(c, producer, adopter)?
  if rc.runnable(adopter) { adopt(c, adopter)? }
  Ok()
}

proc corrupted_adoption(c: xp.Case) -> Result[Unit, Error] {
  let recorded = json.read(fp"{xp.fixtures()?}/{MODULE}/{CLASS}.test_xsh_adopts_a_python_home.json")?.require(List[Map[Any]])?
  let entries = recorded[0].get("entries")?.require(Map[Str])?
  xp.same(".bashrc", entries.get(".bashrc")?, "link ../dotfiles/base/.bashrc")?
  let changed = recorded[0].set("entries", entries.set(".bashrc", "link ../dotfiles/base/.profile"))
  let directory = fp"{c.root}/corrupted"
  directory.mkdir()?
  fp"{directory}/{c.name}.json".write(json.encode([changed] + recorded[1..recorded.len()])?)?
  let fixture = xp.open_fixture(MODULE, c.name, c.root, fp"{c.scratch}/observed-corrupted", directory)?
  xp.refused("corrupted recording", adopted(xp.Case(name: c.name, scratch: c.scratch, root: c.root, fixture: fixture), .Python, .Xsh))
}

proc body(c: xp.Case, scene: Str) -> Result[Unit, Error] {
  match scene {
    "python_adopts_an_xsh_home" => adopted(c, .Xsh, .Python)
    "xsh_adopts_a_python_home" => adopted(c, .Python, .Xsh)
    "a_corrupted_recording_fails_the_replay" => corrupted_adoption(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  rc.open(c)?
  let outcome = body(c, c.name.replace(f"{CLASS}.test_", with: ""))
  let reaped = rc.reap(c)
  outcome?
  reaped
}

exit xp.suite(MODULE, CASES, REPLAY_CASES, dispatch, args)
