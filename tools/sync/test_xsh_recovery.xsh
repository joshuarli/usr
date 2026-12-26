##! Kill the real sync process at fixed points and recover with each executor through the public launcher, offline.
##!
##! A replay never runs Python: each home a Python run hands to XSH is restored from the recording of that run, and each home XSH hands to Python is checked against the recorded one (xsh_tools_recovery.hand_over).

use xsh_prepared as xp
use xsh_tools_builds as b
use xsh_tools_rig as rig
use xsh_tools_recovery as rc
use xsh_home_capture as hc
use sync_locked
use sync_ownership

const MODULE = "test_xsh_recovery"
const CLASS = "XshRecoveryTests"
const MATRIX = ["bundle_download", "bundle_staged", "binary_staged_before_activation", "launchers_mid_activation", "ownership_record_write", "links_mid_apply", "links_journal_write"]
const OTHERS = ["malformed_snapshot_keeps_the_existing_home", "tools_sweeps_beside_records_under_state_home", "file_intents_claim_writes_before_proof"]
const REPLAY_CASES = ["XshRecoveryTests.test_a_corrupted_recording_fails_the_replay"]

## What a gated command is expected to do once recovered.
type Scenario = {command: List[Str], task: Str, recovered: Str}

enum Act { Interrupt, Recover, Rerun }

type Step = {executor: rc.Executor, act: Act}

proc scenario(scene: Str) -> Scenario {
  match scene {
    "bundle_download" => Scenario(command: ["tools", "bctl"], task: "tool:bctl", recovered: "applied")
    "bundle_staged" => Scenario(command: ["tools", "ffmpeg"], task: "tool:ffmpeg", recovered: "applied")
    "binary_staged_before_activation" => Scenario(command: ["tools", "fastermod"], task: "tool:fastermod", recovered: "applied")
    "launchers_mid_activation" => Scenario(command: ["tools", "git"], task: "tool:git", recovered: "applied")
    "ownership_record_write" => Scenario(command: ["tools", "fd"], task: "tool:fd", recovered: "current")
    else => Scenario(command: ["links"], task: "links", recovered: "applied")
  }
}

proc ffmpeg_gated(c: xp.Case) -> Result[Unit, Error] {
  var spec = b.runtime(b.platform_name(c)?, b.R1, "9.0.2")
  let gate = f"[ \"$1\" != -version ] || sh '{c.root}/bin/gate' staged\n"
  let program = spec.programs.get("ffmpeg")?
  spec = {...spec, programs: spec.programs.set("ffmpeg", program.replace("#!/bin/sh\n", with: "#!/bin/sh\n" + gate))}
  let _ = b.ffmpeg_with(c, spec, b.Ffmpeg())?
  Ok()
}

proc prepare(c: xp.Case, scene: Str) -> Result[Unit, Error] {
  match scene {
    "bundle_download" => b.bctl_release(c)
    "bundle_staged" => ffmpeg_gated(c)
    "binary_staged_before_activation" => b.fastermod_release(c)
    else => Ok()
  }
}

proc arm_download(c: xp.Case) -> Result[Str, Error] {
  let command = rc.gate(c, "download")?
  let anchor = "case \"$1 $2\" in"
  let text = fp"{c.root}/bin/gh".read_text()?
  xp.same_int("gh case statements", text.split(anchor).len() - 1, 1)?
  let stall = "case \"$1 $2 $7\" in \"release download \"*.tar.xz) head -c 64 '" + c.root.display() + "/gh-served'/\"$3\"/\"$7\" > \"$9\"/\"$7\"; " + command + " ;; esac\n" + anchor
  rig.script(c, "bin/gh", text.replace(anchor, with: stall))?
  Ok("download")
}

proc arm_bundle_staged(c: xp.Case) -> Result[Str, Error] {
  let _ = rc.gate(c, "staged")?
  Ok("staged")
}

proc arm_binary_staged(c: xp.Case) -> Result[Str, Error] {
  let _ = rc.gate(c, "staged")?
  rc.inject(c, "sync_release_tools.xsh", "let launcher = fp\"{site.dest}/{name}\"", "staged", before: true)?
  Ok("staged")
}

proc arm_launchers(c: xp.Case) -> Result[Str, Error] {
  let _ = rc.gate(c, "launcher")?
  rc.inject(c, "sync_locked.xsh", "link_claimed(site, fp\"{site.dest}/{name}\", wants.get(name)?)?", "launcher", only: "name == activation.launchers[0]")?
  Ok("launcher")
}

proc arm_record(c: xp.Case) -> Result[Str, Error] {
  let _ = rc.gate(c, "record")?
  rc.inject(c, "sync_ownership.xsh", "fs.fsync(file, durability: .Barrier)?", "record", only: "dest.name().ends_with(\".verified.json\") and \"\\\"\\\"\" not in value")?
  Ok("record")
}

proc arm_link(c: xp.Case) -> Result[Str, Error] {
  let _ = rc.gate(c, "link")?
  rc.inject(c, "sync_links.xsh", "owner = own(owner, \"F\", action.path)?", "link", before: true)?
  Ok("link")
}

proc arm_journal(c: xp.Case) -> Result[Str, Error] {
  let _ = rc.gate(c, "journal")?
  rc.inject(c, "sync_links.xsh", "root.write_atomic(Path(entry.journal.name()).require(RelPath)?", "journal", before: true)?
  Ok("journal")
}

proc arm(c: xp.Case, scene: Str) -> Result[Str, Error] {
  match scene {
    "bundle_download" => arm_download(c)
    "bundle_staged" => arm_bundle_staged(c)
    "binary_staged_before_activation" => arm_binary_staged(c)
    "launchers_mid_activation" => arm_launchers(c)
    "ownership_record_write" => arm_record(c)
    "links_mid_apply" => arm_link(c)
    else => arm_journal(c)
  }
}

proc stranded_absent(home: Map[List[Any]], plan: rc.Report, tool: Str) -> Result[Unit, Error] {
  xp.expect(f"tool:{tool}" not in plan, f"plan lists tool:{tool}")?
  let found = [name for name in home.keys() if name.starts_with(".local/bin/") or name.starts_with(".local/state/dl/") or name.ends_with("/current")]
  xp.same_json("home entries of an uninstalled tool", found, [])
}

proc stranded(c: xp.Case, scene: Str, home: Map[List[Any]], plan: rc.Report) -> Result[Unit, Error] {
  let task = scenario(scene).task
  match scene {
    "bundle_download" => stranded_absent(home, plan, "bctl")
    "bundle_staged" => stranded_absent(home, plan, "ffmpeg")
    "ownership_record_write" => xp.same("fd plan", rc.state_of(plan, "tool:fd")?, "check")
    else => xp.same(f"{task} plan", rc.state_of(plan, task)?, "apply")
  }
}

proc interrupt(c: xp.Case, scene: Str, executor: rc.Executor) -> Result[Unit, Error] {
  let name = arm(c, scene)?
  let running = rc.start(c, executor, scenario(scene).command)?
  rc.reached(c, running, name)?
  rc.kill(c, running)?
  rc.disarm(c, name)?
  rc.restore_sources(c)
}

proc recover(c: xp.Case, scene: Str, executor: rc.Executor, killed: rc.Executor, reference: Map[List[Any]]) -> Result[Unit, Error] {
  let found = scenario(scene)
  let home = rc.snapshot(c)?
  stranded(c, scene, home, rc.tasks(c, executor, ["plan"])?)?
  let lost = rc.unrecorded(c, home, reference, if found.recovered == "current" { ["E", "F", "D"] } else { ["E"] })?
  if killed == .Xsh { xp.same_json("claims a killed XSH run created and never recorded", lost, [])? }
  let expected = rc.without_claims(c, reference, lost)?
  let abandoned = rc.scratch_files(c)?
  xp.same("task state", rc.state_of(rc.tasks(c, executor, found.command)?, found.task)?, found.recovered)?
  xp.same_json("leftovers", rc.leftovers(c)?, [])?
  xp.same_json("scratch files", rc.scratch_files(c)?, abandoned)?
  rc.same_home("recovered home", rc.ordered(rc.snapshot(c)?), rc.ordered(expected))?
  xp.same_json("unverified", rc.unverified(c)?, [])?
  rc.settled(c, executor, [found.task])
}

proc rerun(c: xp.Case, scene: Str, executor: rc.Executor) -> Result[Unit, Error] {
  let found = scenario(scene)
  let recovered = rc.snapshot(c)?
  let state = rc.state_of(rc.tasks(c, executor, found.command)?, found.task)?
  xp.expect(state == "current" or state == "applied", f"rerun state {state}")?
  rc.same_home("rerun", rc.snapshot(c)?, recovered)
}

proc act(c: xp.Case, scene: Str, step: Step, killed: rc.Executor, reference: Map[List[Any]]) -> Result[Unit, Error] {
  if step.act == .Interrupt { return interrupt(c, scene, step.executor) }
  if step.act == .Recover { return recover(c, scene, step.executor, killed, reference) }
  rerun(c, scene, step.executor)
}

proc relay(c: xp.Case, scene: Str, steps: List[Step], killed: rc.Executor, reference: Map[List[Any]]) -> Result[Unit, Error] {
  var previous: rc.Executor? = null
  for step in steps {
    rc.hand_over(c, previous, step.executor)?
    if rc.runnable(step.executor) { act(c, scene, step, killed, reference)? }
    previous = step.executor
  }
  Ok()
}

proc interrupted(c: xp.Case, scene: Str) -> Result[Unit, Error] {
  let found = scenario(scene)
  rc.reset_home(c)?
  prepare(c, scene)?
  let reference = rc.reference(c, .Xsh, [["plan"], found.command])?
  for killed in rc.EXECUTORS {
    for recovering in rc.EXECUTORS {
      rc.reset_home(c)?
      prepare(c, scene)?
      relay(c, scene, [Step(executor: killed, act: .Interrupt), Step(executor: recovering, act: .Recover), Step(executor: rc.other(recovering), act: .Rerun)], killed, reference)?
    }
  }
  Ok()
}

proc refused_with(outcome: Result[Unit, Error], needle: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => xp.fail("expected a failure")
    Err(failure) => xp.has("failure", failure.message, needle)
  }
}

proc malformed_snapshot_keeps_the_existing_home(c: xp.Case) -> Result[Unit, Error] {
  rc.reset_home(c)?
  let home = fp"{c.root}/home"
  let marker = fp"{home}/keep"
  marker.write("original")?
  let listing = json.decode("{\"entries\": {\"keep\": null}, \"hardlinks\": []}")?
  refused_with(hc.restore(listing, home, c.root), "home snapshot")?
  xp.same("kept file", marker.read_text()?, "original")
}

proc recovered_links(c: xp.Case) -> Result[Unit, Error] {
  xp.same("links", rc.state_of(rc.tasks(c, .Xsh, ["links"])?, "links")?, "applied")?
  xp.same_json("leftovers", rc.leftovers(c)?, [])
}

proc replayed(c: xp.Case, home: Any, index: Int) -> Result[Unit, Error] {
  let directory = fp"{c.root}/corrupted-{index}"
  directory.mkdir()?
  fp"{directory}/{c.name}.json".write(json.encode([home])?)?
  let fixture = xp.open_fixture(MODULE, c.name, c.root, fp"{c.scratch}/observed-{index}", directory)?
  let replay = xp.Case(name: c.name, scratch: c.scratch, root: c.root, fixture: fixture)
  rc.reset_home(replay)?
  rc.hand_over(replay, null, .Python)?
  rc.hand_over(replay, .Python, .Xsh)?
  recovered_links(replay)?
  xp.finish(fixture)
}

proc a_corrupted_recording_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  let location = fp"{xp.fixtures()?}/{MODULE}/{CLASS}.test_links_mid_apply.json"
  let recorded = json.read(location)?.require(List[Map[Any]])?
  var stranded: Map[Any] = {}
  var found = false
  for home in recorded {
    if !found and home.get("hardlinks")?.require(List[Any])?.len() > 0 {
      stranded = home
      found = true
    }
  }
  xp.expect(found, "no recorded home with hardlinks")?
  let entries = stranded.get("entries")?.require(Map[Str])?
  let journals = [name for name in entries.keys() if ".pending-links/" in name]
  xp.same_int("journals", journals.len(), 1)?
  let corrupted = stranded.set("entries", entries.set(journals[0], entries.get(journals[0])?.replace("\"$STAGE\"", with: "\"" + hc.GONE + "\"")))
  xp.expect(json.encode(corrupted)? != json.encode(stranded)?, "the corruption changed nothing")?
  replayed(c, stranded, 0)?
  xp.refused("corrupted journal", replayed(c, corrupted, 1))
}

proc tools_sweeps_beside_records_under_state_home(c: xp.Case) -> Result[Unit, Error] {
  let state = fp"{c.root}/xdg-state"
  rig.setenv(c, "XDG_STATE_HOME", state.display())?
  let records = fp"{state}/sync"
  records.mkdir(parents: true)?
  let debris = ["dl-owned.999999.claims", ".dl-owned.Ab12Cd.tmp", ".dl-owned.tmp.999999.1"]
  for name in debris { fp"{records}/{name}".write("")? }
  let cache = fp"{c.root}/home/.local/share/buildlib/cache/rg"
  let host = hash.sha256(bytes.from_text(system.hostname()?)).hex()
  let foreign_host = "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"
  let dead = fp"{cache}/.buildlib-stage-{host}-999999-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let live = fp"{cache}/.buildlib-stage-{host}-{process.current_pid()?}-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  let other_host = fp"{cache}/.buildlib-stage-{foreign_host}-999999-cccccccccccccccccccccccccccccccc"
  let wrong_mode = fp"{cache}/.buildlib-stage-{host}-999999-dddddddddddddddddddddddddddddddd"
  for staging in [dead, live, other_host, wrong_mode] {
    staging.mkdir(parents: true)?
    fp"{staging}/partial".write("partial")?
  }
  for staging in [dead, live, other_host] { sync_ownership.set_directory_mode(staging, 0o700)? }
  sync_ownership.set_directory_mode(wrong_mode, 0o755)?
  fp"{cache}/.tmpNotes".write("keep")?
  xp.same("fd", rc.state_of(rc.tasks(c, .Xsh, ["tools", "fd"])?, "tool:fd")?, "applied")?
  xp.same_json("debris left", [name for name in debris if xp.has_entry(fp"{records}/{name}")], [])?
  xp.expect(!xp.has_entry(dead), "a dead buildlib cache stage survived")?
  for staging in [live, other_host, wrong_mode] {
    xp.expect(xp.has_entry(fp"{staging}/partial"), f"a kept buildlib cache stage was removed: {staging}")?
  }
  xp.expect(xp.has_entry(fp"{cache}/.tmpNotes"), "an unrelated cache file was removed")?
  let lines = rig.lines_of(fp"{records}/dl-owned".read_text()?)
  xp.expect([line for line in lines if line.ends_with("/.local/bin/fd")].len() > 0, "the record names no fd launcher")
}

proc file_intents_claim_writes_before_proof(c: xp.Case) -> Result[Unit, Error] {
  rc.reset_home(c)?
  let home = fp"{c.root}/home"
  let dest = fp"{home}/.local/bin"
  let state = fp"{home}/.local/state/dl"
  dest.mkdir(parents: true)?
  state.mkdir(parents: true)?
  fp"{home}/.local/state/sync".mkdir(parents: true)?
  let ownership = fp"{home}/.local/state/sync/dl-owned"
  let site = sync_locked.Site(home: home, dest: dest, state: state, cache: fp"{home}/.cache", data: fp"{home}/.local/share",
                              lock: fp"{c.root}/tools.lock.json", ownership: ownership, triple: "aarch64-apple-darwin",
                              platform: "darwin", verbose: false, color: false, progress_stderr: true)
  let payload = fp"{home}/payload-widget"
  payload.write("widget-bytes")?
  sync_locked.link_claimed(site, fp"{dest}/widget", payload.display())?
  let recorded = sync_locked.write_state(site, "widget", "v1")?
  let proofs = sync_ownership.load(ownership)?
  xp.expect(sync_ownership.intended(proofs.get(fp"{dest}/widget".display())?), "the launcher file intent is not recorded")?
  xp.expect(sync_ownership.intended(proofs.get(recorded.path.display())?), "the state file intent is not recorded")?
  Ok()
}

proc body(c: xp.Case, scene: Str) -> Result[Unit, Error] {
  if scene in MATRIX { return interrupted(c, scene) }
  match scene {
    "malformed_snapshot_keeps_the_existing_home" => malformed_snapshot_keeps_the_existing_home(c)
    "tools_sweeps_beside_records_under_state_home" => tools_sweeps_beside_records_under_state_home(c)
    "file_intents_claim_writes_before_proof" => file_intents_claim_writes_before_proof(c)
    "a_corrupted_recording_fails_the_replay" => a_corrupted_recording_fails_the_replay(c)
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

exit xp.suite(MODULE, [f"{CLASS}.test_{name}" for name in MATRIX + OTHERS], REPLAY_CASES, dispatch, args)
