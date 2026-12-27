use xsh_test

let source = p".".resolve()?
let script = fp"{source}/dotfiles/base/.local/bin/agent-admit"
let launcher_text = r"""#!/bin/sh
printf '%s\n' "$@" >>"$ADMIT_TEST_LAUNCHES"
if [ -n "${ADMIT_TEST_REFUSE:-}" ] && [ "$(grep -c '^--cgroup$' "$ADMIT_TEST_LAUNCHES")" -le "$ADMIT_TEST_REFUSE" ]; then
  echo "launcher: fixture budget is full" >&2
  exit 75
fi
while [ "$1" != -- ]; do shift; done
shift
exec "$@"
"""

type Rig = {root: Path, tree: Path, launches: Path, runtime: Path, scene: Map[Str]}

# A registry that declares these limits, as JSON values, for this machine, and tight ones for its neighbours.
proc declare_limits(registry: Path, reserved: Str, lanes: Str, floor: Str) -> Result[Unit, Error] {
  let own = (run.text uname -n)?.trim().split(".")[0]
  let neighbour = "{\"cpu_lanes\": 1, \"disk_free_min\": \"900T\", \"memory_reserved\": \"1K\", \"name\": \"" + own + "-2\", \"reconcile\": []}"
  registry.write("{\n  \"hosts\": [\n    " + neighbour + ",\n    {\n      \"cpu_lanes\": " + lanes + ",\n      \"disk_free_min\": " + floor + ",\n      \"memory_reserved\": " + reserved +
                 ",\n      \"name\": \"" + own + "\",\n      \"reconcile\": [\n        \"usr\"\n      ]\n    },\n    " + neighbour +
                 "\n  ],\n  \"kind\": \"usr-hosts\",\n  \"schema\": 1\n}\n")
}

# Declares lanes and a reserve that leaves 64M of this machine for work, or returns false where /proc/meminfo is missing.
proc leave_64m(rig: Rig, lanes: Str) -> Result[Bool, Error] {
  if !p"/proc/meminfo".exists()? { return Ok(false) }
  let line = [line for line in p"/proc/meminfo".read_text()?.lines() if line.starts_with("MemTotal:")][0]
  let total = line.replace("MemTotal:", with: "").replace("kB", with: "").trim() as Int
  declare_limits(fp"{rig.root}/hosts.json", f"\"{total - 65536}K\"", lanes, "null")?
  Ok(true)
}

proc build(work: Path) -> Result[Rig, Error] {
  let tree = fp"{work}/experimental"
  fp"{tree}/agent".mkdir(parents: true)?
  let runtime = fp"{work}/run"
  runtime.mkdir()?
  let launcher = fp"{work}/launcher"
  xsh_test.write_exec(launcher, launcher_text)?
  let launches = fp"{work}/launches"
  let registry = fp"{work}/hosts.json"
  declare_limits(registry, "null", "null", "null")?
  let scene: Map[Str] = {
    HOME: work.display(), PATH: "/usr/bin:/bin", XDG_RUNTIME_DIR: runtime.display(), USR_ADMISSION_TREE: tree.display(),
    USR_ADMISSION_REGISTRY: registry.display(), USR_ADMISSION_LAUNCHER: launcher.display(), ADMIT_TEST_LAUNCHES: launches.display(), ADMIT_TEST_KEEP: "two words\nand a line",
  }
  Ok(Rig(root: work, tree: tree, launches: launches, runtime: runtime, scene: scene))
}

pure env_argv(scene: Map[Str]) -> List[Str] {
  ["/usr/bin/env", "-i"] + [f"{key}={value}" for {key, value} in scene]
}

pure with_env(scene: Map[Str], extra: Map[Str]) -> Map[Str] {
  var all = scene
  for {key, value} in extra {
    all[key] = value
  }
  all
}

proc admit(rig: Rig, scene: Map[Str], args: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(env_argv(scene) + ["/bin/sh", script.display()] + args, rig.root, limit: 10s)
}

proc launches(rig: Rig) -> Result[List[Str], Error] {
  if !rig.launches.exists()? { return Ok([]) }
  Ok(rig.launches.read_text()?.lines())
}

proc same_list(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  xsh_test.expect(got == want, f"{label}: expected {json.encode(want)?}, got {json.encode(got)?}")
}

let probe = ["--", "/bin/sh", "-c", "printf '%s|%s|%s' \"$$\" \"$ADMIT_TEST_KEEP\" \"$USER_GIVEN\"; exit 7"]

proc help_is_complete_and_usage_errors_exit_two(rig: Rig) -> Result[Unit, Error] {
  for args in [[], ["-h"], ["--help"]] {
    let shown = admit(rig, rig.scene, args)?
    xsh_test.same_int(json.encode(args)?, shown.code, 0)?
    xsh_test.has(json.encode(args)?, shown.out, "usage: agent-admit")?
    xsh_test.has(json.encode(args)?, shown.out, "\nExamples:\n  agent-admit --class bench --name stuff-build")?
    xsh_test.has(json.encode(args)?, shown.out, "USR_ADMISSION=off")?
    xsh_test.has(json.encode(args)?, shown.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr")?
  }
  for args in [["--bogus", "--", "true"], ["--memory-max"], ["--memory-max", "1G"], ["--memory-max", "1G", "--"],
               ["--class", "niceforge", "--memory-max", "1G", "--", "true"], ["--name", ".hidden", "--memory-max", "1G", "--", "true"],
               ["--wait", "10", "--memory-max", "1G", "--", "true"], ["--wait", "0s", "--memory-max", "1G", "--", "true"],
               ["--name", "a/b", "--memory-max", "1G", "--", "true"], ["--", "true"]] {
    let refused = admit(rig, rig.scene, args)?
    xsh_test.same_int(f"{json.encode(args)?} {refused.err}", refused.code, 2)?
    xsh_test.same(json.encode(args)?, refused.out, "")?
  }
  same_list("launcher calls", launches(rig)?, [])
}

proc the_command_starts_in_its_leaf_with_its_pid_and_environment(rig: Rig) -> Result[Unit, Error] {
  let ready = fp"{rig.root}/ready"
  let scene = with_env(rig.scene, xsh_test.single("USER_GIVEN", "kept"))
  let launched = xsh_test.exec_launched(env_argv(scene) + ["/bin/sh", script.display(), "--class", "bench", "--name", "probe.1",
                                         "--memory-max", "1G", "--ready", ready.display()] + probe, rig.root, limit: 10s)?
  xsh_test.same_int(launched.run.err, launched.run.code, 7)?
  xsh_test.same("pid and environment", launched.run.out, f"{launched.pid}|two words\nand a line|kept")?
  xsh_test.expect(ready.exists()?, "the ready file was not created")?
  let argv = launches(rig)?
  same_list("launcher argv", argv[0..8], ["--cgroup", f"{rig.tree}/bench/probe.1", "--memory-max", "1G", "--", "/usr/bin/env", "-i", "/bin/sh"])?
  xsh_test.expect("--pids-max" not in argv, "--pids-max was passed without being asked for")?
  same_list("environment FIFOs left behind", [entry.name for entry in fs.children(fp"{rig.runtime}/agent-admit")?], [])
}

proc a_full_budget_refuses_without_running_the_command(rig: Rig) -> Result[Unit, Error] {
  let marker = fp"{rig.root}/ran"
  let refused = admit(rig, with_env(rig.scene, xsh_test.single("ADMIT_TEST_REFUSE", "1")),
                      ["--memory-max", "30G", "--pids-max", "64", "--", "/bin/sh", "-c", f"touch '{marker}'"])?
  xsh_test.same_int(refused.err, refused.code, 75)?
  xsh_test.has("refusal", refused.err, "fixture budget is full")?
  xsh_test.expect(!marker.exists()?, "a refused command ran")?
  let argv = launches(rig)?
  xsh_test.expect(argv[1].starts_with(f"{rig.tree}/agent/agent-"), f"default leaf name: {argv[1]}")?
  same_list("budget", argv[2..6], ["--memory-max", "30G", "--pids-max", "64"])
}

proc waiting_retries_a_refusal_and_keeps_input_environment_and_status(rig: Rig) -> Result[Unit, Error] {
  let scene = with_env(rig.scene, {ADMIT_TEST_REFUSE: "2", USER_GIVEN: "kept"})
  let command = ["/bin/sh", "-c", "read -r line; printf '%s|%s' \"$line\" \"$USER_GIVEN\"; exit 75"]
  let ran = xsh_test.exec(env_argv(scene) + ["/bin/sh", script.display(), "--wait", "30s", "--memory-max", "1G", "--"] + command, rig.root,
                          input: "typed\n", limit: 20s)?
  xsh_test.same_int(ran.err, ran.code, 75)?
  xsh_test.same("input and environment", ran.out, "typed|kept")?
  xsh_test.same_int("launches", [line for line in launches(rig)? if line == "--cgroup"].len(), 3)
}

proc waiting_gives_up_at_the_deadline(rig: Rig) -> Result[Unit, Error] {
  let marker = fp"{rig.root}/ran"
  let refused = admit(rig, with_env(rig.scene, xsh_test.single("ADMIT_TEST_REFUSE", "99")),
                      ["--wait", "2s", "--memory-max", "1G", "--", "/bin/sh", "-c", f"touch '{marker}'"])?
  xsh_test.same_int(refused.err, refused.code, 75)?
  xsh_test.expect(!marker.exists()?, "a refused command ran")
}

proc a_stopped_wait_stops_the_command(rig: Rig) -> Result[Unit, Error] {
  let command = f"trap 'echo stopped; exit 9' TERM; : >'{rig.root}/up'; while :; do sleep 0.1; done"
  let driver = r"""
"$@" &
admit=$!
while [ ! -e up ]; do sleep 0.1; done
kill -TERM "$admit"
wait "$admit"
"""
  let ran = xsh_test.exec(env_argv(rig.scene) + ["/bin/sh", "-c", driver, "driver", "/bin/sh", script.display(), "--wait", "5s",
                                               "--memory-max", "1G", "--", "/bin/sh", "-c", command], rig.root, limit: 10s)?
  xsh_test.same_int(ran.err, ran.code, 9)?
  xsh_test.same("the command got TERM", ran.out, "stopped\n")?
  let queued = r"""
"$@" &
admit=$!
while ! grep -q '^--cgroup$' launches 2>/dev/null; do sleep 0.1; done
kill -TERM "$admit"
wait "$admit"
"""
  rig.launches.remove()?
  let waited = xsh_test.exec(env_argv(with_env(rig.scene, xsh_test.single("ADMIT_TEST_REFUSE", "99"))) +
                             ["/bin/sh", "-c", queued, "driver", "/bin/sh", script.display(), "--wait", "1h", "--memory-max", "1G", "--", "true"],
                             rig.root, limit: 10s)?
  xsh_test.same_int(waited.err, waited.code, 143)
}

proc no_tree_or_the_opt_out_runs_directly(rig: Rig) -> Result[Unit, Error] {
  let ready = fp"{rig.root}/ready"
  let absent = with_env(rig.scene, {USR_ADMISSION_TREE: f"{rig.root}/absent", USER_GIVEN: "direct"})
  let direct = admit(rig, absent, ["--ready", ready.display(), "--class", "unchecked"] + probe)?
  xsh_test.same_int(direct.err, direct.code, 7)?
  xsh_test.same("no warning without the tree", direct.err, "")?
  xsh_test.expect(ready.exists()?, "the ready file was not created")?
  let off = admit(rig, with_env(rig.scene, {USR_ADMISSION: "off", USER_GIVEN: "off"}), ["--memory-max", "1G"] + probe)?
  xsh_test.same_int(off.err, off.code, 7)?
  xsh_test.has("opt-out warning", off.err, "USR_ADMISSION=off: /bin/sh runs outside the host budget")?
  same_list("launcher calls", launches(rig)?, [])
}

proc a_host_that_declares_limits_never_runs_unbudgeted(rig: Rig) -> Result[Unit, Error] {
  if !leave_64m(rig, "1")? { return Ok() }
  let marker = fp"{rig.root}/ran"
  let command = ["--", "/bin/sh", "-c", f"touch '{marker}'"]
  let absent = with_env(rig.scene, xsh_test.single("USR_ADMISSION_TREE", f"{rig.root}/absent"))
  for waiting in [[], ["--wait", "1h"]] {
    let refused = admit(rig, absent, waiting + ["--memory-max", "16M"] + command)?
    xsh_test.same_int(refused.err, refused.code, 78)?
    xsh_test.has("no tree", refused.err, "declares admission limits, but")?
    xsh_test.has("no tree", refused.err, "/bin/sh did not start")?
  }
  for cap in ["max", "67112960"] {
    fp"{rig.tree}/memory.max".write(cap + "\n")?
    let refused = admit(rig, rig.scene, ["--memory-max", "16M"] + command)?
    xsh_test.same_int(f"tree at {cap}: {refused.err}", refused.code, 78)?
  }
  declare_limits(fp"{rig.root}/hosts.json", "\"1M\"", "null", "null")?
  let half = admit(rig, absent, ["--memory-max", "16M"] + command)?
  xsh_test.same_int(half.err, half.code, 78)?
  xsh_test.has("half a declaration", half.err, "are not usable")?
  for text in ["{", "{\"hosts\": []}"] {
    fp"{rig.root}/hosts.json".write(text)?
    let unknown = admit(rig, absent, ["--memory-max", "16M"] + command)?
    xsh_test.same_int(unknown.err, unknown.code, 78)?
    xsh_test.has("an unreadable registry", unknown.err, "cannot read")?
  }
  xsh_test.expect(!marker.exists()?, "a refused command ran")?
  same_list("launcher calls", launches(rig)?, [])
}

# A df that reports these free KiB, one per call, and then keeps reporting the last; its total and used columns say otherwise.
proc free_space(rig: Rig, readings: List[Int]) -> Result[Map[Str], Error] {
  let bin = fp"{rig.root}/bin"
  bin.mkdir(parents: true)?
  fp"{rig.root}/free".write([f"{reading}" for reading in readings].join("\n") + "\n")?
  xsh_test.write_exec(fp"{bin}/df", r"""#!/bin/sh
printf 'Filesystem 1024-blocks Used Available Capacity Mounted on\nmap auto x 99999999 99999999 %s 97%% /a b\n' "$(head -n 1 "$HOME/free")"
[ "$(wc -l <"$HOME/free")" -lt 2 ] || { tail -n +2 "$HOME/free" >"$HOME/free.next"; mv "$HOME/free.next" "$HOME/free"; }
""")?
  Ok(with_env(rig.scene, xsh_test.single("PATH", f"{bin}:/usr/bin:/bin")))
}

proc a_disk_below_the_floor_refuses_until_there_is_space(rig: Rig) -> Result[Unit, Error] {
  let marker = fp"{rig.root}/ran"
  let registry = fp"{rig.root}/hosts.json"
  let command = ["--memory-max", "1G", "--", "/bin/sh", "-c", f"echo >>'{marker}'"]
  let absent = xsh_test.single("USR_ADMISSION_TREE", f"{rig.root}/absent")
  let undeclared = admit(rig, free_space(rig, [1])?, command)?
  xsh_test.same_int(f"undeclared: {undeclared.err}", undeclared.code, 0)?
  marker.remove()?
  rig.launches.remove()?
  declare_limits(registry, "null", "null", "\"1G\"")?
  for scene in [free_space(rig, [1048575])?, with_env(free_space(rig, [1048575])?, absent)] {
    let refused = admit(rig, scene, command)?
    xsh_test.same_int(refused.err, refused.code, 75)?
    xsh_test.has("the free space and the floor", refused.err, f"has 1023M free, below this host's floor of 1G; /bin/sh did not start")?
    xsh_test.has("the directory", refused.err, rig.root.name())?
    let waited = admit(rig, scene, ["--wait", "2s"] + command)?
    xsh_test.same_int(waited.err, waited.code, 75)?
  }
  xsh_test.expect(!marker.exists()?, "a refused command ran")?
  same_list("launcher calls", launches(rig)?, [])?
  for overlay in [xsh_test.single("USER_GIVEN", "tree"), absent] {
    let enough = admit(rig, with_env(free_space(rig, [1048576])?, overlay), command)?
    xsh_test.same_int(enough.err, enough.code, 0)?
    let freed = admit(rig, with_env(free_space(rig, [5, 1048576])?, overlay), ["--wait", "30s"] + command)?
    xsh_test.same_int(freed.err, freed.code, 0)?
  }
  xsh_test.same_int("commands run", marker.read_text()?.lines().len(), 4)?
  rig.launches.remove()?
  let filled = with_env(free_space(rig, [1048576, 1048576, 5])?, xsh_test.single("ADMIT_TEST_REFUSE", "1"))
  let refused = admit(rig, filled, ["--wait", "3s"] + command)?
  xsh_test.same_int(f"filled while waiting for memory: {refused.err}", refused.code, 75)?
  xsh_test.same_int("launches", [line for line in launches(rig)? if line == "--cgroup"].len(), 1)?
  declare_limits(registry, "null", "null", "\"plenty\"")?
  let unusable = admit(rig, free_space(rig, [1048576])?, command)?
  xsh_test.same_int(unusable.err, unusable.code, 78)?
  declare_limits(registry, "null", "null", "\"1G\"")?
  let blind = free_space(rig, [1048576])?
  xsh_test.write_exec(fp"{rig.root}/bin/df", "#!/bin/sh\nexit 1\n")?
  let unread = admit(rig, blind, command)?
  xsh_test.same_int(unread.err, unread.code, 78)?
  xsh_test.same_int("commands run", marker.read_text()?.lines().len(), 4)
}

proc a_size_the_host_can_never_hold_is_not_retried(rig: Rig) -> Result[Unit, Error] {
  let marker = fp"{rig.root}/ran"
  let command = ["--wait", "1h", "--memory-max", "4G", "--", "/bin/sh", "-c", f"touch '{marker}'"]
  fp"{rig.tree}/memory.max".write("67108864\n")?
  let small = admit(rig, rig.scene, command)?
  xsh_test.same_int(small.err, small.code, 69)?
  xsh_test.has("a small tree", small.err, "4G never fits")?
  if leave_64m(rig, "1")? {
    for tree in [rig.tree.display(), f"{rig.root}/absent"] {
      let refused = admit(rig, with_env(rig.scene, xsh_test.single("USR_ADMISSION_TREE", tree)), command)?
      xsh_test.same_int(refused.err, refused.code, 69)?
    }
  }
  xsh_test.expect(!marker.exists()?, "a refused command ran")?
  same_list("launcher calls", launches(rig)?, [])
}

proc each_leaf_reserves_a_lane_of_the_tree(rig: Rig) -> Result[Unit, Error] {
  if !leave_64m(rig, "1")? { return Ok() }
  fp"{rig.tree}/memory.max".write("67108864\n")?
  for item in [["1", "16M", "67108864"], ["2", "16M", "33554432"], ["2", "48M", "48M"], ["1", "64M", "64M"]] {
    let _ = leave_64m(rig, item[0])?
    if rig.launches.exists()? { rig.launches.remove()? }
    let ran = admit(rig, rig.scene, ["--memory-max", item[1], "--", "true"])?
    xsh_test.same_int(ran.err, ran.code, 0)?
    xsh_test.same(f"{item[0]} lanes, {item[1]}", launches(rig)?[3], item[2])?
  }
  Ok()
}

proc recorded(rig: Rig, count: Int) -> Result[List[List[Str]], Error] {
  let log = fp"{rig.root}/.local/state/agent-admit/jobs.tsv"
  let deadline = time.monotonic()? + 8000000000
  while time.monotonic()? < deadline and (!log.exists()? or log.read_text()?.lines().len() < count) { time.sleep(50ms)? }
  let lines = log.read_text()?.lines()
  xsh_test.same_int("recorded jobs", lines.len(), count)?
  Ok([line.split("\t") for line in lines])
}

proc each_job_leaves_one_line_without_its_command(rig: Rig) -> Result[Unit, Error] {
  let leaf = fp"{rig.tree}/bench/probe"
  leaf.mkdir(parents: true)?
  fp"{leaf}/memory.peak".write("4096\n")?
  fp"{leaf}/io.stat".write("7:0 rbytes=9 wbytes=9 rios=1\n259:0 rbytes=10 wbytes=5000000000 rios=1 dbytes=3\n8:0 rbytes=1 wbytes=2\n")?
  let job = ["--class", "bench", "--name", "probe", "--memory-max", "1M", "--", "/bin/sh", "-c", "exit 9", "secret"]
  let waited = admit(rig, with_env(rig.scene, xsh_test.single("ADMIT_TEST_REFUSE", "1")), ["--wait", "30s"] + job)?
  xsh_test.same_int(waited.err, waited.code, 9)?
  let first = recorded(rig, 1)?[0]
  same_list("a waiting job", first[1..5], ["bench", "probe", "1048576", "1048576"])?
  xsh_test.expect(first[5] as Int >= 1, f"seconds waited: {first[5]}")?
  same_list("its peak, status and disk traffic", first[7..], ["4096", "9", "11", "5000000002"])?
  fp"{leaf}/io.stat".remove()?
  let direct = admit(rig, rig.scene, job)?
  xsh_test.same_int(direct.err, direct.code, 9)?
  same_list("a job that replaces the launcher", recorded(rig, 2)?[1][7..], ["4096", "-", "-", "-"])?
  rig.launches.remove()?
  let refused = admit(rig, with_env(rig.scene, xsh_test.single("ADMIT_TEST_REFUSE", "99")), ["--wait", "1s"] + job)?
  xsh_test.same_int(refused.err, refused.code, 75)?
  same_list("a refused job", recorded(rig, 3)?[2][6..], ["0", "-", "refused", "-", "-"])?
  let log = fp"{rig.root}/.local/state/agent-admit/jobs.tsv"
  xsh_test.expect("secret" not in log.read_text()?, "the command was recorded")?
  rig.launches.remove()?
  log.write("x\n".repeat(524288)?)?
  let full = admit(rig, rig.scene, ["--wait", "5s"] + job)?
  xsh_test.same_int(full.err, full.code, 9)?
  xsh_test.same_int("lines after the file was full", log.read_text()?.lines().len(), 1)?
  log.remove()?
  log.mkdir()?
  let unwritable = admit(rig, rig.scene, ["--wait", "5s"] + job)?
  xsh_test.same_int(unwritable.err, unwritable.code, 9)?
  xsh_test.same("an unwritable record", unwritable.err, "")
}

# The first job is held in the middle of the rotation while a second one ends.
proc jobs_that_end_together_keep_the_history(rig: Rig) -> Result[Unit, Error] {
  let state = fp"{rig.root}/.local/state/agent-admit"
  state.mkdir(parents: true)?
  let log = state / "jobs.tsv"
  log.write("x\n".repeat(524288)?)?
  let bin = fp"{rig.root}/bin"
  bin.mkdir()?
  xsh_test.write_exec(fp"{bin}/mv", f"#!/bin/sh\n: >'{rig.root}/rotating'\nwhile [ ! -e '{rig.root}/go' ]; do sleep 0.05; done\nexec /bin/mv \"$@\"\n")?
  let job = ["--wait", "5s", "--memory-max", "1M", "--", "true"]
  let held = with_env(rig.scene, xsh_test.single("PATH", f"{bin}:/usr/bin:/bin"))
  let first = spawn process.command_argv("/usr/bin/env", env_argv(held) + ["/bin/sh", script.display(), "--name", "first"] + job, cwd: rig.root)?
  let rotating = fp"{rig.root}/rotating"
  for _ in range(400) {
    break when rotating.exists()?
    time.sleep(20ms)?
  }
  xsh_test.expect(rotating.exists()?, "the full record was not rotated")?
  let second = admit(rig, rig.scene, ["--name", "second"] + job)?
  xsh_test.same_int(second.err, second.code, 0)?
  fp"{rig.root}/go".write("")?
  xsh_test.same_int("the first job", xsh_test.reaped([first], 10s)?.exit_code()?, 0)?
  let lines = (state / "jobs.tsv.1").read_text()?.lines() + (if log.exists()? { log.read_text()?.lines() } else { [] })
  xsh_test.same_int("old lines", [line for line in lines if line == "x"].len(), 524288)?
  xsh_test.same("new lines", ([line.split("\t")[2] for line in lines if line != "x"] |> sort()).join(" "), "first second")
}

# Stands in for the kernel: the lock is always free, and removing a cgroup takes its control files with it.
proc fake_cgroups(rig: Rig) -> Result[Map[Str], Error] {
  let bin = fp"{rig.root}/bin"
  bin.mkdir()?
  xsh_test.write_exec(bin / "flock", "#!/bin/sh\n[ \"$1 $2\" = \"-n $USR_ADMISSION_TREE\" ] || exit 64\nshift 2\nexec \"$@\"\n")?
  xsh_test.write_exec(bin / "rmdir", "#!/bin/sh\nexec rm -r \"$@\"\n")?
  Ok(with_env(rig.scene, xsh_test.single("PATH", f"{bin}:/usr/bin:/bin:/usr/sbin:/sbin")))
}

proc fill(leaf: Path, populated: Int) -> Result[Unit, Error] {
  fp"{leaf}/below".mkdir(parents: true)?
  fp"{leaf}/memory.peak".write("4096\n")?
  fp"{leaf}/cgroup.events".write(f"populated {populated}\nfrozen 0\n")?
}

proc an_ended_job_gives_its_reservation_back(rig: Rig) -> Result[Unit, Error] {
  let scene = fake_cgroups(rig)?
  let leaf = fp"{rig.tree}/agent/probe"
  let job = ["--name", "probe", "--memory-max", "1M", "--", "true"]
  fill(leaf, 0)?
  let waited = admit(rig, scene, ["--wait", "5s"] + job)?
  xsh_test.same_int(waited.err, waited.code, 0)?
  xsh_test.expect(!leaf.exists()?, "the leaf outlived a job with --wait")?
  xsh_test.same("the peak was read first", recorded(rig, 1)?[0][7], "4096")?
  fill(leaf, 0)?
  let direct = admit(rig, scene, job)?
  xsh_test.same_int(direct.err, direct.code, 0)?
  for _ in range(400) {
    break when !leaf.exists()?
    time.sleep(20ms)?
  }
  xsh_test.expect(!leaf.exists()?, "the leaf outlived a job without --wait")?
  xsh_test.same("the peak was read first", recorded(rig, 2)?[1][7], "4096")?
  fill(leaf, 1)?
  let left = admit(rig, scene, ["--wait", "5s"] + job)?
  xsh_test.same_int(left.err, left.code, 0)?
  xsh_test.expect(fp"{leaf}/below".exists()?, "a leaf that a process still uses was removed")?
  fp"{leaf}/cgroup.events".write("populated 0\n")?
  for _ in range(400) {
    break when !leaf.exists()?
    time.sleep(20ms)?
  }
  xsh_test.expect(!leaf.exists()?, "the leaf stayed after its last process ended")
}

proc an_unrecorded_job_leaves_no_line(rig: Rig) -> Result[Unit, Error] {
  let job = ["--unrecorded", "--wait", "1s", "--memory-max", "1M", "--", "true"]
  let ran = admit(rig, rig.scene, job)?
  xsh_test.same_int(ran.err, ran.code, 0)?
  let refused = admit(rig, with_env(rig.scene, xsh_test.single("ADMIT_TEST_REFUSE", "99")), job)?
  xsh_test.same_int(refused.err, refused.code, 75)?
  xsh_test.expect(!fp"{rig.root}/.local/state/agent-admit/jobs.tsv".exists()?, "a line was written")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = build(scratch.host_path()?)?
  match name {
    "help-is-complete-and-usage-errors-exit-two" => help_is_complete_and_usage_errors_exit_two(rig)
    "the-command-starts-in-its-leaf-with-its-pid-and-environment" => the_command_starts_in_its_leaf_with_its_pid_and_environment(rig)
    "a-full-budget-refuses-without-running-the-command" => a_full_budget_refuses_without_running_the_command(rig)
    "waiting-retries-a-refusal-and-keeps-input-environment-and-status" => waiting_retries_a_refusal_and_keeps_input_environment_and_status(rig)
    "waiting-gives-up-at-the-deadline" => waiting_gives_up_at_the_deadline(rig)
    "a-stopped-wait-stops-the-command" => a_stopped_wait_stops_the_command(rig)
    "no-tree-or-the-opt-out-runs-directly" => no_tree_or_the_opt_out_runs_directly(rig)
    "a-host-that-declares-limits-never-runs-unbudgeted" => a_host_that_declares_limits_never_runs_unbudgeted(rig)
    "a-disk-below-the-floor-refuses-until-there-is-space" => a_disk_below_the_floor_refuses_until_there_is_space(rig)
    "a-size-the-host-can-never-hold-is-not-retried" => a_size_the_host_can_never_hold_is_not_retried(rig)
    "each-leaf-reserves-a-lane-of-the-tree" => each_leaf_reserves_a_lane_of_the_tree(rig)
    "each-job-leaves-one-line-without-its-command" => each_job_leaves_one_line_without_its_command(rig)
    "jobs-that-end-together-keep-the-history" => jobs_that_end_together_keep_the_history(rig)
    "an-ended-job-gives-its-reservation-back" => an_ended_job_gives_its_reservation_back(rig)
    "an-unrecorded-job-leaves-no-line" => an_unrecorded_job_leaves_no_line(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else { [
  "help-is-complete-and-usage-errors-exit-two", "the-command-starts-in-its-leaf-with-its-pid-and-environment",
  "a-full-budget-refuses-without-running-the-command", "waiting-retries-a-refusal-and-keeps-input-environment-and-status",
  "waiting-gives-up-at-the-deadline", "a-stopped-wait-stops-the-command", "no-tree-or-the-opt-out-runs-directly",
  "a-host-that-declares-limits-never-runs-unbudgeted", "a-size-the-host-can-never-hold-is-not-retried",
  "each-leaf-reserves-a-lane-of-the-tree", "each-job-leaves-one-line-without-its-command", "jobs-that-end-together-keep-the-history", "a-disk-below-the-floor-refuses-until-there-is-space",
  "an-ended-job-gives-its-reservation-back", "an-unrecorded-job-leaves-no-line",
] }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
