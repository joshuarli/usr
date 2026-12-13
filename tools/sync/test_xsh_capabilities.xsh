##! sync_capabilities on synthetic inventories, replayed against fixtures recorded from `capabilities.py --doctor`.

use sync_capabilities
use xsh_prepared as xp

const MODULE = "test_xsh_capabilities"
const HARNESSES = ["zeta", "codex", "alpha", "pi-subagent-bridge", "devin-free"]
const ORDER = "CapabilityTests.test_lines_follow_switchboard_and_inventory_order"
const GOOD = r"""{"id": "a", "label": "resume", "status": {"zeta": "manual", "codex": "manual", "alpha": "manual"}, "evidence": {}}"""
const INVENTORY = r"""{"capabilities": [
  {"id": "a", "label": "resume", "status": {"zeta": "unverified", "codex": "manual", "alpha": "unverified"}, "evidence": {}},
  {"id": "b", "label": "fork", "status": {"zeta": "unverified", "codex": "verified", "alpha": "manual"}, "evidence": {"codex": "check-codex"}},
  {"id": "c", "label": "hooks", "status": {"zeta": "manual", "codex": "manual", "alpha": "unsupported"}, "evidence": {}}
]}"""

## The switchboard in HARNESSES order, as Python wrote it; overrides replace a value.
pure switches(overrides: Map[Any]) -> Str {
  var members: List[Str] = []
  for name in HARNESSES {
    let value: Any = overrides.get(name) ?? true
    members = members.push(f"{json.encode(name) ?? ""}: {json.encode(value) ?? "true"}")
  }
  "{" + members.join(separator: ", ") + "}"
}

pure reason_of(message: Str) -> Str {
  if message.starts_with("invalid JSON in ") { message.split(": ")[0] + ": " } else { message }
}

## One doctor run on a policy and switches written under the case root: the lines it reports, or null when it fails. The fixture sees whether it failed and the lines or the reason.
proc both(c: xp.Case, fixture: xp.Fixture, policy: Str, found: Str) -> Result[List[Str]?, Error] {
  let policy_file = fp"{c.root}/policy.json"
  policy_file.write(policy)?
  fp"{c.root}/harnesses.json".write(found)?
  match sync_capabilities.unverified(policy_file, fp"{c.root}/harnesses.json") {
    Ok(lines) => {
      let shown = if lines.len() == 0 { "" } else { lines.join(separator: "\n") + "\n" }
      xp.check(fixture, {failed: false, stdout: shown})?
      Ok(lines)
    }
    Err(failure) => {
      xp.check(fixture, {failed: true, reason: reason_of(failure.message)})?
      Ok(null)
    }
  }
}

proc lines_follow_switchboard_and_inventory_order(c: xp.Case) -> Result[Unit, Error] {
  let first = both(c, c.fixture, INVENTORY, switches({}))?
  xp.same_json("every harness enabled", first ?? ["failed"], ["zeta: unverified resume, fork", "alpha: unverified resume"])?
  let second = both(c, c.fixture, INVENTORY, switches({zeta: false}))?
  xp.same_json("zeta disabled", second ?? ["failed"], ["alpha: unverified resume"])
}

proc invalid_inventories_fail(c: xp.Case) -> Result[Unit, Error] {
  let found = switches({})
  let invalid = [
    "{}",
    r"""{"capabilities": {}}""",
    r"""{"capabilities": [1]}""",
    r"""{"capabilities": [{"id": "a"}]}""",
    r"""{"capabilities": [{"id": "a", "label": "resume", "status": {"zeta": "manual"}, "evidence": {}}]}""",
    r"""{"capabilities": [{"id": "a", "label": "resume", "status": {"zeta": "maybe", "codex": "manual", "alpha": "manual"}, "evidence": {}}]}""",
    r"""{"capabilities": [{"id": "a", "label": "resume", "status": {"zeta": "verified", "codex": "manual", "alpha": "manual"}, "evidence": {}}]}""",
    r"""{"capabilities": [{"id": "a", "label": "resume", "status": {"zeta": "manual", "codex": "manual", "alpha": "manual"}, "evidence": []}]}""",
    r"""{"capabilities": [{"id": "a", "label": "resume", "status": {"zeta": "manual", "codex": "manual", "alpha": "manual"}, "evidence": {"other": "x"}}]}""",
    "{not json",
  ]
  for policy in invalid {
    xp.expect(both(c, c.fixture, policy, found)? == null, f"an invalid inventory was accepted: {policy}")?
  }
  let null_evidence = r"""{"capabilities": [{"id": "a", "label": "resume", "status": {"zeta": "manual", "codex": "manual", "alpha": "manual"}, "evidence": null}]}"""
  let accepted = both(c, c.fixture, null_evidence, found)?
  xp.same_json("null evidence", accepted ?? ["failed"], [])?
  xp.expect(both(c, c.fixture, r"""{"capabilities": []}""", switches({zeta: "yes"}))? == null, "a switch that is not a boolean was accepted")
}

proc replays(c: xp.Case, fixture: xp.Fixture) -> Result[Unit, Error] {
  let _ = both(c, fixture, INVENTORY, switches({}))?
  Ok()
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  let source = fp"{xp.fixtures()?}/{MODULE}/{ORDER}.json"
  let recorded = json.read(source)?.require(List[Any])?
  let first = recorded[0].require(Map[Any])?
  let stdout = first.get("stdout")?.require(Str)?
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  let documents = [json.encode(first)?, json.encode({failed: false, stdout: stdout + "x"})?, json.encode({failed: true, stdout: stdout})?]
  for index in range(documents.len()) {
    fp"{directory}/{ORDER}.json".write(f"[{documents[index]}]")?
    let fixture = xp.open_fixture(MODULE, ORDER, c.root, fp"{c.scratch}/corrupted-observed-{index}", directory)?
    let outcome = replays(c, fixture)
    if index == 0 { outcome? } else { xp.refused(f"corrupted recording {index}", outcome)? }
  }
  Ok()
}

const CASES = [ORDER, "CapabilityTests.test_invalid_inventories_fail"]
const REPLAY_CASES = ["CapabilityTests.test_a_corrupted_fixture_fails_the_replay"]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "CapabilityTests.test_lines_follow_switchboard_and_inventory_order" => lines_follow_switchboard_and_inventory_order(c)
    "CapabilityTests.test_invalid_inventories_fail" => invalid_inventories_fail(c)
    "CapabilityTests.test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, REPLAY_CASES, dispatch, args)
