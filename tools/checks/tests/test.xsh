##! Tests for the sync check driver: the planner against the real registry, the suite and changed runners with fake checks, the docs generator, and the git-backed change detection.

use check_driver as driver
use check_registry as reg
use xsh_test

const ALL_COMMANDS = ["node", "npm", "dash", "shellcheck", "uvx", "busybox"]
const PER_PUSH_XSH = ["xsh-json-text", "xsh-lock", "xsh-omp", "xsh-grok-tools", "xsh-progress", "xsh-prepared", "xsh-capabilities", "xsh-bridge-worker", "xsh-auth", "xsh-pi-tasks", "xsh-host", "xsh-fleet",
                      "xsh-uninstall", "xsh-recovery", "xsh-rollback", "xsh-tools-bundles", "xsh-tools-harness-a", "xsh-tools-harness-b", "xsh-tools-node",
                      "xsh-tools-pi", "xsh-tools-release", "xsh-tools-xfx", "xsh-ownership", "xsh-concurrency", "xsh-acquire", "xsh-links", "xsh-integration", "shell-guard", "mail", "wol", "su-exec", "policy-claim",
                      "policy-generator", "policy-pins", "policy-toggles", "bridge-native", "bridge-pi-host", "bridge-scope-check", "bridge-provider-access", "bridge-host-admission", "bridge-codex-worker", "bridge-fx-worker", "bridge-xfx-worker", "bridge-pi-worker", "bridge-stores", "bridge-fx-supervisors", "bridge-cli", "bridge-mcp", "bridge-worker", "bridge-routes", "bridge-effects", "bridge-records", "bridge-sessions"]
const SLOW_XSH = ["xsh-bridges", "xsh-doctor", "xsh-tools-archive"]
const REPLAYED_XSH = ["xsh-auth", "xsh-bridges", "xsh-capabilities", "xsh-concurrency", "xsh-doctor", "xsh-fleet", "xsh-host", "xsh-integration", "xsh-json-text",
                      "xsh-links", "xsh-ownership", "xsh-pi-tasks", "xsh-prepared", "xsh-recovery", "xsh-rollback", "xsh-tools-archive", "xsh-tools-bundles",
                      "xsh-tools-harness-a", "xsh-tools-harness-b", "xsh-tools-node", "xsh-tools-pi", "xsh-tools-release", "xsh-uninstall"]
const HEADS: Map[Str] = {
  "dotfiles/base/.local/bin/pk": "#!/bin/sh\n",
  "dotfiles/base/.local/bin/pyshim": "#!/usr/bin/env python3\n",
  ".githooks/pre-push": "#!/bin/sh\n",
  "b/two.sh": "#!/bin/sh\n",
  "c/three.sh": "#!/usr/bin/env bash\n",
  "dotfiles/base/.agents/skills/instabox-move-repo/scripts/deps.sh": "#!/usr/bin/env bash\n",
  "tools/x/notes": "plain text\n",
}

type Pins = {ruff: Str, ty: Str}

proc available() -> Str { "" }
proc offline() -> Str { "no network" }
proc no_lock() -> Bool { false }
proc no_shebang(location: Str) -> Str { "" }
proc head_of(location: Str) -> Str { HEADS.get(location) ?? "" }

proc asking() -> Str {
  let log = fp"{env.get("CHECKS_TEST_DIR") ?? ""}/asked"
  let before = if log.exists()? { log.read_text()? } else { "" }
  log.write(before + "asked\n")?
  "no network"
}

proc capture(name: Str, text: Str) -> Result[Unit, Error] {
  let location = fp"{env.get("CHECKS_TEST_DIR") ?? ""}/{name}"
  let before = if location.exists()? { location.read_text()? } else { "" }
  location.write(before + text)?
  Ok()
}

proc capture_out(text: Str) -> Result[Unit, Error] { capture("out", text) }
proc capture_err(text: Str) -> Result[Unit, Error] { capture("err", text) }

let source = p".".resolve()?
let registry = reg.registry(source)?
let linux_host = driver.Host(platform: .Linux, commands: ALL_COMMANDS, xsh_unavailable: available, has_actions_lock: no_lock)
let darwin_host = driver.Host(platform: .Darwin, commands: ALL_COMMANDS, xsh_unavailable: available, has_actions_lock: no_lock)
let sink = driver.Sink(out: capture_out, err: capture_err)
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?

proc fresh(name: Str) -> Result[Path, Error] {
  let directory = fp"{temp}/{name}"
  directory.mkdir(parents: true)?
  Ok(directory)
}

proc contents(location: Path) -> Result[Str, Error] {
  if location.exists()? { location.read_text() } else { Ok("") }
}

pure changes_of(paths: List[Str]) -> List[driver.Change] {
  [driver.Change(path: name) for name in paths]
}

proc planned(paths: List[Str], host: driver.Host) -> Result[driver.Plan, Error] {
  driver.plan(changes_of(paths), host, no_shebang, registry)
}

pure ids_of(result: driver.Plan) -> List[Str] {
  [item.check.id for item in result.checks]
}

pure commands_of(result: driver.Plan) -> List[List[Str]] {
  [item.argv for item in result.checks if item.skip == null]
}

proc subset(label: Str, wanted: List[Str], found: List[Str]) -> Result[Unit, Error] {
  for name in wanted { xsh_test.expect(name in found, f"{label}: {name} was not selected from {found.join(separator: ", ")}")? }
  Ok()
}

proc same_set(label: Str, found: List[Str], wanted: List[Str]) -> Result[Unit, Error] {
  let left = found |> sort() |> collect()
  let right = wanted |> sort() |> collect()
  xsh_test.same(label, left.join(separator: ","), right.join(separator: ","))
}

proc one(result: driver.Plan, id: Str) -> Result[driver.Planned, Error] {
  for item in result.checks { return Ok(item) when item.check.id == id }
  Err(xsh_test.TestError.Failed(f"{id} was not planned"))
}

proc linter_pins() -> Result[Pins, Error] {
  let found = reg.linter_pins(source)?
  Ok(Pins(ruff: found.get("ruff")?, ty: found.get("ty")?))
}

type Row = {path: Str, parity: Bool}
type Pin = {path: Str, ids: List[Str]}
type Pair = {path: Str, id: Str}

pure listed(items: List[Str]) -> Str {
  items.join(separator: ", ")
}

proc lookup(id: Str) -> Result[reg.Check, Error] {
  for item in registry { return Ok(item) when item.id == id }
  Err(xsh_test.TestError.Failed(f"{id} is not registered"))
}

pure stem_of(name: Str) -> Str {
  let parts = name.split("/")
  parts[parts.len() - 1].split(".")[0]
}

proc selects(pins: List[Pin]) -> Result[Unit, Error] {
  for pin in pins {
    subset(pin.path, pin.ids, ids_of(planned([pin.path], linux_host)?))?
  }
  Ok()
}

proc workflow_lint_checks_follow_sources_and_workflow_changes() -> Result[Unit, Error] {
  for row in [Row(path: ".github/workflows/ci.yml", parity: false), Row(path: ".github/workflows/actions.lock", parity: false), Row(path: "action.yml", parity: false),
              Row(path: "actions/setup/action.yaml", parity: false), Row(path: "tools/workflow-lint/src/main.xsh", parity: true),
              Row(path: "dotfiles/base/.local/bin/workflow-lint", parity: true), Row(path: "bootstrap/xsh-runtime.lock", parity: true)] {
    let commands = commands_of(planned([row.path], linux_host)?)
    xsh_test.expect(["sh", "tools/workflow-lint/check.sh", "default"] in commands, f"{row.path}: the default workflow-lint check was not planned")?
    let parity = ["sh", "tools/workflow-lint/check.sh", "parity"] in commands
    xsh_test.expect(parity == row.parity, f"{row.path}: parity selection was {parity}")?
  }
  Ok()
}

proc standards_changes_run_xsh_against_the_recorded_corpus() -> Result[Unit, Error] {
  for location in ["tools/standards/standards.xsh", "tools/standards/manifest.xsh", "tools/standards/reference-corpus.jsonl", "dotfiles/base/.local/bin/standards"] {
    let commands = commands_of(planned([location], linux_host)?)
    xsh_test.expect(["sh", "tools/standards/reference-corpus.sh", "check"] in commands, f"{location}: the recorded-corpus check was not planned")?
  }
  Ok()
}

proc standard_edits_require_current_manifest_without_cargo() -> Result[Unit, Error] {
  let commands = commands_of(planned(["dotfiles/base/.agents/standards/python.md"], linux_host)?)
  xsh_test.expect(["dotfiles/base/.local/bin/standards", "manifest", "--check"] in commands, "the manifest check was not planned")?
  xsh_test.expect(["dotfiles/base/.local/bin/standards", "check"] in commands, "the standards check was not planned")
}

proc yes_lock() -> Bool { true }

proc workflow_lock_check_requires_actions_lock_and_verifies_the_full_directory() -> Result[Unit, Error] {
  let check = lookup("actions-lock")?
  let with_gh = driver.Host(platform: .Linux, commands: [@ALL_COMMANDS, "gh"], xsh_unavailable: available, has_actions_lock: no_lock)
  let supporting = driver.Host(platform: .Linux, commands: [@ALL_COMMANDS, "gh"], xsh_unavailable: available, has_actions_lock: yes_lock)
  for location in [".github/workflows/ci.yml", ".github/workflows/actions.lock"] {
    let missing = driver.plan(changes_of([location]), linux_host, no_shebang, [check])?.checks[0]
    xsh_test.same(f"{location} without gh", missing.skip ?? "", "requires gh on PATH")?
    let unsupported = driver.plan(changes_of([location]), with_gh, no_shebang, [check])?.checks[0]
    xsh_test.same(f"{location} with an old gh", unsupported.skip ?? "", "requires gh actions-lock; run sh sync tools gh")?
    let supported = driver.plan(changes_of([location]), supporting, no_shebang, [check])?.checks[0]
    xsh_test.expect(supported.skip == null, f"{location}: gh actions-lock was refused")?
    xsh_test.same(f"{location} argv", supported.argv.join(separator: " "), "gh actions-lock --verify-local --fail-on-warning")?
  }
  Ok()
}

proc the_actions_lock_probe_runs_gh_actions_lock_version() -> Result[Unit, Error] {
  let directory = fresh("probe")?
  let status = fp"{directory}/status"
  let log = fp"{directory}/gh.log"
  fp"{directory}/gh".write("#!/bin/sh\nprintf '%s\\n' \"$*\" >> " + log.display() + "\nexit $(cat " + status.display() + ")\n")?
  fp"{directory}/gh".chmod(0o755)?
  let search = directory.display() + ":" + (env.get("PATH") ?? "")
  status.write("1")?
  let old = env ({PATH: search}) { driver.actions_lock_available() }?
  xsh_test.expect(!old, "an old gh was accepted")?
  status.write("0")?
  let current = env ({PATH: search}) { driver.actions_lock_available() }?
  xsh_test.expect(current, "a gh with actions-lock was refused")?
  xsh_test.same("probe arguments", contents(log)?, "actions-lock --version\nactions-lock --version\n")
}

proc doctor_change_selects_the_replay_with_a_reason() -> Result[Unit, Error] {
  let location = "tools/sync/sync_doctor.xsh"
  let doctor = one(planned([location], linux_host)?, "xsh-doctor")?
  xsh_test.same_int("reason count", doctor.reasons.len(), 1)?
  xsh_test.same("reason path", doctor.reasons[0].path, location)?
  xsh_test.same("reason pattern", doctor.reasons[0].pattern, "tools/sync/*.xsh")
}

proc instruction_text_selects_every_test_that_pins_it() -> Result[Unit, Error] {
  let policy = ["decide", "orchestrate", "policy-generated", "instructions"]
  selects([
    Pin(path: "dotfiles/base/.agents/instructions/lean.md", ids: policy),
    Pin(path: "dotfiles/base/.agents/instructions/AGENTS.md", ids: policy),
    Pin(path: "dotfiles/base/.agents/instructions/lean.claude.md", ids: policy),
    Pin(path: "dotfiles/base/.agents/instructions/normal.claude.md", ids: policy),
    Pin(path: "dotfiles/base/.agents/instructions/bootstrap.md", ids: ["decide", "skills-campaign", "instructions", "policy-generated"]),
    Pin(path: "tools/policy/generate_core.xsh", ids: ["instructions", "policy-generated"]),
    Pin(path: "tools/policy/policy_cli.xsh", ids: ["instructions", "policy-generated"]),
    Pin(path: "dotfiles/base/.agents/skills/do/SKILL.md", ids: ["decide", "skills"]),
    Pin(path: "dotfiles/base/.agents/skills/orchestrate/SKILL.md", ids: ["decide", "orchestrate", "policy-generated", "pi-profile"]),
  ])
}

proc skill_edits_skip_the_fixture_machinery_checks() -> Result[Unit, Error] {
  let edited = ids_of(planned(["dotfiles/base/.agents/skills/do/SKILL.md"], linux_host)?)
  xsh_test.expect("skills-campaign" in edited, "a skill edit does not check the skill contents")?
  xsh_test.expect("skills-fixtures" not in edited, "a skill edit runs the fixture machinery checks")?
  selects([Pin(path: "dotfiles/skill_fixtures.xsh", ids: ["skills-campaign", "skills-fixtures"]),
           Pin(path: ".agents/skills/verify-usr/scripts/links-journey.sh", ids: ["skills-fixtures"])])
}

proc native_agent_and_adapter_changes_select_their_validators() -> Result[Unit, Error] {
  var pins = [
    Pin(path: "tools/checks/checks.xsh", ids: ["sync-checks"]),
    Pin(path: "tools/checks/tests/test.xsh", ids: ["sync-checks"]),
    Pin(path: "dotfiles/base/.copilot/settings.json", ids: ["orchestrate"]),
    Pin(path: "dotfiles/base/.copilot/agents/usr-scout.agent.md", ids: ["policy-generated", "orchestrate"]),
    Pin(path: "dotfiles/base/.gemini/config/agents/usr-scout.md", ids: ["policy-generated"]),
    Pin(path: "tools/policy/policy.generated.json", ids: ["orchestrate"]),
    Pin(path: "tools/policy/capabilities.xsh", ids: ["policy-generated", "policy-generator", "xsh-capabilities"]),
  ]
  for location in ["dotfiles/base/.copilot/copilot-instructions.md", "dotfiles/base/.config/devin/AGENTS.md",
                   "dotfiles/base/.config/muse/AGENTS.md", "dotfiles/base/.config/opencode/AGENTS.md", "dotfiles/base/.dsh/AGENTS.md", "dotfiles/base/.fx/AGENTS.md",
                   "dotfiles/base/.gemini/config/AGENTS.md", "dotfiles/base/.grok/AGENTS.md", "dotfiles/base/.pi/agent/AGENTS.md"] {
    pins = pins.push(Pin(path: location, ids: ["decide", "skills-campaign", "policy-generated", "orchestrate", "instructions"]))
  }
  selects(pins)
}

proc policy_source_changes_select_behavioral_policy_checks() -> Result[Unit, Error] {
  selects([Pin(path: "tools/policy/policy_data.xsh", ids: ["policy-generated", "policy-generator", "policy-pins", "policy-toggles", "bridge-pi-sdk", "bridge-native", "bridge-pi-host", "bridge-scope-check", "bridge-provider-access", "bridge-codex-worker", "bridge-fx-worker", "bridge-xfx-worker", "bridge-pi-worker", "bridge-stores", "bridge-fx-supervisors", "bridge-cli", "bridge-mcp", "bridge-worker", "bridge-routes", "bridge-effects", "bridge-records", "bridge-sessions", "pi-profile", "pi-provider-switches-sdk"])])
}

proc rename_contributes_old_and_new_paths() -> Result[Unit, Error] {
  let found = driver.parse_name_status("R100\0dotfiles/pk-test.xsh\0dotfiles/zz-new.py\0", "")
  xsh_test.expect(found == [driver.Change(path: "dotfiles/pk-test.xsh", deleted: true), driver.Change(path: "dotfiles/zz-new.py")], "the rename was parsed as something else")?
  let result = driver.plan(found, linux_host, no_shebang, registry)?
  xsh_test.expect("pk" in ids_of(result), "the old path did not select pk")?
  xsh_test.expect("dotfiles/zz-new.py" in result.unmapped, "the new path was mapped")?
  let pins = linter_pins()?
  let ruff = [item.argv for item in result.checks if item.check.id == "ruff"]
  xsh_test.expect(ruff == [["uvx", f"ruff@{pins.ruff}", "check", "dotfiles/zz-new.py"]], f"ruff ran as {json.encode(ruff)?}")
}

proc deletion_selects_area_checks_but_not_per_file_checks() -> Result[Unit, Error] {
  let result = driver.plan([driver.Change(path: "dotfiles/pk-test.xsh", deleted: true)], linux_host, no_shebang, registry)?
  xsh_test.expect("pk" in ids_of(result), "a deleted file did not select pk")?
  xsh_test.expect(!("ruff" in ids_of(result)), "a deleted file selected ruff")
}

proc untracked_paths_are_planned() -> Result[Unit, Error] {
  let found = driver.parse_name_status("", "tools/decide/new.txt\0")
  xsh_test.expect(found == [driver.Change(path: "tools/decide/new.txt")], "the untracked path was parsed as something else")?
  xsh_test.expect("decide" in ids_of(driver.plan(found, linux_host, no_shebang, registry)?), "an untracked file did not select decide")
}

proc unmapped_paths_are_reported() -> Result[Unit, Error] {
  let result = planned(["LICENSE", "tools/sync/sync_doctor.xsh"], linux_host)?
  xsh_test.expect(result.unmapped == ["LICENSE"], f"unmapped was {listed(result.unmapped)}")
}

proc lint_alone_does_not_cover_a_python_file() -> Result[Unit, Error] {
  let result = planned(["tools/zz/new.py"], linux_host)?
  subset("linters", ["ruff", "ty"], ids_of(result))?
  xsh_test.expect(result.unmapped == ["tools/zz/new.py"], f"unmapped was {listed(result.unmapped)}")
}

proc python_sources_and_tests_select_their_behavior_suites() -> Result[Unit, Error] {
  for pin in [Pair(path: "tools/usage/src/usage.xsh", id: "usage"), Pair(path: "dotfiles/usage-test.xsh", id: "usage"),
              Pair(path: "dotfiles/base/.local/bin/usage", id: "usage"), Pair(path: "tools/close-stale-prs/src/close_stale_prs.xsh", id: "close-stale-prs"),
              Pair(path: "dotfiles/close-stale-prs-test.xsh", id: "close-stale-prs"), Pair(path: "dotfiles/base/.local/bin/close-stale-prs", id: "close-stale-prs"),
              Pair(path: "tools/checks/checks.xsh", id: "sync-checks"), Pair(path: "tools/checks/check_driver.xsh", id: "sync-checks"),
              Pair(path: "tools/checks/check_registry.xsh", id: "sync-checks"), Pair(path: "tools/checks/tests/test.xsh", id: "sync-checks"),
              Pair(path: "tools/checks/tests/test.sh", id: "sync-checks"), Pair(path: "dotfiles/setup-kache-test.xsh", id: "setup-kache"),
              Pair(path: "tools/pi/tests/test_runtime_profiles.xsh", id: "pi-runtime-profiles")] {
    let result = planned([pin.path], linux_host)?
    xsh_test.expect(pin.id in ids_of(result), f"{pin.path} did not select {pin.id}")?
    xsh_test.expect(result.unmapped.is_empty(), f"{pin.path} is unmapped")?
  }
  Ok()
}

proc todo_parity_covers_xsh_tool_and_runtime() -> Result[Unit, Error] {
  for location in ["dotfiles/base/.local/bin/todo", "tools/todo/src/todo.xsh", "tools/todo/tests/fixtures/replay.json", "bootstrap/xsh-run",
                   "bootstrap/xsh-runtime.lock", "tools/sync/sync_json_text.xsh"] {
    let parity = one(planned([location], linux_host)?, "todo")?
    xsh_test.same(location, parity.argv.join(separator: " "), "sh tools/todo/tests/parity.sh")?
  }
  Ok()
}

proc platform_and_command_requirements_mark_checks_unrunnable() -> Result[Unit, Error] {
  let there = one(planned(["dotfiles/sbx-test.xsh"], linux_host)?, "sbx-live")?
  xsh_test.same("on Linux", there.skip ?? "", "requires darwin")?
  let here = one(planned(["dotfiles/sbx-test.xsh"], darwin_host)?, "sbx-live")?
  xsh_test.expect(here.skip == null, "sbx-live was skipped on darwin")
}

proc xsh_executor_and_runtime_changes_select_every_xsh_suite() -> Result[Unit, Error] {
  let everything = [@PER_PUSH_XSH, @SLOW_XSH]
  let sync_xsh = [id for id in everything if id.starts_with("xsh-")]
  for location in ["tools/sync/sync_host.xsh", "bootstrap/xsh-runtime.lock", "bootstrap/xsh-library.lock", "bootstrap/xsh-run", "bootstrap/xsh-library-run",
                   "tools/sync/test_runtime_driver.xsh"] {
    let expected = if location == "bootstrap/xsh-runtime.lock" or location == "bootstrap/xsh-run" { everything } else { sync_xsh }
    let result = planned([location], linux_host)?
    subset(location, expected, ids_of(result))?
    xsh_test.expect(result.unmapped.is_empty(), f"{location} is unmapped")?
    let skipped = [item.check.id for item in result.checks if item.skip != null and item.check.id in expected]
    same_set(f"{location}: skipped", skipped, SLOW_XSH)?
  }
  let fixture = ids_of(planned(["tools/sync/test_xsh_acquire.xsh"], linux_host)?)
  xsh_test.expect("xsh-acquire" in fixture, "the acquisition test module did not select its own check")?
  xsh_test.expect("xsh-json-text" in fixture, "the acquisition test module did not select the shared XSH suites")
}

proc each_xsh_test_module_selects_its_own_check() -> Result[Unit, Error] {
  for input in ["tools/sync/test_xsh_inventory_report.xsh", "tools/sync/tools.lock.json", "host/alpine/packages.txt",
                "host/alpine/packages-portable.txt", "host/macos/Brewfile", "dotfiles/base/.local/bin/ecount",
                "dotfiles/base/.config/ish/config.ish", "dotfiles/base/.config/xshi/config.ish"] {
    xsh_test.expect("xsh-inventory" in ids_of(planned([input], linux_host)?), f"{input} did not select inventory coverage")?
  }
  for pair in [Pair(path: "test_json_text.xsh", id: "xsh-json-text"), Pair(path: "test_xsh_host.xsh", id: "xsh-host"), Pair(path: "test_xsh_tools_pi.xsh", id: "xsh-tools-pi"),
               Pair(path: "test_links.xsh", id: "xsh-links"), Pair(path: "test_integration.xsh", id: "xsh-integration"), Pair(path: "test_xsh_acquire.xsh", id: "xsh-acquire"),
               Pair(path: "test_xsh_concurrency.xsh", id: "xsh-concurrency"), Pair(path: "test_xsh_bridges.xsh", id: "xsh-bridges")] {
    xsh_test.expect(pair.id in ids_of(planned([f"tools/sync/{pair.path}"], linux_host)?), f"{pair.path} did not select {pair.id}")?
  }
  var registered: List[Str] = []
  for item in registry {
    for word in item.argv { registered = registered.push(stem_of(word)) when item.xsh }
  }
  var present = ["test_json_text", "test_links", "test_integration"]
  for pattern in ["test_xsh_*.py", "test_xsh_*.xsh"] {
    for found in fp"{source}/tools/sync".glob(pattern)? {
      let name = stem_of(found.display())
      present = present.push(name) when name != "test_xsh_tools_journey"
    }
  }
  for name in present {
    xsh_test.expect(name in registered, f"{name} is not registered by an xsh check")?
  }
  Ok()
}

proc an_xsh_hosted_test_module_follows_its_launcher_harness_and_recordings() -> Result[Unit, Error] {
  for location in ["tools/sync/run-xsh.sh", "tools/sync/xsh_prepared.xsh", "tools/sync/test_xsh_capabilities.xsh", "tools/sync/fixtures/update"] {
    subset(location, ["xsh-prepared", "xsh-capabilities"], ids_of(planned([location], linux_host)?))?
  }
  xsh_test.same("xsh-capabilities argv", lookup("xsh-capabilities")?.argv.join(separator: " "), "sh tools/sync/run-xsh.sh test_xsh_capabilities")
}

proc a_replayed_module_follows_its_fixtures() -> Result[Unit, Error] {
  let replayed = REPLAYED_XSH |> sort() |> collect()
  for id in replayed {
    let words = lookup(id)?.argv
    var script = ""
    for word in words { script = stem_of(word) when script == "" and stem_of(word).starts_with("test_") }
    let recorded = planned([f"tools/sync/fixtures/{script}/Tests.test_a_case.json"], linux_host)?
    let selected = [name for name in ids_of(recorded) if name.starts_with("xsh-")]
    xsh_test.expect(selected == [id], f"{id}: recordings selected {listed(selected)}")?
    xsh_test.expect(recorded.unmapped.is_empty(), f"{id}: recordings are unmapped")?
  }
  Ok()
}

# Tracked Python test files with no registered check, each with its reason. Empty today.
const PY_TEST_EXCLUSIONS: List[Str] = []

proc every_python_test_file_is_registered() -> Result[Unit, Error] {
  let tracked = cd (source) { run.text git ls-files "*test_*.py" "*-test.py" }?
  for file in tracked.lines() {
    if file in PY_TEST_EXCLUSIONS { continue }
    let parent = Path(file).parent().display()
    var found = false
    for check in registry {
      if file in check.argv { found = true }
      if !found {
        for index in range(check.argv.len()) {
          if check.argv[index] == parent and index > 0 and check.argv[index - 1] in ["discover", "-s"] { found = true }
        }
      }
    }
    xsh_test.expect(found, f"{file} is not run by any registered check")?
  }
  Ok()
}

proc xsh_checks_are_unrunnable_without_the_runtime_and_slow_ones_never_resolve_it() -> Result[Unit, Error] {
  let directory = fresh("asked")?
  let host = driver.Host(platform: .Linux, commands: ALL_COMMANDS, xsh_unavailable: asking, has_actions_lock: no_lock)
  let result = env ({CHECKS_TEST_DIR: directory.display()}) { planned(["tools/sync/sync_host.xsh"], host)? }?
  var skips: Map[Str] = {}
  for item in result.checks { skips = skips.set(item.check.id, item.skip ?? "") }
  xsh_test.same("xsh-host", skips.get("xsh-host")?, "requires the pinned XSH runtime: no network")?
  xsh_test.same("xsh-bridges", skips.get("xsh-bridges")?, "slow; run `TMPDIR=\"$PWD/.work/tmp\" sh tools/sync/run-xsh.sh test_xsh_bridges` before merging")?
  xsh_test.same("xsh-lock", skips.get("xsh-lock")?, "requires the pinned XSH runtime: no network")?
  xsh_test.same("probes", contents(fp"{directory}/asked")?, "asked\n")?
  let other = env ({CHECKS_TEST_DIR: directory.display()}) { planned(["tools/decide/new.txt"], host)? }?
  xsh_test.expect([item for item in other.checks if item.check.xsh].is_empty(), "a change outside the xsh suites planned an xsh check")?
  xsh_test.same("probes after", contents(fp"{directory}/asked")?, "asked\n")
}

proc per_file_checks_expand_once_per_changed_script() -> Result[Unit, Error] {
  let result = driver.plan(changes_of(["a/one.sh", "dotfiles/base/.local/bin/pk", "dotfiles/base/.local/bin/pyshim", ".githooks/pre-push", "b/two.sh", "c/three.sh",
                                       "dotfiles/base/.agents/skills/instabox-move-repo/scripts/deps.sh", "tools/x/notes"]),
                           linux_host, head_of, registry)?
  let found = [item.argv.join(separator: " ") for item in result.checks if item.check.id == "shellcheck"] |> sort() |> collect()
  xsh_test.expect(found == [
    "shellcheck -S warning -e SC3013 -s sh .githooks/pre-push",
    "shellcheck -S warning -e SC3013 -s sh a/one.sh",
    "shellcheck -S warning -e SC3013 -s sh b/two.sh",
    "shellcheck -S warning -e SC3013 -s sh dotfiles/base/.local/bin/pk",
  ], f"shellcheck ran as {listed(found)}")
  let deps = [item.argv.join(separator: " ") for item in result.checks if item.check.id == "instabox-deps-shellcheck"]
  xsh_test.expect(deps == ["shellcheck -S warning -e SC3013 -s bash dotfiles/base/.agents/skills/instabox-move-repo/scripts/deps.sh"],
    f"instabox deps shellcheck ran as {listed(deps)}")
}

proc glob_patterns_follow_fnmatch() -> Result[Unit, Error] {
  let area = reg.Area(label: "fake")
  let globs = reg.Check(id: "globs", areas: [area], argv: ["true"], covers: ["a?c.txt", "[!x]y.md", "[ab].c", "dir/*.sh", "*.toml", "t[", "w.+(1)"])
  let result = driver.plan(changes_of(["abc.txt", "abbc.txt", "zy.md", "xy.md", "a.c", "c.c", "dir/s.sh", "dir/sub/s.sh", "deep/x.toml", "t[", "w.+(1)", "wx"]),
                           linux_host, no_shebang, [globs])?
  let selected = [reason.path for reason in result.checks[0].reasons]
  xsh_test.same("selected paths", selected.join(separator: ","), "abc.txt,zy.md,a.c,dir/s.sh,dir/sub/s.sh,deep/x.toml,t[,w.+(1)")?
  xsh_test.same("unmapped", result.unmapped.join(separator: ","), "abbc.txt,c.c,wx,xy.md")
}

type Suite = {code: Int, out: Str, err: Str}

proc discard(text: Str) -> Result[Unit, Error] { Ok() }

let quiet = driver.Sink(out: discard, err: discard)

pure fake(id: Str, script: Str) -> reg.Check {
  reg.Check(id: id, areas: [reg.Area(label: "fake")], argv: ["sh", "-c", script], covers: [])
}

proc suite_of(name: Str, selected: List[reg.Check], host: driver.Host, jobs: Int) -> Result[Suite, Error] {
  let directory = fresh(name)?
  let code = env ({CHECKS_TEST_DIR: directory.display()}) { driver.run_suite(source, selected, host, jobs, sink)? }?
  Ok(Suite(code: code, out: contents(fp"{directory}/out")?, err: contents(fp"{directory}/err")?))
}

pure before_duration(line: Str) -> Str {
  line.split(" (")[0]
}

proc summary_of(err: Str) -> List[Str] {
  var found: List[Str] = []
  var seen = false
  for line in err.lines() {
    found = found.push(line) when seen
    seen = true when line == "suite summary:"
  }
  found
}

proc each_lookup(ids: List[Str]) -> Result[List[reg.Check], Error] {
  driver.by_id(registry, ids)
}

proc suite_lists_each_registered_check_once() -> Result[Unit, Error] {
  var seen: Map[Bool] = {}
  for id in reg.SUITE {
    xsh_test.expect(!(id in seen), f"{id} is listed twice in the suite")?
    seen = seen.set(id, true)
  }
  var commands: Map[Bool] = {}
  for item in each_lookup(reg.SUITE)? {
    let text = item.argv.join(separator: " ")
    xsh_test.expect(!(text in commands), f"{item.id} repeats the command of another suite check")?
    commands = commands.set(text, true)
  }
  Ok()
}

proc python_linters_run_at_the_versions_in_the_pin_file() -> Result[Unit, Error] {
  var pins: Map[Str] = {}
  for line in fp"{source}/bootstrap/python-lint.pin".read_lines()? {
    let words = line.fields()
    pins = pins.set(words[0], words[1]) when words.len() == 2
  }
  xsh_test.same("pinned tools", pins.keys().join(separator: ","), "ruff,ty")?
  var runners: Map[Bool] = {}
  for item in registry {
    runners = runners.set(f"{item.argv[0]} {item.argv[1]}", true) when item.argv[0] == "uvx"
  }
  xsh_test.same("uvx runners", runners.keys().join(separator: ","), f"uvx ruff@{pins.get("ruff")?},uvx ty@{pins.get("ty")?}")
}

proc lint_script_runs_ruff_at_the_pinned_version() -> Result[Unit, Error] {
  let pins = linter_pins()?
  let directory = fresh("lint-pin")?
  let bins = fp"{directory}/bin"
  bins.mkdir(parents: true)?
  let log = fp"{directory}/uvx.log"
  fp"{bins}/shellcheck".write("#!/bin/sh\nexit 0\n")?
  fp"{bins}/uvx".write("#!/bin/sh\nprintf \"%s\\n\" \"$*\" > " + log.display() + "\n")?
  fp"{bins}/shellcheck".chmod(0o755)?
  fp"{bins}/uvx".chmod(0o755)?
  let search = bins.display() + ":" + (env.get("PATH") ?? "")
  let ran = env ({PATH: search}) { cd (source) { run.capture --text sh lint }? }?
  xsh_test.expect(ran.status.ok, "lint failed with fake linters")?
  xsh_test.expect(contents(log)?.starts_with(f"ruff@{pins.ruff} check --no-cache "), "lint did not run ruff at the pinned version")
}

proc make_test_runs_the_suite_and_nothing_else() -> Result[Unit, Error] {
  var recipe: List[Str] = []
  var inside = false
  var done = false
  for line in fp"{source}/Makefile".read_lines()? {
    if inside and !done {
      if line.starts_with("\t") { recipe = recipe.push(line.trim()) } else { done = true }
    }
    inside = true when line.starts_with("test:") and !inside
  }
  xsh_test.expect(recipe == ["@sh sync check"], f"the test recipe was {listed(recipe)}")
}

proc ci_runs_the_suite_and_the_checks_for_the_changed_files() -> Result[Unit, Error] {
  let workflow = fp"{source}/.github/workflows/ci.yml".read_text()?
  let from = workflow.find("\n  ubuntu:") ?? -1
  let to = workflow.find("\n  macos:") ?? -1
  xsh_test.expect(from >= 0 and to > from, "ci.yml has no ubuntu job before the macos job")?
  let ubuntu = workflow[from..to]
  let begin = ubuntu.find("- name: Run the suite and the checks for the changed files") ?? -1
  xsh_test.expect(begin >= 0, "the step that runs the checks is missing")?
  let step = ubuntu[begin..ubuntu.byte_len()].split("\n\n")[0]
  xsh_test.expect(!("if:" in step), "the step does not run on every shard and event")?
  xsh_test.expect("tools/checks/checks.xsh -- \"$MODE\" --base HEAD^1 --shard \"$SHARD\"" in step, "the step does not check the changed files against HEAD^1")?
  xsh_test.expect(r"SHARD: ${{ matrix.shard }}/${{ strategy.job-total }}" in step, "the shard count is not the number of jobs")?
  xsh_test.expect(r"fetch-depth: ${{ matrix.shard == 1 && '0' || '2' }}" in ubuntu, "the pin shard needs full history and every other shard needs HEAD^1")?
  let pin_step = ubuntu.split("Require the hook release to match the proposed merge")[1].split("\n\n")[0]
  xsh_test.expect("if: matrix.shard == 1" in pin_step and "USR_HOOK_REQUIRE_PIN: \"1\"" in pin_step and
    "tools/checks/checks.xsh -- --only usr-hook-release" in pin_step, "the shard with full history must reject hook drift")?
  xsh_test.expect(r"MODE: ${{ (needs.changes.result != 'success' || fromJSON(needs.changes.outputs.groups).suite) && '--full' || '--changed' }}" in step, "the suite is skipped without a successful path filter")?
  let shards = ubuntu.split("shard: ")[1].split("\n")[0]
  xsh_test.expect(shards.starts_with(r"${{ fromJSON((needs.changes.result != 'success' || fromJSON(needs.changes.outputs.groups).suite) && '["), "the shards do not follow the path filter")?
  let listed_shards = shards.split("'[")[1].split("]'")[0].split(", ")
  xsh_test.same("shards", listed_shards.join(separator: ","), [f"{index + 1}" for index in range(listed_shards.len())].join(separator: ","))
}

proc the_pi_workflow_runs_every_shard_on_each_host() -> Result[Unit, Error] {
  let workflow = fp"{source}/.github/workflows/pi-offline-verify.yml".read_text()?
  xsh_test.expect("sh sync check --shard \"$SHARD\"" in workflow and r"SHARD: ${{ matrix.shard }}" in workflow, "the suite does not run the matrix shard")?
  let rows = [line.trim() for line in workflow.lines() if line.trim().starts_with("- { os:")]
  xsh_test.same("matrix", rows.join(separator: "\n"), [
    "- { os: ubuntu-26.04, shard: 1/1 }",
    "- { os: xcode-27, shard: 1/2 }",
    "- { os: xcode-27, shard: 2/2 }",
  ].join(separator: "\n"))
}

proc every_check_runs_in_exactly_one_shard() -> Result[Unit, Error] {
  let suite = each_lookup(reg.SUITE)?
  let planned_checks = driver.plan(changes_of(["bootstrap/xsh-run", "a/one.sh", "b/two.sh"]), linux_host, head_of, registry)?.checks
  let whole = driver.with_suite(suite, planned_checks)
  let wanted = [check.argv.join(separator: " ") for check in whole] |> sort() |> collect()
  var unique: Map[Bool] = {}
  for command in wanted { unique = unique.set(command, true) }
  xsh_test.same_int("distinct commands", unique.len(), wanted.len())?
  for command in [check.argv.join(separator: " ") for check in suite] + [item.argv.join(separator: " ") for item in planned_checks if item.skip == null] {
    xsh_test.expect(command in unique, f"{command} is not run")?
  }
  for count in [1, 2, 4, 7] {
    var found: List[Str] = []
    for index in range(count) {
      found = found + [check.argv.join(separator: " ") for check in driver.in_shard(whole, driver.shard_of(f"{index + 1}/{count}")?)]
    }
    xsh_test.expect((found |> sort() |> collect()) == wanted, f"{count} shards do not run every check once")?
  }
  Ok()
}

proc shards_balance_recorded_costs_and_start_the_costliest_first() -> Result[Unit, Error] {
  let suite = each_lookup(reg.SUITE)?
  var costs: List[Int] = []
  for index in range(3) {
    let mine = [reg.cost(check.id) for check in driver.in_shard(suite, driver.shard_of(f"{index + 1}/3")?)]
    for at in range(mine.len() - 1) { xsh_test.expect(mine[at] >= mine[at + 1], "a cheaper check starts first")? }
    var sum = 0
    for value in mine { sum += value }
    costs = costs.push(sum)
  }
  let ordered = costs |> sort() |> collect()
  xsh_test.expect(ordered[2] - ordered[0] <= ordered[0] / 10, f"unbalanced shards: {json.encode(costs)?}")?
  for id in reg.costed() { let _ = lookup(id)? }
  Ok()
}

proc a_shard_is_a_position_within_a_count() -> Result[Unit, Error] {
  for bad in ["", "0/2", "3/2", "1", "1/0", "a/b", "1/2/3", "-1/2", "01/2"] {
    xsh_test.expect(driver.shard_of(bad) is Err(_), f"--shard {bad} was accepted")?
  }
  Ok()
}

proc a_dsh_launcher_change_selects_the_dsh_check() -> Result[Unit, Error] {
  xsh_test.expect("dsh" in ids_of(planned(["dotfiles/base/.local/bin/dsh"], linux_host)?), "a dsh launcher change did not select dsh")?
  xsh_test.expect(!("dsh" in reg.SUITE), "dsh is in the suite")
}

proc registry_ids_are_unique_and_suite_entries_exist() -> Result[Unit, Error] {
  var known: Map[reg.Check] = {}
  for item in registry { known = known.set(item.id, item) }
  xsh_test.same_int("registry size", known.len(), registry.len())?
  var xsh_in_suite: List[Str] = []
  for id in reg.SUITE {
    let item = known.get(id)?
    xsh_test.expect(!item.per_file, f"{id} is per-file and in the suite")?
    xsh_test.expect(!item.slow, f"{id} is slow and in the suite")?
    xsh_in_suite = xsh_in_suite.push(id) when item.xsh
  }
  same_set("xsh checks in the suite", xsh_in_suite, PER_PUSH_XSH)?
  same_set("slow checks", [item.id for item in registry if item.slow], ["bridge-fx", @SLOW_XSH])
}

proc suite_skips_xsh_checks_without_the_runtime_and_runs_the_rest() -> Result[Unit, Error] {
  let skipped = reg.Check(id: "fake-xsh", areas: [reg.Area(label: "fake")], argv: ["sh", "-c", "exit 3"], covers: [], xsh: true)
  let offline_host = driver.Host(platform: .Linux, commands: ALL_COMMANDS, xsh_unavailable: offline, has_actions_lock: no_lock)
  let ran = suite_of("suite-skip", [skipped, fake("fake", "true")], offline_host, 2)?
  xsh_test.same_int("exit code", ran.code, 0)?
  xsh_test.same("output", ran.out, "skipped fake-xsh: requires the pinned XSH runtime: no network\n")?
  let wanting = reg.Check(id: "fake-needs", areas: [reg.Area(label: "fake")], argv: ["sh", "-c", "exit 3"], covers: [], needs: ["shellcheck"])
  let bare_host = driver.Host(platform: .Linux, commands: ["node"], xsh_unavailable: available, has_actions_lock: no_lock)
  let bare = suite_of("suite-skip-needs", [wanting, fake("fake", "true")], bare_host, 2)?
  xsh_test.same_int("exit code without the command", bare.code, 0)?
  xsh_test.same("output without the command", bare.out, "skipped fake-needs: requires shellcheck on PATH\n")?
  let equipped = suite_of("suite-run-needs", [wanting], linux_host, 1)?
  xsh_test.same_int("exit code with the command", equipped.code, 1)
}

proc suite_runs_every_check_after_a_failure_and_summarises_durations() -> Result[Unit, Error] {
  let directory = fresh("suite-after-failure")?
  let marker = fp"{directory}/ran"
  let ran = suite_of("suite-after-failure-run", [fake("fake-bad", "exit 3"), fake("fake-after", "touch " + marker.display()), fake("fake-last", "true")], linux_host, 3)?
  xsh_test.same_int("exit code", ran.code, 1)?
  xsh_test.expect(marker.exists()?, "the check after the failure did not run")?
  let summary = summary_of(ran.err)
  xsh_test.same("summary", [before_duration(line) for line in summary].join(separator: "|"), "  fake-bad: exit 3|  fake-after: exit 0|  fake-last: exit 0|suite failed: fake-bad")?
  let timing = regex.compile("\\([0-9]+\\.[0-9]{2}s\\)$")?
  for line in summary[0..3] {
    xsh_test.expect(timing.matches(line), f"no duration on: {line}")?
  }
  xsh_test.expect("check failed: fake-bad: " in ran.err, "the failure was not reported")
}

proc suite_runs_independent_checks_concurrently() -> Result[Unit, Error] {
  let directory = fresh("suite-concurrent")?
  let place = directory.display()
  let ran = suite_of("suite-concurrent-run", [fake("fake-a", meet(place, "a", "b")), fake("fake-b", meet(place, "b", "c")), fake("fake-c", meet(place, "c", "a"))], linux_host, 3)?
  xsh_test.same_int(f"exit code with errors {ran.err}", ran.code, 0)
}

pure meet(place: Str, mine: Str, other: Str) -> Str {
  "touch " + place + "/" + mine + "; i=0; while [ ! -e " + place + "/" + other + " ] && [ $i -lt 300 ]; do sleep 0.1; i=$(expr $i + 1); done; test -e " + place + "/" + other
}

pure alone(place: Str, name: Str) -> Str {
  "mkdir " + place + "/" + name + "; sleep 0.2; test \"$(ls " + place + " | wc -l | tr -d ' ')\" = 1; status=$?; rmdir " + place + "/" + name + "; exit $status"
}

proc suite_checks_get_the_default_sigpipe_action() -> Result[Unit, Error] {
  process.set_signal_action("PIPE", "ignore")?
  let ran = suite_of("suite-sigpipe", [fake("fake-pipe", "yes | head -n 1 > /dev/null")], linux_host, 1)?
  xsh_test.same_int(f"exit code with errors {ran.err}", ran.code, 0)?
  xsh_test.expect(!("Broken pipe" in ran.out) and !("Broken pipe" in ran.err), f"a check inherited an ignored SIGPIPE: {ran.out}{ran.err}")
}

proc suite_job_limit_bounds_concurrency() -> Result[Unit, Error] {
  let directory = fresh("suite-bounded")?
  let place = directory.display()
  let ran = suite_of("suite-bounded-run", [fake("fake-a", alone(place, "a")), fake("fake-b", alone(place, "b")), fake("fake-c", alone(place, "c"))], linux_host, 1)?
  xsh_test.same_int(f"exit code with errors {ran.err}", ran.code, 0)
}

pure lines_of(name: Str) -> Str {
  "for n in 1 2 3; do echo " + name + "$n; sleep 0.05; done"
}

proc suite_keeps_each_checks_output_together_and_summarises_in_suite_order() -> Result[Unit, Error] {
  let ran = suite_of("suite-output", [fake("fake-slow", "sleep 0.5; " + lines_of("s")), fake("fake-fast", lines_of("f"))], linux_host, 2)?
  xsh_test.same_int("exit code", ran.code, 0)?
  xsh_test.expect("== fake-slow\ns1\ns2\ns3\n" in ran.out, f"slow output was split: {ran.out}")?
  xsh_test.expect("== fake-fast\nf1\nf2\nf3\n" in ran.out, f"fast output was split: {ran.out}")?
  xsh_test.expect((ran.out.find("== fake-fast") ?? 0) < (ran.out.find("== fake-slow") ?? 0), "the fast check did not print first")?
  xsh_test.same("summary", [before_duration(line) for line in summary_of(ran.err)].join(separator: "|"), "  fake-slow: exit 0|  fake-fast: exit 0")
}

proc suite_job_count_comes_from_the_environment_or_the_cpu_count() -> Result[Unit, Error] {
  xsh_test.same_int("explicit", driver.suite_jobs("3", 7)?, 3)?
  xsh_test.same_int("cpu count", driver.suite_jobs("", 7)?, 7)?
  xsh_test.same_int("one cpu", driver.suite_jobs("", 1)?, 1)?
  for bad in ["0", "-1", "two", "1.5"] {
    xsh_test.expect(driver.suite_jobs(bad, 7) is Err(_), f"SYNC_CHECK_JOBS={bad} was accepted")?
  }
  Ok()
}

proc docs_render_is_deterministic_and_check_detects_drift() -> Result[Unit, Error] {
  let root = fresh("checks-docs")?
  let doc = fp"{root}/docs/development.md"
  doc.parent().mkdir(parents: true)?
  doc.write("intro — café\n\n<!-- checks:begin -->\nstale\n<!-- checks:end -->\n\noutro\n")?
  xsh_test.same_int("stale check", driver.docs(root, registry, true, quiet)?, 1)?
  xsh_test.expect("stale" in doc.read_text()?, "the check rewrote the file")?
  xsh_test.same_int("rewrite", driver.docs(root, registry, false, quiet)?, 0)?
  let first = doc.read_text()?
  xsh_test.expect(first.starts_with("intro — café\n\n<!-- checks:begin -->\n") and first.ends_with("\noutro\n"), "the prose around the table changed")?
  xsh_test.same_int("current check", driver.docs(root, registry, true, quiet)?, 0)?
  xsh_test.same("idempotent", driver.render_doc(first, registry)?, first)
}

proc docs_reject_missing_or_duplicate_markers() -> Result[Unit, Error] {
  xsh_test.expect(driver.render_doc("no markers", registry) is Err(_), "a document without markers was accepted")?
  xsh_test.expect(driver.render_doc("<!-- checks:begin --><!-- checks:end --><!-- checks:begin --><!-- checks:end -->", registry) is Err(_), "duplicate markers were accepted")?
  xsh_test.expect(driver.render_doc("<!-- checks:end --><!-- checks:begin -->", registry) is Err(_), "reversed markers were accepted")
}

proc repository_docs_are_current() -> Result[Unit, Error] {
  xsh_test.same_int("docs drift", driver.docs(source, registry, true, quiet)?, 0)
}

proc a_stale_docs_check_names_the_command_that_fixes_it() -> Result[Unit, Error] {
  let root = fresh("checks-docs-stale")?
  let doc = fp"{root}/docs/development.md"
  doc.parent().mkdir(parents: true)?
  doc.write("<!-- checks:begin -->\nstale\n<!-- checks:end -->\n")?
  let directory = fresh("checks-docs-stale-sink")?
  let code = env ({CHECKS_TEST_DIR: directory.display()}) { driver.docs(root, registry, true, sink)? }?
  xsh_test.same_int("exit code", code, 1)?
  xsh_test.same("message", contents(fp"{directory}/err")?, "docs/development.md is stale; run sh sync check docs\n")
}

proc the_command_line_rejects_what_it_does_not_define() -> Result[Unit, Error] {
  for words in [["--bogus"], ["--json"], ["--base", "HEAD"], ["--plan", "--changed"], ["--base"], ["--full", "--json"], ["--full", "--changed"], ["--shard"], ["--shard", "3/2"], ["--changed", "--shard", "1/2"], ["docs", "extra"], ["docs", "--check", "--check"],
                ["--only"], ["--only", ""], ["--only", "nope"], ["--only", "shellcheck"], ["--only", "xfx-adoption", "--json"], ["--plan", "--only", "xfx-adoption"], ["--only", "xfx-adoption", "--shard", "1/2"], ["--changed", "--only", "xfx-adoption"],
                ["--full", "--only", "xfx-adoption"], ["--only", "xfx-adoption", "--base", "HEAD"]] {
    xsh_test.expect(driver.drive(words, source, quiet) is Err(_), f"{listed(words)} was accepted")?
  }
  Ok()
}

proc only_runs_the_named_checks() -> Result[Unit, Error] {
  let directory = fresh("checks-only")?
  let recorded = driver.Sink(out: capture_out, err: capture_err)
  let once = env ({CHECKS_TEST_DIR: directory.display()}) { driver.drive(["--only", "policy-generated,policy-generated"], source, recorded)? }?
  xsh_test.same_int("a repeated id exits 0", once, 0)?
  let out_text = contents(fp"{directory}/out")?
  let headings = [line for line in out_text.lines() if line == "== policy-generated"]
  xsh_test.expect(headings.len() <= 1, f"policy-generated ran {headings.len()} times")?
  let err_text = contents(fp"{directory}/err")?
  let summaries = [before_duration(line.trim()) for line in summary_of(err_text)]
  xsh_test.same("a repeated id runs once", summaries.join(separator: ","), "policy-generated: exit 0")?
  let directory2 = fresh("checks-only-two")?
  let both = env ({CHECKS_TEST_DIR: directory2.display()}) { driver.drive(["--only", "policy-generated,policy-pins"], source, recorded)? }?
  xsh_test.same_int("two checks exit 0", both, 0)?
  let err_both = contents(fp"{directory2}/err")?
  let both_summaries = [before_duration(line.trim()) for line in summary_of(err_both)]
  xsh_test.same("two checks run in order", both_summaries.join(separator: ","), "policy-generated: exit 0,policy-pins: exit 0")?
  Ok()
}

proc the_docs_command_checks_the_repository_table() -> Result[Unit, Error] {
  xsh_test.same_int("docs --check", driver.drive(["docs", "--check"], source, quiet)?, 0)
}

proc git_out(directory: Path, words: List[Str]) -> Result[Str, Error] {
  let found = cd (directory) { run.text git @words }?
  Ok(found)
}

proc git_run(directory: Path, words: List[Str]) -> Result[Unit, Error] {
  let _ = git_out(directory, words)?
  Ok()
}

proc commit_all(directory: Path, message: Str) -> Result[Str, Error] {
  git_run(directory, ["commit", "-qm", message])?
  Ok(git_out(directory, ["rev-parse", "HEAD"])?.trim())
}

proc repository(name: Str) -> Result[Path, Error] {
  let root = fresh(name)?
  git_run(root, ["init", "-q"])?
  git_run(root, ["config", "user.email", "t@example.invalid"])?
  git_run(root, ["config", "user.name", "t"])?
  git_run(root, ["config", "commit.gpgsign", "false"])?
  fp"{root}/a.txt".write("one\n")?
  git_run(root, ["add", "a.txt"])?
  let _ = commit_all(root, "init")?
  Ok(root)
}

pure covering_a(id: Str, script: Str) -> reg.Check {
  reg.Check(id: id, areas: [reg.Area(label: "fake")], argv: ["sh", "-c", script], covers: ["a.txt"])
}

proc changed_run(root: Path, selected: List[reg.Check], jobs: Int, as_json: Bool, directory: Path) -> Result[Int, Error] {
  env ({CHECKS_TEST_DIR: directory.display()}) { driver.run_changed(root, [], as_json, selected, jobs, sink)? }
}

proc results_record_exit_code_head_and_tree_fingerprint() -> Result[Unit, Error] {
  let root = repository("checks-run-results")?
  let good = covering_a("ok", "true")
  let bad = covering_a("bad", "echo boom; exit 3")
  let first = driver.execute(root, good, good.argv)?
  let failed = driver.execute(root, bad, bad.argv)?
  xsh_test.same_int("passing exit code", first.exit_code, 0)?
  xsh_test.same_int("failing exit code", failed.exit_code, 3)?
  xsh_test.same("output tail", failed.output_tail, "boom\n")?
  xsh_test.same("head", first.head, git_out(root, ["rev-parse", "HEAD"])?.trim())?
  xsh_test.same("same tree", first.tree_fingerprint, failed.tree_fingerprint)?
  fp"{root}/a.txt".write("two\n")?
  let later = driver.execute(root, good, good.argv)?
  xsh_test.expect(first.tree_fingerprint != later.tree_fingerprint, "an edit did not change the tree fingerprint")
}

proc changed_reads_staged_unstaged_untracked_and_base_commits() -> Result[Unit, Error] {
  let root = repository("checks-run-changed")?
  fp"{root}/b.txt".write("b\n")?
  git_run(root, ["add", "b.txt"])?
  let _ = commit_all(root, "b")?
  fp"{root}/a.txt".write("changed\n")?
  fp"{root}/c.txt".write("staged\n")?
  git_run(root, ["add", "c.txt"])?
  fp"{root}/d.txt".write("untracked\n")?
  git_run(root, ["mv", "b.txt", "e.txt"])?
  let working = driver.changed(root, [])?
  xsh_test.expect(working == [driver.Change(path: "a.txt"), driver.Change(path: "b.txt", deleted: true), driver.Change(path: "c.txt"), driver.Change(path: "d.txt"),
                              driver.Change(path: "e.txt")], "the working-tree changes were read as something else")?
  let since = [item.path for item in driver.changed(root, ["HEAD~1"])?]
  xsh_test.same("since the first commit", since.join(separator: ","), "a.txt,b.txt,c.txt,d.txt,e.txt")
}

proc commit_file(root: Path, name: Str, text: Str) -> Result[Str, Error] {
  fp"{root}/{name}".write(text)?
  git_run(root, ["add", name])?
  commit_all(root, name)
}

proc changed_from_several_bases_keeps_paths_that_differ_from_all() -> Result[Unit, Error] {
  let root = repository("checks-run-bases")?
  let trunk = git_out(root, ["rev-parse", "--abbrev-ref", "HEAD"])?.trim()
  git_run(root, ["checkout", "-qb", "lane"])?
  let lane = commit_file(root, "l.txt", "lane\n")?
  git_run(root, ["checkout", "-q", trunk])?
  let main = commit_file(root, "m.txt", "main\n")?
  git_run(root, ["checkout", "-q", "lane"])?
  git_run(root, ["merge", "-q", "--no-edit", main])?
  xsh_test.expect(driver.changed(root, [lane, main])?.is_empty(), "a merge of both bases differed from both")?
  let _ = commit_file(root, "a.txt", "lane edit\n")?
  xsh_test.expect(driver.changed(root, [lane, main])? == [driver.Change(path: "a.txt")], "only the lane edit should differ from both bases")?
  let from_lane = [item.path for item in driver.changed(root, [lane])?]
  xsh_test.same("from the lane alone", from_lane.join(separator: ","), "a.txt,m.txt")
}

proc changed_reuses_a_pass_on_the_same_tree_and_reruns_failures() -> Result[Unit, Error] {
  let root = repository("checks-run-reuse")?
  let directory = fresh("checks-reuse-sink")?
  let log = fp"{fresh("checks-reuse-log")?}/log"
  let selected = [covering_a("ok", "echo ok >> " + log.display()), covering_a("bad", "echo bad >> " + log.display() + "; exit 1")]
  fp"{root}/a.txt".write("two\n")?
  xsh_test.same_int("first run", changed_run(root, selected, 1, false, directory)?, 1)?
  xsh_test.same_int("second run", changed_run(root, selected, 1, false, directory)?, 1)?
  xsh_test.same("runs", contents(log)?.fields().join(separator: " "), "ok bad bad")?
  xsh_test.expect("ok: exit 0 (passed on this tree before)" in contents(fp"{directory}/out")?, "the reused pass was not reported")?
  fp"{root}/a.txt".write("three\n")?
  let _ = changed_run(root, selected, 1, false, directory)?
  xsh_test.same("runs after an edit", contents(log)?.fields().join(separator: " "), "ok bad bad ok bad")
}

proc changed_does_not_cache_a_pass_after_an_edit_during_the_check() -> Result[Unit, Error] {
  let root = repository("checks-run-mid-check-edit")?
  let directory = fresh("checks-mid-check-edit-sink")?
  let once = fp"{fresh("checks-mid-check-edit-gate")?}/once"
  let selected = [reg.Check(id: "edited", areas: [], argv: ["sh", "-c",
    r"""if test ! -e "$1"; then touch "$1"; printf 'good\n' > a.txt; fi; test "$(cat a.txt)" = good""", "check", once.display()], covers: ["a.txt"])]
  let value = fp"{root}/a.txt"
  value.write("bad\n")?
  let before = driver.fingerprint(root)?
  xsh_test.same_int("first run", changed_run(root, selected, 1, false, directory)?, 0)?
  xsh_test.same("changed while running", value.read_text()?, "good\n")?
  value.write("bad\n")?
  xsh_test.same("restored original tree", driver.fingerprint(root)?, before)?
  xsh_test.same_int("restored bad input must rerun and fail", changed_run(root, selected, 1, false, directory)?, 1)?
  xsh_test.expect(!fp"{root}/.git/sync-check-passes".exists()?, "a changed or failing check published a cache marker")?
  xsh_test.expect("not caching edited: checkout changed during the check" in contents(fp"{directory}/err")?, "the changed tree was not reported")
}

proc changed_does_not_cache_when_the_post_check_fingerprint_fails() -> Result[Unit, Error] {
  let root = repository("checks-run-post-fingerprint-error")?
  let directory = fresh("checks-post-fingerprint-error-sink")?
  let support = fresh("checks-post-fingerprint-error-bin")?
  let stop = fp"{support}/stop"
  let real_git = process.which("git")?.display()
  fp"{support}/git".write(r"""#!/bin/sh
if test -f "$CHECKS_FINGERPRINT_STOP" && test "$3" = status; then
    printf '%s\n' 'fixture fingerprint failure' >&2
    exit 42
fi
exec "$CHECKS_REAL_GIT" "$@"
""", mode: 0o755)?
  fp"{root}/a.txt".write("two\n")?
  let selected = [reg.Check(id: "ok", areas: [], argv: ["sh", "-c", "touch \"$CHECKS_FINGERPRINT_STOP\""], covers: ["a.txt"])]
  let search = support.display() + ":" + (env.get("PATH") ?? "")
  let code = env ({PATH: search, CHECKS_FINGERPRINT_STOP: stop.display(), CHECKS_REAL_GIT: real_git}) {
    changed_run(root, selected, 1, false, directory)?
  }?
  xsh_test.same_int("the passing command retains its exit status", code, 0)?
  xsh_test.expect("ok: exit 0" in contents(fp"{directory}/out")?, "the passing command was not reported")?
  xsh_test.expect(!fp"{root}/.git/sync-check-passes".exists()?, "the failed post-check fingerprint published a cache marker")?
  xsh_test.expect("not caching ok: cannot fingerprint checkout after the check" in contents(fp"{directory}/err")?, "the fingerprint failure was not reported")
}

proc changed_runs_independent_checks_at_the_same_time() -> Result[Unit, Error] {
  let root = repository("checks-run-meet")?
  let directory = fresh("checks-meet-sink")?
  let place = fresh("checks-meet")?.display()
  let selected = [covering_a("one", meet_forever(place, "one", "two")), covering_a("two", meet_forever(place, "two", "one"))]
  fp"{root}/a.txt".write("two\n")?
  xsh_test.same_int("exit code", changed_run(root, selected, 2, false, directory)?, 0)?
  xsh_test.same("output", contents(fp"{directory}/out")?, "one: exit 0\ntwo: exit 0\n")
}

pure meet_forever(place: Str, mine: Str, other: Str) -> Str {
  "touch " + place + "/" + mine + "; i=0; while [ ! -e " + place + "/" + other + " ]; do i=$(expr $i + 1); [ $i -gt 100 ] && exit 1; sleep 0.1; done"
}

proc changed_starts_the_costliest_check_first() -> Result[Unit, Error] {
  let root = repository("checks-run-costly-first")?
  let directory = fresh("checks-costly-first-sink")?
  let log = fp"{fresh("checks-costly-first-log")?}/log"
  let selected = [covering_a("cheapone", "echo cheap >> " + log.display()), covering_a("swarm", "echo swarm >> " + log.display())]
  fp"{root}/a.txt".write("two\n")?
  xsh_test.same_int("exit code", changed_run(root, selected, 1, false, directory)?, 0)?
  xsh_test.same("start order", contents(log)?.fields().join(separator: " "), "swarm cheap")?
  xsh_test.same("output", contents(fp"{directory}/out")?, "cheapone: exit 0\nswarm: exit 0\n")
}

proc changed_reports_progress_on_stderr_as_checks_finish() -> Result[Unit, Error] {
  let root = repository("checks-run-progress")?
  let directory = fresh("checks-progress-sink")?
  let selected = [covering_a("one", "true"), covering_a("two", "true")]
  fp"{root}/a.txt".write("two\n")?
  xsh_test.same_int("exit code", changed_run(root, selected, 2, false, directory)?, 0)?
  xsh_test.same("output", contents(fp"{directory}/out")?, "one: exit 0\ntwo: exit 0\n")?
  let lines = contents(fp"{directory}/err")?.lines()
  xsh_test.same("first line", lines[0], "checks: running 2 of 2 checks with 2 workers")?
  let progress = [line for line in lines[1..lines.len()] if line.starts_with("checks: [")]
  xsh_test.same_int("progress lines", progress.len(), 2)?
  let counts = [line.split("[")[1].split("/")[0] for line in progress] |> sort() |> collect()
  xsh_test.same("counts", counts.join(separator: ","), "1,2")?
  xsh_test.expect([line for line in progress if "one: exit 0" in line].len() == 1, "one was not reported")?
  xsh_test.expect([line for line in progress if "two: exit 0" in line].len() == 1, "two was not reported")
}

proc a_cancelled_staged_change_is_planned_and_reported() -> Result[Unit, Error] {
  let root = repository("checks-run-cancelled")?
  let sample = fp"{root}/sample.py"
  sample.write("original\n")?
  git_run(root, ["add", "sample.py"])?
  let _ = commit_all(root, "sample")?
  sample.write("staged\n")?
  git_run(root, ["add", "sample.py"])?
  sample.write("original\n")?
  xsh_test.expect(driver.Change(path: "sample.py") in driver.changed(root, [])?, "the cancelled staged change was not planned")?
  let directory = fresh("checks-cancelled-sink")?
  xsh_test.same_int("json plan", env ({CHECKS_TEST_DIR: directory.display()}) { driver.show_plan(root, [], true, registry, sink)? }?, 0)?
  let shown = json.decode(contents(fp"{directory}/out")?)?.require(Map[Any])?
  xsh_test.same("index_differs", json.encode(shown.get("index_differs")?)?, "[\"sample.py\"]")?
  let text = fresh("checks-cancelled-text")?
  xsh_test.same_int("text plan", env ({CHECKS_TEST_DIR: text.display()}) { driver.show_plan(root, [], false, registry, sink)? }?, 0)?
  xsh_test.expect("index differs from working tree: sample.py" in contents(fp"{text}/out")?, "the plan did not name the cancelled path")
}

proc a_staged_rename_and_a_cancelled_unstaged_edit_are_selected() -> Result[Unit, Error] {
  let root = repository("checks-run-rename")?
  git_run(root, ["mv", "a.txt", "renamed.txt"])?
  fp"{root}/edit.py".write("original\n")?
  git_run(root, ["add", "edit.py"])?
  let _ = commit_all(root, "rename and file")?
  git_run(root, ["mv", "renamed.txt", "new.txt"])?
  fp"{root}/edit.py".write("staged\n")?
  git_run(root, ["add", "edit.py"])?
  fp"{root}/edit.py".write("original\n")?
  xsh_test.expect(driver.changed(root, [])? == [driver.Change(path: "edit.py"), driver.Change(path: "new.txt"), driver.Change(path: "renamed.txt", deleted: true)],
                  "the rename and the cancelled edit were read as something else")
}

proc the_fingerprint_tracks_untracked_bytes_but_not_ignored_bytes() -> Result[Unit, Error] {
  let root = repository("checks-run-fingerprint")?
  fp"{root}/.gitignore".write("ignored.txt\n")?
  let untracked = fp"{root}/new.py"
  untracked.write("raise SystemExit(0)\n")?
  let first = driver.fingerprint(root)?
  fp"{root}/ignored.txt".write("ignored one\n")?
  xsh_test.same("ignored bytes", driver.fingerprint(root)?, first)?
  untracked.write("raise SystemExit(9)\n")?
  xsh_test.expect(driver.fingerprint(root)? != first, "untracked bytes did not change the fingerprint")?
  let second = driver.fingerprint(root)?
  fp"{root}/ignored.txt".write("ignored two\n")?
  xsh_test.same("ignored bytes again", driver.fingerprint(root)?, second)
}

proc the_fingerprint_tracks_the_index_when_the_worktree_is_restored() -> Result[Unit, Error] {
  let root = repository("checks-run-index")?
  let file = fp"{root}/a.txt"
  file.write("staged\n")?
  git_run(root, ["add", "a.txt"])?
  file.write("one\n")?
  let first = driver.fingerprint(root)?
  git_run(root, ["reset", "-q", "HEAD", "--", "a.txt"])?
  file.write("other\n")?
  git_run(root, ["add", "a.txt"])?
  file.write("one\n")?
  xsh_test.expect(driver.fingerprint(root)? != first, "a different staged blob left the fingerprint unchanged")
}

proc the_plan_json_has_the_documented_shape() -> Result[Unit, Error] {
  let result = planned(["tools/sync/sync_doctor.xsh", "LICENSE"], linux_host)?
  let shown = json.decode(json.encode(driver.plan_json(result))?)?.require(Map[Any])?
  xsh_test.same("unmapped", json.encode(shown.get("unmapped")?)?, "[\"LICENSE\"]")?
  var entries: List[Any] = shown.get("checks")?.require(List[Any])?
  var keys = ""
  for entry in entries {
    let fields = entry.require(Map[Any])?
    keys = fields.keys().join(separator: ",") when fields.get("id")?.require(Str)? == "xsh-doctor"
  }
  xsh_test.same("doctor fields", keys, "argv,cwd,id,runnable,skip_reason,why")
}

proc the_runtime_probe_honors_the_link_overrides() -> Result[Unit, Error] {
  let modules = fresh("checks-runtime-modules")?
  fp"{modules}/install.xsh".write("")?
  let usable = env ({SYNC_LINKS_XSH: "/bin/sh", SYNC_LINKS_XSH_BUILDLIB: modules.display()}) { driver.xsh_unavailable() }?
  xsh_test.same("a complete override", usable, "")?
  let real = fp"{modules}/xsh-real"
  real.write("#!/bin/sh\n")?
  real.chmod(493)?
  cd (modules) { run.text ln -s xsh-real xsh }?
  let linked = env ({SYNC_LINKS_XSH: fp"{modules}/xsh".display(), SYNC_LINKS_XSH_BUILDLIB: modules.display()}) { driver.xsh_unavailable() }?
  xsh_test.same("an override through a relative symlink", linked, "")?
  let missing = env ({SYNC_LINKS_XSH: fp"{modules}/absent".display(), SYNC_LINKS_XSH_BUILDLIB: modules.display()}) { driver.xsh_unavailable() }?
  xsh_test.expect(missing != "", "a missing executable was accepted")?
  let partial = env ({SYNC_LINKS_XSH: "/bin/sh", SYNC_LINKS_XSH_BUILDLIB: ""}) { driver.xsh_unavailable() }?
  xsh_test.same("a partial override", partial, "set SYNC_LINKS_XSH to an absolute xsh executable and SYNC_LINKS_XSH_BUILDLIB to a buildlib XSH module directory, or neither")?
  let relative = env ({SYNC_LINKS_XSH: "sh", SYNC_LINKS_XSH_BUILDLIB: modules.display()}) { driver.xsh_unavailable() }?
  xsh_test.expect(relative != "", "a relative executable was accepted")
}

proc dispatch(name: Str) -> Result[Unit, Error] {
  match name {
    "workflow-lint-checks-follow-sources-and-workflow-changes" => workflow_lint_checks_follow_sources_and_workflow_changes()
    "standards-changes-run-xsh-against-the-recorded-corpus" => standards_changes_run_xsh_against_the_recorded_corpus()
    "standard-edits-require-current-manifest-without-cargo" => standard_edits_require_current_manifest_without_cargo()
    "workflow-lock-check-requires-actions-lock-and-verifies-the-full-directory" => workflow_lock_check_requires_actions_lock_and_verifies_the_full_directory()
    "the-actions-lock-probe-runs-gh-actions-lock-version" => the_actions_lock_probe_runs_gh_actions_lock_version()
    "doctor-change-selects-the-replay-with-a-reason" => doctor_change_selects_the_replay_with_a_reason()
    "instruction-text-selects-every-test-that-pins-it" => instruction_text_selects_every_test_that_pins_it()
    "skill-edits-skip-the-fixture-machinery-checks" => skill_edits_skip_the_fixture_machinery_checks()
    "native-agent-and-adapter-changes-select-their-validators" => native_agent_and_adapter_changes_select_their_validators()
    "policy-source-changes-select-behavioral-policy-checks" => policy_source_changes_select_behavioral_policy_checks()
    "rename-contributes-old-and-new-paths" => rename_contributes_old_and_new_paths()
    "deletion-selects-area-checks-but-not-per-file-checks" => deletion_selects_area_checks_but_not_per_file_checks()
    "untracked-paths-are-planned" => untracked_paths_are_planned()
    "unmapped-paths-are-reported" => unmapped_paths_are_reported()
    "lint-alone-does-not-cover-a-python-file" => lint_alone_does_not_cover_a_python_file()
    "python-sources-and-tests-select-their-behavior-suites" => python_sources_and_tests_select_their_behavior_suites()
    "todo-parity-covers-xsh-tool-and-runtime" => todo_parity_covers_xsh_tool_and_runtime()
    "platform-and-command-requirements-mark-checks-unrunnable" => platform_and_command_requirements_mark_checks_unrunnable()
    "xsh-executor-and-runtime-changes-select-every-xsh-suite" => xsh_executor_and_runtime_changes_select_every_xsh_suite()
    "each-xsh-test-module-selects-its-own-check" => each_xsh_test_module_selects_its_own_check()
    "an-xsh-hosted-test-module-follows-its-launcher-harness-and-recordings" => an_xsh_hosted_test_module_follows_its_launcher_harness_and_recordings()
    "a-replayed-module-follows-its-fixtures" => a_replayed_module_follows_its_fixtures()
    "every-python-test-file-is-registered" => every_python_test_file_is_registered()
    "xsh-checks-are-unrunnable-without-the-runtime-and-slow-ones-never-resolve-it" => xsh_checks_are_unrunnable_without_the_runtime_and_slow_ones_never_resolve_it()
    "per-file-checks-expand-once-per-changed-script" => per_file_checks_expand_once_per_changed_script()
    "glob-patterns-follow-fnmatch" => glob_patterns_follow_fnmatch()
    "suite-lists-each-registered-check-once" => suite_lists_each_registered_check_once()
    "python-linters-run-at-the-versions-in-the-pin-file" => python_linters_run_at_the_versions_in_the_pin_file()
    "lint-script-runs-ruff-at-the-pinned-version" => lint_script_runs_ruff_at_the_pinned_version()
    "make-test-runs-the-suite-and-nothing-else" => make_test_runs_the_suite_and_nothing_else()
    "ci-runs-the-suite-and-the-checks-for-the-changed-files" => ci_runs_the_suite_and_the_checks_for_the_changed_files()
    "the-pi-workflow-runs-every-shard-on-each-host" => the_pi_workflow_runs_every_shard_on_each_host()
    "every-check-runs-in-exactly-one-shard" => every_check_runs_in_exactly_one_shard()
    "shards-balance-recorded-costs-and-start-the-costliest-first" => shards_balance_recorded_costs_and_start_the_costliest_first()
    "a-shard-is-a-position-within-a-count" => a_shard_is_a_position_within_a_count()
    "a-dsh-launcher-change-selects-the-dsh-check" => a_dsh_launcher_change_selects_the_dsh_check()
    "registry-ids-are-unique-and-suite-entries-exist" => registry_ids_are_unique_and_suite_entries_exist()
    "suite-skips-xsh-checks-without-the-runtime-and-runs-the-rest" => suite_skips_xsh_checks_without_the_runtime_and_runs_the_rest()
    "suite-runs-every-check-after-a-failure-and-summarises-durations" => suite_runs_every_check_after_a_failure_and_summarises_durations()
    "suite-runs-independent-checks-concurrently" => suite_runs_independent_checks_concurrently()
    "suite-checks-get-the-default-sigpipe-action" => suite_checks_get_the_default_sigpipe_action()
    "suite-job-limit-bounds-concurrency" => suite_job_limit_bounds_concurrency()
    "suite-keeps-each-checks-output-together-and-summarises-in-suite-order" => suite_keeps_each_checks_output_together_and_summarises_in_suite_order()
    "suite-job-count-comes-from-the-environment-or-the-cpu-count" => suite_job_count_comes_from_the_environment_or_the_cpu_count()
    "docs-render-is-deterministic-and-check-detects-drift" => docs_render_is_deterministic_and_check_detects_drift()
    "docs-reject-missing-or-duplicate-markers" => docs_reject_missing_or_duplicate_markers()
    "repository-docs-are-current" => repository_docs_are_current()
    "a-stale-docs-check-names-the-command-that-fixes-it" => a_stale_docs_check_names_the_command_that_fixes_it()
    "the-command-line-rejects-what-it-does-not-define" => the_command_line_rejects_what_it_does_not_define()
    "only-runs-the-named-checks" => only_runs_the_named_checks()
    "the-docs-command-checks-the-repository-table" => the_docs_command_checks_the_repository_table()
    "results-record-exit-code-head-and-tree-fingerprint" => results_record_exit_code_head_and_tree_fingerprint()
    "changed-reads-staged-unstaged-untracked-and-base-commits" => changed_reads_staged_unstaged_untracked_and_base_commits()
    "changed-from-several-bases-keeps-paths-that-differ-from-all" => changed_from_several_bases_keeps_paths_that_differ_from_all()
    "changed-reuses-a-pass-on-the-same-tree-and-reruns-failures" => changed_reuses_a_pass_on_the_same_tree_and_reruns_failures()
    "changed-does-not-cache-a-pass-after-an-edit-during-the-check" => changed_does_not_cache_a_pass_after_an_edit_during_the_check()
    "changed-does-not-cache-when-the-post-check-fingerprint-fails" => changed_does_not_cache_when_the_post_check_fingerprint_fails()
    "changed-runs-independent-checks-at-the-same-time" => changed_runs_independent_checks_at_the_same_time()
    "changed-starts-the-costliest-check-first" => changed_starts_the_costliest_check_first()
    "changed-reports-progress-on-stderr-as-checks-finish" => changed_reports_progress_on_stderr_as_checks_finish()
    "a-cancelled-staged-change-is-planned-and-reported" => a_cancelled_staged_change_is_planned_and_reported()
    "a-staged-rename-and-a-cancelled-unstaged-edit-are-selected" => a_staged_rename_and_a_cancelled_unstaged_edit_are_selected()
    "the-fingerprint-tracks-untracked-bytes-but-not-ignored-bytes" => the_fingerprint_tracks_untracked_bytes_but_not_ignored_bytes()
    "the-fingerprint-tracks-the-index-when-the-worktree-is-restored" => the_fingerprint_tracks_the_index_when_the_worktree_is_restored()
    "the-plan-json-has-the-documented-shape" => the_plan_json_has_the_documented_shape()
    "the-runtime-probe-honors-the-link-overrides" => the_runtime_probe_honors_the_link_overrides()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

const CASES = ["workflow-lint-checks-follow-sources-and-workflow-changes",
         "standards-changes-run-xsh-against-the-recorded-corpus",
         "standard-edits-require-current-manifest-without-cargo",
         "workflow-lock-check-requires-actions-lock-and-verifies-the-full-directory",
         "the-actions-lock-probe-runs-gh-actions-lock-version",
         "doctor-change-selects-the-replay-with-a-reason",
         "instruction-text-selects-every-test-that-pins-it",
         "skill-edits-skip-the-fixture-machinery-checks", "native-agent-and-adapter-changes-select-their-validators",
         "policy-source-changes-select-behavioral-policy-checks",
         "rename-contributes-old-and-new-paths",
         "deletion-selects-area-checks-but-not-per-file-checks",
         "untracked-paths-are-planned",
         "unmapped-paths-are-reported",
         "lint-alone-does-not-cover-a-python-file",
         "python-sources-and-tests-select-their-behavior-suites",
         "todo-parity-covers-xsh-tool-and-runtime",
         "platform-and-command-requirements-mark-checks-unrunnable",
         "xsh-executor-and-runtime-changes-select-every-xsh-suite",
         "each-xsh-test-module-selects-its-own-check",
         "an-xsh-hosted-test-module-follows-its-launcher-harness-and-recordings",
         "a-replayed-module-follows-its-fixtures",
         "every-python-test-file-is-registered",
         "xsh-checks-are-unrunnable-without-the-runtime-and-slow-ones-never-resolve-it",
         "per-file-checks-expand-once-per-changed-script",
         "glob-patterns-follow-fnmatch",
         "suite-lists-each-registered-check-once",
         "python-linters-run-at-the-versions-in-the-pin-file",
         "lint-script-runs-ruff-at-the-pinned-version",
         "make-test-runs-the-suite-and-nothing-else",
         "ci-runs-the-suite-and-the-checks-for-the-changed-files",
         "the-pi-workflow-runs-every-shard-on-each-host",
         "every-check-runs-in-exactly-one-shard",
         "shards-balance-recorded-costs-and-start-the-costliest-first",
         "a-shard-is-a-position-within-a-count",
         "a-dsh-launcher-change-selects-the-dsh-check",
         "registry-ids-are-unique-and-suite-entries-exist",
         "suite-skips-xsh-checks-without-the-runtime-and-runs-the-rest",
         "suite-runs-every-check-after-a-failure-and-summarises-durations",
         "suite-runs-independent-checks-concurrently",
         "suite-checks-get-the-default-sigpipe-action",
         "suite-job-limit-bounds-concurrency",
         "suite-keeps-each-checks-output-together-and-summarises-in-suite-order",
         "suite-job-count-comes-from-the-environment-or-the-cpu-count",
         "docs-render-is-deterministic-and-check-detects-drift",
         "docs-reject-missing-or-duplicate-markers",
         "repository-docs-are-current",
         "a-stale-docs-check-names-the-command-that-fixes-it",
         "the-command-line-rejects-what-it-does-not-define",
         "only-runs-the-named-checks",
         "the-docs-command-checks-the-repository-table",
         "results-record-exit-code-head-and-tree-fingerprint",
         "changed-reads-staged-unstaged-untracked-and-base-commits",
         "changed-from-several-bases-keeps-paths-that-differ-from-all",
         "changed-reuses-a-pass-on-the-same-tree-and-reruns-failures",
         "changed-does-not-cache-a-pass-after-an-edit-during-the-check",
         "changed-does-not-cache-when-the-post-check-fingerprint-fails",
         "changed-runs-independent-checks-at-the-same-time",
         "changed-starts-the-costliest-check-first",
         "changed-reports-progress-on-stderr-as-checks-finish",
         "a-cancelled-staged-change-is-planned-and-reported",
         "a-staged-rename-and-a-cancelled-unstaged-edit-are-selected",
         "the-fingerprint-tracks-untracked-bytes-but-not-ignored-bytes",
         "the-fingerprint-tracks-the-index-when-the-worktree-is-restored",
         "the-plan-json-has-the-documented-shape",
         "the-runtime-probe-honors-the-link-overrides"]

let wanted = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in wanted {
  if !xsh_test.report(name, dispatch(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{wanted.len()} cases passed"
