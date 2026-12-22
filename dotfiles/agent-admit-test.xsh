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

proc build(work: Path) -> Result[Rig, Error] {
  let tree = fp"{work}/experimental"
  fp"{tree}/agent".mkdir(parents: true)?
  let runtime = fp"{work}/run"
  runtime.mkdir()?
  let launcher = fp"{work}/launcher"
  xsh_test.write_exec(launcher, launcher_text)?
  let launches = fp"{work}/launches"
  let scene: Map[Str] = {
    HOME: work.display(), PATH: "/usr/bin:/bin", XDG_RUNTIME_DIR: runtime.display(), USR_ADMISSION_TREE: tree.display(),
    USR_ADMISSION_LAUNCHER: launcher.display(), ADMIT_TEST_LAUNCHES: launches.display(), ADMIT_TEST_KEEP: "two words\nand a line",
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
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else { [
  "help-is-complete-and-usage-errors-exit-two", "the-command-starts-in-its-leaf-with-its-pid-and-environment",
  "a-full-budget-refuses-without-running-the-command", "waiting-retries-a-refusal-and-keeps-input-environment-and-status",
  "waiting-gives-up-at-the-deadline", "a-stopped-wait-stops-the-command", "no-tree-or-the-opt-out-runs-directly",
] }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
