##! sync hosts and sync COMMAND --all through the public launcher on the XSH executor, replayed against fixtures recorded from the Python executor.
##!
## Each run uses a scratch checkout, a fake ssh that answers by host name, a fake tailscale, and a policy file under the scratch root; nothing contacts a real host.

use sync_registry
use xsh_prepared as xp
use xsh_tools_rig as rig

const MODULE = "test_xsh_fleet"
const PLAN_STATES = ["conflict", "apply", "check", "current", "login", "warn"]
const APPLY_STATES = ["failed", "blocked", "applied", "current", "tolerated", "login"]

const PLAN = "FleetReportTests.test_plan_classifies_every_host"
const BEHIND = "FleetReportTests.test_a_behind_host_is_a_preview_of_its_old_revision_never_a_green_tick"
const DEFAULT = "FleetReportTests.test_default_command_is_plan_and_show_all_lists_quiet_tasks"
const DOCTOR = "FleetReportTests.test_doctor_counts_pending_work_as_failure"
const PULL = "FleetReportTests.test_pull_reports_the_checkout_only"
const APPLY = "FleetReportTests.test_apply_syncs_only_hosts_whose_checkout_is_usable"
const FILTER = "FleetReportTests.test_host_filter_keeps_policy_order_and_unknown_hosts_fail"
const ARGUMENTS = "FleetReportTests.test_hosts_argument_errors"
const MAPS = "FleetReportTests.test_all_maps_to_the_fleet_command"
const REFUSALS = "FleetReportTests.test_all_refusals"
const ORDER = "FleetReportTests.test_stderr_lists_hosts_in_completion_order"
const NO_TAILSCALE = "FleetPolicyTests.test_a_missing_tailscale_leaves_every_host_remote"
const LOCAL_PLAN = "FleetLocalHostTests.test_local_host_plan_runs_in_the_checkout"
const LOCAL_APPLY = "FleetLocalHostTests.test_local_apply_fast_forwards_then_syncs"
const LOCAL_BLOCKED = "FleetLocalHostTests.test_local_blocked_pull_never_applies"
const LOCAL_PULL = "FleetLocalHostTests.test_pull_and_doctor_on_the_local_host"
const TIMEOUTS = "FleetTimeoutTests.test_timeouts_classify"
const REFUSED = "FleetRegistryTests.test_the_registry_decides_which_hosts_a_run_visits"
const UNREADABLE = "FleetRegistryTests.test_an_unusable_registry_visits_nothing"
const STATES = "FleetReposTests.test_repos_reports_each_host_and_remembers_it"
const LOCAL_REPOS = "FleetReposTests.test_this_machine_runs_repomod_from_the_pinned_stuff_revision"
const LOGIN = "FleetReposTests.test_a_broken_github_login_stops_before_the_first_repository"
const CORRUPTED = "FleetReplayTests.test_a_corrupted_fixture_fails_the_replay"

const FAKE_SSH = r"""#!/bin/sh
[ "$#" -eq 6 ] && [ "$1" = -o ] && [ "$2" = BatchMode=yes ] && [ "$3" = -o ] && [ "$4" = ConnectTimeout=8 ] || { echo "fake ssh: unexpected arguments" >&2; exit 97; }
name=$5
case "$6" in
  *"git fetch"*) kind=repo; case "$6" in *"merge --ff-only"*) [ ! -f "$FLEET_FAKE/$name.pull.out" ] || kind=pull ;; esac ;;
  *"sh sync "*) kind=sync ;;
  *) kind=other ;;
esac
printf '%s\n' "$@" > "$FLEET_FAKE/log/$name.$kind.argv"
if [ -f "$FLEET_FAKE/$name.$kind.after" ]; then
  waited=0
  until grep -qF "$(cat "$FLEET_FAKE/$name.$kind.after")" "$FLEET_FAKE/stderr"; do
    [ "$waited" -lt 600 ] || { echo "fake ssh: $name never saw $(cat "$FLEET_FAKE/$name.$kind.after")" >&2; exit 96; }
    sleep 0.05
    waited=$((waited + 1))
  done
fi
[ ! -f "$FLEET_FAKE/$name.$kind.sleep" ] || exec sleep "$(cat "$FLEET_FAKE/$name.$kind.sleep")"
[ ! -f "$FLEET_FAKE/$name.$kind.out" ] || cat "$FLEET_FAKE/$name.$kind.out"
[ ! -f "$FLEET_FAKE/$name.$kind.err" ] || cat "$FLEET_FAKE/$name.$kind.err" >&2
code=0
[ ! -f "$FLEET_FAKE/$name.$kind.code" ] || code=$(cat "$FLEET_FAKE/$name.$kind.code")
exit "$code"
"""

const FAKE_TAILSCALE = r"""#!/bin/sh
[ "$1" = ip ] || exit 3
cat "$FLEET_FAKE/tailscale.ips" 2>/dev/null
exit 0
"""

const STUB_SYNC = r"""#!/bin/sh
printf '%s\n' "$@" > "$FLEET_FAKE/log/local.sync.argv"
cat "$FLEET_FAKE/local.sync.out"
exit 0
"""

const REMOTE = ["work", "ok", "busy", "conflict", "down", "gone", "nojson", "doc", "multi", "badschema", "broken", "blocked", "fetchfail", "diverged", "feature", "failcode", "empty", "ahead", "longerr", "silent", "partial", "weird"]

const REPO_OK = "before=abc1234\nbranch=main\ndirty=0\nbehind=0\nahead=0\n"
const PULLED = "before=abc1234\nbranch=main\ndirty=0\nbehind=1\nahead=0\npull=updated\nafter=def5678\n"
const LONG_ERROR = "first\nxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxé\n"
const CURRENT: List[List[Str]] = [["links", "current", "links match"], ["tool:fd", "check", "installed"]]

type Lane = {code: Int, out: Str, err: Str, logs: Map[Str]}

# One registry record: a static machine usr keeps current, unless a field says otherwise.
pure machine(name: Str, ip: Str, lifecycle: Str = "static", retiring: Bool = false, reconcile: List[Str] = ["usr", "checkouts"]) -> Map[Any] {
  {name: name, tailnet: ip, lifecycle: lifecycle, retiring: retiring, reconcile: reconcile}
}

proc registry(c: xp.Case, machines: List[Map[Any]]) -> Result[Unit, Error] {
  registry_of(c).write(json.encode({schema: 1, kind: "usr-hosts", source: "test", hosts: machines})?)
}

proc report(command: Str, tasks: List[List[Str]]) -> Str {
  let states = if command == "apply" { APPLY_STATES } else { PLAN_STATES }
  var rows: List[Str] = []
  for task in tasks {
    rows = rows.push("{\"name\": \"" + task[0] + "\", \"state\": \"" + task[1] + "\", \"detail\": \"" + task[2] + "\"}")
  }
  var counts: List[Str] = []
  for state in states {
    var total = 0
    for task in tasks { if task[1] == state { total += 1 } }
    counts = counts.push(f"\"{state}\": {total}")
  }
  "{\"schema\": 1, \"command\": \"" + command + "\", \"host\": \"x\", \"tasks\": [" + rows.join(separator: ", ") + "], \"counts\": {" + counts.join(separator: ", ") + "}}\n"
}

proc fake_path(c: xp.Case, relative: Str) -> Path {
  fp"{c.root}/fake/{relative}"
}

proc tailscale(c: xp.Case, text: Str) -> Result[Unit, Error] {
  fake_path(c, "tailscale.ips").write(text)
}

proc registry_of(c: xp.Case) -> Path {
  fp"{c.root}/tools/sync/hosts.json"
}

# A repomod report with one row per [repository, action, message].
proc repomod(rows: List[List[Str]]) -> Str {
  let failed = [row for row in rows if row[1] == "failed"].len() > 0
  let repositories = [{repository: row[0], action: row[1], message: row[2], failed: row[1] == "failed"} for row in rows]
  (json.encode({schema: 1, dry_run: false, failed: failed, repositories: repositories}) ?? "") + "\n"
}

# A local stand-in for the Stuff repository, whose repomod records its arguments; returns its main revision.
proc stuff(c: xp.Case) -> Result[Str, Error] {
  let source = fp"{c.scratch}/stuff"
  fp"{source}/fleet".mkdir(parents: true)?
  let stub = "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$FLEET_FAKE/log/repomod.argv\"\ncat <<'EOF'\n" + repomod([["acme/a", "current", "at tip"]]) + "EOF\n"
  fp"{source}/fleet/repomod".write(stub)?
  let _ = git(c, source, ["init", "-q", "-b", "main"])?
  let _ = git(c, source, ["add", "."])?
  let _ = git(c, source, ["commit", "-q", "-m", "base"])?
  rig.setenv(c, "GIT_CONFIG_COUNT", "1")?
  rig.setenv(c, "GIT_CONFIG_KEY_0", f"url.file://{source}.insteadOf")?
  rig.setenv(c, "GIT_CONFIG_VALUE_0", "https://github.com/laputa-systems/stuff.git")?
  git(c, source, ["rev-parse", "HEAD"])
}

# The hosts a run reached over ssh.
proc visited(found: Lane) -> List[Str] {
  var names: List[Str] = []
  for pair in found.logs {
    let name = pair.key.split(".")[0]
    if name != "repomod" and name not in names { names = names.push(name) }
  }
  ordered(names)
}

proc start(c: xp.Case) -> Result[Unit, Error] {
  rig.setup(c)?
  rig.script(c, "bin/uname", "#!/bin/sh\ncase \"$1\" in -m) echo x86_64 ;; *) echo Linux ;; esac\n")?
  rig.script(c, "bin/ssh", FAKE_SSH)?
  rig.script(c, "bin/tailscale", FAKE_TAILSCALE)?
  let _ = fs.copy_file(fp"{c.root}/sync", fp"{c.root}/hosts-sync")?
  fake_path(c, "log").mkdir(parents: true)?
  var machines: List[Map[Any]] = []
  for index in range(REMOTE.len()) { machines = machines.push(machine(REMOTE[index], f"100.0.0.{index + 1}")) }
  registry(c, machines)?
  rig.setenv(c, "FLEET_FAKE", fp"{c.root}/fake".display())?
  tailscale(c, "100.9.9.9\nfd7a::1\n")?
  rig.write(c, ".config/sh/config.sh", "# fixture stub\n", 0o644)
}

proc behave(c: xp.Case, name: Str, kind: Str, out: Str = "", err: Str = "", code: Int = 0, sleep: Str = "", after: Str = "") -> Result[Unit, Error] {
  let values: List[List[Str]] = [["out", out], ["err", err], ["after", after]]
  for pair in values {
    if pair[1] != "" { fake_path(c, f"{name}.{kind}.{pair[0]}").write(pair[1])? }
  }
  if code != 0 { fake_path(c, f"{name}.{kind}.code").write(f"{code}")? }
  if sleep != "" { fake_path(c, f"{name}.{kind}.sleep").write(sleep)? }
  Ok()
}

proc matrix(c: xp.Case) -> Result[Unit, Error] {
  for name in ["work", "ok", "ahead", "feature", "diverged", "blocked", "fetchfail", "failcode", "empty", "gone", "partial", "weird"] {
    behave(c, name, "sync", out: report("plan", CURRENT))?
  }
  for name in ["work", "ok"] {
    behave(c, name, "repo", out: REPO_OK)?
    behave(c, name, "pull", out: PULLED)?
  }
  let behind_dirty = REPO_OK.replace("behind=0", with: "behind=2").replace("dirty=0", with: "dirty=1")
  behave(c, "busy", "repo", out: behind_dirty)?
  behave(c, "busy", "sync", out: "progress line\n" + report("plan", [["links", "current", "links match"],
         ["tool:agent-browser", "apply", "missing agent-browser; LINK: a; LINK: b; CONFLICT: c"],
         ["auth:devin", "login", "not signed in"], ["pi", "check", "ok"]]))?
  behave(c, "conflict", "repo", out: REPO_OK)?
  behave(c, "conflict", "sync", out: report("plan", [["links", "conflict", "CONFLICT: .zshrc"]]), code: 1)?
  behave(c, "down", "repo", err: "ssh: connect to host down: Operation timed out\n", code: 255)?
  behave(c, "gone", "repo", out: "repo=missing\n")?
  behave(c, "nojson", "repo", out: REPO_OK)?
  behave(c, "nojson", "sync", out: "not json\n", err: "sync: no working Python\n", code: 1)?
  behave(c, "doc", "repo", out: REPO_OK)?
  behave(c, "doc", "sync", out: report("doctor", [["links", "apply", "drift"]]), err: "warn\nproblem: simulated legacy failure\n\n", code: 1)?
  behave(c, "multi", "repo", out: REPO_OK)?
  behave(c, "multi", "sync", out: report("plan", [["links", "conflict", "CONFLICT: first"]]) + "progress\n" + report("plan", CURRENT) + "done\n")?
  behave(c, "badschema", "repo", out: REPO_OK)?
  behave(c, "badschema", "sync", out: report("plan", CURRENT) + "{\"schema\": 2, \"tasks\": []}\n", err: "old sync\nlast stderr line\n")?
  behave(c, "broken", "repo", out: REPO_OK)?
  behave(c, "broken", "sync", out: report("plan", CURRENT) + "{\"schema\": 1, \"tasks\": [\n", code: 2)?
  let blocked = REPO_OK.replace("behind=0", with: "behind=1").replace("dirty=0", with: "dirty=1")
  behave(c, "blocked", "repo", out: blocked)?
  behave(c, "blocked", "pull", out: blocked + "pull=blocked\nafter=abc1234\n")?
  behave(c, "fetchfail", "repo", out: "before=abc1234\nbranch=main\ndirty=0\nfetch=failed\n")?
  behave(c, "diverged", "repo", out: REPO_OK.replace("behind=0", with: "behind=1").replace("ahead=0", with: "ahead=3"))?
  behave(c, "feature", "repo", out: REPO_OK.replace("branch=main", with: "branch=feature"))?
  behave(c, "failcode", "repo", out: REPO_OK, code: 3)?
  behave(c, "empty", "repo")?
  behave(c, "ahead", "repo", out: REPO_OK.replace("ahead=0", with: "ahead=2").replace("dirty=0", with: "dirty=3"))?
  behave(c, "longerr", "repo", out: REPO_OK)?
  behave(c, "longerr", "sync", err: LONG_ERROR, code: 1)?
  behave(c, "silent", "repo", out: REPO_OK)?
  behave(c, "silent", "sync", code: 4)?
  behave(c, "partial", "repo", out: REPO_OK, err: "ssh: connection reset\n", code: 255)?
  behave(c, "weird", "repo", err: "exec failed\n", code: 1)
}

proc git(c: xp.Case, cwd: Path, arguments: List[Str]) -> Result[Str, Error] {
  let found = rig.environment(c)?.set("GIT_AUTHOR_NAME", "t").set("GIT_AUTHOR_EMAIL", "t@t").set("GIT_COMMITTER_NAME", "t").set("GIT_COMMITTER_EMAIL", "t@t")
  let ran = xp.exec(["/usr/bin/git", "-C", cwd.display()] + arguments, found, c.root)?
  xp.expect(ran.code == 0, f"git {arguments.join(separator: " ")}: {ran.err}")?
  Ok(ran.out.trim())
}

proc lane(c: xp.Case, args: List[Str], launcher: Str = "hosts-sync", driver: List[Str]? = null) -> Result[Lane, Error] {
  let logs = fake_path(c, "log")
  logs.remove()?
  logs.mkdir(parents: true)?
  var variables = rig.environment(c)?
  var argv = ["/bin/sh", f"{c.root}/{launcher}"] + args
  if let extra = driver {
    argv = [xp.runtime()?.exe, f"{xp.source()?}/test_fleet_driver.xsh", "--", c.root.display()] + extra + args
    variables = variables.set("XSH_MODULE_PATH", xp.module_path()?)
  }
  let out = fp"{c.scratch}/lane-stdout"
  let err = fake_path(c, "stderr")
  let words = ["/usr/bin/env", "-i"] + xp.assignments_for(variables) + argv
  let status = process.run(process.command_argv("/usr/bin/env", words, cwd: c.root, stdin: bytes.from_text(""), stdout: out, stderr: err, timeout: 120s))?
  let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
  var seen: Map[Str] = {}
  for entry in fs.children(logs)? { seen = seen.set(entry.name, entry.path.read_text()?) }
  let progress = err.read_text()?
  xp.lacks("python was attempted", progress, "python-attempted")?
  Ok(Lane(code: code, out: out.read_text()?, err: progress, logs: seen))
}

proc scrub(c: xp.Case, text: Str) -> Result[Str, Error] {
  var found = text
  for name in ["base", "advanced"] {
    let marker = fp"{c.scratch}/{name}"
    if xp.has_file(marker) {
      let sha = marker.read_text()?
      let token = if name == "base" { "<BASE>" } else { "<ADVANCED>" }
      found = found.replace(sha, with: token).replace(sha[0..7], with: token)
    }
  }
  Ok(found)
}

proc observation(c: xp.Case, found: Lane, strict: Bool) -> Result[Any, Error] {
  let timing = regex.compile(r"done in \d+s")?
  let stderr = rig.lines_of(scrub(c, timing.replace(found.err, with: "done in Ns"))?)
  var logs: Map[Str] = {}
  for pair in found.logs { logs = logs.set(pair.key, scrub(c, pair.value)?) }
  let head: List[Str] = if stderr.len() == 0 { [] } else { [stderr[0]] }
  let tail: List[Str] = if stderr.len() == 0 { [] } else { stderr[1..stderr.len()] }
  let rest = ordered(tail)
  let shown: Any = if strict { stderr } else { {first: head, rest: rest} }
  Ok({stdout: scrub(c, found.out)?, exit: found.code, stderr: shown, logs: logs})
}

proc prepare(c: xp.Case, mode: Str) -> Result[Unit, Error] {
  return Ok() when mode == ""
  let _ = git(c, c.root, ["reset", "-q", "--hard", fp"{c.scratch}/base".read_text()?])?
  if mode == "dirty" { fp"{c.root}/note.txt".write("local edit\n")? }
  Ok()
}

proc compare(c: xp.Case, args: List[Str], status: Int, reset: Str = "", strict: Bool = false, driver: List[Str]? = null) -> Result[Lane, Error] {
  prepare(c, reset)?
  let found = lane(c, args, driver: driver)?
  xp.check(c.fixture, observation(c, found, strict)?)?
  xp.expect(found.code == status, f"expected status {status}, got {found.code}: {found.out}{found.err}")?
  Ok(found)
}

proc hosts(c: xp.Case, args: List[Str], status: Int, reset: Str = "", strict: Bool = false) -> Result[Lane, Error] {
  compare(c, ["hosts"] + args, status, reset: reset, strict: strict)
}

proc see(label: Str, text: Str, pattern: Str) -> Result[Unit, Error] {
  xp.expect(regex.compile(pattern)?.matches(text), f"{label}: {pattern} is not in {text}")
}

proc miss(label: Str, text: Str, pattern: Str) -> Result[Unit, Error] {
  xp.expect(!regex.compile(pattern)?.matches(text), f"{label}: {pattern} is in {text}")
}

proc position(text: Str, needle: Str) -> Result[Int, Error] {
  guard let at = text.find(needle) else {
    xp.fail(f"{needle} is not in {text}")?
    return Ok(0)
  }
  Ok(at)
}

proc ordered(items: List[Str]) -> List[Str] {
  items |> sort() |> collect()
}

proc syncing_hosts(found: Lane) -> List[Str] {
  var names: List[Str] = []
  for pair in found.logs {
    if pair.key.ends_with(".sync.argv") { names = names.push(pair.key.split(".")[0]) }
  }
  ordered(names)
}

proc plan_classifies_every_host(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  matrix(c)?
  let out = hosts(c, ["plan"], 1)?.out
  see("down", out, r"(?m)^  down +- +unreachable$")?
  see("gone", out, r"(?m)^  gone +- +no ~/usr +skipped$")?
  see("nojson", out, r"(?m)^  nojson +abc1234 +up to date +sync plan: sync: no working Python$")?
  see("busy", out, r"(?m)^  busy +abc1234 +2 behind, 1 local change +~ 1 to apply · 1 signed out · 2 up to date \(preview of abc1234\)$")?
  xp.has("conflict", out, "1 conflict")?
  xp.has("busy tasks", out, "\nbusy\n  apply     tool:agent-browser  3 changes\n")?
  xp.has("no python", out, "sync plan: sync: no working Python")?
  see("multi", out, r"(?m)^  multi +abc1234 +up to date +✓ 2 up to date$")?
  see("badschema", out, r"(?m)^  badschema +abc1234 +up to date +sync plan: last stderr line$")?
  see("broken", out, r"(?m)^  broken +abc1234 +up to date +sync plan: ")?
  see("longerr", out, r"(?m)^  longerr +abc1234 +up to date +sync plan: x{160}$")?
  see("silent", out, r"(?m)^  silent +abc1234 +up to date +sync plan: exit 4$")?
  see("partial", out, r"(?m)^  partial +abc1234 +up to date +✓ 2 up to date$")?
  see("weird", out, r"(?m)^  weird +- +on None, not main +✓ 2 up to date$")?
  see("ahead", out, r"(?m)^  ahead +abc1234 +2 unpushed, 3 local changes ")
}

proc a_behind_host_is_a_preview_of_its_old_revision_never_a_green_tick(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  matrix(c)?
  let out = hosts(c, ["plan"], 1)?.out
  miss("busy tick", out, r"(?m)^  busy .*✓")?
  see("ok", out, r"(?m)^  ok +abc1234 +up to date +✓ 2 up to date$")?
  var previews: List[Str] = []
  for item in regex.compile(r"(?m)^  (\w+) .*preview of abc1234\)$")?.find(out) { previews = previews.push(item.text.trim().split(" ")[0]) }
  xp.same_json("previews", ordered(previews), ["blocked", "busy", "diverged"])?
  let applied = hosts(c, ["apply"], 1)?.out
  see("applied", applied, r"(?m)^  ok +def5678 +updated abc1234→def5678 +✓ 2 up to date$")?
  miss("applied preview", applied, r"(?m)^  \w+ .*(updated .*preview of|✓.*preview of)")
}

proc default_command_is_plan_and_show_all_lists_quiet_tasks(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  matrix(c)?
  let plain = hosts(c, [], 1)?.out
  xp.expect(plain.starts_with("sync hosts plan\n"), f"plain output: {plain}")?
  let shown = hosts(c, ["--show-all", "plan"], 1)?.out
  xp.has("show all", shown, "\nok\n  current   links    links match\n  check     tool:fd  installed\n")?
  xp.lacks("plain", plain, "\nok\n")
}

proc doctor_counts_pending_work_as_failure(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  matrix(c)?
  let out = hosts(c, ["doctor"], 1)?.out
  see("doc", out, r"(?m)^  doc +abc1234 +up to date +sync doctor: problem: simulated legacy failure$")?
  see("busy", out, r"(?m)^  busy .*✗ 1 to apply")
}

proc pull_reports_the_checkout_only(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  matrix(c)?
  let out = hosts(c, ["pull"], 1)?.out
  see("ok", out, r"(?m)^  ok +def5678 +updated abc1234→def5678$")?
  see("blocked", out, r"(?m)^  blocked +abc1234 +pull blocked by local changes, 1 local change$")?
  see("fetchfail", out, r"(?m)^  fetchfail +abc1234 +fetch failed$")?
  see("diverged", out, r"(?m)^  diverged +abc1234 +diverged \(3 ahead, 1 behind\)$")?
  see("feature", out, r"(?m)^  feature +abc1234 +on feature, not main$")?
  xp.same_json("sync runs", syncing_hosts(lane(c, ["hosts", "pull"])?), [])
}

proc apply_syncs_only_hosts_whose_checkout_is_usable(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  matrix(c)?
  let first = lane(c, ["hosts", "apply"])?
  xp.same_json("syncs", syncing_hosts(first), ordered(["work", "ok", "busy", "conflict", "nojson", "doc", "multi", "badschema", "broken", "ahead", "longerr", "silent"]))?
  let out = hosts(c, ["apply"], 1)?.out
  see("failcode", out, r"(?m)^  failcode +- +repository update failed \(exit 3\)$")?
  see("empty", out, r"(?m)^  empty +- +repository update check produced no output$")?
  see("partial", out, r"(?m)^  partial +- +repository update failed \(exit 255\)$")?
  see("weird", out, r"(?m)^  weird +- +repository update failed \(exit 1\)$")?
  see("blocked", out, r"(?m)^  blocked +abc1234 +pull blocked by local changes, 1 local change +skipped$")?
  see("ok", out, r"(?m)^  ok +def5678 +updated abc1234→def5678 +✓ ")?
  xp.has("apply", out, "sync apply")
}

proc host_filter_keeps_policy_order_and_unknown_hosts_fail(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  matrix(c)?
  let out = hosts(c, ["plan", "doc", "ok"], 1)?.out
  let first = position(out, "\n  ok ")?
  let second = position(out, "\n  doc ")?
  xp.expect(first < second, f"ok comes before doc: {out}")?
  xp.lacks("filtered", out, "busy")?
  let twice = hosts(c, ["plan", "ok", "ok"], 0)?.out
  let once = hosts(c, ["plan", "ok"], 0)?.out
  xp.same("repeated host", twice, once)?
  let unknown = hosts(c, ["plan", "ok", "nope", "nada"], 1)?
  xp.same("unknown stderr", unknown.err, "sync: not in tools/sync/hosts.json: nope, nada\n")?
  xp.same("unknown stdout", unknown.out, "")
}

proc hosts_argument_errors(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  matrix(c)?
  let usage = "sync: usage: sync hosts [pull|plan|doctor|apply] [HOST...] [--all] [--show-all]\n"
  for argv in [["plan", "--bogus"], ["--json"], ["plan", "--json"], ["-x", "ok"]] {
    xp.same("usage", hosts(c, argv, 1)?.err, usage)?
  }
  for argv in [["--all", "ok"], ["plan", "--all", "ok"], ["apply", "ok", "--all"]] {
    xp.same("both", hosts(c, argv, 1)?.err, "sync: hosts: use either --all or host names, not both\n")?
  }
  let all = hosts(c, ["--all", "--show-all"], 1)?.out
  let plan = hosts(c, ["plan", "--show-all"], 1)?.out
  xp.same("all shows plan", all, plan)
}

proc all_maps_to_the_fleet_command(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  matrix(c)?
  for command in ["plan", "doctor", "apply"] {
    let mapped = compare(c, [command, "--all"], 1)?
    let direct = hosts(c, [command], 1)?
    xp.same("mapped", mapped.out, direct.out)?
    let shown = compare(c, [command, "--all", "--show-all"], 1)?
    let direct_shown = hosts(c, [command, "--show-all"], 1)?
    xp.same("shown", shown.out, direct_shown.out)?
    xp.expect(mapped.out.starts_with(f"sync hosts {command}\n"), f"{command} output: {mapped.out}")?
  }
  Ok()
}

proc refusal(c: xp.Case, argv: List[Str], message: Str) -> Result[Unit, Error] {
  let found = compare(c, argv, 1)?
  xp.same("stdout", found.out, "")?
  xp.same("stderr", found.err, message)
}

proc all_refusals(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  matrix(c)?
  let everything = "sync: --all needs a command; use 'sh sync apply --all' to sync every machine\n"
  let selects = "--all selects all machines; use 'sh sync hosts apply' to sync every machine\n"
  refusal(c, ["--all"], everything)?
  refusal(c, ["--all", "--json"], everything)?
  refusal(c, ["plan", "--all", "--json"], "sync: --all --json: a fleet run has no JSON output; use 'sh sync plan --json' for this machine\n")?
  refusal(c, ["--json", "doctor", "--all"], "sync: --json --all: " + selects)?
  refusal(c, ["plan", "--all", "ok"], "sync: plan --all: unexpected argument 'ok'; use 'sh sync hosts plan HOST' to select machines\n")?
  refusal(c, ["doctor", "--show-all", "--all", "--x"], "sync: doctor --all: unexpected argument '--x'; use 'sh sync hosts doctor HOST' to select machines\n")?
  refusal(c, ["links", "--all"], "sync: links --all: " + selects)?
  refusal(c, ["check", "--all"], "sync: check --all: " + selects)?
  refusal(c, ["tools", "fd", "--all"], "sync: tools --all: " + selects)?
  refusal(c, ["nonsense", "--all", "--json"], "sync: nonsense --all: " + selects)
}

proc stderr_lists_hosts_in_completion_order(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  matrix(c)?
  behave(c, "down", "repo", after: " busy done in ")?
  behave(c, "ok", "repo", after: " down done in ")?
  let found = hosts(c, ["plan", "ok", "busy", "down"], 1, strict: true)?
  let lines = rig.lines_of(found.err)
  var names: List[Str] = []
  for line in lines[1..lines.len()] { names = names.push(line.split(" ")[1]) }
  xp.same_json("completion order", names, ["busy", "down", "ok"])?
  xp.same("heading", lines[0], "sync hosts plan: ok busy down")
}

proc a_missing_tailscale_leaves_every_host_remote(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  fp"{c.root}/bin/tailscale".remove()?
  var entries: List[Str] = []
  var index = 0
  for entry in rig.environment(c)?.get("PATH")?.split(":") {
    continue when entry == ""
    var kept = entry
    if xp.has_entry(fp"{entry}/tailscale") {
      let mirror = fp"{c.root}/path-{index}"
      mirror.mkdir(parents: true)?
      for program in fs.children(Path(entry))? {
        if program.name != "tailscale" { fp"{mirror}/{program.name}".symlink(to: program.path)? }
      }
      kept = mirror.display()
    }
    entries = entries.push(kept)
    index += 1
  }
  for entry in entries { xp.expect(!xp.has_entry(fp"{entry}/tailscale"), f"{entry} still holds tailscale")? }
  rig.setenv(c, "PATH", entries.join(separator: ":"))?
  for name in ["work", "ok"] {
    behave(c, name, "repo", out: REPO_OK)?
    behave(c, name, "sync", out: report("plan", CURRENT))?
  }
  registry(c, [machine("work", "100.0.0.1"), machine("ok", "100.0.0.2")])?
  let found = hosts(c, ["plan"], 0)?
  xp.lacks("this machine", found.out, "this machine")
}

proc local_start(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let side = fp"{c.scratch}/side"
  side.mkdir(parents: true)?
  registry(c, [machine("work", "100.0.0.1"), machine("ok", "100.0.0.2")])?
  tailscale(c, "100.0.0.1\nfd7a::1\n")?
  behave(c, "ok", "repo", out: REPO_OK)?
  behave(c, "ok", "sync", out: report("plan", CURRENT))?
  rig.script(c, "sync", STUB_SYNC)?
  fake_path(c, "local.sync.out").write(report("plan", [["links", "current", "links match"], ["tool:fd", "apply", "missing fd"]]))?
  fp"{c.root}/.gitignore".write("fake/\n__pycache__/\ntmp/\n")?
  let origin = fp"{side}/origin.git"
  let _ = git(c, side, ["init", "-q", "--bare", "-b", "main", origin.display()])?
  let _ = git(c, c.root, ["init", "-q", "-b", "main"])?
  fp"{c.root}/note.txt".write("base\n")?
  let _ = git(c, c.root, ["add", "."])?
  let _ = git(c, c.root, ["commit", "-q", "-m", "base"])?
  let _ = git(c, c.root, ["remote", "add", "origin", origin.display()])?
  let _ = git(c, c.root, ["push", "-q", "-u", "origin", "main"])?
  fp"{c.scratch}/base".write(git(c, c.root, ["rev-parse", "HEAD"])?)?
  let seed = fp"{side}/seed"
  let _ = git(c, side, ["clone", "-q", origin.display(), seed.display()])?
  fp"{seed}/note.txt".write("advanced\n")?
  let _ = git(c, seed, ["commit", "-qam", "advance"])?
  let _ = git(c, seed, ["push", "-q", "origin", "main"])?
  fp"{c.scratch}/advanced".write(git(c, seed, ["rev-parse", "HEAD"])?)
}

proc local_host_plan_runs_in_the_checkout(c: xp.Case) -> Result[Unit, Error] {
  local_start(c)?
  let found = hosts(c, ["plan"], 0, reset: "reset")?
  see("local row", found.out, r"(?m)^  work\* +[0-9a-f]{7} +1 behind +~ 1 to apply · 1 up to date \(preview of [0-9a-f]{7}\)$")?
  xp.has("legend", found.out, "\n  * this machine\n")?
  let logs = lane(c, ["hosts", "plan"])?.logs
  xp.same("local argv", logs.get("local.sync.argv")?, "plan\n--json\n")?
  xp.expect("work.repo.argv" not in logs, "the local host went through ssh")?
  xp.expect("ok.repo.argv" in logs, "the remote host skipped ssh")
}

proc local_apply_fast_forwards_then_syncs(c: xp.Case) -> Result[Unit, Error] {
  local_start(c)?
  let found = hosts(c, ["apply"], 0, reset: "reset")?
  see("local row", found.out, r"(?m)^  work\* +[0-9a-f]{7} +updated [0-9a-f]{7}→[0-9a-f]{7} ")?
  let head = git(c, c.root, ["rev-parse", "--short=7", "HEAD"])?
  let origin = git(c, c.root, ["rev-parse", "--short=7", "origin/main"])?
  xp.same("fast forward", head, origin)
}

proc local_blocked_pull_never_applies(c: xp.Case) -> Result[Unit, Error] {
  local_start(c)?
  let found = hosts(c, ["apply"], 1, reset: "dirty")?
  xp.has("blocked", found.out, "pull blocked by local changes")?
  xp.expect("local.sync.argv" not in lane(c, ["hosts", "apply"])?.logs, "the blocked host was synced")
}

proc pull_and_doctor_on_the_local_host(c: xp.Case) -> Result[Unit, Error] {
  local_start(c)?
  let _ = hosts(c, ["pull"], 0, reset: "reset")?
  let _ = hosts(c, ["doctor"], 1, reset: "reset")?
  Ok()
}

proc timeouts_classify(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  registry(c, [machine("slow", "100.0.0.1"), machine("late", "100.0.0.2"), machine("ok", "100.0.0.3")])?
  tailscale(c, "")?
  behave(c, "slow", "repo", sleep: "5")?
  behave(c, "late", "repo", out: REPO_OK)?
  behave(c, "late", "sync", sleep: "5")?
  behave(c, "ok", "repo", out: REPO_OK)?
  behave(c, "ok", "sync", out: report("plan", CURRENT))?
  let found = compare(c, ["plan"], 1, driver: ["1", "1"])?
  see("slow", found.out, r"(?m)^  slow +- +timed out$")?
  see("late", found.out, r"(?m)^  late +abc1234 +up to date +sync plan timed out$")?
  see("ok", found.out, r"(?m)^  ok +abc1234 +up to date +✓ ")
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  matrix(c)?
  let recorded = json.read(fp"{xp.fixtures()?}/{MODULE}/{DEFAULT}.json")?.require(List[Any])?[0].require(Map[Any])?
  let found = lane(c, ["hosts"])?
  xp.expect(found.code == 1, f"expected status 1, got {found.code}: {found.out}{found.err}")?
  let seen = observation(c, found, false)?
  let stderr = recorded.get("stderr")?.require(Map[Any])?
  let rest = stderr.get("rest")?.require(List[Any])?
  let logs = recorded.get("logs")?.require(Map[Any])?
  var entry = ""
  for pair in logs { if entry == "" { entry = pair.key } }
  let text = logs.get(entry)?.require(Str)?
  let documents: List[Any] = [
    recorded,
    recorded.set("stdout", recorded.get("stdout")?.require(Str)? + "x"),
    recorded.set("exit", 0),
    recorded.set("stderr", stderr.set("rest", rest[1..rest.len()])),
    recorded.set("logs", logs.set(entry, text + "x")),
    recorded.set("logs", logs.remove(entry)),
  ]
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  for index in range(documents.len()) {
    fp"{directory}/{CORRUPTED}.json".write(json.encode([documents[index]])?)?
    let fixture = xp.open_fixture(MODULE, CORRUPTED, c.root, fp"{c.scratch}/corrupted-observed-{index}", directory)?
    let outcome = xp.check(fixture, seen)
    if index == 0 { outcome? } else { xp.refused(f"corrupted recording {index}", outcome)? }
  }
  Ok()
}

proc the_registry_decides_which_hosts_a_run_visits(c: xp.Case) -> Result[Unit, Error] {
  let committed = sync_registry.read(xp.repository()?)?
  let _ = sync_registry.select(committed, .UsrItself, [])?
  let _ = sync_registry.select(committed, .Checkouts, [])?
  let boxes = [machine for machine in committed if machine.name == "boxes"][0]
  xp.expect(boxes.tailnet != null, "boxes has no tailnet address")?
  let left_alone = sync_registry.excluded(committed, .UsrItself) + sync_registry.excluded(committed, .Checkouts)
  xp.same("both duties leave boxes alone", [host.reason for host in left_alone if host.host == "boxes"].join(", "), "not kept current by usr, not kept current by usr")?
  let policy = json.read(fp"{xp.repository()?}/tailscale/policy.json")?.require(Map[Any])?.get("hosts")?.require(Map[Str])?
  xp.same_json("the tailnet policy names the registered addresses", [f"{name} {policy[name]}" for name in policy.keys()] |> sort(),
               [f"{machine.name} {machine.tailnet ?? ""}" for machine in committed if machine.tailnet != null] |> sort())?
  start(c)?
  let _ = stuff(c)?
  registry(c, [
    machine("ok", "100.0.0.1"),
    machine("old", "100.0.0.2", retiring: true),
    machine("runner", "100.0.0.3", lifecycle: "ephemeral"),
    machine("appliance", "100.0.0.4", reconcile: []),
    machine("home", "100.0.0.5", reconcile: ["usr"]),
  ])?
  for name in ["ok", "home"] {
    behave(c, name, "repo", out: REPO_OK)?
    behave(c, name, "sync", out: report("plan", CURRENT))?
  }
  behave(c, "ok", "other", out: repomod([["acme/a", "current", "at tip"]]))?
  xp.same_json("plan visits", visited(lane(c, ["hosts", "plan"])?), ["home", "ok"])?
  let repos = lane(c, ["hosts", "repos"])?
  xp.same_json("repos visits", visited(repos), ["ok"])?
  xp.has("left alone", repos.out, "left alone: old (retiring), runner (ephemeral), appliance (not kept current by usr), home (not kept current by usr)")?
  for command in ["plan", "apply", "repos"] {
    for pair in [["old", "retiring"], ["runner", "ephemeral"], ["appliance", "not kept current by usr"]] {
      let refused = lane(c, ["hosts", command, "ok", pair[0]])?
      xp.same_int(f"{command} {pair[0]} exit", refused.code, 1)?
      xp.same("refusal", refused.err, f"sync: {pair[0]} is {pair[1]}; its record is in iac's inventory/hosts.toml\n")?
      xp.same_json("nothing visited", visited(refused), [])?
    }
  }
  Ok()
}

proc an_unusable_registry_visits_nothing(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let _ = stuff(c)?
  let render = "render it with 'bin/iac render --scope usr' in iac"
  let cases = [
    ["{", f"tools/sync/hosts.json is not a host registry; {render}"],
    ["{\"schema\": 1, \"kind\": \"usr-hosts\", \"source\": \"t\", \"hosts\": [{\"name\": \"ok\", \"tailnet\": \"100.0.0.1\"}]}", f"tools/sync/hosts.json is not a host registry; {render}"],
    ["{\"schema\": 2, \"kind\": \"usr-hosts\", \"source\": \"t\", \"hosts\": []}", "tools/sync/hosts.json has schema 2, and this sync reads schema 1"],
    ["{\"schema\": 1, \"kind\": \"usr-hosts\", \"source\": \"t\", \"hosts\": []}", "tools/sync/hosts.json has no machine to sync"],
  ]
  for item in cases {
    registry_of(c).write(item[0])?
    for command in ["apply", "repos"] {
      let refused = lane(c, ["hosts", command])?
      xp.same_int("exit", refused.code, 1)?
      xp.same("refusal", refused.err, f"sync: {item[1]}\n")?
    }
  }
  registry_of(c).remove()?
  xp.same("missing", lane(c, ["hosts", "apply"])?.err, f"sync: cannot read tools/sync/hosts.json; {render}\n")
}

proc repos_reports_each_host_and_remembers_it(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let revision = stuff(c)?
  registry(c, [machine("ok", "100.0.0.1"), machine("busy", "100.0.0.2"), machine("down", "100.0.0.3"), machine("new", "100.0.0.4")])?
  behave(c, "new", "other", out: repomod([["acme/a", "rebased", "an action this sync does not know"]]))?
  let unread = lane(c, ["hosts", "repos", "new", "--dry-run"])?
  xp.same_int("unread exit", unread.code, 1)?
  see("unread", unread.out, r"(?m)^  new +failed +this sync cannot read repomod's report$")?
  registry(c, [machine("ok", "100.0.0.1"), machine("busy", "100.0.0.2"), machine("down", "100.0.0.3")])?
  behave(c, "ok", "other", out: repomod([["acme/a", "current", "at tip"], ["acme/b", "updated", "fast-forwarded"]]), err: "progress\n")?
  behave(c, "busy", "other", out: repomod([["acme/a", "fetched", "worktree is dirty"], ["acme/b", "current", "at tip"]]))?
  behave(c, "down", "other", err: "ssh: connect to host down port 22: Operation timed out\n", code: 255)?
  let first = lane(c, ["hosts", "repos"])?
  xp.same_int("offline exit", first.code, 3)?
  see("ok", first.out, r"(?m)^  ok +current +1 current · 1 updated$")?
  see("busy", first.out, r"(?m)^  busy +partial +1 current · 1 kept local work$")?
  see("down", first.out, r"(?m)^  down +offline +ssh: connect to host down port 22: Operation timed out$")?
  xp.has("kept work", first.out, "\nbusy\n  acme/a: worktree is dirty\n")?
  let script = first.logs.get("ok.other.argv")?
  xp.has("one revision", script, f"revision={revision} ")?
  xp.has("never prunes", script, "sync --keep-archived --json")?

  let remembered = lane(c, ["hosts", "status"])?
  xp.same_int("status exit", remembered.code, 3)?
  xp.same_json("status visits", visited(remembered), [])?
  see("remembered", remembered.out, r"(?m)^  busy +partial +1 current · 1 kept local work  0m ago$")?

  behave(c, "ok", "other", out: repomod([["acme/a", "failed", "fetch failed"]]), code: 1)?
  let failed = lane(c, ["hosts", "repos", "ok", "--json"])?
  xp.same_int("failed exit", failed.code, 1)?
  let document = json.decode(failed.out)?.require(Map[Any])?
  xp.expect(document.get("ok")?.require(Bool)? == false, "a failed host is not ok")?
  xp.same_json("failed host", [row.get("state")?.require(Str)? for row in document.get("hosts")?.require(List[Map[Any]])?], ["failed"])?

  behave(c, "ok", "other", out: "no report\n", err: "sh: git: not found\n", code: 127)?
  let broken = lane(c, ["hosts", "repos", "ok", "--dry-run"])?
  xp.same_int("broken exit", broken.code, 1)?
  see("broken", broken.out, r"(?m)^  ok +failed +sh: git: not found$")?
  see("a dry run is not remembered", lane(c, ["hosts", "status", "ok"])?.out, r"(?m)^  ok +failed +1 failed  0m ago$")
}

proc this_machine_runs_repomod_from_the_pinned_stuff_revision(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let revision = stuff(c)?
  registry(c, [machine("work", "100.0.0.1")])?
  tailscale(c, "100.0.0.1\n")?
  rig.script(c, "home/.local/bin/gh", "#!/bin/sh\nexit 0\n")?
  let found = lane(c, ["hosts", "repos"])?
  xp.same_int("exit", found.code, 0)?
  see("local", found.out, r"(?m)^  work +current +1 current$")?
  xp.same("arguments", found.logs.get("repomod.argv")?, "sync\n--keep-archived\n--json\n--workers\n8\n")?
  xp.same_json("no ssh", visited(found), [])?
  let trees = fp"{rig.environment(c)?.get("HOME")?}/.cache/usr/fleet-stuff"
  xp.same_json("one clean copy", [entry.name for entry in fs.children(trees)?], [revision])?
  let preview = lane(c, ["hosts", "repos", "--dry-run"])?
  xp.same("preview arguments", preview.logs.get("repomod.argv")?, "sync\n--keep-archived\n--json\n--workers\n8\n--dry-run\n")
}

proc a_broken_github_login_stops_before_the_first_repository(c: xp.Case) -> Result[Unit, Error] {
  start(c)?
  let _ = stuff(c)?
  registry(c, [machine("work", "100.0.0.1")])?
  tailscale(c, "100.0.0.1\n")?
  rig.script(c, "home/.local/bin/gh", "#!/bin/sh\nprintf '%s\\n' \"$@\" >> \"$FLEET_FAKE/log/gh.argv\"\necho 'X Failed to log in to github.com' >&2\nexit 1\n")?
  for args in [["hosts", "repos"], ["hosts", "repos", "--dry-run"]] {
    let found = lane(c, args)?
    xp.same_int("exit", found.code, 1)?
    see("one line", found.out, r"(?m)^  work +failed +gh auth status failed for github\.com: run 'gh auth login' on this host$")?
    xp.same("one login check", found.logs.get("gh.argv")?, "auth\nstatus\n--hostname\ngithub.com\n")?
    xp.expect("repomod.argv" not in found.logs, "repomod ran without a GitHub login")?
  }
}

const CASES = [PLAN, BEHIND, DEFAULT, DOCTOR, PULL, APPLY, FILTER, ARGUMENTS, MAPS, REFUSALS, ORDER, NO_TAILSCALE,
               LOCAL_PLAN, LOCAL_APPLY, LOCAL_BLOCKED, LOCAL_PULL, TIMEOUTS]
const REPLAY_CASES = [CORRUPTED, REFUSED, UNREADABLE, STATES, LOCAL_REPOS, LOGIN]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "FleetReportTests.test_plan_classifies_every_host" => plan_classifies_every_host(c)
    "FleetReportTests.test_a_behind_host_is_a_preview_of_its_old_revision_never_a_green_tick" => a_behind_host_is_a_preview_of_its_old_revision_never_a_green_tick(c)
    "FleetReportTests.test_default_command_is_plan_and_show_all_lists_quiet_tasks" => default_command_is_plan_and_show_all_lists_quiet_tasks(c)
    "FleetReportTests.test_doctor_counts_pending_work_as_failure" => doctor_counts_pending_work_as_failure(c)
    "FleetReportTests.test_pull_reports_the_checkout_only" => pull_reports_the_checkout_only(c)
    "FleetReportTests.test_apply_syncs_only_hosts_whose_checkout_is_usable" => apply_syncs_only_hosts_whose_checkout_is_usable(c)
    "FleetReportTests.test_host_filter_keeps_policy_order_and_unknown_hosts_fail" => host_filter_keeps_policy_order_and_unknown_hosts_fail(c)
    "FleetReportTests.test_hosts_argument_errors" => hosts_argument_errors(c)
    "FleetReportTests.test_all_maps_to_the_fleet_command" => all_maps_to_the_fleet_command(c)
    "FleetReportTests.test_all_refusals" => all_refusals(c)
    "FleetReportTests.test_stderr_lists_hosts_in_completion_order" => stderr_lists_hosts_in_completion_order(c)
    "FleetPolicyTests.test_a_missing_tailscale_leaves_every_host_remote" => a_missing_tailscale_leaves_every_host_remote(c)
    "FleetLocalHostTests.test_local_host_plan_runs_in_the_checkout" => local_host_plan_runs_in_the_checkout(c)
    "FleetLocalHostTests.test_local_apply_fast_forwards_then_syncs" => local_apply_fast_forwards_then_syncs(c)
    "FleetLocalHostTests.test_local_blocked_pull_never_applies" => local_blocked_pull_never_applies(c)
    "FleetLocalHostTests.test_pull_and_doctor_on_the_local_host" => pull_and_doctor_on_the_local_host(c)
    "FleetTimeoutTests.test_timeouts_classify" => timeouts_classify(c)
    "FleetReplayTests.test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    "FleetRegistryTests.test_the_registry_decides_which_hosts_a_run_visits" => the_registry_decides_which_hosts_a_run_visits(c)
    "FleetRegistryTests.test_an_unusable_registry_visits_nothing" => an_unusable_registry_visits_nothing(c)
    "FleetReposTests.test_repos_reports_each_host_and_remembers_it" => repos_reports_each_host_and_remembers_it(c)
    "FleetReposTests.test_this_machine_runs_repomod_from_the_pinned_stuff_revision" => this_machine_runs_repomod_from_the_pinned_stuff_revision(c)
    "FleetReposTests.test_a_broken_github_login_stops_before_the_first_repository" => a_broken_github_login_stops_before_the_first_repository(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, REPLAY_CASES, dispatch, args)
