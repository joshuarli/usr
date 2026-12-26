##! Starting bridge workers in budget leaves: agent-admit runs for real, and a fake launcher and a scratch tree stand in for the host's.

use xsh_test

type Host = {root: Path, tree: Path, log: Path, bin: Path, overlay: Map[Str]}

const CASES = [
  "a-worker-starts-in-its-own-leaf", "a-full-budget-refuses-before-the-start", "another-launcher-failure-is-final", "a-low-disk-is-busy",
  "a-host-below-the-budget-says-so", "unenforced-limits-start-nothing", "the-bridge-decides-admission", "only-a-busy-host-is-asked-again",
  "a-reason-is-the-last-line", "an-ended-leaf-is-removed", "a-launcher-that-hangs-is-stopped",
]
const NAMES = ["USR_ADMISSION", "USR_ADMISSION_TREE", "USR_ADMISSION_LAUNCHER", "USR_ADMISSION_REGISTRY", "FAKE_LAUNCHER_STATUS"]
const LAUNCHER = r"""#!/bin/sh
printf '%s\n' "$@" >>"$FAKE_LAUNCHER_LOG"
if [ -n "${FAKE_LAUNCHER_STATUS:-}" ]; then
  echo "launcher: fake refusal" >&2
  exit "$FAKE_LAUNCHER_STATUS"
fi
while [ "$#" -gt 0 ] && [ "$1" != -- ]; do shift; done
shift
exec "$@"
"""
const PROBE = r"""use host_admission as admission
use json_record as records
use provider_access as access

proc started() -> Result[Int, Error] {
  let output = fp"{args[1]}/one.codex.ndjson"
  let worker = admission.worker(args[2..], admission.leaf_of("codex", output), access.worker_environment()?)?
  admission.start(worker, fp"{args[1]}", fp"{args[1]}", output:, errors: fp"{args[1]}/one.stderr", hint: "See the log.")
}

proc attempts(failure: Error, refusals: Int, window_ms: Int, pause_ms: Int) -> Result[Str, Error] {
  let deadline = admission.budget_deadline(window_ms:)?
  var asked = 0
  loop {
    asked += 1
    return Ok(f"started after {asked}") when asked > refusals
    return Ok(f"refused after {asked}") when !admission.may_retry(failure, deadline, pause_ms:)?
  }
}

match args[0] {
  "start" => {
    match started() {
      Ok(pid) => print f"started {pid}"
      Err(failure) => print f"{if failure is admission.AdmissionError.Busy { "busy" } else { "final" }}: {failure.message}"
    }
  }
  "worker" => {
    let worker = admission.worker(["fx", "ask"], "leaf", {HOME: b"/worker"})?
    print (json.encode({leaf: worker.leaf, argv: worker.argv, environment: {name: value.utf8()? for {key: name, value} in worker.environment}})?)
  }
  "retry" => {
    let busy = admission.AdmissionError.Busy("busy")
    print (attempts(busy, 1, 0, 1)?)
    print (attempts(busy, 2, 5000, 1)?)
    print (attempts(admission.AdmissionError.Final("never fits"), 1, 5000, 1)?)
    print (attempts(busy, 99, 200, 150)?)
  }
  "reason" => print (admission.refusal_reason(args[1]))
  "release" => admission.release_leaf(args[1], wait_ms: 100)?
  else => exit 2
}
"""

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

proc declare(host: Host, limits: Map[Any]) -> Result[Unit, Error] {
  var entry = limits
  entry["name"] = system.hostname()?.split(".")[0]
  entry["reconcile"] = []
  (host.root / "hosts.json").write(json.encode({hosts: [entry], kind: "usr-hosts", schema: 1})?)?
  Ok()
}

proc new_host(name: Str) -> Result[Host, Error] {
  let root = temp / name
  let bin = root / "bin"
  for each in [root / "experimental/agent", bin, root / "run", root / "work"] { each.mkdir(parents: true)? }
  xsh_test.write_exec(root / "launcher", LAUNCHER)?
  xsh_test.write_exec(bin / "worker", f"#!/bin/sh\nprintf '%s %s\\n' \"$$\" \"$USR_SCOPED_WORKER\" > '{root}/marker'\necho out\necho err >&2\n")?
  let host = Host(root:, tree: root / "experimental", log: root / "launcher.log", bin:, overlay: {
    USR_ADMISSION_TREE: f"{root}/experimental", USR_ADMISSION_LAUNCHER: f"{root}/launcher", USR_ADMISSION_REGISTRY: f"{root}/hosts.json",
    XDG_RUNTIME_DIR: f"{root}/run", XDG_STATE_HOME: "/dev/null", FAKE_LAUNCHER_LOG: f"{root}/launcher.log", PATH: f"{bin}:/usr/bin:/bin",
    XSH_MODULE_PATH: f"{source}/tools/subagent-bridge/src:{source}/tools/policy",
  })
  declare(host, {memory_reserved: null, cpu_lanes: null})?
  Ok(host)
}

proc probe(host: Host, given: List[Str], changes: Map[Str] = {}) -> Result[Str, Error] {
  var overlay = host.overlay
  for {key, value} in changes { overlay[key] = value }
  let ran = xsh_test.exec([applet.current_exe()?.display(), f"{temp}/probe.xsh", @given], temp, overlay:, drop: [name for name in NAMES if name not in overlay])?
  xsh_test.same_int(f"{given[0]}: {ran.err}", ran.code, 0)?
  Ok(ran.out.trim())
}

proc start(host: Host, changes: Map[Str] = {}) -> Result[Str, Error] {
  let work = host.root / "work"
  work.remove()?
  work.mkdir()?
  probe(host, ["start", work.display(), "worker"], changes:)
}

proc after(listed: List[Str], flag: Str) -> Str {
  for index in range(listed.len() - 1) { return listed[index + 1] when listed[index] == flag }
  ""
}

proc eventually(location: Path) -> Result[Unit, Error] {
  for _ in range(300) {
    return Ok() when location.exists()?
    time.sleep(10ms)?
  }
  Err(xsh_test.TestError.Failed(f"{location} did not appear"))
}

proc refused(host: Host, answer: Str, kind: Str, says: Str, asked: Bool) -> Result[Unit, Error] {
  xsh_test.expect(answer.starts_with(f"{kind}: ") and says in answer, answer)?
  xsh_test.expect(answer.ends_with("See the log."), f"the hint is missing: {answer}")?
  xsh_test.expect(!(host.root / "marker").exists()?, "an unbudgeted worker started")?
  xsh_test.expect(host.log.exists()? == asked, f"whether the launcher was asked is not {asked}")
}

proc starts_in_leaf() -> Result[Unit, Error] {
  let host = new_host("leaf")?
  let answer = start(host)?
  xsh_test.expect(answer.starts_with("started "), answer)?
  eventually(host.root / "marker")?
  time.sleep(200ms)?
  let launched = host.log.read_text()?.lines()
  xsh_test.same("the leaf", after(launched, "--cgroup"), f"{host.tree}/agent/bridge-codex-one")?
  xsh_test.same("the memory", after(launched, "--memory-max"), "4G")?
  xsh_test.same("the processes", after(launched, "--pids-max"), "4096")?
  xsh_test.same("the worker's PID and environment", (host.root / "marker").read_text()?.trim(), f"{answer.fields()[1]} 1")?
  xsh_test.same("the output", (host.root / "work/one.codex.ndjson").read_text()?, "out\n")?
  xsh_test.same("the errors", (host.root / "work/one.stderr").read_text()?, "err\n")?
  xsh_test.same_int("the mode of the output", fs.stat(host.root / "work/one.codex.ndjson")?.mode % 0o1000, 0o600)?
  xsh_test.expect(!(host.root / "work/bridge-codex-one.admitted").exists()?, "the ready marker was left")
}

proc full_budget() -> Result[Unit, Error] {
  let host = new_host("full")?
  refused(host, start(host, changes: {FAKE_LAUNCHER_STATUS: "75", XDG_STATE_HOME: f"{host.root}/state"})?, "busy", "launcher: fake refusal", true)?
  xsh_test.same_int("launches", [line for line in host.log.read_text()?.lines() if line == "--cgroup"].len(), 2)?
  let log = host.root / "state/agent-admit/jobs.tsv"
  eventually(log)?
  time.sleep(2500ms)?
  xsh_test.same_int("lines for one refused start", log.read_text()?.lines().len(), 1)
}

proc other_failure() -> Result[Unit, Error] {
  let host = new_host("other")?
  refused(host, start(host, changes: {FAKE_LAUNCHER_STATUS: "2"})?, "final", "ended with status 2 and no worker started", true)
}

proc low_disk() -> Result[Unit, Error] {
  let host = new_host("disk")?
  declare(host, {memory_reserved: null, cpu_lanes: null, disk_free_min: "1G"})?
  xsh_test.write_exec(host.bin / "df", "#!/bin/sh\nprintf 'Filesystem 1024-blocks Used Available Capacity Mounted on\\n/dev/x 9 9 1048575 99%% /\\n'\n")?
  refused(host, start(host)?, "busy", "free, below this host's floor", false)?
  refused(host, start(host, changes: {USR_ADMISSION_TREE: f"{host.root}/absent"})?, "busy", "free, below this host's floor", false)
}

proc small_host() -> Result[Unit, Error] {
  let host = new_host("small")?
  (host.tree / "memory.max").write("67108864\n")?
  let answer = start(host)?
  refused(host, answer, "final", "can never hold a bridge worker", false)?
  xsh_test.expect("another host instead of retrying" in answer, answer)
}

proc unenforced() -> Result[Unit, Error] {
  let host = new_host("unenforced")?
  let absent: Map[Str] = {USR_ADMISSION_TREE: f"{host.root}/absent"}
  declare(host, {memory_reserved: "1K", cpu_lanes: null})?
  refused(host, start(host, changes: absent)?, "final", "limits are not enforced", false)?
  (host.root / "hosts.json").write("{")?
  refused(host, start(host, changes: absent)?, "final", "not readable", false)
}

proc bridge_decides() -> Result[Unit, Error] {
  let host = new_host("decides")?
  let direct = json.encode({leaf: null, argv: ["fx", "ask"], environment: {HOME: "/worker"}})?
  let forwarded = {HOME: "/worker", USR_ADMISSION_TREE: host.tree.display(), USR_ADMISSION_LAUNCHER: f"{host.root}/launcher", USR_ADMISSION_REGISTRY: f"{host.root}/hosts.json"}
  let admitted = json.decode(probe(host, ["worker"])?)?
  xsh_test.expect(admitted == json.decode(json.encode({leaf: "leaf", argv: ["fx", "ask"], environment: forwarded})?)?, json.encode(admitted)?)?
  for each in [["USR_ADMISSION", "off"], ["USR_ADMISSION_TREE", f"{host.root}/absent"]] {
    var changes: Map[Str] = {}
    changes[each[0]] = each[1]
    xsh_test.expect(json.decode(probe(host, ["worker"], changes:)?)? == json.decode(direct)?, f"{each[0]} did not start the worker directly")?
  }
  let answer = start(host, changes: {USR_ADMISSION: "off"})?
  xsh_test.expect(answer.starts_with("started "), answer)?
  eventually(host.root / "marker")?
  xsh_test.expect(!host.log.exists()?, "a direct start asked the launcher")
}

proc asked_again() -> Result[Unit, Error] {
  xsh_test.same("the attempts", probe(new_host("again")?, ["retry"])?, "refused after 1\nstarted after 3\nrefused after 1\nrefused after 2")
}

proc last_line() -> Result[Unit, Error] {
  let host = new_host("reason")?
  let floor = "the filesystem of /w has 9M free, below this host's floor of 1G"
  xsh_test.same("a refusal", probe(host, ["reason", f"note\nagent-admit: {floor}; codex did not start\n"])?, floor)?
  xsh_test.same("no refusal", probe(host, ["reason", ""])?, "")
}

proc leaf_removed() -> Result[Unit, Error] {
  let host = new_host("release")?
  let ended = host.tree / "agent/ended"
  ended.mkdir()?
  let _ = probe(host, ["release", "ended"])?
  xsh_test.expect(!ended.exists()?, "the leaf stayed")?
  let live = host.tree / "agent/live"
  live.mkdir()?
  (live / "cgroup.procs").write("1\n")?
  let _ = probe(host, ["release", "live"])?
  let _ = probe(host, ["release", "absent"])?
  xsh_test.expect((live / "cgroup.procs").exists()?, "a leaf in use was emptied")
}

proc hanging() -> Result[Unit, Error] {
  let host = new_host("hangs")?
  xsh_test.write_exec(host.root / "launcher", f"#!/bin/sh\necho $$ > '{host.root}/pid'\nexec sleep 60\n")?
  let answer = start(host)?
  xsh_test.expect(answer.starts_with("final: ") and "did not finish within 15000 ms; the worker was stopped" in answer, answer)?
  time.sleep(200ms)?
  match process.kill((host.root / "pid").read_text()?.trim().parse_int()?, signal: "0") {
    Ok(_) => Err(xsh_test.TestError.Failed("the launcher still runs"))
    Err(_) => Ok()
  }
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "a-worker-starts-in-its-own-leaf" => starts_in_leaf()
    "a-full-budget-refuses-before-the-start" => full_budget()
    "another-launcher-failure-is-final" => other_failure()
    "a-low-disk-is-busy" => low_disk()
    "a-host-below-the-budget-says-so" => small_host()
    "unenforced-limits-start-nothing" => unenforced()
    "the-bridge-decides-admission" => bridge_decides()
    "only-a-busy-host-is-asked-again" => asked_again()
    "a-reason-is-the-last-line" => last_line()
    "an-ended-leaf-is-removed" => leaf_removed()
    "a-launcher-that-hangs-is-stopped" => hanging()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

(temp / "probe.xsh").write(PROBE)?
let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
