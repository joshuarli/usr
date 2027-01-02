error TestError = Failed

type CliResult = {code: Int, stdout: Str, stderr: Str}

proc fail(message: Str) -> Result[Unit, Error] {
  Err(TestError.Failed(message))
}

proc shell_quote(text: Str) -> Str {
  "'" + text.replace("'", with: "'\"'\"'") + "'"
}

proc assert_eq_str(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  if got != want {
    return fail(f"{label}: expected {want}, got {got}")
  }
  Ok()
}

proc assert_eq_int(label: Str, got: Int, want: Int) -> Result[Unit, Error] {
  if got != want {
    return fail(f"{label}: expected {want}, got {got}")
  }
  Ok()
}

proc wait_detail(code_file: Path, err_file: Path, out_file: Path, extra: Str) -> Result[Str, Error] {
  let code = code_file.read_text()?.trim()
  return Ok(code) when code == "0"
  Ok(f"{code} err={err_file.read_text() ?? "?"} out={out_file.read_text() ?? "?"} {extra}")
}

proc assert_true(label: Str, cond: Bool) -> Result[Unit, Error] {
  if !cond {
    return fail(f"{label}: assertion failed")
  }
  Ok()
}

proc write_exec(location: Path, content: Str) -> Result[Unit, Error] {
  location.write(content)?
  location.chmod(493)?
  Ok()
}

proc mkdir_p(location: Path) -> Result[Unit, Error] {
  if location.is_dir() ?? false { return Ok() }
  let parent = location.parent()
  if parent != location { mkdir_p(parent)? }
  if !(location.is_dir() ?? false) { location.mkdir()? }
  Ok()
}

proc invoke(launcher: Path, cli_args: List[Str], variables: Map[Str]) -> Result[CliResult, Error] {
  let words = cli_args
  env (variables) {
    let res = run.capture --text $launcher @words
    let code = res.status.exit_code() ?? -1
    return Ok(CliResult(code: code, stdout: res.stdout, stderr: res.stderr))
  }
  Err(TestError.Failed("invoke failed"))
}

proc read_json_map(location: Path) -> Result[Map[Any], Error] {
  let decoded = json.decode(location.read_text()?)?
  decoded.require(Map[Any])
}

proc map_at(table: Map[Any], key: Str) -> Result[Map[Any], Error] {
  table.get(key)?.require(Map[Any])
}

proc str_at(table: Map[Any], key: Str) -> Result[Str, Error] {
  table.get(key)?.require(Str)
}

proc opt_str_at(table: Map[Any], key: Str) -> Result[Str?, Error] {
  let val = table.get(key)?
  if val == null { return Ok(null) }
  Ok(val.require(Str)?)
}

proc int_at(table: Map[Any], key: Str) -> Result[Int, Error] {
  table.get(key)?.require(Int)
}

proc bool_at(table: Map[Any], key: Str) -> Result[Bool, Error] {
  table.get(key)?.require(Bool)
}

proc base_env(fake_bin: Path, home_dir: Path, extra: Map[Str]) -> Map[Str] {
  let sys_path = env.get("PATH") ?? "/usr/bin:/bin"
  var merged: Map[Str] = {
    PATH: f"{fake_bin.display()}:{sys_path}",
    HOME: home_dir.display(),
    CODEX_HOME: f"{home_dir.display()}/.codex",
    ANTIGRAVITY_HOME: f"{home_dir.display()}/.gemini/antigravity-cli",
  }
  for key in extra.keys() {
    if let Ok(val) = extra.get(key) {
      merged = merged.set(key, val)
    }
  }
  merged
}

proc install_fake_codex(fake_bin: Path) -> Result[Unit, Error] {
  let script = r"""#!/bin/sh
set -eu
log="${FAKE_CODEX_LOG:?}"
printf 'PWD=%s\n' "$(pwd -P)" >> "$log"
printf 'ARGS=' >> "$log"
for a in "$@"; do
  printf '[%s]' "$a" >> "$log"
done
printf '\n' >> "$log"
stdin_text=$(cat)
printf 'STDIN=%s\n' "$stdin_text" >> "$log"

out_file=""
prev=""
for a in "$@"; do
  if [ "$prev" = "-o" ]; then
    out_file="$a"
  fi
  prev="$a"
done

mode="${FAKE_CODEX_MODE:-success}"
tid="${FAKE_CODEX_THREAD:-thread-codex-1}"
model_ev="${FAKE_CODEX_RESOLVED_MODEL:-gpt-6.1-terra}"
effort_ev="${FAKE_CODEX_RESOLVED_EFFORT:-medium}"

if [ "${FAKE_CODEX_WRITE_ROLLOUT:-1}" = "1" ]; then
  rdir="${CODEX_HOME:-$HOME/.codex}/sessions/2026/12/12"
  mkdir -p "$rdir"
  rfile="$rdir/rollout-2026-12-12T10-00-00-${tid}.jsonl"
  printf '{"type":"session_meta","payload":{"id":"%s"}}\n' "$tid" > "$rfile"
  printf '{"type":"turn_context","payload":{"model":"%s","effort":"%s"}}\n' "$model_ev" "$effort_ev" >> "$rfile"
fi

case "$mode" in
  success)
    if [ -n "$out_file" ]; then printf 'codex done\n' > "$out_file"; fi
    printf '{"type":"thread.started","thread_id":"%s"}\n' "$tid"
    printf '{"type":"item.completed","item":{"type":"agent_message","text":"codex done"}}\n'
    printf '{"type":"turn.completed","usage":{"input_tokens":10,"output_tokens":5}}\n'
    exit 0
    ;;
  resume_success)
    if [ -n "$out_file" ]; then printf 'codex resumed\n' > "$out_file"; fi
    printf '{"type":"item.completed","item":{"type":"agent_message","text":"codex resumed"}}\n'
    printf '{"type":"turn.completed","usage":{"input_tokens":12,"output_tokens":6}}\n'
    exit 0
    ;;
  fail)
    printf '{"type":"thread.started","thread_id":"%s"}\n' "$tid"
    printf '{"type":"turn.failed","error":{"message":"tool command failed"}}\n'
    exit 1
    ;;
  refused)
    printf '{"type":"thread.started","thread_id":"%s"}\n' "$tid"
    printf '{"type":"turn.failed","error":{"message":"Request was flagged for possible cybersecurity risk."}}\n'
    exit 1
    ;;
  unknown)
    printf '{"type":"thread.started","thread_id":"%s"}\n' "$tid"
    exit 0
    ;;
esac
"""
  write_exec(fp"{fake_bin}/codex", script)
}

proc install_fake_agy(fake_bin: Path) -> Result[Unit, Error] {
  let script = r"""#!/bin/sh
set -eu
log="${FAKE_AGY_LOG:?}"
printf 'PWD=%s\n' "$(pwd -P)" >> "$log"
printf 'ARGS=' >> "$log"
for a in "$@"; do
  printf '[%s]' "$a" >> "$log"
done
printf '\n' >> "$log"

mode="${FAKE_AGY_MODE:-success}"
sleep "${FAKE_AGY_SECONDS:-0}"
cid="${FAKE_AGY_CONV:-conv-agy-1}"
model_ev="${FAKE_AGY_RESOLVED_MODEL:-gemini-helium-xhigh}"

if [ "${FAKE_AGY_WRITE_TRANSCRIPT:-1}" = "1" ]; then
  tdir="${ANTIGRAVITY_HOME:-$HOME/.gemini/antigravity-cli}/brain/${cid}/.system_generated/logs"
  mkdir -p "$tdir"
  tfile="$tdir/transcript_full.jsonl"
  printf '{"step_index":1,"source":"MODEL","type":"PLANNER_RESPONSE","status":"DONE","model":"%s"}\n' "$model_ev" > "$tfile"
fi

case "$mode" in
  success)
    printf '{"event":"init","conversation_id":"%s","init":{"model":"%s"}}\n' "$cid" "$model_ev"
    printf '{"event":"step_update","step_update":{"conversation_id":"%s","step_index":1,"state":"DONE"}}\n' "$cid"
    printf '{"event":"result","result":{"conversation_id":"%s","status":"SUCCESS","response":"agy done\\n"}}\n' "$cid"
    exit 0
    ;;
  resume_success)
    printf '{"event":"init","conversation_id":"%s","init":{"model":"%s"}}\n' "$cid" "$model_ev"
    printf '{"event":"result","result":{"conversation_id":"%s","status":"SUCCESS","response":"agy resumed\\n"}}\n' "$cid"
    exit 0
    ;;
  fail)
    printf '{"event":"init","conversation_id":"%s","init":{"model":"%s"}}\n' "$cid" "$model_ev"
    printf '{"event":"result","result":{"conversation_id":"%s","status":"ERROR","error":"quota exceeded"}}\n' "$cid"
    exit 1
    ;;
  probe)
    printf '{"event":"init","conversation_id":"%s","init":{"model":"%s"}}\n' "$cid" "$model_ev"
    "${FAKE_AGY_LAUNCHER:?}" status "${FAKE_AGY_RUN_DIR:?}" --json > "${FAKE_AGY_STATUS_OUT:?}" 2> "${FAKE_AGY_STATUS_OUT}.err" || true
    printf '{"event":"result","result":{"conversation_id":"%s","status":"SUCCESS","response":"agy probed\\n"}}\n' "$cid"
    exit 0
    ;;
esac
"""
  write_exec(fp"{fake_bin}/agy", script)
}

proc install_fake_ssh_and_tmux(fake_bin: Path) -> Result[Unit, Error] {
  let tmux_script = r"""#!/bin/sh
set -eu
sub="$1"
shift
case "$sub" in
  new-session)
    sess=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -d) shift ;;
        -s) sess="$2"; shift 2 ;;
        *) break ;;
      esac
    done
    printf 'NEW_SESSION=%s CMD=%s\n' "$sess" "$*" >> "${FAKE_TMUX_LOG:?}"
    "$@" >/dev/null 2>&1 &
    echo "$!" > "$FAKE_TMUX_LOG.$sess.pid"
    exit 0
    ;;
  has-session)
    pid="${FAKE_TMUX_LOG:-}.${2#=}.pid"
    [ -f "$pid" ] && kill -0 "$(cat "$pid")" 2>/dev/null
    exit
    ;;
esac
exit 1
"""
  write_exec(fp"{fake_bin}/tmux", tmux_script)?
  let ssh_script = r"""#!/bin/sh
set -eu
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
host="$1"
shift
printf 'SSH_HOST=%s\n' "$host" >> "${FAKE_SSH_LOG:?}"
if [ -n "${FAKE_SSH_REQUIRE_LOCK:-}" ] && perl -MFcntl=:flock -e 'open(my $f, ">>", $ARGV[0]) or exit 1; exit(flock($f, LOCK_EX | LOCK_NB) ? 0 : 1)' "$FAKE_SSH_REQUIRE_LOCK"; then
  echo "run directory lock not held" >&2
  exit 99
fi
if [ -n "${FAKE_SSH_HANG:-}" ]; then
  echo "$$" > "$FAKE_SSH_HANG"
  exec sleep 30
fi
exec sh -c "$*"
"""
  write_exec(fp"{fake_bin}/ssh", ssh_script)
}

proc test_codex_tier_and_config_bypass(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let root = fp"{scratch}/codex_tier"
  let fake_bin = fp"{root}/bin"
  let home_dir = fp"{root}/home"
  let work_dir = fp"{root}/repo"
  let brief = fp"{root}/brief.md"
  let out1 = fp"{root}/run1"
  let out2 = fp"{root}/run2"
  let log = fp"{root}/codex.log"
  mkdir_p(fake_bin)?
  mkdir_p(fp"{home_dir}/.codex")?
  mkdir_p(work_dir)?
  install_fake_codex(fake_bin)?
  brief.write("implement feature x")?

  let trusted_cfg = "approval_policy = \"never\"\nsandbox_mode = \"danger-full-access\"\n"
  fp"{home_dir}/.codex/config.toml".write(trusted_cfg)?

  let env1 = base_env(fake_bin, home_dir, {FAKE_CODEX_LOG: log.display(), FAKE_CODEX_MODE: "success"})
  let res1 = invoke(launcher, ["run", "codex", "--tier", "worker", "--cwd", work_dir.display(), "--brief", brief.display(), "--out", out1.display()], env1)?
  assert_eq_int("codex worker exit", res1.code, 0)?
  let logged1 = log.read_text()?
  assert_true("codex -C cwd", f"[-C][{work_dir.resolve()?.display()}]" in logged1)?
  assert_true("codex worker model from policy", "[-m][gpt-6.1-terra]" in logged1)?
  assert_true("codex worker effort from policy", "[-c][model_reasoning_effort=high]" in logged1)?
  assert_true("codex omits bypass when config is trusted", !("--dangerously-bypass-approvals-and-sandbox" in logged1))?
  assert_true("codex reads stdin -", "[--json][-o]" in logged1 and "[-]\n" in logged1)?
  assert_true("codex received brief on stdin", "STDIN=implement feature x" in logged1)?

  let rec1 = read_json_map(fp"{out1}/run.json")?
  assert_eq_str("harness", str_at(rec1, "harness")?, "codex")?
  assert_eq_str("tier", opt_str_at(rec1, "tier")? ?? "", "worker")?
  assert_eq_str("requested.model", str_at(map_at(rec1, "requested")?, "model")?, "gpt-6.1-terra")?
  assert_eq_str("requested.effort", opt_str_at(map_at(rec1, "requested")?, "effort")? ?? "", "high")?
  assert_eq_str("ids.thread_id", opt_str_at(map_at(rec1, "ids")?, "thread_id")? ?? "", "thread-codex-1")?
  let ev1 = map_at(rec1, "model_evidence")?
  assert_eq_str("model_evidence.level", str_at(ev1, "level")?, "resolved")?
  assert_eq_str("model_evidence.resolved", opt_str_at(ev1, "resolved")? ?? "", "gpt-6.1-terra")?
  let comp1 = map_at(rec1, "completion")?
  assert_eq_str("transport.state", str_at(map_at(comp1, "transport")?, "state")?, "exited")?
  assert_eq_str("transport.terminal_event", opt_str_at(map_at(comp1, "transport")?, "terminal_event")? ?? "", "turn.completed")?
  assert_eq_str("execution.status", str_at(map_at(comp1, "execution")?, "status")?, "succeeded")?
  assert_true("accepted is always null", comp1.get("accepted")? == null)?

  fp"{home_dir}/.codex/config.toml".write("approval_policy = \"on-request\"\nsandbox_mode = \"workspace-write\"\n")?
  log.write("")?
  let env2 = base_env(fake_bin, home_dir, {FAKE_CODEX_LOG: log.display(), FAKE_CODEX_WRITE_ROLLOUT: "0", FAKE_CODEX_THREAD: "thread-no-rollout"})
  let res2 = invoke(launcher, ["run", "codex", "--tier", "expert", "--cwd", work_dir.display(), "--brief", brief.display(), "--out", out2.display()], env2)?
  assert_eq_int("codex expert exit", res2.code, 0)?
  let logged2 = log.read_text()?
  assert_true("codex expert model from policy", "[-m][gpt-6.3-astra]" in logged2)?
  assert_true("codex adds bypass when config blocks", "[--dangerously-bypass-approvals-and-sandbox]" in logged2)?
  let rec2 = read_json_map(fp"{out2}/run.json")?
  let ev2 = map_at(rec2, "model_evidence")?
  assert_eq_str("missing rollout stays requested", str_at(ev2, "level")?, "requested")?
  assert_true("missing rollout resolved is null", opt_str_at(ev2, "resolved")? == null)?

  let st = invoke(launcher, ["status", out1.display(), "--json"], env1)?
  assert_eq_int("status --json exit", st.code, 0)?
  let st_map = json.decode(st.stdout)?.require(Map[Any])?
  assert_eq_str("status --json harness", str_at(st_map, "harness")?, "codex")?

  let wt = invoke(launcher, ["wait", out1.display(), "--json"], env1)?
  assert_eq_int("wait --json exit", wt.code, 0)?
  Ok()
}

proc test_codex_failure_refusal_unknown_and_resume(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let root = fp"{scratch}/codex_states"
  let fake_bin = fp"{root}/bin"
  let home_dir = fp"{root}/home"
  let work_dir = fp"{root}/repo"
  let brief = fp"{root}/brief.md"
  let brief2 = fp"{root}/followup.md"
  let log = fp"{root}/codex.log"
  mkdir_p(fake_bin)?
  mkdir_p(fp"{home_dir}/.codex")?
  mkdir_p(work_dir)?
  install_fake_codex(fake_bin)?
  brief.write("initial brief")?
  brief2.write("continue work")?
  fp"{home_dir}/.codex/config.toml".write("approval_policy = \"never\"\nsandbox_mode = \"danger-full-access\"\n")?

  let out_fail = fp"{root}/fail"
  let env_fail = base_env(fake_bin, home_dir, {FAKE_CODEX_LOG: log.display(), FAKE_CODEX_MODE: "fail", FAKE_CODEX_THREAD: "thread-fail-1"})
  let r_fail = invoke(launcher, ["run", "codex", "--tier", "scout", "--cwd", work_dir.display(), "--brief", brief.display(), "--out", out_fail.display()], env_fail)?
  assert_eq_int("codex fail exit", r_fail.code, 1)?
  let rec_fail = read_json_map(fp"{out_fail}/run.json")?
  assert_eq_str("fail status", str_at(map_at(map_at(rec_fail, "completion")?, "execution")?, "status")?, "failed")?

  log.write("")?
  let env_resume = base_env(fake_bin, home_dir, {FAKE_CODEX_LOG: log.display(), FAKE_CODEX_MODE: "resume_success", FAKE_CODEX_THREAD: "thread-fail-1"})
  let r_res = invoke(launcher, ["resume", out_fail.display(), "--brief", brief2.display()], env_resume)?
  assert_eq_int("codex resume exit", r_res.code, 0)?
  let logged_res = log.read_text()?
  assert_true("codex resume argv", "[exec][resume][-m][gpt-6-luna][-c][model_reasoning_effort=medium][--json][-o]" in logged_res)?
  assert_true("codex resume thread id", "[thread-fail-1][-]" in logged_res)?
  assert_true("codex resume cwd", f"PWD={work_dir.resolve()?.display()}" in logged_res)?
  assert_true("codex resume stdin", "STDIN=continue work" in logged_res)?
  let rec_res = read_json_map(fp"{out_fail}/run.json")?
  assert_eq_int("turns incremented", int_at(rec_res, "turns")?, 2)?
  assert_eq_str("resumed status", str_at(map_at(map_at(rec_res, "completion")?, "execution")?, "status")?, "succeeded")?

  let out_ref = fp"{root}/refused"
  let env_ref = base_env(fake_bin, home_dir, {FAKE_CODEX_LOG: log.display(), FAKE_CODEX_MODE: "refused", FAKE_CODEX_THREAD: "thread-ref-1"})
  let r_ref = invoke(launcher, ["run", "codex", "--tier", "worker", "--cwd", work_dir.display(), "--brief", brief.display(), "--out", out_ref.display()], env_ref)?
  assert_eq_int("provider-refused exit", r_ref.code, 3)?
  let rec_ref = read_json_map(fp"{out_ref}/run.json")?
  let exec_ref = map_at(map_at(rec_ref, "completion")?, "execution")?
  assert_eq_str("provider-refused status", str_at(exec_ref, "status")?, "provider-refused")?
  assert_true("provider-refused resumable=false", !bool_at(exec_ref, "resumable")?)?
  let note = opt_str_at(exec_ref, "note")? ?? ""
  assert_true("provider-refused note reports blocker", "report the blocker" in note and "cannot be resumed" in note)?

  let r_ref_resume = invoke(launcher, ["resume", out_ref.display(), "--brief", brief2.display()], env_resume)?
  assert_eq_int("resume of provider-refused blocked", r_ref_resume.code, 3)?
  assert_true("resume refusal stderr", "cannot be resumed" in r_ref_resume.stderr)?

  let out_unk = fp"{root}/unknown"
  let env_unk = base_env(fake_bin, home_dir, {FAKE_CODEX_LOG: log.display(), FAKE_CODEX_MODE: "unknown", FAKE_CODEX_THREAD: "thread-unk-1"})
  let r_unk = invoke(launcher, ["run", "codex", "--tier", "mechanic", "--cwd", work_dir.display(), "--brief", brief.display(), "--out", out_unk.display()], env_unk)?
  assert_eq_int("unknown status exit", r_unk.code, 1)?
  let rec_unk = read_json_map(fp"{out_unk}/run.json")?
  assert_eq_str("unknown status", str_at(map_at(map_at(rec_unk, "completion")?, "execution")?, "status")?, "unknown")?
  Ok()
}

# A run directory records one lane: a second launch would replace its record and session, and a second resume would
# put two agents on one session.
proc test_one_lane_per_run_directory(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let fake_bin = fp"{scratch}/bin_one_lane"
  let home_dir = fp"{scratch}/home_one_lane"
  let work_dir = fp"{scratch}/work_one_lane"
  for directory in [fake_bin, home_dir, work_dir] { mkdir_p(directory)? }
  let brief = fp"{scratch}/one-lane.md"
  let other = fp"{scratch}/other-lane.md"
  brief.write("first\n")?
  other.write("second\n")?
  let log = fp"{scratch}/one-lane.log"
  let run_dir = fp"{scratch}/run one lane"
  let command = ["run", "codex", "--tier", "worker", "--cwd", work_dir.display(), "--out", run_dir.display(), "--brief"]
  let first = base_env(fake_bin, home_dir, {FAKE_CODEX_LOG: log.display(), FAKE_CODEX_THREAD: "thread-first"})
  let second = base_env(fake_bin, home_dir, {FAKE_CODEX_LOG: log.display(), FAKE_CODEX_THREAD: "thread-second"})

  write_exec(fp"{fake_bin}/codex", "#!/bin/sh\nexit 9\n")?
  assert_eq_int("lane without a session", invoke(launcher, command + [other.display()], first)?.code, 1)?
  install_fake_codex(fake_bin)?
  let started = invoke(launcher, command + [brief.display()], first)?
  assert_eq_int(f"directory of a lane without a session is used again: {started.stderr}", started.code, 0)?

  let refused = invoke(launcher, command + [other.display()], second)?
  assert_eq_int(f"second lane: {refused.stderr}", refused.code, 3)?
  assert_true("the refusal names the way on", "already records a lane" in refused.stderr and "agent-run resume" in refused.stderr)?
  let record_path = fp"{run_dir}/run.json"
  assert_eq_str("kept thread", str_at(map_at(read_json_map(record_path)?, "ids")?, "thread_id")?, "thread-first")?
  assert_eq_str("kept brief", fp"{run_dir}/brief.md".read_text()?, "first\n")?

  # This test is the launcher that still runs the lane.
  let settled = record_path.read_text()?
  record_path.write(settled.replace("\"state\": \"exited\"", with: "\"state\": \"running\""))?
  assert_true("the record reads running", record_path.read_text()? != settled)?
  fp"{run_dir}/launcher.pid".write(f"{process.current_pid()?}")?
  let calls = log.read_text()?
  let resumed = invoke(launcher, ["resume", run_dir.display(), "--brief", other.display()], second)?
  assert_eq_int(f"resume of a running lane: {resumed.stderr}", resumed.code, 3)?
  assert_true("the refusal says why", "still running" in resumed.stderr)?
  assert_eq_str("no second agent", log.read_text()?, calls)
}

proc test_wait_ends_with_a_resource_warning(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let root = fp"{scratch}/resource"
  let fake_bin = fp"{root}/bin"
  let home_dir = fp"{root}/home"
  let work_dir = fp"{root}/repo"
  for directory in [fake_bin, fp"{home_dir}/.local/bin", work_dir] { mkdir_p(directory)? }
  install_fake_codex(fake_bin)?
  let registered = fp"{root}/registered"
  write_exec(fp"{fake_bin}/stats", f"#!/bin/sh\nprintf '%s ' \"$@\" > {shell_quote(registered.display())}\nexit 2\n")?
  let brief = fp"{root}/brief.md"
  brief.write("grow")?
  let run_dir = fp"{root}/run"
  let variables = base_env(fake_bin, home_dir, {FAKE_CODEX_LOG: f"{root}/codex.log"})
  let ran = invoke(launcher, ["run", "codex", "--tier", "worker", "--cwd", work_dir.display(), "--out", run_dir.display(), "--brief", brief.display()], variables)?
  assert_eq_int(f"a refused registration does not stop the lane: {ran.stderr}", ran.code, 0)?
  let pid = fp"{run_dir}/launcher.pid".read_text()?.trim()
  assert_eq_str("registration", registered.read_text()?.trim(), f"register --pid {pid} --agent codex --run run --worktree repo")?
  write_exec(fp"{fake_bin}/stats", f"#!/bin/sh\nprintf '%s ' \"$@\" >> {shell_quote(registered.display())}\n")?
  for limit in ["", "20"] {
    let name = f"tracked{limit}"
    let tracked = fp"{root}/{name}"
    registered.write("")?
    let extra = if limit == "" { [] } else { ["--timeout", limit] }
    let launch = invoke(launcher, ["run", "codex", "--tier", "worker", "--cwd", work_dir.display(), "--out", tracked.display(), "--brief", brief.display(), @extra], variables)?
    assert_eq_int(f"tracked launch: {launch.stderr}", launch.code, 0)?
    let launcher_pid = fp"{tracked}/launcher.pid".read_text()?.trim()
    let deadline = if limit == "" { "" } else { " --timeout-seconds 20" }
    let args = f"register --pid {launcher_pid} --agent codex --run {name} --worktree repo{deadline}"
    let bytes = fs.stat(fp"{tracked}/events.jsonl")?.size
    assert_eq_str("workload lifecycle", registered.read_text()?.trim(), f"{args} --state running --output-bytes 0 {args} --state completed --output-bytes {bytes}")?
  }

  # This test is the launcher that still runs the lane.
  let record_path = fp"{run_dir}/run.json"
  record_path.write(record_path.read_text()?.replace("\"state\": \"exited\"", with: "\"state\": \"running\""))?
  let own = process.current_pid()?
  fp"{run_dir}/launcher.pid".write(f"{own}")?
  let hook = fp"{home_dir}/.local/bin/usr-hook"
  write_exec(hook, f"#!/bin/sh\n[ \"$*\" = 'lane {own}' ] && echo 'memory is growing'\n")?
  let warned = invoke(launcher, ["wait", run_dir.display(), "--timeout", "20"], variables)?
  assert_eq_int(f"warning: {warned.stderr}", warned.code, 5)?
  assert_true("the message says the lane runs and why", "still running" in warned.stderr and "memory is growing" in warned.stderr)?

  write_exec(hook, "#!/bin/sh\necho usage\nexit 2\n")?
  let older = invoke(launcher, ["wait", run_dir.display(), "--timeout", "1"], variables)?
  assert_eq_int(f"an older usr-hook changes nothing: {older.stderr}", older.code, 124)
}

# A tmux lane registers its own script, and wait asks the host that runs it.
proc test_wait_on_tmux_lanes_ends_with_a_resource_warning(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  for host in ["localhost", "buildbox"] {
    let r = rig(scratch, f"claude_resource_{host}")?
    let gate = fp"{r.root}/gate"
    let variables: Map[Str] = {FAKE_CLAUDE_MODE: "success", FAKE_CLAUDE_GATE: gate.display()}
    let calls = fp"{r.root}/stats.log"
    write_exec(fp"{r.fake_bin}/stats", f"#!/bin/sh\nprintf '%s\\n' \"$*\" >> {shell_quote(calls.display())}\n[ \"$1\" != warnings ] || printf '%s\\n' '[{{\"id\":\"g1\"}}]'\n")?
    let hook = fp"{r.home_dir}/.local/bin/usr-hook"
    mkdir_p(hook.dirname())?
    let asked = fp"{r.root}/hook.log"
    write_exec(hook, f"#!/bin/sh\n{{ printf '%s ' \"$*\"; cat; }} >> {shell_quote(asked.display())}\necho 'memory is growing'\n")?
    let out = fp"{r.root}/run"
    let ran = run_claude(launcher, r, ["--tier", "scout", "--host", host, "--out", out.display()], variables)?
    assert_eq_int(f"{host}: run: {ran.stderr}", ran.code, 0)?
    let pid_file = fp"{str_at(map_at(read_json_map(fp"{out}/run.json")?, "remote")?, "run_dir")?}/turn-1/pid"
    wait_for_text(f"{host}: registration", calls, "register")?
    let pid = pid_file.read_text()?.trim()
    assert_true(f"{host}: the lane registers its script", f"register --pid {pid} --agent claude --run run --worktree repo" in calls.read_text()?)?
    let warned = invoke(launcher, ["wait", out.display(), "--timeout", "20"], rig_env(r, variables))?
    assert_eq_int(f"{host}: warning: {warned.stderr}", warned.code, 5)?
    assert_true(f"{host}: the message says why", "memory is growing" in warned.stderr)?
    let expected = if host == "localhost" { f"lane {pid} " } else { "lane --from buildbox [{\"id\":\"g1\"}]" }
    assert_true(f"{host}: the hook was asked about the lane: {asked.read_text()?}", expected in asked.read_text()?)?
    write_exec(hook, "#!/bin/sh\nexit 0\n")?
    gate.write("")?
    let done = wait_json(launcher, r, out, variables)?
    assert_eq_str(f"{host}: the lane finishes", exec_status(done)?, "succeeded")?
    let size = fs.stat(fp"{pid_file.parent()}/events.jsonl", follow_symlinks: false)?.size
    assert_true("the turn emitted events", size > 0)?
    assert_true("tmux reports completion", f"--state completed --output-bytes {size}" in calls.read_text()?)?
  }
  Ok()
}

proc test_agy_tier_profile_evidence_failure_and_resume(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let root = fp"{scratch}/agy"
  let fake_bin = fp"{root}/bin"
  let home_dir = fp"{root}/home"
  let work_dir = fp"{root}/repo"
  let brief = fp"{root}/brief.md"
  let brief2 = fp"{root}/followup.md"
  let out1 = fp"{root}/run1"
  let out2 = fp"{root}/run2"
  let log = fp"{root}/agy.log"
  mkdir_p(fake_bin)?
  mkdir_p(home_dir)?
  mkdir_p(work_dir)?
  install_fake_agy(fake_bin)?
  brief.write("review module")?
  brief2.write("apply review")?

  let env1 = base_env(fake_bin, home_dir, {FAKE_AGY_LOG: log.display(), FAKE_AGY_MODE: "success", FAKE_AGY_CONV: "conv-123", FAKE_AGY_RESOLVED_MODEL: "gemini-helium-xhigh"})
  let r1 = invoke(launcher, ["run", "agy", "--tier", "expert", "--cwd", work_dir.display(), "--brief", brief.display(), "--out", out1.display()], env1)?
  assert_eq_int("agy expert exit", r1.code, 0)?
  let logged1 = log.read_text()?
  assert_true("agy runs inside cwd", f"PWD={work_dir.resolve()?.display()}" in logged1)?
  assert_true("agy model from policy", "[--model][gemini-helium-xhigh]" in logged1)?
  assert_true("agy skip permissions", "[--dangerously-skip-permissions]" in logged1)?
  assert_true("agy stream-json", "[--output-format][stream-json]" in logged1)?
  assert_true("agy passes brief via -p", "[-p][review module]" in logged1)?
  assert_true("agy never passes --effort", !("--effort" in logged1))?
  assert_true("agy has no default --agent", !("--agent" in logged1))?

  let rec1 = read_json_map(fp"{out1}/run.json")?
  assert_eq_str("agy harness", str_at(rec1, "harness")?, "agy")?
  assert_eq_str("agy conv id", opt_str_at(map_at(rec1, "ids")?, "conversation_id")? ?? "", "conv-123")?
  let ev1 = map_at(rec1, "model_evidence")?
  assert_eq_str("agy evidence resolved", str_at(ev1, "level")?, "resolved")?
  assert_eq_str("agy resolved model", opt_str_at(ev1, "resolved")? ?? "", "gemini-helium-xhigh")?
  assert_eq_str("agy last.md written", fp"{out1}/last.md".read_text()?.trim(), "agy done")?
  assert_true("agy accepted is null", map_at(rec1, "completion")?.get("accepted")? == null)?

  log.write("")?
  let env_res = base_env(fake_bin, home_dir, {FAKE_AGY_LOG: log.display(), FAKE_AGY_MODE: "resume_success", FAKE_AGY_CONV: "conv-123"})
  let r_res = invoke(launcher, ["resume", out1.display(), "--brief", brief2.display()], env_res)?
  assert_eq_int("agy resume exit", r_res.code, 0)?
  let logged_res = log.read_text()?
  assert_true("agy resume uses --conversation", "[--conversation][conv-123]" in logged_res)?
  assert_true("agy resume passes new brief", "[-p][apply review]" in logged_res)?
  assert_eq_str("agy resumed last.md", fp"{out1}/last.md".read_text()?.trim(), "agy resumed")?

  log.write("")?
  let env2 = base_env(fake_bin, home_dir, {FAKE_AGY_LOG: log.display(), FAKE_AGY_MODE: "fail", FAKE_AGY_CONV: "conv-fail", FAKE_AGY_WRITE_TRANSCRIPT: "0"})
  let r2 = invoke(launcher, ["run", "agy", "--model", "gemini-helium-high", "--profile", "usr-worker", "--cwd", work_dir.display(), "--brief", brief.display(), "--out", out2.display()], env2)?
  assert_eq_int("agy fail exit", r2.code, 1)?
  let logged2 = log.read_text()?
  assert_true("agy passes --agent when --profile given", "[--agent][usr-worker]" in logged2)?
  let rec2 = read_json_map(fp"{out2}/run.json")?
  assert_eq_str("agy fail status", str_at(map_at(map_at(rec2, "completion")?, "execution")?, "status")?, "failed")?
  assert_eq_str("agy missing transcript stays requested", str_at(map_at(rec2, "model_evidence")?, "level")?, "requested")?
  Ok()
}

proc test_local_status_during_run(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let root = fp"{scratch}/agy-live"
  let fake_bin = fp"{root}/bin"
  let home_dir = fp"{root}/home"
  let work_dir = fp"{root}/repo"
  let brief = fp"{root}/brief.md"
  let out = fp"{root}/run"
  let log = fp"{root}/agy.log"
  let probe1 = fp"{root}/status-run.json"
  let probe2 = fp"{root}/status-resume.json"
  mkdir_p(fake_bin)?
  mkdir_p(home_dir)?
  mkdir_p(work_dir)?
  install_fake_agy(fake_bin)?
  brief.write("long task")?

  let probe_env: Map[Str] = {FAKE_AGY_LOG: log.display(), FAKE_AGY_MODE: "probe", FAKE_AGY_CONV: "conv-live", FAKE_AGY_LAUNCHER: launcher.display(), FAKE_AGY_RUN_DIR: out.display(), FAKE_AGY_STATUS_OUT: probe1.display()}
  let r1 = invoke(launcher, ["run", "agy", "--tier", "expert", "--cwd", work_dir.display(), "--brief", brief.display(), "--out", out.display()], base_env(fake_bin, home_dir, probe_env))?
  assert_eq_int("live run exit", r1.code, 0)?
  let probe1_text = probe1.read_text()?
  if !probe1_text.starts_with("{") { return fail(f"status during run: {probe1_text}") }
  let live = read_json_map(probe1)?
  let live_completion = map_at(live, "completion")?
  assert_eq_str("status during run sees running transport", str_at(map_at(live_completion, "transport")?, "state")?, "running")?
  assert_eq_str("status during run sees running execution", str_at(map_at(live_completion, "execution")?, "status")?, "running")?
  assert_eq_str("status during run reads the conversation id", opt_str_at(map_at(live, "ids")?, "conversation_id")? ?? "", "conv-live")?
  let final1 = read_json_map(fp"{out}/run.json")?
  let final_completion = map_at(final1, "completion")?
  assert_eq_str("run record ends exited", str_at(map_at(final_completion, "transport")?, "state")?, "exited")?
  assert_eq_str("run record ends succeeded", str_at(map_at(final_completion, "execution")?, "status")?, "succeeded")?

  let resume_env = probe_env.set("FAKE_AGY_STATUS_OUT", probe2.display())
  let r2 = invoke(launcher, ["resume", out.display(), "--brief", brief.display()], base_env(fake_bin, home_dir, resume_env))?
  assert_eq_int("live resume exit", r2.code, 0)?
  let live2 = read_json_map(probe2)?
  let live2_completion = map_at(live2, "completion")?
  assert_eq_str("status during resume sees running transport", str_at(map_at(live2_completion, "transport")?, "state")?, "running")?
  assert_eq_str("status during resume ignores the finished turn", str_at(map_at(live2_completion, "execution")?, "status")?, "running")?
  assert_eq_int("status during resume counts the new turn", int_at(live2, "turns")?, 2)?
  let final2 = read_json_map(fp"{out}/run.json")?
  assert_eq_str("resume record ends succeeded", str_at(map_at(map_at(final2, "completion")?, "execution")?, "status")?, "succeeded")?
  assert_eq_int("resume record keeps two turns", int_at(final2, "turns")?, 2)?
  assert_true("resume keeps both turns' events", fp"{out}/events.jsonl".read_text()?.split("\"event\":\"init\"").len() == 3)?

  let exited = run.capture --text sh -c "echo \$\$"
  let rec_path = fp"{out}/run.json"
  rec_path.write(rec_path.read_text()?.replace("\"state\": \"exited\"", with: "\"state\": \"running\""))?
  fp"{out}/launcher.pid".write(exited.stdout.trim())?
  assert_true("fixture marks the record running", "\"state\": \"running\"" in rec_path.read_text()?)?
  let _ = invoke(launcher, ["status", out.display(), "--json"], base_env(fake_bin, home_dir, {}))?
  let orphan = read_json_map(rec_path)?
  assert_eq_str("status after a dead launcher records unknown transport", str_at(map_at(map_at(orphan, "completion")?, "transport")?, "state")?, "unknown")?
  Ok()
}

proc test_policy_prohibitions_and_validation(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let root = fp"{scratch}/validation"
  let fake_bin = fp"{root}/bin"
  let home_dir = fp"{root}/home"
  let work_dir = fp"{root}/repo"
  let brief = fp"{root}/brief.md"
  mkdir_p(fake_bin)?
  mkdir_p(home_dir)?
  mkdir_p(work_dir)?
  brief.write("hi")?
  let env0 = base_env(fake_bin, home_dir, {})

  for banned in ["gemini-4-carbon", "gemini-4-carbon-high", "gpt-6-astra", "gpt-6.1-astra", "gpt-6.2-astra", "claude-fable", "fable"] {
    let harness = if "gemini" in banned { "agy" } else { "codex" }
    let res = invoke(launcher, ["run", harness, "--model", banned, "--cwd", work_dir.display(), "--brief", brief.display()], env0)?
    assert_eq_int(f"banned model {banned} refused", res.code, 2)?
    assert_true(f"banned model {banned} message", "prohibited" in res.stderr)?
  }

  let r_eff = invoke(launcher, ["run", "agy", "--model", "gemini-helium-xhigh", "--effort", "medium", "--cwd", work_dir.display(), "--brief", brief.display()], env0)?
  assert_eq_int("agy --effort refused", r_eff.code, 2)?

  let r_prof = invoke(launcher, ["run", "codex", "--tier", "worker", "--profile", "usr-worker", "--cwd", work_dir.display(), "--brief", brief.display()], env0)?
  assert_eq_int("codex --profile refused", r_prof.code, 2)?

  let r_both = invoke(launcher, ["run", "codex", "--tier", "worker", "--model", "gpt-6.2-sol", "--cwd", work_dir.display(), "--brief", brief.display()], env0)?
  assert_eq_int("tier+model refused", r_both.code, 2)?

  let r_help = invoke(launcher, ["--help"], env0)?
  assert_eq_int("--help exit", r_help.code, 0)?
  assert_true("help has maintainer line", "Maintained by Joshua Li: https://github.com/joshuarli/usr" in r_help.stdout)?
  Ok()
}

proc test_remote_ssh_tmux(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let root = fp"{scratch}/remote"
  let fake_bin = fp"{root}/bin"
  let home_dir = fp"{root}/home"
  let remote_cwd = fp"{root}/remote_repo"
  let brief = fp"{root}/brief.md"
  let out = fp"{root}/local_run"
  let ssh_log = fp"{root}/ssh.log"
  let tmux_log = fp"{root}/tmux.log"
  let agy_log = fp"{root}/agy.log"
  mkdir_p(fake_bin)?
  mkdir_p(home_dir)?
  mkdir_p(remote_cwd)?
  install_fake_agy(fake_bin)?
  install_fake_ssh_and_tmux(fake_bin)?
  brief.write("remote task")?

  let env_r = base_env(fake_bin, home_dir, {
    FAKE_SSH_LOG: ssh_log.display(),
    FAKE_TMUX_LOG: tmux_log.display(),
    FAKE_AGY_LOG: agy_log.display(),
    FAKE_AGY_MODE: "success",
    FAKE_AGY_CONV: "conv-remote-1",
    FAKE_AGY_RESOLVED_MODEL: "gemini-helium-high",
    FAKE_AGY_SECONDS: "1",
  })
  let r_run = invoke(launcher, ["run", "agy", "--tier", "worker", "--host", "buildbox", "--cwd", remote_cwd.display(), "--brief", brief.display(), "--out", out.display()], env_r)?
  assert_eq_int("remote run exit", r_run.code, 0)?
  assert_true("ssh invoked for buildbox", "SSH_HOST=buildbox" in ssh_log.read_text()?)?
  assert_true("tmux detached session started", "NEW_SESSION=agent-run-local_run" in tmux_log.read_text()?)?

  let r_wait = invoke(launcher, ["wait", out.display(), "--timeout", "10", "--json"], env_r)?
  assert_eq_int("remote wait exit", r_wait.code, 0)?
  let rec = json.decode(r_wait.stdout)?.require(Map[Any])?
  assert_eq_str("remote host recorded", opt_str_at(rec, "host")? ?? "", "buildbox")?
  assert_eq_str("remote conv id", opt_str_at(map_at(rec, "ids")?, "conversation_id")? ?? "", "conv-remote-1")?
  assert_eq_str("remote evidence resolved", str_at(map_at(rec, "model_evidence")?, "level")?, "resolved")?
  assert_eq_str("remote execution succeeded", str_at(map_at(map_at(rec, "completion")?, "execution")?, "status")?, "succeeded")?
  Ok()
}


proc install_fake_claude(fake_bin: Path) -> Result[Unit, Error] {
  let script = r"""#!/bin/sh
set -eu
log="${FAKE_CLAUDE_LOG:?}"
{
  printf 'PWD=%s\n' "$(pwd -P)"
  printf 'ARGS='
  for a in "$@"; do printf '[%s]' "$a"; done
  printf '\n'
  printf 'SLOT=%s LOCK=%s\n' "${AGENT_RUN_SLOT:-}" "${AGENT_RUN_SLOT_LOCK:-}"
  printf 'STDIN<<\n'
  cat
  printf '>>\n'
} >> "$log"
mode="${FAKE_CLAUDE_MODE:-success}"
if [ -n "${FAKE_CLAUDE_MODES:-}" ] && [ -s "$FAKE_CLAUDE_MODES" ]; then
  mode=$(head -n 1 "$FAKE_CLAUDE_MODES")
  tail -n +2 "$FAKE_CLAUDE_MODES" > "$FAKE_CLAUDE_MODES.next"
  mv "$FAKE_CLAUDE_MODES.next" "$FAKE_CLAUDE_MODES"
fi
case "$mode" in *@*) FAKE_CLAUDE_GATE="${mode#*@}"; mode="${mode%%@*}" ;; esac
sid="${FAKE_CLAUDE_SESSION:-sess-1}"
model="${FAKE_CLAUDE_MODEL:-claude-fake-model-1}"
if [ -n "${FAKE_CLAUDE_GATE:-}" ]; then
  waited=0
  while [ ! -f "$FAKE_CLAUDE_GATE" ] && [ "$waited" -lt 600 ]; do sleep 0.1; waited=$((waited + 1)); done
fi
init() { printf '{"type":"system","subtype":"init","session_id":"%s","model":"%s","cwd":"x","tools":[%s]}\n' "$sid" "$model" "${FAKE_CLAUDE_TOOLS:-}"; }
result() { printf '{"type":"result","subtype":"success","is_error":%s,"result":"%s","session_id":"%s"}\n' "$1" "$2" "$sid"; }
case "$mode" in
  success) init; printf '{"type":"assistant","message":"working"}\n'; result false "all done" ;;
  waiting) init; result false "The build is still running in the background; I will check back." ;;
  bg)
    init
    sleep 30 > /dev/null 2>&1 &
    printf '%s\n' "$!" > "${FAKE_CLAUDE_BGPID:?}"
    result false "started the build"
    ;;
  fail) init; printf '{"type":"result","subtype":"error_during_execution","is_error":true,"result":"tool command failed","session_id":"%s"}\n' "$sid"; exit 1 ;;
  crash) exit 1 ;;
  noresult) init ;;
esac
"""
  write_exec(fp"{fake_bin}/claude", script)
}

proc install_fake_tmux_sessions(fake_bin: Path) -> Result[Unit, Error] {
  let script = r"""#!/bin/sh
set -eu
sub="$1"
shift
dir="${FAKE_TMUX_DIR:?}"
mkdir -p "$dir"
case "$sub" in
  new-session)
    sess=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -d) shift ;;
        -s) sess="$2"; shift 2 ;;
        *) break ;;
      esac
    done
    printf 'NEW_SESSION=%s CMD=%s\n' "$sess" "$*" >> "${FAKE_TMUX_LOG:?}"
    [ -z "${FAKE_TMUX_FAIL:-}" ] || exit 1
    # A pane is a session leader, so its processes share one process group: give the lane its own.
    perl -e 'use POSIX qw(setsid); setsid(); exec @ARGV or exit 127' -- "$@" > /dev/null 2>&1 &
    printf '%s\n' "$!" > "$dir/$sess"
    exit 0
    ;;
  has-session)
    name="$2"
    case "$name" in
      =*)
        name="${name#=}"
        if [ -f "$dir/$name" ] && kill -0 "$(cat "$dir/$name")" 2> /dev/null; then exit 0; fi
        exit 1
        ;;
      *)
        for f in "$dir"/*; do
          [ -f "$f" ] || continue
          n=${f##*/}
          case "$n" in
            "$name"*) if kill -0 "$(cat "$f")" 2> /dev/null; then exit 0; fi ;;
          esac
        done
        exit 1
        ;;
    esac
    ;;
esac
"""
  write_exec(fp"{fake_bin}/tmux", script)
}

proc install_fake_flock(fake_bin: Path) -> Result[Unit, Error] {
  let script = r"""#!/bin/sh
conflict=1
while [ "$#" -gt 0 ]; do
  case "$1" in
    -n) shift ;;
    -E) conflict="$2"; shift 2 ;;
    *) break ;;
  esac
done
file="$1"
shift
case "$file" in *"${FAKE_FLOCK_BROKEN:-@@none@@}") exit 1 ;; esac
mkdir "$file.d" 2> /dev/null || exit "$conflict"
"$@"
rc=$?
rmdir "$file.d"
exit "$rc"
"""
  write_exec(fp"{fake_bin}/flock", script)
}

type Rig = {
  root: Path,
  fake_bin: Path,
  home_dir: Path,
  work_dir: Path,
  brief: Path,
  claude_log: Path,
  ssh_log: Path,
  tmux_log: Path,
}

proc rig(scratch: Path, name: Str) -> Result[Rig, Error] {
  let root = fp"{scratch}/{name}"
  let fake_bin = fp"{root}/bin"
  let home_dir = fp"{root}/home"
  let work_dir = fp"{root}/repo"
  mkdir_p(fake_bin)?
  mkdir_p(home_dir)?
  mkdir_p(work_dir)?
  install_fake_ssh_and_tmux(fake_bin)?
  install_fake_tmux_sessions(fake_bin)?
  install_fake_claude(fake_bin)?
  install_fake_flock(fake_bin)?
  let brief = fp"{root}/brief.md"
  brief.write("print the git HEAD")?
  Ok(Rig(root: root, fake_bin: fake_bin, home_dir: home_dir, work_dir: work_dir, brief: brief, claude_log: fp"{root}/claude.log", ssh_log: fp"{root}/ssh.log", tmux_log: fp"{root}/tmux.log"))
}

proc rig_env(r: Rig, extra: Map[Str]) -> Map[Str] {
  var merged: Map[Str] = {
    FAKE_CLAUDE_LOG: r.claude_log.display(),
    FAKE_SSH_LOG: r.ssh_log.display(),
    FAKE_TMUX_LOG: r.tmux_log.display(),
    FAKE_TMUX_DIR: fp"{r.root}/tmux-state".display(),
  }
  for key in extra.keys() {
    if let Ok(val) = extra.get(key) { merged = merged.set(key, val) }
  }
  base_env(r.fake_bin, r.home_dir, merged)
}

proc run_claude(launcher: Path, r: Rig, extra_args: List[Str], variables: Map[Str]) -> Result[CliResult, Error] {
  invoke(launcher, ["run", "claude", "--cwd", r.work_dir.display(), "--brief", r.brief.display()] + extra_args, rig_env(r, variables))
}

proc wait_json(launcher: Path, r: Rig, run_dir: Path, variables: Map[Str]) -> Result[Map[Any], Error] {
  let res = invoke(launcher, ["wait", run_dir.display(), "--timeout", "60", "--json"], rig_env(r, variables))?
  if res.code != 0 and res.code != 1 and res.code != 4 { return Err(TestError.Failed(f"wait exited {res.code}: {res.stderr}")) }
  json.decode(res.stdout)?.require(Map[Any])
}

proc exec_status(rec: Map[Any]) -> Result[Str, Error] {
  str_at(map_at(map_at(rec, "completion")?, "execution")?, "status")
}

# Wait until a file exists and contains a marker: the lane script runs detached, so its pids and its claude start asynchronously.
proc wait_for_text(label: Str, location: Path, marker: Str) -> Result[Unit, Error] {
  var tries = 0
  while tries < 300 {
    if location.exists() {
      let body = location.read_text()?
      if marker in body { return Ok() }
    }
    time.sleep(100ms)?
    tries = tries + 1
  }
  fail(f"{label}: timed out waiting for {marker} in {location.display()}")
}

proc stop_pid_file(location: Path) -> Result[Unit, Error] {
  if !(location.is_file() ?? false) { return Ok() }
  let pid = location.read_text()?.trim().parse_int()?
  let _ = process.kill(pid, signal: "TERM")
  Ok()
}

proc test_claude_tiers_and_record(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_tiers")?
  let out1 = fp"{r.root}/run1"
  let res1 = run_claude(launcher, r, ["--tier", "scout", "--out", out1.display()], {})?
  assert_eq_int("claude scout run exit", res1.code, 0)?
  assert_true("claude on this machine skips ssh", !r.ssh_log.exists()?)?
  assert_true("claude runs in tmux", "NEW_SESSION=agent-run-run1" in r.tmux_log.read_text()?)?
  let rec1 = wait_json(launcher, r, out1, {})?
  assert_eq_str("claude harness", str_at(rec1, "harness")?, "claude")?
  assert_eq_str("claude host defaults to localhost", opt_str_at(rec1, "host")? ?? "", "localhost")?
  assert_eq_str("claude scout model comes from policy", str_at(map_at(rec1, "requested")?, "model")?, "haiku")?
  assert_eq_str("claude scout effort from policy", opt_str_at(map_at(rec1, "requested")?, "effort")? ?? "", "high")?
  assert_eq_str("claude session id", opt_str_at(map_at(rec1, "ids")?, "session_id")? ?? "", "sess-1")?
  let ev1 = map_at(rec1, "model_evidence")?
  assert_eq_str("claude observed model level", str_at(ev1, "level")?, "resolved")?
  assert_eq_str("claude observed model", opt_str_at(ev1, "resolved")? ?? "", "claude-fake-model-1")?
  assert_eq_str("claude effort is unverified", str_at(ev1, "effort_status")?, "unverified")?
  let comp1 = map_at(rec1, "completion")?
  assert_eq_str("claude transport", str_at(map_at(comp1, "transport")?, "state")?, "exited")?
  assert_eq_int("claude exit code", int_at(map_at(comp1, "transport")?, "exit_code")?, 0)?
  assert_eq_str("claude terminal event", opt_str_at(map_at(comp1, "transport")?, "terminal_event")? ?? "", "result:success")?
  assert_eq_str("claude execution", str_at(map_at(comp1, "execution")?, "status")?, "succeeded")?
  assert_eq_str("claude last message", fp"{out1}/last.md".read_text()?.trim(), "all done")?
  let logged = r.claude_log.read_text()?
  assert_true("claude headless argv", "[-p][--model][haiku]" in logged and "[--permission-mode][bypassPermissions][--output-format][stream-json][--verbose]" in logged)?
  assert_true("claude scout passes explicit effort", "[--model][haiku][--effort][high]" in logged)?
  assert_true("claude runs in the lane cwd", f"PWD={r.work_dir.resolve()?.display()}" in logged)?
  assert_true("claude brief carries the wait-inline preamble", "Wait inline for any background command" in logged and "print the git HEAD" in logged)?
  assert_true("claude without a pool exports no slot", "SLOT= LOCK=" in logged)?

  let out2 = fp"{r.root}/run2"
  r.claude_log.write("")?
  let res2 = run_claude(launcher, r, ["--tier", "expert", "--out", out2.display()], {})?
  assert_eq_int("claude expert run exit", res2.code, 0)?
  let rec2 = wait_json(launcher, r, out2, {})?
  assert_eq_str("claude expert model from policy", str_at(map_at(rec2, "requested")?, "model")?, "opus")?
  assert_eq_str("claude expert effort from policy", opt_str_at(map_at(rec2, "requested")?, "effort")? ?? "", "medium")?
  assert_true("claude expert argv", "[--model][opus][--effort][medium]" in r.claude_log.read_text()?)?

  let out3 = fp"{r.root}/run3"
  r.claude_log.write("")?
  let res3 = run_claude(launcher, r, ["--model", "claude-sonnet-fixture", "--effort", "high", "--out", out3.display()], {})?
  assert_eq_int("claude explicit model run exit", res3.code, 0)?
  let rec3 = wait_json(launcher, r, out3, {})?
  assert_eq_str("claude explicit effort recorded", opt_str_at(map_at(rec3, "requested")?, "effort")? ?? "", "high")?
  assert_eq_str("claude explicit effort stays unverified", str_at(map_at(rec3, "model_evidence")?, "effort_status")?, "unverified")?
  assert_true("claude explicit argv", "[--model][claude-sonnet-fixture][--effort][high]" in r.claude_log.read_text()?)?

  Ok()
}

proc test_claude_remote_host(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_remote")?
  let out = fp"{r.root}/remote_run"
  let res = run_claude(launcher, r, ["--tier", "mechanic", "--host", "buildbox", "--out", out.display()], {})?
  assert_eq_int("claude remote run exit", res.code, 0)?
  assert_true("claude remote uses ssh for the host", "SSH_HOST=buildbox" in r.ssh_log.read_text()?)?
  assert_true("claude remote starts tmux", "NEW_SESSION=agent-run-remote_run" in r.tmux_log.read_text()?)?
  let rec = wait_json(launcher, r, out, {})?
  assert_eq_str("claude remote host", opt_str_at(rec, "host")? ?? "", "buildbox")?
  assert_eq_str("claude mechanic model from policy", str_at(map_at(rec, "requested")?, "model")?, "sonnet")?
  assert_eq_str("claude mechanic effort from policy", opt_str_at(map_at(rec, "requested")?, "effort")? ?? "", "low")?
  let remote = map_at(rec, "remote")?
  let remote_dir = str_at(remote, "run_dir")?
  assert_eq_str("claude remote run dir", remote_dir, f"{r.work_dir.resolve()?.display()}/.work/tmp/agent-run/remote_run/lane")?
  assert_eq_str("claude remote tmux session", str_at(remote, "tmux_session")?, "agent-run-remote_run")?
  assert_eq_str("claude remote succeeded", exec_status(rec)?, "succeeded")?
  let raw = fp"{remote_dir}/turn-1/events.jsonl".read_text()?
  assert_true("claude remote keeps the raw stream on the host", "\"type\":\"assistant\"" in raw)?
  let digest = fp"{out}/events.jsonl".read_text()?
  assert_true("claude local events are the init and result digest", "\"subtype\":\"init\"" in digest and "\"type\":\"result\"" in digest and !("\"type\":\"assistant\"" in digest))?
  Ok()
}

proc test_claude_slots(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_slots")?
  let slot_dir = fp"{r.root}/slots"
  mkdir_p(slot_dir)?
  let pool = f"{slot_dir}/slot-{{N}}.lock:1-2"
  let gate_a = fp"{r.root}/gate-a"
  let gate_b = fp"{r.root}/gate-b"
  let out_a = fp"{r.root}/lane_a"
  let out_b = fp"{r.root}/lane_b"
  let out_c = fp"{r.root}/lane_c"

  let res_a = run_claude(launcher, r, ["--tier", "scout", "--slot-pool", pool, "--out", out_a.display()], {FAKE_CLAUDE_GATE: gate_a.display()})?
  assert_eq_int("slot lane A run exit", res_a.code, 0)?
  let res_b = run_claude(launcher, r, ["--tier", "scout", "--slot-pool", pool, "--out", out_b.display()], {FAKE_CLAUDE_GATE: gate_b.display()})?
  assert_eq_int("slot lane B run exit", res_b.code, 0)?
  let rec_a = read_json_map(fp"{out_a}/run.json")?
  let rec_b = read_json_map(fp"{out_b}/run.json")?
  assert_eq_str("lane A holds slot 1", opt_str_at(map_at(rec_a, "slot")?, "id")? ?? "", "1")?
  assert_eq_str("lane B holds slot 2", opt_str_at(map_at(rec_b, "slot")?, "id")? ?? "", "2")?
  assert_eq_str("slot lock names the build lock", opt_str_at(map_at(rec_a, "slot")?, "lock")? ?? "", f"{slot_dir}/slot-1.lock")?
  assert_true("reservation is held on the lane lock, not the build lock", fp"{slot_dir}/slot-1.lock.lane.d".exists()? and !fp"{slot_dir}/slot-1.lock.d".exists()?)?

  let res_c = run_claude(launcher, r, ["--tier", "scout", "--slot-pool", pool, "--out", out_c.display()], {})?
  assert_eq_int("a full pool fails the launch", res_c.code, 1)?
  let rec_c = read_json_map(fp"{out_c}/run.json")?
  assert_eq_str("full pool status", exec_status(rec_c)?, "failed")?
  assert_true("full pool names the pool", "no free slot in pool" in (opt_str_at(map_at(map_at(rec_c, "completion")?, "execution")?, "detail")? ?? ""))?
  assert_true("full pool reserves no slot", opt_str_at(map_at(rec_c, "slot")?, "id")? == null)?

  let listed = invoke(launcher, ["list", r.root.display(), "--active", "--json"], rig_env(r, {}))?
  assert_eq_int("list exit", listed.code, 0)?
  let rows = json.decode(listed.stdout)?.require(List[Any])?
  assert_eq_int("list --active shows the two running lanes", rows.len(), 2)?
  let first = rows[0].require(Map[Any])?
  assert_eq_str("list row state source is live", str_at(first, "state_source")?, "live")?
  assert_eq_str("list row slot", str_at(first, "slot")?, "1")?
  assert_eq_str("list row host", str_at(first, "host")?, "localhost")?
  let mistyped = invoke(launcher, ["list", f"{r.root}/no such"], rig_env(r, {}))?
  assert_eq_int("list of a missing directory exits", mistyped.code, 1)?
  assert_true("list of a missing directory names it", f"no directory {r.root}/no such" in mistyped.stderr)?
  let table = invoke(launcher, ["list", r.root.display()], rig_env(r, {}))?
  assert_true("list table has a header and every lane", "RUN" in table.stdout and "lane_a" in table.stdout and "lane_c" in table.stdout and "failed" in table.stdout)?

  let logged = r.claude_log.read_text()?
  assert_true("lane A sees its slot in the environment", f"SLOT=1 LOCK={slot_dir}/slot-1.lock" in logged)?
  assert_true("lane B sees its slot in the environment", f"SLOT=2 LOCK={slot_dir}/slot-2.lock" in logged)?
  assert_true("the brief names the slot", "build slot 1 is reserved for this lane" in logged)?

  gate_a.write("")?
  gate_b.write("")?
  let done_a = wait_json(launcher, r, out_a, {})?
  let done_b = wait_json(launcher, r, out_b, {})?
  assert_eq_str("lane A succeeded", exec_status(done_a)?, "succeeded")?
  assert_eq_str("lane B succeeded", exec_status(done_b)?, "succeeded")?
  assert_true("the reservation is released when the turn ends", !fp"{slot_dir}/slot-1.lock.lane.d".exists()?)?

  r.claude_log.write("")?
  let held = invoke(launcher, ["run", "claude", "--tier", "scout", "--slot-pool", pool, "--cwd", r.work_dir.display(), "--brief", r.brief.display(), "--out", fp"{r.root}/lane_d".display()], rig_env(r, {FAKE_CLAUDE_GATE: fp"{r.root}/gate-d".display()}))?
  assert_eq_int("a freed slot is reusable", held.code, 0)?
  let resumed = invoke(launcher, ["resume", out_b.display(), "--continue"], rig_env(r, {FAKE_CLAUDE_GATE: fp"{r.root}/gate-e".display()}))?
  assert_eq_int("resume re-reserves a slot", resumed.code, 0)?
  let rec_resumed = read_json_map(fp"{out_b}/run.json")?
  assert_eq_str("resume prefers the lane's earlier slot, taking another when it is busy", opt_str_at(map_at(rec_resumed, "slot")?, "id")? ?? "", "2")?
  fp"{r.root}/gate-d".write("")?
  fp"{r.root}/gate-e".write("")?
  let _ = wait_json(launcher, r, fp"{r.root}/lane_d", {})?
  let _ = wait_json(launcher, r, out_b, {})?
  Ok()
}

proc test_claude_end_of_turn_guard(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_guard")?
  let bg_pid = fp"{r.root}/bg.pid"
  defer { let _ = stop_pid_file(bg_pid) }

  let out1 = fp"{r.root}/bg_lane"
  let env_bg: Map[Str] = {FAKE_CLAUDE_MODE: "bg", FAKE_CLAUDE_BGPID: bg_pid.display()}
  let res1 = run_claude(launcher, r, ["--tier", "worker", "--out", out1.display()], env_bg)?
  assert_eq_int("guard run exit", res1.code, 0)?
  let waited = invoke(launcher, ["wait", out1.display(), "--timeout", "60", "--json"], rig_env(r, env_bg))?
  assert_eq_int("a turn that ended with background work exits 4", waited.code, 4)?
  let rec1 = json.decode(waited.stdout)?.require(Map[Any])?
  let exec1 = map_at(map_at(rec1, "completion")?, "execution")?
  assert_eq_str("background status", str_at(exec1, "status")?, "ended-with-background-work")?
  assert_true("background detail names the live process", "sleep" in (opt_str_at(exec1, "detail")? ?? "") and "still running" in (opt_str_at(exec1, "detail")? ?? ""))?
  assert_true("background note names the continue command", "resume RUN_DIR --continue" in (opt_str_at(exec1, "note")? ?? ""))?
  assert_eq_int("the claude process itself exited 0", int_at(map_at(map_at(rec1, "completion")?, "transport")?, "exit_code")?, 0)?
  let status1 = invoke(launcher, ["status", out1.display(), "--json"], rig_env(r, {}))?
  assert_eq_str("status reports the same state", exec_status(json.decode(status1.stdout)?.require(Map[Any])?)?, "ended-with-background-work")?

  let session_pid = fp"{r.root}/tmux-state/agent-run-bg_lane".read_text()?.trim().parse_int()?
  let lingering = match process.kill(session_pid, signal: "0") {
    Ok(_) => true
    Err(_) => false
  }
  assert_true("the session lingers while background work runs, so closing the pane cannot kill it", lingering)?
  stop_pid_file(bg_pid)?
  r.claude_log.write("")?
  let resumed = invoke(launcher, ["resume", out1.display(), "--continue"], rig_env(r, {}))?
  assert_eq_int("resume --continue exit", resumed.code, 0)?
  let rec_resumed = wait_json(launcher, r, out1, {})?
  assert_eq_str("the continued lane succeeds", exec_status(rec_resumed)?, "succeeded")?
  assert_eq_int("continue adds a turn", int_at(rec_resumed, "turns")?, 2)?
  assert_eq_int("continue is counted", int_at(map_at(rec_resumed, "turn_guard")?, "continues")?, 1)?
  let logged = r.claude_log.read_text()?
  assert_true("continue resumes the recorded session", "[--resume][sess-1]" in logged)?
  assert_true("a continued turn gets its own tmux session", "NEW_SESSION=agent-run-bg_lane-t2" in r.tmux_log.read_text()?)?
  assert_eq_str("the record follows the new session", str_at(map_at(rec_resumed, "remote")?, "tmux_session")?, "agent-run-bg_lane-t2")?
  assert_true("continue sends the standard prompt", "Do not end your turn until that work has finished" in logged)?
  assert_true("resume keeps the model flag", "[--model][sonnet]" in logged)?

  let out2 = fp"{r.root}/waiting_lane"
  let env_wait: Map[Str] = {FAKE_CLAUDE_MODE: "waiting"}
  let _ = run_claude(launcher, r, ["--tier", "worker", "--out", out2.display()], env_wait)?
  let rec2 = wait_json(launcher, r, out2, env_wait)?
  let exec2 = map_at(map_at(rec2, "completion")?, "execution")?
  assert_eq_str("a waiting final message is flagged", str_at(exec2, "status")?, "ended-with-background-work")?
  assert_true("the waiting phrase is named", "says the lane is waiting" in (opt_str_at(exec2, "detail")? ?? ""))?

  let out3 = fp"{r.root}/auto_lane"
  let modes3 = fp"{r.root}/modes3"
  modes3.write("waiting\nsuccess\n")?
  let env3: Map[Str] = {FAKE_CLAUDE_MODES: modes3.display()}
  r.claude_log.write("")?
  let _ = run_claude(launcher, r, ["--tier", "worker", "--auto-continue", "2", "--out", out3.display()], env3)?
  let rec3 = wait_json(launcher, r, out3, env3)?
  assert_eq_str("auto-continue finishes the lane", exec_status(rec3)?, "succeeded")?
  assert_eq_int("auto-continue ran one extra turn", int_at(rec3, "turns")?, 2)?
  assert_eq_int("auto-continue ceiling is recorded", int_at(map_at(rec3, "turn_guard")?, "auto_continue_max")?, 2)?
  assert_true("auto-continue resumed the session", "[--resume][sess-1]" in r.claude_log.read_text()?)?

  let out4 = fp"{r.root}/capped_lane"
  let modes4 = fp"{r.root}/modes4"
  modes4.write("waiting\nwaiting\nwaiting\n")?
  let env4: Map[Str] = {FAKE_CLAUDE_MODES: modes4.display()}
  let _ = run_claude(launcher, r, ["--tier", "worker", "--out", out4.display()], env4)?
  let capped = invoke(launcher, ["wait", out4.display(), "--timeout", "60", "--auto-continue", "1", "--json"], rig_env(r, env4))?
  assert_eq_int("an exhausted auto-continue ceiling leaves the guard status", capped.code, 4)?
  let rec4 = json.decode(capped.stdout)?.require(Map[Any])?
  assert_eq_int("the ceiling bounds the continues", int_at(rec4, "turns")?, 2)?
  Ok()
}

proc test_claude_failures_and_refusals(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_failures")?
  let out_fail = fp"{r.root}/fail_lane"
  let env_fail: Map[Str] = {FAKE_CLAUDE_MODE: "fail"}
  let _ = run_claude(launcher, r, ["--tier", "scout", "--out", out_fail.display()], env_fail)?
  let failed = invoke(launcher, ["wait", out_fail.display(), "--timeout", "60", "--json"], rig_env(r, env_fail))?
  assert_eq_int("a failed claude turn exits 1", failed.code, 1)?
  let rec_fail = json.decode(failed.stdout)?.require(Map[Any])?
  let exec_fail = map_at(map_at(rec_fail, "completion")?, "execution")?
  assert_eq_str("failed status", str_at(exec_fail, "status")?, "failed")?
  assert_eq_str("failed detail is the result text", opt_str_at(exec_fail, "detail")? ?? "", "tool command failed")?
  assert_true("a failed turn with a session is resumable", bool_at(exec_fail, "resumable")?)?
  assert_eq_int("failed exit code is recorded", int_at(map_at(map_at(rec_fail, "completion")?, "transport")?, "exit_code")?, 1)?
  assert_true("failed stderr path is recorded", str_at(map_at(rec_fail, "artifacts")?, "stderr")?.ends_with("stderr.log"))?

  let out_crash = fp"{r.root}/crash_lane"
  let env_crash: Map[Str] = {FAKE_CLAUDE_MODE: "crash"}
  let _ = run_claude(launcher, r, ["--tier", "scout", "--out", out_crash.display()], env_crash)?
  let crashed = invoke(launcher, ["wait", out_crash.display(), "--timeout", "60", "--json"], rig_env(r, env_crash))?
  assert_eq_int("a crash before a session exits 1", crashed.code, 1)?
  let rec_crash = json.decode(crashed.stdout)?.require(Map[Any])?
  assert_true("a crash records no session", opt_str_at(map_at(rec_crash, "ids")?, "session_id")? == null)?
  let refused = invoke(launcher, ["resume", out_crash.display(), "--continue"], rig_env(r, {}))?
  assert_eq_int("resuming a lane without a session is refused", refused.code, 3)?
  assert_true("the refusal says why", "no session id" in refused.stderr)?

  let out_none = fp"{r.root}/noresult_lane"
  let env_none: Map[Str] = {FAKE_CLAUDE_MODE: "noresult"}
  let _ = run_claude(launcher, r, ["--tier", "scout", "--out", out_none.display()], env_none)?
  let unknown = invoke(launcher, ["wait", out_none.display(), "--timeout", "60", "--json"], rig_env(r, env_none))?
  assert_eq_int("exit 0 without a result is unknown", unknown.code, 1)?
  assert_eq_str("unknown status", exec_status(json.decode(unknown.stdout)?.require(Map[Any])?)?, "unknown")?

  let out_orphan = fp"{r.root}/orphan_lane"
  let gate_orphan = fp"{r.root}/gate-orphan"
  let env_orphan: Map[Str] = {FAKE_CLAUDE_GATE: gate_orphan.display()}
  r.claude_log.write("")?
  let _ = run_claude(launcher, r, ["--tier", "scout", "--out", out_orphan.display()], env_orphan)?
  # The pane runs its script through a shell wrapper, so kill the script itself, as a dying pane would.
  let script_pids_file = fp"{r.work_dir.resolve()?.display()}/.work/tmp/agent-run/orphan_lane/lane/script.pids"
  wait_for_text("the lane script started", script_pids_file, "\n")?
  wait_for_text("claude started", r.claude_log, ">>")?
  let script_pids = script_pids_file.read_text()?
  for word in script_pids.split("\n") {
    if let Ok(orphan_pid) = word.trim().parse_int() { let _ = process.kill(orphan_pid, signal: "KILL") }
  }
  var orphaned = invoke(launcher, ["status", out_orphan.display(), "--json"], rig_env(r, {}))?
  var rec_orphan = json.decode(orphaned.stdout)?.require(Map[Any])?
  var orphan_detail = opt_str_at(map_at(map_at(rec_orphan, "completion")?, "execution")?, "detail")? ?? ""
  var orphan_tries = 0
  while !("lane process(es) are still running" in orphan_detail) and orphan_tries < 30 {
    time.sleep(100ms)?
    orphaned = invoke(launcher, ["status", out_orphan.display(), "--json"], rig_env(r, {}))?
    rec_orphan = json.decode(orphaned.stdout)?.require(Map[Any])?
    orphan_detail = opt_str_at(map_at(map_at(rec_orphan, "completion")?, "execution")?, "detail")? ?? ""
    orphan_tries = orphan_tries + 1
  }
  let exec_orphan = map_at(map_at(rec_orphan, "completion")?, "execution")?
  assert_eq_str("a killed session is not running", str_at(map_at(map_at(rec_orphan, "completion")?, "transport")?, "state")?, "unknown")?
  assert_eq_str("a killed session is unknown", str_at(exec_orphan, "status")?, "unknown")?
  assert_true("the orphaned lane process is counted", "lane process(es) are still running" in (opt_str_at(exec_orphan, "detail")? ?? ""))?
  assert_true("an orphaned lane is not resumable until it is stopped", !bool_at(exec_orphan, "resumable")?)?
  gate_orphan.write("")?

  let out_live = fp"{r.root}/live_lane"
  let gate = fp"{r.root}/gate"
  let env_live: Map[Str] = {FAKE_CLAUDE_GATE: gate.display()}
  let _ = run_claude(launcher, r, ["--tier", "scout", "--out", out_live.display()], env_live)?
  let live = invoke(launcher, ["status", out_live.display(), "--json"], rig_env(r, {}))?
  let rec_live = json.decode(live.stdout)?.require(Map[Any])?
  assert_eq_str("status of a running lane", str_at(map_at(map_at(rec_live, "completion")?, "transport")?, "state")?, "running")?
  assert_eq_str("running execution", exec_status(rec_live)?, "running")?
  let early = invoke(launcher, ["resume", out_live.display(), "--continue"], rig_env(r, {}))?
  assert_eq_int("resuming a running lane is refused", early.code, 3)?
  gate.write("")?
  let finished = wait_json(launcher, r, out_live, env_live)?
  assert_eq_str("the gated lane finishes", exec_status(finished)?, "succeeded")?
  Ok()
}

proc test_claude_policy_and_validation(launcher: Path, scratch: Path, root: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_validation")?
  let env0 = rig_env(r, {})
  let base = ["run", "claude", "--cwd", r.work_dir.display(), "--brief", r.brief.display()]
  for banned in ["fable", "claude-fable-5-1", "fable-high"] {
    let res = invoke(launcher, base + ["--model", banned], env0)?
    assert_eq_int(f"banned claude model {banned} refused", res.code, 2)?
    assert_true(f"banned claude model {banned} message", "prohibited" in res.stderr)?
  }
  let timeout = invoke(launcher, base + ["--tier", "scout", "--timeout", "5"], env0)?
  assert_eq_int("--timeout is refused for claude", timeout.code, 2)?
  let profile = invoke(launcher, base + ["--tier", "scout", "--profile", "x"], env0)?
  assert_eq_int("--profile is refused for claude", profile.code, 2)?
  let codex_pool = invoke(launcher, ["run", "codex", "--tier", "worker", "--slot-pool", "build", "--cwd", r.work_dir.display(), "--brief", r.brief.display()], env0)?
  assert_eq_int("--slot-pool is refused for codex", codex_pool.code, 2)?
  let bad_pool = invoke(launcher, base + ["--tier", "scout", "--slot-pool", "bogus"], env0)?
  assert_eq_int("a malformed slot pool is a usage error", bad_pool.code, 2)?
  let bad_range = invoke(launcher, base + ["--tier", "scout", "--slot-pool", "/tmp/x-{N}.lock:5-1"], env0)?
  assert_eq_int("a reversed slot range is a usage error", bad_range.code, 2)?
  let too_many = invoke(launcher, base + ["--tier", "scout", "--auto-continue", "11"], env0)?
  assert_eq_int("--auto-continue above the bound is a usage error", too_many.code, 2)?
  let neither = invoke(launcher, ["resume", r.root.display()], env0)?
  assert_eq_int("resume needs a brief or --continue", neither.code, 2)?
  let both = invoke(launcher, ["resume", r.root.display(), "--brief", r.brief.display(), "--continue"], env0)?
  assert_eq_int("--brief and --continue are exclusive", both.code, 2)?

  let policy_text = fp"{root}/tools/policy/policy.generated.json".read_text()?
  let fixture_dir = fp"{r.root}/policy"
  mkdir_p(fixture_dir)?
  fp"{fixture_dir}/changed.json".write(policy_text.replace("\"haiku\"", with: "\"fixture-haiku\""))?
  let out = fp"{r.root}/policy_lane"
  let changed = run_claude(launcher, r, ["--tier", "scout", "--out", out.display()], {AGENT_RUN_POLICY: fp"{fixture_dir}/changed.json".display()})?
  assert_eq_int("a policy-pinned claude run exits 0", changed.code, 0)?
  let _ = wait_json(launcher, r, out, {})?
  assert_true("the scout model is read from the policy file", "[--model][fixture-haiku]" in r.claude_log.read_text()?)?
  fp"{fixture_dir}/disabled.json".write(policy_text.replace("\"claude\": true,", with: "\"claude\": false,"))?
  let disabled = run_claude(launcher, r, ["--tier", "scout"], {AGENT_RUN_POLICY: fp"{fixture_dir}/disabled.json".display()})?
  assert_eq_int("a disabled claude harness is refused", disabled.code, 2)?
  Ok()
}

# The real tmux binary on this machine, if any.
proc real_tmux_binary() -> Result[Str?, Error] {
  match process.which("tmux") {
    Ok(location) => Ok(location.display())
    Err(_) => Ok(null)
  }
}

# Two waiters auto-continuing the same waiting lane must not both start the next turn.
# Two waiters over the lock file of an owner that crashed must still continue once.
proc test_claude_concurrent_waiters_after_crashed_owner(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_concurrent_dead_lock")?
  let out = fp"{r.root}/lane"
  let gate = fp"{r.root}/gate-2"
  defer { let _ = gate.write("") }
  let modes = fp"{r.root}/modes"
  modes.write(f"waiting\nsuccess@{gate.display()}\n")?
  let env_m: Map[Str] = {FAKE_CLAUDE_MODES: modes.display()}
  let _ = run_claude(launcher, r, ["--tier", "worker", "--out", out.display()], env_m)?
  let first = wait_json(launcher, r, out, env_m)?
  assert_eq_str("turn 1 is waiting", exec_status(first)?, "ended-with-background-work")?
  fp"{out}/.run.lock".write("")?
  r.claude_log.write("")?
  r.tmux_log.write("")?
  let w1 = fp"{r.root}/w1.json"
  let w2 = fp"{r.root}/w2.json"
  let c1 = fp"{r.root}/c1"
  let c2 = fp"{r.root}/c2"
  let e1 = fp"{r.root}/e1"
  let e2 = fp"{r.root}/e2"
  let one = shell_quote(launcher.display()) + " wait " + shell_quote(out.display()) + " --timeout 60 --auto-continue 2 --json"
  let command = one + " > " + shell_quote(w1.display()) + " 2> " + shell_quote(e1.display()) + " & p1=$!; " +
    one + " > " + shell_quote(w2.display()) + " 2> " + shell_quote(e2.display()) + " & p2=$!; sleep 3; : > " + shell_quote(gate.display()) +
    "; wait $p1; echo $? > " + shell_quote(c1.display()) +
    "; wait $p2; echo $? > " + shell_quote(c2.display())
  let racers = invoke(p"/bin/sh", ["-c", command], rig_env(r, env_m))?
  assert_eq_int("the waiter shell exits", racers.code, 0)?
  let logs = f"claudelog={r.claude_log.read_text() ?? "?"} tmuxlog={r.tmux_log.read_text() ?? "?"}"
  assert_eq_str("first waiter exits 0", wait_detail(c1, e1, w1, logs)?, "0")?
  assert_eq_str("second waiter exits 0", wait_detail(c2, e2, w2, logs)?, "0")?
  let rec1 = read_json_map(w1)?
  let rec2 = read_json_map(w2)?
  assert_eq_int("one turn was continued", int_at(rec1, "turns")?, 2)?
  assert_eq_int("the other waiter saw the same lane", int_at(rec2, "turns")?, 2)?
  assert_eq_int("one continue is counted", int_at(map_at(rec1, "turn_guard")?, "continues")?, 1)?
  let calls = r.claude_log.read_text()?.split("ARGS=").len() - 1
  assert_eq_int("claude ran once for the continued turn", calls, 1)?
  let starts = r.tmux_log.read_text()?.split("NEW_SESSION=agent-run-lane-t2").len() - 1
  assert_eq_int("one tmux session was started for the continued turn", starts, 1)?
  assert_true("the lock is released", !lock_held(fp"{out}/.run.lock")?)
}

proc test_claude_concurrent_auto_continue(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_concurrent")?
  let out = fp"{r.root}/lane"
  let gate = fp"{r.root}/gate-2"
  defer { let _ = gate.write("") }
  let modes = fp"{r.root}/modes"
  modes.write(f"waiting\nsuccess@{gate.display()}\n")?
  let env_m: Map[Str] = {FAKE_CLAUDE_MODES: modes.display()}
  let _ = run_claude(launcher, r, ["--tier", "worker", "--out", out.display()], env_m)?
  let first = wait_json(launcher, r, out, env_m)?
  assert_eq_str("turn 1 is waiting", exec_status(first)?, "ended-with-background-work")?
  r.claude_log.write("")?
  r.tmux_log.write("")?
  let w1 = fp"{r.root}/w1.json"
  let w2 = fp"{r.root}/w2.json"
  let c1 = fp"{r.root}/c1"
  let c2 = fp"{r.root}/c2"
  let e1 = fp"{r.root}/e1"
  let e2 = fp"{r.root}/e2"
  let one = shell_quote(launcher.display()) + " wait " + shell_quote(out.display()) + " --timeout 60 --auto-continue 2 --json"
  let command = one + " > " + shell_quote(w1.display()) + " 2> " + shell_quote(e1.display()) + " & p1=$!; " +
    one + " > " + shell_quote(w2.display()) + " 2> " + shell_quote(e2.display()) + " & p2=$!; sleep 3; : > " + shell_quote(gate.display()) +
    "; wait $p1; echo $? > " + shell_quote(c1.display()) +
    "; wait $p2; echo $? > " + shell_quote(c2.display())
  let racers = invoke(p"/bin/sh", ["-c", command], rig_env(r, env_m))?
  assert_eq_int("the waiter shell exits", racers.code, 0)?
  let logs = f"claudelog={r.claude_log.read_text() ?? "?"} tmuxlog={r.tmux_log.read_text() ?? "?"}"
  assert_eq_str("first waiter exits 0", wait_detail(c1, e1, w1, logs)?, "0")?
  assert_eq_str("second waiter exits 0", wait_detail(c2, e2, w2, logs)?, "0")?
  let rec1 = read_json_map(w1)?
  let rec2 = read_json_map(w2)?
  assert_eq_int("one turn was continued", int_at(rec1, "turns")?, 2)?
  assert_eq_int("the other waiter saw the same lane", int_at(rec2, "turns")?, 2)?
  assert_eq_int("one continue is counted", int_at(map_at(rec1, "turn_guard")?, "continues")?, 1)?
  let calls = r.claude_log.read_text()?.split("ARGS=").len() - 1
  assert_eq_int("claude ran once for the continued turn", calls, 1)?
  let starts = r.tmux_log.read_text()?.split("NEW_SESSION=agent-run-lane-t2").len() - 1
  assert_eq_int("one tmux session was started for the continued turn", starts, 1)?
  Ok()
}

# A remote lane whose tmux session is gone must not look alive because a longer-named session exists.
proc test_remote_exact_session(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "remote_exact")?
  install_fake_agy(r.fake_bin)?
  let out = fp"{r.root}/pre"
  let remote_dir = fp"{r.work_dir.resolve()?.display()}/.work/tmp/agent-run/pre"
  let env_r = rig_env(r, {FAKE_AGY_LOG: fp"{r.root}/agy.log".display(), FAKE_AGY_MODE: "success", FAKE_AGY_CONV: "conv-remote-exact"})
  let calls = fp"{r.root}/stats.log"
  write_exec(fp"{r.fake_bin}/stats", f"#!/bin/sh\nprintf '%s\\n' \"$*\" >> {shell_quote(calls.display())}\n")?
  let launched = invoke(launcher, ["run", "agy", "--tier", "worker", "--host", "buildbox", "--timeout", "90", "--cwd", r.work_dir.display(), "--brief", r.brief.display(), "--out", out.display()], env_r)?
  assert_eq_int("remote agy lane starts", launched.code, 0)?
  let waited = invoke(launcher, ["wait", out.display(), "--timeout", "60", "--json"], env_r)?
  assert_eq_int("remote agy lane finishes", waited.code, 0)?
  let reports = calls.read_text()?
  assert_true("remote launch reports the requested deadline", "--timeout-seconds 90 --state running --output-bytes 0" in reports)?
  let size = fs.stat(fp"{remote_dir}/events.jsonl", follow_symlinks: false)?.size
  assert_true("remote completion reports the final size", f"--timeout-seconds 90 --state completed --output-bytes {size}" in reports)?
  let lane = fp"{r.root}/tmux-state/agent-run-pre".read_text()?.trim().parse_int()?
  for _ in range(50) {
    if process.kill(lane, "0") is Err(_) { break }
    time.sleep(100ms)?
  }
  fp"{remote_dir}/exit_code".remove()?
  fp"{r.root}/tmux-state/agent-run-pre2".write(f"{process.current_pid()?}\n")?
  let checked = invoke(launcher, ["status", out.display(), "--json"], env_r)?
  assert_eq_int("status exits 0", checked.code, 0)?
  let rec = json.decode(checked.stdout)?.require(Map[Any])?
  assert_eq_str("the dead session is not kept alive by a longer name", str_at(map_at(map_at(rec, "completion")?, "transport")?, "state")?, "unknown")?
  Ok()
}

# A short-path private tmux server directory under /tmp, so a test can use real tmux panes without touching any other server.
proc private_tmux_dir() -> Result[Path, Error] {
  let dir = fp"/tmp/artmx-{process.current_pid()?}"
  mkdir_p(dir)?
  Ok(dir)
}

# The private server's socket path. Refuses to continue unless that socket is inside the private directory.
proc private_tmux_socket(dir: Path) -> Result[Path, Error] {
  let raw = dir.display()
  let base = dir.resolve()?.display()
  let sock = fp"{base}/sock"
  if !raw.starts_with("/tmp/artmx-") or !sock.display().starts_with(f"{base}/") {
    return Err(TestError.Failed(f"refusing real tmux: socket {sock.display()} is not inside private dir {raw}"))
  }
  Ok(sock)
}

# A tmux wrapper in the test's fake bin: every invocation agent-run makes targets the private socket with -S and drops any inherited TMUX, so it can never reach the default server.
proc install_private_tmux(fake_bin: Path, real_tmux: Str, sock: Path) -> Result[Unit, Error] {
  let script = "#!/bin/sh\nset -eu\nexec env -u TMUX " + shell_quote(real_tmux) + " -S " + shell_quote(sock.display()) + " \"$@\"\n"
  write_exec(fp"{fake_bin}/tmux", script)
}

proc real_tmux_env(dir: Path, extra: Map[Str]) -> Map[Str] {
  var merged: Map[Str] = {TMUX_TMPDIR: dir.display()}
  for key in extra.keys() {
    if let Ok(val) = extra.get(key) { merged = merged.set(key, val) }
  }
  merged
}

proc stop_real_tmux(real_tmux: Str, dir: Path, sock: Path) -> Result[Unit, Error] {
  let raw = dir.display()
  let base = dir.resolve()?.display()
  if !raw.starts_with("/tmp/artmx-") or !sock.display().starts_with(f"{base}/") {
    return fail(f"refusing to stop real tmux: socket {sock.display()} is not inside private dir {raw}")
  }
  let command = "env -u TMUX " + shell_quote(real_tmux) + " -S " + shell_quote(sock.display()) +
    " kill-server >/dev/null 2>&1 || true; rm -rf " + shell_quote(base)
  let _ = invoke(p"/bin/sh", ["-c", command], {TMUX_TMPDIR: base})
  Ok()
}

proc pid_alive(pid: Int) -> Bool {
  match process.kill(pid, signal: "0") {
    Ok(_) => true
    Err(_) => false
  }
}

# Real tmux panes, because a fake session cannot show what closing a pane does to the lane's process group: a turn that ended with background work, then resumed, must leave that work running and the lane's state its own.
proc test_claude_real_tmux_resume(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let found_tmux = real_tmux_binary()?
  if found_tmux == null {
    print "skip: tmux is not installed"
    return Ok()
  }
  let real_tmux = found_tmux ?? ""
  let r = rig(scratch, "claude_real_resume")?
  let real_flock = process.which("flock") is Ok(_)
  if real_flock { fp"{r.fake_bin}/flock".unlink()? }
  let tmx = private_tmux_dir()?
  let sock = private_tmux_socket(tmx)?
  install_private_tmux(r.fake_bin, real_tmux, sock)?
  defer { let _ = stop_real_tmux(real_tmux, tmx, sock) }
  let slot_dir = fp"{r.root}/slots"
  mkdir_p(slot_dir)?
  let pool = f"{slot_dir}/slot-{{N}}.lock:1-2"
  let bg_pid = fp"{r.root}/bg.pid"
  defer { let _ = stop_pid_file(bg_pid) }
  let gate2 = fp"{r.root}/gate-2"
  defer { let _ = gate2.write("") }
  let modes = fp"{r.root}/modes"
  modes.write(f"bg\nsuccess@{gate2.display()}\n")?
  let env_all = real_tmux_env(tmx, {FAKE_CLAUDE_MODES: modes.display(), FAKE_CLAUDE_BGPID: bg_pid.display()})
  let out = fp"{r.root}/lane"
  let started = run_claude(launcher, r, ["--tier", "worker", "--slot-pool", pool, "--out", out.display()], env_all)?
  assert_eq_int("real tmux lane starts", started.code, 0)?
  let first = wait_json(launcher, r, out, env_all)?
  assert_eq_str("turn 1 ended with background work", exec_status(first)?, "ended-with-background-work")?
  assert_eq_str("turn 1 holds slot 1", opt_str_at(map_at(first, "slot")?, "id")? ?? "", "1")?
  let bg = bg_pid.read_text()?.trim().parse_int()?
  assert_true("the background process runs after turn 1", pid_alive(bg))?

  let resumed = invoke(launcher, ["resume", out.display(), "--continue"], rig_env(r, env_all))?
  assert_eq_int("resume --continue starts turn 2", resumed.code, 0)?
  time.sleep(6s)?
  assert_true("the background process survives turn 2 starting (turn 1's pane is not closed under it)", pid_alive(bg))?
  let mid = invoke(launcher, ["status", out.display(), "--json"], rig_env(r, env_all))?
  let rec_mid = json.decode(mid.stdout)?.require(Map[Any])?
  assert_eq_str("turn 2 is running, not the finished turn 1", str_at(map_at(map_at(rec_mid, "completion")?, "transport")?, "state")?, "running")?
  assert_eq_str("running execution", exec_status(rec_mid)?, "running")?
  if real_flock {
    assert_eq_str("turn 2 takes slot 2: turn 1's background process inherited the real flock", opt_str_at(map_at(rec_mid, "slot")?, "id")? ?? "", "2")?
  } else {
    assert_eq_str("turn 2 takes the lane's slot again once turn 1 released it (fake flock)", opt_str_at(map_at(rec_mid, "slot")?, "id")? ?? "", "1")?
  }
  gate2.write("")?
  let done = wait_json(launcher, r, out, env_all)?
  assert_eq_int("two turns ran", int_at(done, "turns")?, 2)?
  assert_eq_int("turn 2 exited 0", int_at(map_at(map_at(done, "completion")?, "transport")?, "exit_code")?, 0)?
  Ok()
}

# Real tmux again: has-session matches names by prefix unless the name is exact, so a lane whose session is gone must not look alive because a longer-named lane's session is.
proc test_claude_real_tmux_exact_session(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let found_tmux = real_tmux_binary()?
  if found_tmux == null {
    print "skip: tmux is not installed"
    return Ok()
  }
  let real_tmux = found_tmux ?? ""
  let r = rig(scratch, "claude_real_exact")?
  let tmx = private_tmux_dir()?
  let sock = private_tmux_socket(tmx)?
  install_private_tmux(r.fake_bin, real_tmux, sock)?
  defer { let _ = stop_real_tmux(real_tmux, tmx, sock) }
  let gate_a = fp"{r.root}/gate-a"
  let gate_b = fp"{r.root}/gate-b"
  defer { let _ = gate_a.write("") }
  defer { let _ = gate_b.write("") }
  let modes = fp"{r.root}/modes"
  modes.write(f"success@{gate_a.display()}\nsuccess@{gate_b.display()}\n")?
  let env_all = real_tmux_env(tmx, {FAKE_CLAUDE_MODES: modes.display()})
  let short = fp"{r.root}/pre"
  let long = fp"{r.root}/pre2"
  let _ = run_claude(launcher, r, ["--tier", "scout", "--out", short.display()], env_all)?
  wait_for_text("the first lane's claude started", r.claude_log, ">>")?
  r.claude_log.write("")?
  let _ = run_claude(launcher, r, ["--tier", "scout", "--out", long.display()], env_all)?
  wait_for_text("the second lane's claude started", r.claude_log, ">>")?
  let pids_file = fp"{r.work_dir.resolve()?.display()}/.work/tmp/agent-run/pre/lane/script.pids"
  wait_for_text("the first lane's script started", pids_file, "\n")?
  for word in pids_file.read_text()?.split("\n") {
    if let Ok(script_pid) = word.trim().parse_int() { let _ = process.kill(script_pid, signal: "KILL") }
  }
  time.sleep(1s)?
  let lost = invoke(launcher, ["status", short.display(), "--json"], rig_env(r, env_all))?
  let rec_lost = json.decode(lost.stdout)?.require(Map[Any])?
  assert_eq_str("a lane whose session is gone is not running because pre2's session is", str_at(map_at(map_at(rec_lost, "completion")?, "transport")?, "state")?, "unknown")?
  let kept = invoke(launcher, ["status", long.display(), "--json"], rig_env(r, env_all))?
  let rec_kept = json.decode(kept.stdout)?.require(Map[Any])?
  assert_eq_str("the lane with the longer name is still running", str_at(map_at(map_at(rec_kept, "completion")?, "transport")?, "state")?, "running")?
  gate_a.write("")?
  gate_b.write("")?
  let done = wait_json(launcher, r, long, env_all)?
  assert_eq_str("the surviving lane finishes", exec_status(done)?, "succeeded")?
  Ok()
}

# A resume that finds the pool full ran no turn: the lane stays resumable and the continue is not counted.
proc test_claude_resume_admission(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_admission")?
  let slot_dir = fp"{r.root}/slots"
  mkdir_p(slot_dir)?
  let pool = f"{slot_dir}/slot-{{N}}.lock:1-1"
  let out = fp"{r.root}/lane"
  let _ = run_claude(launcher, r, ["--tier", "scout", "--slot-pool", pool, "--out", out.display()], {})?
  let first = wait_json(launcher, r, out, {})?
  assert_eq_str("the first turn succeeded", exec_status(first)?, "succeeded")?
  let gate = fp"{r.root}/gate-hold"
  let holder = fp"{r.root}/holder"
  let _ = run_claude(launcher, r, ["--tier", "scout", "--slot-pool", pool, "--out", holder.display()], {FAKE_CLAUDE_GATE: gate.display()})?
  let _ = invoke(launcher, ["resume", out.display(), "--continue"], rig_env(r, {}))?
  let after = invoke(launcher, ["status", out.display(), "--json"], rig_env(r, {}))?
  let rec = json.decode(after.stdout)?.require(Map[Any])?
  let execution = map_at(map_at(rec, "completion")?, "execution")?
  assert_eq_str("the refused resume reports the full pool", str_at(execution, "status")?, "failed")?
  assert_true("the detail names the pool", "no free slot in pool" in (opt_str_at(execution, "detail")? ?? ""))?
  assert_true("the lane stays resumable", bool_at(execution, "resumable")?)?
  assert_eq_int("a turn that never started is not a continue", int_at(map_at(rec, "turn_guard")?, "continues")?, 0)?
  gate.write("")?
  let _ = wait_json(launcher, r, holder, {})?
  let again = invoke(launcher, ["resume", out.display(), "--continue"], rig_env(r, {}))?
  assert_eq_int("the lane resumes once a slot is free", again.code, 0)?
  let done = wait_json(launcher, r, out, {})?
  assert_eq_str("the resumed lane succeeds", exec_status(done)?, "succeeded")?
  assert_eq_int("one continue ran", int_at(map_at(done, "turn_guard")?, "continues")?, 1)?
  Ok()
}

# Each turn reads only its own events: a turn that ends without a result must not inherit the previous turn's.
proc test_claude_turn_events_are_separate(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_turn_events")?
  let out = fp"{r.root}/lane"
  let _ = run_claude(launcher, r, ["--tier", "scout", "--out", out.display()], {})?
  let first = wait_json(launcher, r, out, {})?
  assert_eq_str("turn 1 succeeded", exec_status(first)?, "succeeded")?
  let env2: Map[Str] = {FAKE_CLAUDE_MODE: "noresult"}
  let resumed = invoke(launcher, ["resume", out.display(), "--continue"], rig_env(r, env2))?
  assert_eq_int("resume starts", resumed.code, 0)?
  let second = wait_json(launcher, r, out, env2)?
  assert_eq_str("turn 2 without a result is unknown, not turn 1's success", exec_status(second)?, "unknown")?
  let turn1 = fp"{r.work_dir.resolve()?.display()}/.work/tmp/agent-run/lane/lane/turn-1/events.jsonl".read_text()?
  let turn2 = fp"{r.work_dir.resolve()?.display()}/.work/tmp/agent-run/lane/lane/turn-2/events.jsonl".read_text()?
  assert_true("turn 1 kept its result", "\"type\":\"result\"" in turn1)?
  assert_true("turn 2 has its own events without one", !("\"type\":\"result\"" in turn2))?
  Ok()
}

# flock failing for a reason other than a busy slot must not be taken for claude's exit status or end the slot search.
proc test_claude_slot_lock_errors(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_lock_errors")?
  let slot_dir = fp"{r.root}/slots"
  mkdir_p(slot_dir)?
  let broken: Map[Str] = {FAKE_FLOCK_BROKEN: "slot-1.lock.lane"}
  let out = fp"{r.root}/skips"
  let _ = run_claude(launcher, r, ["--tier", "scout", "--slot-pool", f"{slot_dir}/slot-{{N}}.lock:1-2", "--out", out.display()], broken)?
  let done = wait_json(launcher, r, out, broken)?
  assert_eq_str("an unusable slot is skipped", exec_status(done)?, "succeeded")?
  assert_eq_str("the lane holds the next slot", opt_str_at(map_at(done, "slot")?, "id")? ?? "", "2")?
  let out_all = fp"{r.root}/none"
  let _ = run_claude(launcher, r, ["--tier", "scout", "--slot-pool", f"{slot_dir}/slot-{{N}}.lock:1-1", "--out", out_all.display()], broken)?
  let failed = wait_json(launcher, r, out_all, broken)?
  let execution = map_at(map_at(failed, "completion")?, "execution")?
  assert_eq_str("no usable slot fails the launch", str_at(execution, "status")?, "failed")?
  assert_true("the detail says the lock failed, not that claude did", "could not lock slot(s)" in (opt_str_at(execution, "detail")? ?? ""))?
  Ok()
}

# The record exists before tmux starts, so a launcher that fails or dies after starting still leaves a record naming the lane.
proc test_claude_record_before_start(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_record_first")?
  let out = fp"{r.root}/lane"
  let env_fail: Map[Str] = {FAKE_TMUX_FAIL: "1"}
  let res = run_claude(launcher, r, ["--tier", "scout", "--out", out.display()], env_fail)?
  assert_true("a lane that cannot start fails", res.code != 0)?
  assert_true("its record exists", fp"{out}/run.json".is_file()?)?
  let rec = read_json_map(fp"{out}/run.json")?
  assert_eq_str("the record says it failed", exec_status(rec)?, "failed")?
  assert_true("the record says why", "did not start" in (opt_str_at(map_at(map_at(rec, "completion")?, "execution")?, "detail")? ?? ""))?
  Ok()
}

# Whether another process holds the flock(2) lock on path.
proc lock_held(lock: Path) -> Result[Bool, Error] {
  let probe = invoke(p"/bin/sh", ["-c", "perl -MFcntl=:flock -e 'open(my $f, \">>\", $ARGV[0]) or exit 2; exit(flock($f, LOCK_EX | LOCK_NB) ? 0 : 1)' \"$1\"", "sh", lock.display()], {})?
  if probe.code == 2 { return Err(TestError.Failed(f"cannot open {lock.display()}")) }
  Ok(probe.code == 1)
}

# Concurrent launchers share one run.json: every ssh call of a status or resume must run under the run directory's lock.
proc test_claude_run_directory_lock(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_lock")?
  let out = fp"{r.root}/lane"
  let _ = run_claude(launcher, r, ["--tier", "scout", "--host", "fakehost", "--out", out.display()], {})?
  let _ = wait_json(launcher, r, out, {})?
  let guarded: Map[Str] = {FAKE_SSH_REQUIRE_LOCK: f"{out.display()}/.run.lock"}
  let status = invoke(launcher, ["status", out.display(), "--json"], rig_env(r, guarded))?
  assert_eq_int("status reads the lane under the lock", status.code, 0)?
  let resumed = invoke(launcher, ["resume", out.display(), "--continue"], rig_env(r, guarded))?
  assert_eq_int("resume runs under the lock", resumed.code, 0)?
  let waited = invoke(launcher, ["wait", out.display(), "--timeout", "60", "--json"], rig_env(r, guarded))?
  assert_eq_int("wait refreshes under the lock", waited.code, 0)?
  assert_true("the lock is released", !lock_held(fp"{out}/.run.lock")?)?
  let order = fp"{r.root}/order"
  let hold = "perl -MFcntl=:flock -e 'open(my $f, \">>\", $ARGV[0]) or die; flock($f, LOCK_EX) or die; open(my $o, \">>\", $ARGV[1]) or die; print $o \"held\\n\"; close $o; sleep 2; open($o, \">>\", $ARGV[1]) or die; print $o \"released\\n\"; close $o' \"$1\" \"$2\" & " +
    "while ! [ -s \"$2\" ]; do sleep 0.1; done; \"$3\" status \"$4\" --json > /dev/null; echo \"status $?\" >> \"$2\"; wait"
  let waited_out = invoke(p"/bin/sh", ["-c", hold, "sh", f"{out.display()}/.run.lock", order.display(), launcher.display(), out.display()], rig_env(r, {}))?
  assert_eq_int("the holder and the waiting status finish", waited_out.code, 0)?
  assert_eq_str("status waits for a live holder to release the lock", order.read_text()?, "held\nreleased\nstatus 0\n")?
  let hung = fp"{r.root}/hung-ssh"
  let crash = "FAKE_SSH_HANG=\"$1\" \"$2\" status \"$3\" --json > /dev/null 2>&1 & l=$!; " +
    "while ! [ -s \"$1\" ]; do sleep 0.1; done; kill -9 \"$l\"; wait \"$l\"; " +
    "\"$2\" status \"$3\" --json > /dev/null; echo \"status $?\"; " +
    "c=$(cat \"$1\"); if kill -0 \"$c\" 2> /dev/null; then echo 'ssh alive'; kill \"$c\"; else echo 'ssh gone'; fi"
  let crashed = invoke(p"/bin/sh", ["-c", crash, "sh", hung.display(), launcher.display(), out.display()], rig_env(r, {}))?
  assert_eq_str("a launcher killed while holding the lock leaves it free, though its ssh child lives on", crashed.stdout, "status 0\nssh alive\n")?
  Ok()
}

# Long run names that share a prefix keep distinct tmux sessions.
proc test_claude_long_run_names(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_long_names")?
  let stem = "a-run-name-that-is-much-longer-than-the-session-name-limit"
  let out_a = fp"{r.root}/{stem}-one"
  let out_b = fp"{r.root}/{stem}-two"
  let _ = run_claude(launcher, r, ["--tier", "scout", "--out", out_a.display()], {})?
  let _ = run_claude(launcher, r, ["--tier", "scout", "--out", out_b.display()], {})?
  let rec_a = read_json_map(fp"{out_a}/run.json")?
  let rec_b = read_json_map(fp"{out_b}/run.json")?
  let sess_a = str_at(map_at(rec_a, "remote")?, "tmux_session")?
  let sess_b = str_at(map_at(rec_b, "remote")?, "tmux_session")?
  assert_true("long names that share a prefix get distinct sessions", sess_a != sess_b)?
  assert_true("the session name stays bounded", sess_a.count_chars() <= 46 and sess_b.count_chars() <= 46)?
  assert_true("the prefix is kept for reading", sess_a.starts_with("agent-run-a-run-name-that-is"))?
  let _ = wait_json(launcher, r, out_a, {})?
  let _ = wait_json(launcher, r, out_b, {})?
  Ok()
}

# The agent has no tools but those of the caller's MCP servers, on every turn, and a lane that had others fails.
proc test_claude_only_mcp(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_only_mcp")?
  let config = fp"{r.root}/servers.json"
  config.write(r"""{"mcpServers":{"environment":{"command":"true"}}}""")?
  let own: Map[Str] = {FAKE_CLAUDE_TOOLS: "\"mcp__environment__run\""}
  let out = fp"{r.root}/lane"
  let started = run_claude(launcher, r, ["--tier", "scout", "--only-mcp", config.display(), "--out", out.display()], own)?
  assert_eq_int("a lane with only MCP tools starts", started.code, 0)?
  assert_eq_str("and succeeds", exec_status(wait_json(launcher, r, out, own)?)?, "succeeded")?
  config.remove()?
  let resumed = invoke(launcher, ["resume", out.display(), "--continue"], rig_env(r, own))?
  assert_eq_int("it resumes without the caller's file", resumed.code, 0)?
  assert_eq_str("and succeeds again", exec_status(wait_json(launcher, r, out, own)?)?, "succeeded")?
  let logged = r.claude_log.read_text()?.lines()
  let launches = [line for line in logged if line.starts_with("ARGS=")]
  assert_eq_int("two turns ran", launches.len(), 2)?
  for line in logged { if line.starts_with("PWD=") { assert_true(f"Claude Code starts where nothing tells of this machine: {line}", line in ["PWD=/var/empty", "PWD=/private/var/empty"] or "/tmp/agent-run." in line)? } }
  # The same turn on a system without /var/empty, twice.
  let script = fp"{out}/remote-exec-turn-1.sh".read_text()?.replace("/var/empty", with: f"{r.root}/absent")
  r.claude_log.write("")?
  for _ in [1, 2] {
    let _ = env (rig_env(r, own)) { run.text sh -c $script }?
  }
  let places = [line for line in r.claude_log.read_text()?.lines() if line.starts_with("PWD=")]
  assert_true(f"the lane keeps a directory of its own: {places.join(" ")}", places.len() == 2 and places[0] == places[1] and "/tmp/agent-run." in places[0])?
  # This fails if the directory is not empty.
  let own_place = Path(places[0].byte_slice("PWD=".byte_len()))
  own_place.remove_dir()?
  # What somebody else could put there afterwards: a link, or a directory of their own.
  own_place.symlink(to: r.root)?
  let uid = run.text id -u?
  let run_dir = [line.byte_slice("run=".byte_len()).replace("'", with: "") for line in script.lines() if line.starts_with("run=")][0]
  for entered in if uid.trim() == "0" { [own_place] } else { [own_place, p"/usr"] } {
    fp"{run_dir}/nowhere".write(f"{entered}\n")?
    let _ = env (rig_env(r, own)) { run.text sh -c $script }?
    let later = [line for line in r.claude_log.read_text()?.lines() if line.starts_with("PWD=")]
    assert_true(f"a turn does not start in {entered}: {later.join(" ")}", later == places)?
  }
  own_place.remove()?
  for line in launches {
    for part in ["[--restricted]", "[--tools][]", "[--strict-mcp-config]", f"[--mcp-config][{out}/mcp.json]", "[--permission-mode][dontAsk]", "[--allowedTools][mcp__environment]"] {
      assert_true(f"every turn has {part}: {line}", part in line)?
    }
    assert_true("no turn bypasses permissions", "bypassPermissions" not in line)?
  }
  config.write(r"""{"mcpServers":{"environment":{"command":"true"}}}""")?
  for tools in ["\"mcp__environment__run\",\"Bash\"", ""] {
    let wrong = fp"{r.root}/wrong-{tools.byte_len()}"
    let variables: Map[Str] = {FAKE_CLAUDE_TOOLS: tools}
    let _ = run_claude(launcher, r, ["--tier", "scout", "--only-mcp", config.display(), "--out", wrong.display()], variables)?
    assert_eq_str(f"a lane with the tools [{tools}] fails", exec_status(wait_json(launcher, r, wrong, variables)?)?, "failed")?
  }
  let remote = run_claude(launcher, r, ["--tier", "scout", "--only-mcp", config.display(), "--host", "fakehost"], {})?
  assert_eq_int("another host is refused", remote.code, 2)?
  let codex = invoke(launcher, ["run", "codex", "--tier", "worker", "--cwd", r.work_dir.display(), "--brief", r.brief.display(), "--only-mcp", config.display()], rig_env(r, {}))?
  assert_eq_int("codex is refused", codex.code, 2)?
  config.write("{}")?
  let none = run_claude(launcher, r, ["--tier", "scout", "--only-mcp", config.display()], {})?
  assert_eq_int("a file without servers is refused", none.code, 1)
}

# Flags that a command would silently ignore are refused instead.
proc test_claude_flag_hygiene(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = rig(scratch, "claude_flags")?
  let env0 = rig_env(r, {})
  let base = ["run", "claude", "--tier", "scout", "--brief", r.brief.display()]
  let dash = invoke(launcher, base + ["--cwd", r.work_dir.display(), "--host", "-oProxyCommand=true"], env0)?
  assert_eq_int("a host that looks like an ssh option is refused", dash.code, 2)?
  assert_true("the refusal names the host", "must not be empty or start with -" in dash.stderr)?
  let relative = invoke(launcher, base + ["--cwd", "relative/dir", "--host", "fakehost"], env0)?
  assert_eq_int("a relative --cwd with --host is refused", relative.code, 2)?
  assert_true("the refusal asks for an absolute path", "absolute path" in relative.stderr)?
  let local_relative = invoke(launcher, base + ["--cwd", "relative/dir"], env0)?
  assert_true("a relative --cwd on this machine is still allowed to fail on its own terms", local_relative.code != 2)?

  let out = fp"{r.root}/lane"
  let _ = run_claude(launcher, r, ["--tier", "scout", "--out", out.display()], {})?
  let _ = wait_json(launcher, r, out, {})?
  let timeout = invoke(launcher, ["resume", out.display(), "--continue", "--timeout", "5"], env0)?
  assert_eq_int("resume --timeout is refused for claude", timeout.code, 3)?
  assert_true("the refusal says so", "--timeout is not supported for claude" in timeout.stderr)?

  install_fake_codex(r.fake_bin)?
  let codex_out = fp"{r.root}/codex_lane"
  let codex_env = rig_env(r, {FAKE_CODEX_LOG: fp"{r.root}/codex.log".display(), FAKE_CODEX_MODE: "success"})
  let started = invoke(launcher, ["run", "codex", "--tier", "worker", "--cwd", r.work_dir.display(), "--brief", r.brief.display(), "--out", codex_out.display()], codex_env)?
  assert_eq_int("codex lane for the flag check", started.code, 0)?
  let auto = invoke(launcher, ["wait", codex_out.display(), "--auto-continue", "1"], codex_env)?
  assert_eq_int("wait --auto-continue is refused for codex", auto.code, 3)?
  assert_true("the refusal says so", "only supported for claude" in auto.stderr)?

  install_fake_agy(r.fake_bin)?
  let agy_out = fp"{r.root}/agy_lane"
  let agy_env = rig_env(r, {FAKE_AGY_LOG: fp"{r.root}/agy.log".display(), FAKE_AGY_MODE: "success", FAKE_AGY_CONV: "conv-flag"})
  let agy_started = invoke(launcher, ["run", "agy", "--tier", "worker", "--cwd", r.work_dir.display(), "--brief", r.brief.display(), "--out", agy_out.display()], agy_env)?
  assert_eq_int("agy lane for the flag check", agy_started.code, 0)?
  let agy_auto = invoke(launcher, ["wait", agy_out.display(), "--auto-continue", "1"], agy_env)?
  assert_eq_int("wait --auto-continue is refused for agy", agy_auto.code, 3)?
  assert_true("the agy refusal says so", "only supported for claude" in agy_auto.stderr)?
  Ok()
}


const ACCEPT_PASSING_CHECKS = """[{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"SUCCESS"},{"__typename":"CheckRun","name":"docs","status":"COMPLETED","conclusion":"SKIPPED"},{"__typename":"StatusContext","context":"ci/lint","state":"SUCCESS"},{"__typename":"CheckRun","name":"neutral","status":"COMPLETED","conclusion":"NEUTRAL"}]"""

type AcceptRig = {
  root: Path,
  fake_bin: Path,
  home_dir: Path,
  repo: Path,
  origin: Path,
  lane: Path,
  run_dir: Path,
  gh_dir: Path,
  gh_log: Path,
  branch: Str,
  base_sha: Str,
  head_sha: Str,
  usr_bin: Path,
}

proc list_at(table: Map[Any], key: Str) -> Result[List[Any], Error] {
  table.get(key)?.require(List[Any])
}

proc accept_env(fake_bin: Path, home_dir: Path, extra: Map[Str]) -> Map[Str] {
  var merged: Map[Str] = {
    PATH: f"{fake_bin.display()}:/usr/bin:/bin:/usr/sbin:/sbin",
    HOME: home_dir.display(),
    GH_HOST: "",
    GH_TOKEN: "",
    GITHUB_TOKEN: "",
    GH_ENTERPRISE_TOKEN: "",
    GITHUB_ENTERPRISE_TOKEN: "",
    GITHUB_API_URL: "http://127.0.0.1:1/api/v3",
    GIT_TERMINAL_PROMPT: "0",
    GIT_AUTHOR_NAME: "Test",
    GIT_AUTHOR_EMAIL: "test@example.com",
    GIT_COMMITTER_NAME: "Test",
    GIT_COMMITTER_EMAIL: "test@example.com",
  }
  for key in extra.keys() {
    if let Ok(val) = extra.get(key) { merged = merged.set(key, val) }
  }
  merged
}

proc accept_rig_env(r: AcceptRig, extra: Map[Str]) -> Map[Str] {
  var merged: Map[Str] = {
    FAKE_GH_DIR: r.gh_dir.display(),
    FAKE_GH_LOG: r.gh_log.display(),
    FAKE_GH_BARE: r.origin.display(),
    FAKE_GH_BRANCH: r.branch,
    FAKE_GH_HEAD: r.head_sha,
    FAKE_TMUX_DIR: fp"{r.root}/tmux-state".display(),
    FAKE_TMUX_LOG: fp"{r.root}/tmux.log".display(),
  }
  for key in extra.keys() {
    if let Ok(val) = extra.get(key) { merged = merged.set(key, val) }
  }
  accept_env(r.fake_bin, r.home_dir, merged)
}

proc install_fake_gh(fake_bin: Path) -> Result[Unit, Error] {
  let script = r"""#!/bin/sh
set -eu
log="${FAKE_GH_LOG:?}"
printf 'ARGS=' >> "$log"
for a in "$@"; do printf '[%s]' "$a" >> "$log"; done
printf '\n' >> "$log"
if [ "${1:-}" = "api" ] && [ "${2:-}" = "graphql" ]; then
  queue=${FAKE_GH_QUEUE:-}
  if [ -f "$FAKE_GH_DIR/enqueued" ]; then queue=queued; fi
  case "$queue" in
    unavailable) echo 'gh: HTTP 403 private-diagnostic' >&2; exit 1 ;;
    queued) membership='true,"mergeQueueEntry":{"id":"q7","state":"AWAITING_CHECKS","position":1,"headCommit":null}' ;;
    *) membership='false,"mergeQueueEntry":null' ;;
  esac
  printf '{"data":{"repository":{"pullRequest":{"number":7,"state":"OPEN","isDraft":false,"headRefOid":"%s","isInMergeQueue":%s}}}}\n' "$FAKE_GH_HEAD" "$membership"
  exit 0
fi
if [ "${1:-}" = "repo" ] && [ "${2:-}" = "view" ]; then
  default="${FAKE_GH_DEFAULT_BRANCH:-main}"
  printf '{"defaultBranchRef":{"name":"%s"},"nameWithOwner":"%s"}\n' "$default" "${FAKE_GH_REPO_SLUG:-owner/repo}"
  exit 0
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "view" ]; then
  if [ -f "${FAKE_GH_DIR:?}/merged" ]; then cat "$FAKE_GH_DIR/view-merged.json"; else cat "$FAKE_GH_DIR/view.json"; fi
  exit 0
fi
if [ "${1:-}" = "pr" ] && [ "${2:-}" = "merge" ]; then
  match=""
  prev=""
  for a in "$@"; do
    if [ "$prev" = "--match-head-commit" ]; then match="$a"; fi
    prev="$a"
  done
  branch="${FAKE_GH_BRANCH:?}"
  main="${FAKE_GH_MAIN:-main}"
  advance_ref() {
    ref="$1"
    parent=$(git --git-dir="$FAKE_GH_BARE" rev-parse "$ref")
    tree=$(git --git-dir="$FAKE_GH_BARE" rev-parse "$parent^{tree}")
    new=$(printf 'later push\n' | GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com git --git-dir="$FAKE_GH_BARE" commit-tree "$tree" -p "$parent")
    git --git-dir="$FAKE_GH_BARE" update-ref "$ref" "$new" "$parent"
  }
  if [ -n "${FAKE_GH_ADVANCE_ON_MERGE:-}" ] && [ ! -f "$FAKE_GH_DIR/advanced" ]; then
    advance_ref "refs/heads/$branch"
    : > "$FAKE_GH_DIR/advanced"
  fi
  if [ -n "$match" ]; then
    current=$(git --git-dir="$FAKE_GH_BARE" rev-parse "refs/heads/$branch")
    if [ "$match" != "$current" ]; then
      echo "Head branch was modified. Review and try the merge again." >&2
      exit 1
    fi
  fi
  case "${FAKE_GH_MERGE_RESULT:-ok}" in
    lost-reply)
      : > "$FAKE_GH_DIR/enqueued"
      exit 1
      ;;
    fail-open)
      echo "auto-merge enabled; waiting for merge queue" >&2
      exit 1
      ;;
  esac
  if [ -n "${FAKE_GH_BARE:-}" ]; then
    old=$(git --git-dir="$FAKE_GH_BARE" rev-parse "refs/heads/$main")
    head=$(git --git-dir="$FAKE_GH_BARE" rev-parse "refs/heads/$branch")
    tree=$(git --git-dir="$FAKE_GH_BARE" rev-parse "$head^{tree}")
    sha=$(printf 'merge pr\n' | GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com git --git-dir="$FAKE_GH_BARE" commit-tree "$tree" -p "$old" -p "$head")
    git --git-dir="$FAKE_GH_BARE" update-ref "refs/heads/$main" "$sha" "$old"
    printf '%s\n' "$sha" > "$FAKE_GH_DIR/merge-sha"
    sed "s/@MERGE_SHA@/$sha/g" "$FAKE_GH_DIR/view-merged.json" > "$FAKE_GH_DIR/view-merged.tmp"
    mv "$FAKE_GH_DIR/view-merged.tmp" "$FAKE_GH_DIR/view-merged.json"
    if [ -n "${FAKE_GH_DELETE_ON_MERGE:-}" ]; then
      git --git-dir="$FAKE_GH_BARE" update-ref -d "refs/heads/$branch" "$head"
    fi
    if [ -n "${FAKE_GH_ADVANCE_AFTER_MERGE:-}" ]; then
      advance_ref "refs/heads/$branch"
      git --git-dir="$FAKE_GH_BARE" rev-parse "refs/heads/$branch" > "$FAKE_GH_DIR/later-sha"
    fi
  fi
  : > "$FAKE_GH_DIR/merged"
  if [ "${FAKE_GH_MERGE_RESULT:-ok}" = "fail-after-merge" ]; then
    echo "merge command timed out after merging" >&2
    exit 1
  fi
  exit 0
fi
echo "fake gh: unsupported arguments: $*" >&2
exit 1
"""
  write_exec(fp"{fake_bin}/gh", script)
}

proc install_fake_ssh_local(fake_bin: Path) -> Result[Unit, Error] {
  let script = r"""#!/bin/sh
set -eu
while [ "$#" -gt 0 ]; do
  case "$1" in
    -o) shift 2 ;;
    --) shift; break ;;
    *) break ;;
  esac
done
host="$1"
shift
printf 'SSH_HOST=%s\n' "$host" >> "${FAKE_SSH_LOG:?}"
exec sh -c "$*"
"""
  write_exec(fp"{fake_bin}/ssh", script)
}

proc install_fake_fleet(fake_bin: Path) -> Result[Unit, Error] {
  let script = r"""#!/bin/sh
set -eu
printf 'FLEET_ARGS=' >> "${FAKE_FLEET_LOG:?}"
for a in "$@"; do printf '[%s]' "$a" >> "$FAKE_FLEET_LOG"; done
printf '\n' >> "$FAKE_FLEET_LOG"
exit 0
"""
  write_exec(fp"{fake_bin}/fleet", script)
}

proc install_failing_retire(fake_bin: Path) -> Result[Unit, Error] {
  let script = r"""#!/bin/sh
printf '%s\n' "kept /lane: 1 path(s) cannot be deleted by uid 1000, so nothing was removed: /lane/out (owned by uid 0). Make them removable, then rerun: chmod -R u+rwX /lane for read-only paths; for paths owned by another uid (such as root-owned container output) docker run --rm -v /lane:/fix alpine chown -R 1000:1000 /fix" >&2
exit 1
"""
  write_exec(fp"{fake_bin}/worktree-retire", script)
}

proc git_checked(variables: Map[Str], git_args: List[Str]) -> Result[Str, Error] {
  var words: List[Str] = []
  for arg in git_args { words = words.push(shell_quote(arg)) }
  let res = invoke(p"/bin/sh", ["-c", "set -eu; git " + words.join(separator: " ")], variables)?
  if res.code != 0 { return Err(TestError.Failed(f"git failed: {res.stderr}")) }
  Ok(res.stdout.trim())
}

proc accept_fixture(scratch: Path, name: Str, usr_root: Path) -> Result[AcceptRig, Error] {
  let root = fp"{scratch}/{name}"
  let fake_bin = fp"{root}/bin"
  let home_dir = fp"{root}/home"
  let origin = fp"{root}/origin.git"
  let seed = fp"{root}/seed"
  let repo = fp"{root}/repo"
  let lane = fp"{repo}/.work/wt/lane"
  let run_dir = fp"{root}/run"
  let gh_dir = fp"{root}/gh"
  let gh_log = fp"{root}/gh.log"
  let usr_bin = fp"{usr_root}/dotfiles/base/.local/bin"
  mkdir_p(fake_bin)?
  mkdir_p(home_dir)?
  mkdir_p(seed)?
  mkdir_p(run_dir)?
  mkdir_p(gh_dir)?
  install_fake_gh(fake_bin)?
  install_fake_tmux_sessions(fake_bin)?
  let retire_target = fp"{usr_bin}/worktree-retire"
  write_exec(fp"{fake_bin}/worktree-retire", "#!/bin/sh\nexec " + shell_quote(retire_target.display()) + " \"$@\"\n")?
  let env_git = accept_env(fake_bin, home_dir, {})
  let _ = git_checked(env_git, ["init", "-q", "--bare", origin.display()])?
  let _ = git_checked(env_git, ["--git-dir=" + origin.display(), "symbolic-ref", "HEAD", "refs/heads/main"])?
  let _ = git_checked(env_git, ["-C", seed.display(), "init", "-q"])?
  fp"{seed}/.gitignore".write(".work/\n*.ignored\n")?
  fp"{seed}/base.txt".write("base\n")?
  let _ = git_checked(env_git, ["-C", seed.display(), "add", "-A"])?
  let _ = git_checked(env_git, ["-C", seed.display(), "commit", "-q", "-m", "init"])?
  let _ = git_checked(env_git, ["-C", seed.display(), "branch", "-M", "main"])?
  let _ = git_checked(env_git, ["-C", seed.display(), "remote", "add", "origin", origin.display()])?
  let _ = git_checked(env_git, ["-C", seed.display(), "push", "-q", "origin", "main"])?
  let _ = git_checked(env_git, ["clone", "-q", origin.display(), repo.display()])?
  let _ = git_checked(env_git, ["-C", repo.display(), "config", "user.name", "Test"])?
  let _ = git_checked(env_git, ["-C", repo.display(), "config", "user.email", "test@example.com"])?
  let _ = git_checked(env_git, ["-C", repo.display(), "remote", "set-url", "origin", "https://github.com/owner/repo.git"])?
  let _ = git_checked(env_git, ["-C", repo.display(), "config", "url." + origin.display() + ".insteadOf", "https://github.com/owner/repo.git"])?
  let _ = git_checked(env_git, ["-C", repo.display(), "remote", "set-url", "--push", "origin", origin.display()])?
  let _ = git_checked(env_git, ["-C", repo.display(), "worktree", "add", "-q", "-b", "feat/lane", lane.display(), "origin/main"])?
  fp"{lane}/feature.txt".write("feature\n")?
  let _ = git_checked(env_git, ["-C", lane.display(), "add", "feature.txt"])?
  let _ = git_checked(env_git, ["-C", lane.display(), "commit", "-q", "-m", "feature"])?
  let _ = git_checked(env_git, ["-C", lane.display(), "push", "-q", "-u", "origin", "feat/lane"])?
  let base_sha = git_checked(env_git, ["-C", lane.display(), "rev-parse", "HEAD~1"])?
  let head_sha = git_checked(env_git, ["-C", lane.display(), "rev-parse", "HEAD"])?
  Ok(AcceptRig(
    root: root, fake_bin: fake_bin, home_dir: home_dir, repo: repo, origin: origin, lane: lane,
    run_dir: run_dir, gh_dir: gh_dir, gh_log: gh_log, branch: "feat/lane", base_sha: base_sha,
    head_sha: head_sha, usr_bin: usr_bin,
  ))
}

proc write_gh_files_full(
  r: AcceptRig, head_sha: Str, base_sha: Str, state: Str, draft: Bool, mergeable: Str,
  checks_json: Str, head_ref: Str, is_cross: Bool, head_repo: Str, base_ref: Str,
) -> Result[Unit, Error] {
  let url = "https://github.com/owner/repo/pull/7"
  let draft_text = if draft { "true" } else { "false" }
  let cross_text = if is_cross { "true" } else { "false" }
  let repo_fields = "\"baseRefName\":" + json.encode(base_ref)? +
    ",\"isCrossRepository\":" + cross_text +
    ",\"headRepository\":{\"nameWithOwner\":" + json.encode(head_repo)? + "}"
  let open_body = "{\"state\":" + json.encode(state)? + ",\"isDraft\":" + draft_text +
    ",\"mergeable\":" + json.encode(mergeable)? + ",\"headRefName\":" + json.encode(head_ref)? +
    ",\"headRefOid\":" + json.encode(head_sha)? + ",\"baseRefOid\":" + json.encode(base_sha)? +
    ",\"url\":" + json.encode(url)? + "," + repo_fields +
    ",\"statusCheckRollup\":" + checks_json + ",\"mergeCommit\":null}\n"
  let merged_body = "{\"state\":\"MERGED\",\"isDraft\":false,\"mergeable\":\"MERGEABLE\",\"headRefName\":" +
    json.encode(head_ref)? + ",\"headRefOid\":" + json.encode(head_sha)? +
    ",\"baseRefOid\":" + json.encode(base_sha)? + ",\"url\":" + json.encode(url)? + "," +
    repo_fields + ",\"statusCheckRollup\":" + checks_json +
    ",\"mergeCommit\":{\"oid\":\"@MERGE_SHA@\"}}\n"
  fp"{r.gh_dir}/view.json".write(open_body)?
  fp"{r.gh_dir}/view-merged.json".write(merged_body)?
  Ok()
}

proc write_gh_files(
  r: AcceptRig, head_sha: Str, state: Str, draft: Bool, mergeable: Str, checks_json: Str,
) -> Result[Unit, Error] {
  write_gh_files_full(r, head_sha, r.base_sha, state, draft, mergeable, checks_json, r.branch, false, "owner/repo", "main")
}

proc write_default_view(r: AcceptRig) -> Result[Unit, Error] {
  write_gh_files(r, r.head_sha, "OPEN", false, "MERGEABLE", ACCEPT_PASSING_CHECKS)
}

proc patch_file(location: Path, old: Str, new: Str) -> Result[Unit, Error] {
  location.write(location.read_text()?.replace(old, with: new))?
  Ok()
}

proc write_accept_record(
  run_dir: Path, cwd: Str, harness: Str, host: Str?, remote_dir: Str?, tmux_session: Str?,
  execution: Str, exit_code: Int?,
) -> Result[Unit, Error] {
  mkdir_p(run_dir)?
  let host_json = if let value = host { json.encode(value)? } else { "null" }
  let remote_json = if let value = remote_dir {
    "{\"run_dir\":" + json.encode(value)? + ",\"tmux_session\":" + json.encode(tmux_session ?? "")? + "}"
  } else { "null" }
  let exit_json = if let code = exit_code { f"{code}" } else { "null" }
  let body = "{" +
    "\"schema_version\":1," +
    "\"harness\":" + json.encode(harness)? + "," +
    "\"tier\":\"worker\"," +
    "\"requested\":{\"model\":\"gpt-6.2-sol\",\"effort\":\"medium\"}," +
    "\"profile\":null," +
    "\"cwd\":" + json.encode(cwd)? + "," +
    "\"host\":" + host_json + "," +
    "\"remote\":" + remote_json + "," +
    "\"ids\":{\"thread_id\":null,\"conversation_id\":null,\"session_id\":null}," +
    "\"model_evidence\":{\"level\":\"requested\",\"requested\":\"gpt-6.2-sol\",\"resolved\":null,\"resolved_effort\":null,\"source\":null,\"effort_status\":\"unverified\"}," +
    "\"completion\":{\"transport\":{\"state\":\"exited\",\"exit_code\":" + exit_json + ",\"terminal_event\":\"turn.completed\"}," +
      "\"execution\":{\"status\":" + json.encode(execution)? + ",\"detail\":null,\"resumable\":true,\"note\":null},\"accepted\":null}," +
    "\"artifacts\":{\"brief\":\"\",\"events\":\"\",\"stderr\":\"\",\"last_message\":\"\"}," +
    "\"turns\":1," +
    "\"slot\":null," +
    "\"turn_guard\":null" +
    "}\n"
  fp"{run_dir}/run.json".write(body)?
  Ok()
}

proc add_claim_to_record(run_dir: Path, target: Str, name: Str) -> Result[Unit, Error] {
  let location = fp"{run_dir}/run.json"
  let decoded = json.decode(location.read_text()?)?.require(Map[Any])?
  let claim: Map[Any] = {target: target, name: name}
  let updated = decoded.set("claim", claim)
  let raw = json.encode(updated)?
  location.write(raw + "\n")?
  Ok()
}

proc write_succeeded_local_run(r: AcceptRig) -> Result[Unit, Error] {
  write_accept_record(r.run_dir, r.lane.display(), "codex", null, null, null, "succeeded", 0)
}

proc run_accept(launcher: Path, r: AcceptRig, extra_args: List[Str], variables: Map[Str]) -> Result[CliResult, Error] {
  invoke(launcher, ["accept", r.run_dir.display(), "--pr", "owner/repo#7"] + extra_args, accept_rig_env(r, variables))
}


type ApiRig = {child: ProcessHandle, dir: Path, url: Str}

proc enc(value: Any) -> Str {
  match json.encode(value) {
    Ok(text) => text
    Err(_) => ""
  }
}

proc api_pull(head: Str, extra: Map[Any]) -> Map[Any] {
  var base: Map[Any] = {id: "PR_7", number: 7, state: "OPEN", isDraft: false, headRefOid: head, mergeable: "MERGEABLE", mergeStateStatus: "CLEAN", url: "https://github.com/owner/repo/pull/7", autoMergeRequest: null}
  for {key, value} in extra { base = base.set(key, value) }
  base
}

proc api_repo(extra: Map[Any]) -> Map[Any] {
  var base: Map[Any] = {autoMergeAllowed: true, squashMergeAllowed: true, mergeCommitAllowed: true, rebaseMergeAllowed: true}
  for {key, value} in extra { base = base.set(key, value) }
  base
}

proc start_api(dir: Path, usr_root: Path) -> Result[ApiRig, Error] {
  dir.mkdir(parents: true)?
  let script = fp"{usr_root}/tools/agent-run/tests/fake_github_api.xsh"
  let exe = applet.current_exe()?
  let out = dir / "server.out"
  let err = dir / "server.err"
  let child = spawn process.command_argv(exe.display(), [exe.display(), script.display(), dir.display()], stdin: p"/dev/null", stdout: out, stderr: err)?
  let deadline = time.now()? + 15000
  while !((dir / "port").exists()?) {
    if let _ = process.wait_timeout([child], 1ms)? {
      let _ = child.cancel(kill_after: 100ms)
      return Err(TestError.Failed(f"fake API exited early: {err.read_text() ?? "?"}"))
    }
    if time.now()? > deadline {
      let _ = child.cancel(kill_after: 100ms)
      return Err(TestError.Failed("fake API never wrote its port"))
    }
    time.sleep(10ms)?
  }
  let port = (dir / "port").read_text()?.trim()
  Ok(ApiRig(child: child, dir: dir, url: f"http://127.0.0.1:{port}/api/v3"))
}

proc write_api_query(dir: Path, n: Int, head: Str, pull_extra: Map[Any], repo_extra: Map[Any]) -> Result[Unit, Error] {
  let repository = api_repo(repo_extra).set("pullRequest", api_pull(head, pull_extra))
  let name = if n == 0 { "query.json" } else { f"query-{n}.json" }
  (dir / name).write(enc({data: {repository: repository}}) + "\n")?
  Ok()
}

proc write_api_mutation(dir: Path) -> Result[Unit, Error] {
  let body = {data: {enablePullRequestAutoMerge: {pullRequest: {url: "https://github.com/owner/repo/pull/7", autoMergeRequest: {enabledAt: "2027-01-02T00:00:00Z"}}}}}
  (dir / "mutation.json").write(enc(body) + "\n")?
  Ok()
}

proc test_accept_run_state_refusals(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = accept_fixture(scratch, "accept_state", launcher.parent().parent().parent().parent().parent())?
  write_default_view(r)?
  write_succeeded_local_run(r)?
  fp"{r.run_dir}/launcher.pid".write(f"{process.current_pid()?}\n")?
  let live = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a live launcher", live.code, 3)?
  assert_true("live launcher is named", "check 1" in live.stderr and "still running" in live.stderr)?
  fp"{r.run_dir}/launcher.pid".remove()?

  write_accept_record(r.run_dir, r.lane.display(), "codex", null, null, null, "ended-with-background-work", 0)?
  let bg = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses ended-with-background-work", bg.code, 3)?
  assert_true("background work is named", "ended with background work" in bg.stderr)?

  write_accept_record(r.run_dir, r.lane.display(), "codex", null, null, null, "failed", 1)?
  let failed = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a failed run", failed.code, 3)?
  assert_true("nonzero exit is named", "exit code is 1" in failed.stderr)?

  let remote_dir = f"{r.lane.display()}/.work/tmp/agent-run/run/lane"
  mkdir_p(fp"{remote_dir}/turn-1")?
  mkdir_p(fp"{r.root}/tmux-state")?
  fp"{remote_dir}/turn-1/exit_code".write("0\n")?
  fp"{r.root}/tmux-state/agent-run-run".write(f"{process.current_pid()?}\n")?
  write_accept_record(r.run_dir, r.lane.display(), "claude", "localhost", remote_dir, "agent-run-run", "succeeded", 0)?
  let alive = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a live tmux session", alive.code, 3)?
  assert_true("live tmux session is named", "still alive" in alive.stderr)?
  assert_true("no merge ran on refusal", !("[pr][merge]" in (if r.gh_log.exists() { r.gh_log.read_text()? } else { "" })))?
  Ok()
}

proc test_accept_worktree_refusals(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = accept_fixture(scratch, "accept_worktree", launcher.parent().parent().parent().parent().parent())?
  write_default_view(r)?
  write_succeeded_local_run(r)?
  let git_env = accept_rig_env(r, {})

  fp"{r.lane}/untracked.txt".write("x\n")?
  let untracked = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses an untracked path", untracked.code, 3)?
  assert_true("untracked path is named", "check 2" in untracked.stderr and "untracked.txt" in untracked.stderr)?
  fp"{r.lane}/untracked.txt".remove()?

  fp"{r.lane}/feature.txt".write("changed\n")?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "add", "feature.txt"])?
  let staged = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a staged path", staged.code, 3)?
  assert_true("staged path is named", "feature.txt" in staged.stderr)?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "reset", "-q", "HEAD", "--", "feature.txt"])?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "checkout", "--", "feature.txt"])?

  fp"{r.lane}/feature.txt".write("modified\n")?
  let modified = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a modified path", modified.code, 3)?
  assert_true("modified path is named", "feature.txt" in modified.stderr)?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "checkout", "--", "feature.txt"])?

  fp"{r.lane}/scratch.ignored".write("ignored\n")?
  let ignored = run_accept(launcher, r, ["--dry-run", "--json"], {})?
  assert_eq_int("ignored files do not block", ignored.code, 0)?
  let report = json.decode(ignored.stdout)?.require(Map[Any])?
  let files = list_at(report, "ignored_files")?
  assert_true("ignored files are reported", "scratch.ignored" in [item.require(Str) ?? "" for item in files])?
  Ok()
}

proc test_accept_branch_and_diff_refusals(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = accept_fixture(scratch, "accept_sync", launcher.parent().parent().parent().parent().parent())?
  write_default_view(r)?
  write_succeeded_local_run(r)?
  let git_env = accept_rig_env(r, {})

  let other_sha = "1111111111111111111111111111111111111111"
  write_gh_files(r, other_sha, "OPEN", false, "MERGEABLE", ACCEPT_PASSING_CHECKS)?
  let head_mismatch = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a lane HEAD that differs from the PR head", head_mismatch.code, 3)?
  assert_true("head mismatch is named", "check 3" in head_mismatch.stderr and other_sha in head_mismatch.stderr)?
  write_default_view(r)?

  let _ = git_checked(git_env, ["--git-dir=" + r.origin.display(), "update-ref", "refs/heads/feat/lane", r.base_sha])?
  let origin_mismatch = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses an origin ref that differs from HEAD", origin_mismatch.code, 3)?
  assert_true("origin mismatch is named", "origin refs/heads/feat/lane" in origin_mismatch.stderr)?
  let _ = git_checked(git_env, ["--git-dir=" + r.origin.display(), "update-ref", "refs/heads/feat/lane", r.head_sha])?

  fp"{r.lane}/feature.txt".write("feature\nbad   \n")?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "add", "feature.txt"])?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "commit", "-q", "-m", "whitespace"])?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "push", "-q", "origin", "feat/lane"])?
  let new_head = git_checked(git_env, ["-C", r.lane.display(), "rev-parse", "HEAD"])?
  write_gh_files(r, new_head, "OPEN", false, "MERGEABLE", ACCEPT_PASSING_CHECKS)?
  let whitespace = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a diff --check error", whitespace.code, 3)?
  assert_true("diff --check failure is named", "check 4" in whitespace.stderr and "trailing whitespace" in whitespace.stderr)?
  Ok()
}

proc test_accept_pr_and_check_refusals(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = accept_fixture(scratch, "accept_pr", launcher.parent().parent().parent().parent().parent())?
  write_succeeded_local_run(r)?

  write_gh_files(r, r.head_sha, "CLOSED", false, "MERGEABLE", ACCEPT_PASSING_CHECKS)?
  let closed = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a closed PR", closed.code, 3)?
  assert_true("closed state is named", "PR is CLOSED" in closed.stderr)?

  write_gh_files(r, r.head_sha, "OPEN", true, "MERGEABLE", ACCEPT_PASSING_CHECKS)?
  let draft = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a draft PR", draft.code, 3)?
  assert_true("draft state is named", "draft" in draft.stderr)?

  write_gh_files(r, r.head_sha, "OPEN", false, "CONFLICTING", ACCEPT_PASSING_CHECKS)?
  let conflicting = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a conflicting PR", conflicting.code, 3)?
  assert_true("mergeable state is named", "CONFLICTING" in conflicting.stderr)?

  let failed_checks = """[{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"FAILURE"}]"""
  write_gh_files(r, r.head_sha, "OPEN", false, "MERGEABLE", failed_checks)?
  let failed = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a failed check", failed.code, 3)?
  assert_true("failed check is named", "checks failed: build" in failed.stderr)?

  let usr_root = launcher.parent().parent().parent().parent().parent()
  let api_dir = fp"{r.root}/api"
  let api = start_api(api_dir, usr_root)?
  defer { let _ = api.child.cancel(kill_after: 100ms) }
  write_api_query(api_dir, 0, r.head_sha, {}, {autoMergeAllowed: false})?
  let api_env: Map[Str] = {GITHUB_API_URL: api.url, GITHUB_ENTERPRISE_TOKEN: "test"}

  let pending_checks = """[{"__typename":"CheckRun","name":"build","status":"IN_PROGRESS","conclusion":""}]"""
  write_gh_files(r, r.head_sha, "OPEN", false, "MERGEABLE", pending_checks)?
  let pending = run_accept(launcher, r, [], api_env)?
  assert_eq_int("pending checks have a distinct exit code", pending.code, 5)?
  assert_true("pending check is named", "checks pending: build" in pending.stderr)?

  let pending_context = """[{"__typename":"StatusContext","context":"ci/lint","state":"PENDING"}]"""
  write_gh_files(r, r.head_sha, "OPEN", false, "MERGEABLE", pending_context)?
  let context = run_accept(launcher, r, [], api_env)?
  assert_eq_int("a pending status context is waitable", context.code, 5)?
  assert_true("pending context is named", "ci/lint" in context.stderr)?

  let macos_checks = """[{"__typename":"CheckRun","name":"macos-arm","status":"QUEUED","conclusion":""},{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"SUCCESS"}]"""
  write_gh_files(r, r.head_sha, "OPEN", false, "MERGEABLE", macos_checks)?
  let not_exact = run_accept(launcher, r, ["--dry-run", "--ignore-check", "macos"], {})?
  assert_eq_int("--ignore-check matches exact names only", not_exact.code, 5)?
  let ignored = run_accept(launcher, r, ["--dry-run", "--json", "--ignore-check", "macos-arm"], {})?
  assert_eq_int("--ignore-check ignores the named pending check", ignored.code, 0)?
  let report = json.decode(ignored.stdout)?.require(Map[Any])?
  assert_true("report is a dry run", bool_at(report, "dry_run")?)?
  let checks = list_at(report, "checks")?
  var macos_ignored = false
  for item in checks {
    let table = item.require(Map[Any])?
    if str_at(table, "name")? == "macos-arm" and bool_at(table, "ignored")? { macos_ignored = true }
  }
  assert_true("ignored check is recorded as ignored", macos_ignored)?
  Ok()
}

proc test_accept_dry_run_mutates_nothing(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = accept_fixture(scratch, "accept_dry", launcher.parent().parent().parent().parent().parent())?
  write_default_view(r)?
  write_succeeded_local_run(r)?
  let git_env = accept_rig_env(r, {})
  let record_before = fp"{r.run_dir}/run.json".read_text()?
  let refs_before = git_checked(git_env, ["--git-dir=" + r.origin.display(), "show-ref"])?
  let worktrees_before = git_checked(git_env, ["-C", r.repo.display(), "worktree", "list", "--porcelain"])?
  let res = run_accept(launcher, r, ["--dry-run"], {})?
  assert_eq_int("dry run passes", res.code, 0)?
  assert_true("dry run prints the merge plan", "gh pr merge 7 --repo owner/repo --merge" in res.stdout)?
  assert_true("dry run prints the retire plan", "worktree-retire" in res.stdout and "--discard-ignored" in res.stdout)?
  assert_true("dry run prints the branch deletion plan", "refs/heads/feat/lane" in res.stdout)?
  assert_true("dry run plan names the run record path", f"record the accept outcome in {r.run_dir.display()}/run.json" in res.stdout)?
  assert_true("dry run plan does not name the lane cwd as the record path", !(f"record the accept outcome in {r.lane.display()}" in res.stdout))?
  assert_true("dry run plan carries --match-head-commit", "--match-head-commit " + r.head_sha in res.stdout)?
  assert_true("dry run plan carries a lease delete", "--force-with-lease=refs/heads/feat/lane:" + r.head_sha in res.stdout)?
  let json_res = run_accept(launcher, r, ["--dry-run", "--json"], {})?
  assert_eq_int("dry run JSON passes", json_res.code, 0)?
  let report = json.decode(json_res.stdout)?.require(Map[Any])?
  assert_true("JSON result is a dry run", bool_at(report, "dry_run")? and bool_at(report, "ok")?)?
  assert_true("JSON result has no merge sha", opt_str_at(report, "merge_sha")? == null)?
  assert_true("JSON plan has steps", list_at(report, "plan")?.len() >= 4)?
  assert_eq_str("run.json is untouched", fp"{r.run_dir}/run.json".read_text()?, record_before)?
  assert_eq_str("origin refs are untouched", git_checked(git_env, ["--git-dir=" + r.origin.display(), "show-ref"])?, refs_before)?
  assert_eq_str("worktree list is untouched", git_checked(git_env, ["-C", r.repo.display(), "worktree", "list", "--porcelain"])?, worktrees_before)?
  assert_true("worktree directory still exists", r.lane.is_dir() ?? false)?
  assert_true("dry run takes no lock", !fp"{r.run_dir}/.run.lock".exists()?)?
  let log = r.gh_log.read_text()?
  assert_true("dry run only viewed the PR", !("[pr][merge]" in log))?
  Ok()
}

proc test_accept_pending_merge_and_reruns(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let usr_root = launcher.parent().parent().parent().parent().parent()
  let r_pending = accept_fixture(scratch, "accept_pending_merge", usr_root)?
  write_default_view(r_pending)?
  write_succeeded_local_run(r_pending)?
  patch_file(fp"{r_pending.gh_dir}/view.json", "\"mergeCommit\":null}", "\"mergeCommit\":null,\"autoMergeRequest\":{}}")?
  let pending = run_accept(launcher, r_pending, [], {FAKE_GH_MERGE_RESULT: "fail-open"})?
  assert_eq_int("a pending auto-merge exits 5", pending.code, 5)?
  assert_true("pending merge is named", "auto-merge pending" in pending.stderr)?
  assert_true("pending merge retires nothing", r_pending.lane.is_dir() ?? false)?
  assert_true("scheduled auto-merge is not resubmitted", !("[pr][merge]" in r_pending.gh_log.read_text()?))?
  let queued = accept_fixture(scratch, "accept_queued", usr_root)?
  write_default_view(queued)?
  write_succeeded_local_run(queued)?
  let waiting = run_accept(launcher, queued, [], {FAKE_GH_QUEUE: "queued"})?
  assert_eq_int("queued head waits", waiting.code, 5)?
  assert_true("queue identity", "queue entry q7" in waiting.stderr)?
  let missing = run_accept(launcher, queued, [], {FAKE_GH_QUEUE: "unavailable"})?
  assert_eq_int("unknown membership refused", missing.code, 3)?
  assert_true("queue error includes safe cause", "gh api graphql exit 1): access denied" in missing.stderr and "private-diagnostic" not in missing.stderr)?
  let stale = run_accept(launcher, queued, [], {FAKE_GH_HEAD: queued.base_sha})?
  assert_eq_int("changed head refused", stale.code, 3)?
  assert_true("queue uncertainty never submits", !("[pr][merge]" in queued.gh_log.read_text()?))?
  assert_true("queue uncertainty preserves lane", queued.lane.is_dir() ?? false)?
  let submitted = run_accept(launcher, queued, [], {FAKE_GH_MERGE_RESULT: "lost-reply"})?
  assert_eq_int("observed enqueue after missing response", submitted.code, 5)?
  assert_true("observed entry after submission", "queue entry q7" in submitted.stderr)?
  let resumed = run_accept(launcher, queued, [], {})?
  assert_eq_int("recheck waits for integration", resumed.code, 5)?
  assert_eq_int("only one submission", queued.gh_log.read_text()?.split("[pr][merge]").len(), 2)?
  assert_true("pending entry never retires", queued.lane.is_dir() ?? false)?

  let r_merged = accept_fixture(scratch, "accept_already_merged", usr_root)?
  write_default_view(r_merged)?
  write_succeeded_local_run(r_merged)?
  let env_merged = accept_rig_env(r_merged, {})
  let merge_script = "set -e; old=$(git --git-dir=" + shell_quote(r_merged.origin.display()) + " rev-parse refs/heads/main); " +
    "head=$(git --git-dir=" + shell_quote(r_merged.origin.display()) + " rev-parse refs/heads/feat/lane); " +
    "tree=$(git --git-dir=" + shell_quote(r_merged.origin.display()) + " rev-parse \"$head^{tree}\"); " +
    "sha=$(printf 'merge pr\\n' | GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com git --git-dir=" + shell_quote(r_merged.origin.display()) + " commit-tree \"$tree\" -p \"$old\" -p \"$head\"); " +
    "git --git-dir=" + shell_quote(r_merged.origin.display()) + " update-ref refs/heads/main \"$sha\" \"$old\"; printf '%s' \"$sha\""
  let merged_run = invoke(p"/bin/sh", ["-c", merge_script], env_merged)?
  assert_eq_int("fixture merge runs", merged_run.code, 0)?
  let merge_sha = merged_run.stdout.trim()
  patch_file(fp"{r_merged.gh_dir}/view.json", "\"state\":\"OPEN\"", "\"state\":\"MERGED\"")?
  patch_file(fp"{r_merged.gh_dir}/view.json", "\"mergeCommit\":null}", "\"mergeCommit\":{\"oid\":\"" + merge_sha + "\"}}")?
  let rerun = run_accept(launcher, r_merged, [], {})?
  assert_eq_int("a rerun on an already-merged PR closes out", rerun.code, 0)?
  assert_true("rerun retires the worktree", !r_merged.lane.exists()?)?
  let rec_merged = read_json_map(fp"{r_merged.run_dir}/run.json")?
  assert_eq_str("rerun records the merge sha", str_at(map_at(rec_merged, "accept")?, "merge_sha")?, merge_sha)?

  let r_sibling = accept_fixture(scratch, "accept_sibling_branch", usr_root)?
  write_default_view(r_sibling)?
  write_succeeded_local_run(r_sibling)?
  let _ = git_checked(accept_rig_env(r_sibling, {}), ["--git-dir=" + r_sibling.origin.display(), "update-ref", "refs/heads/feat/lane-extra", r_sibling.base_sha])?
  let sibling = run_accept(launcher, r_sibling, [], {})?
  assert_eq_int("a prefix sibling branch does not shadow the exact ref", sibling.code, 0)?
  assert_true("sibling accept retires the worktree", !r_sibling.lane.exists()?)
}

proc test_accept_success_path(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = accept_fixture(scratch, "accept_success", launcher.parent().parent().parent().parent().parent())?
  install_fake_fleet(r.fake_bin)?
  write_default_view(r)?
  write_succeeded_local_run(r)?
  add_claim_to_record(r.run_dir, "build-slot-7", "lane-1")?
  let fleet_log = fp"{r.root}/fleet.log"
  let git_env = accept_rig_env(r, {FAKE_FLEET_LOG: fleet_log.display()})
  let res = invoke(launcher, ["accept", r.run_dir.display(), "--pr", "owner/repo#7", "--json"], git_env)?
  assert_eq_int("accept success exits 0", res.code, 0)?
  let report = json.decode(res.stdout)?.require(Map[Any])?
  let merge_sha = fp"{r.gh_dir}/merge-sha".read_text()?.trim()
  assert_eq_str("report merge sha", opt_str_at(report, "merge_sha")? ?? "", merge_sha)?
  assert_true("report ok", bool_at(report, "ok")?)?
  assert_eq_str("report retire", opt_str_at(report, "retire_status")? ?? "", "retired")?
  assert_eq_str("report claim", opt_str_at(report, "claim")? ?? "", "released")?
  assert_true("report records checks seen", list_at(report, "checks")?.len() == 4)?

  let log = r.gh_log.read_text()?
  assert_true("merge was called with --merge and --match-head-commit", "[pr][merge][7][--repo][owner/repo][--merge][--match-head-commit][" + r.head_sha + "]" in log)?
  let success_env = accept_rig_env(r, {})
  assert_eq_str("claim test uses a controlled PATH", success_env.get("PATH") ?? "", f"{r.fake_bin.display()}:/usr/bin:/bin:/usr/sbin:/sbin")?
  assert_true("merge was not squash or rebase", !("--squash" in log) and !("--rebase" in log))?
  let fleet_calls = fleet_log.read_text()?
  assert_true("claim was released with the recorded target and name", "FLEET_ARGS=[claim][release][build-slot-7][--as][lane-1]" in fleet_calls)?

  assert_true("worktree was removed", !r.lane.exists()?)?
  let listing = git_checked(git_env, ["-C", r.repo.display(), "worktree", "list", "--porcelain"])?
  assert_true("worktree registration was removed", !(r.lane.display() in listing))?
  let remote_ref = invoke(p"/bin/sh", ["-c", "git " + shell_quote("--git-dir=" + r.origin.display()) + " show-ref --verify --quiet refs/heads/feat/lane"], git_env)?
  assert_true("remote branch was deleted", remote_ref.code != 0)?
  let local_ref = invoke(p"/bin/sh", ["-c", "git -C " + shell_quote(r.repo.display()) + " show-ref --verify --quiet refs/heads/feat/lane"], git_env)?
  assert_true("local branch was deleted", local_ref.code != 0)?

  let rec = read_json_map(fp"{r.run_dir}/run.json")?
  let accepted = map_at(rec, "accept")?
  assert_eq_str("run.json records merge sha", str_at(accepted, "merge_sha")?, merge_sha)?
  assert_eq_str("run.json records retire status", str_at(map_at(accepted, "retire")?, "status")?, "retired")?
  assert_eq_str("run.json records claim", opt_str_at(accepted, "claim")? ?? "", "released")?
  assert_true("run.json records checks", list_at(accepted, "checks")?.len() == 4)?
  Ok()
}

proc test_accept_claim_missing_and_retire_failure(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let root = launcher.parent().parent().parent().parent().parent()
  let r1 = accept_fixture(scratch, "accept_claim_missing", root)?
  write_default_view(r1)?
  write_succeeded_local_run(r1)?
  add_claim_to_record(r1.run_dir, "gpu-slot-2", "lane-2")?
  let res1 = run_accept(launcher, r1, [], {})?
  assert_eq_int("missing fleet does not fail accept", res1.code, 0)?
  assert_true("claim not released is reported", "claim not released" in res1.stdout)?
  let rec1 = read_json_map(fp"{r1.run_dir}/run.json")?
  assert_eq_str("run.json records claim not released", opt_str_at(map_at(rec1, "accept")?, "claim")? ?? "", "claim not released")?

  let r2 = accept_fixture(scratch, "accept_retire_fail", root)?
  install_failing_retire(r2.fake_bin)?
  write_default_view(r2)?
  write_succeeded_local_run(r2)?
  let res2 = run_accept(launcher, r2, [], {})?
  assert_eq_int("retirement failure exits 1", res2.code, 1)?
  assert_true("retirement failure reports owned paths", "owned by uid 0" in res2.stderr and "worktree-retire failed" in res2.stderr)?
  assert_true("retirement failure reports the remediation command", "docker run --rm -v /lane:/fix alpine chown -R 1000:1000 /fix" in res2.stderr)?
  let rec2 = read_json_map(fp"{r2.run_dir}/run.json")?
  let accepted2 = map_at(rec2, "accept")?
  assert_eq_str("run.json records retire failure", str_at(map_at(accepted2, "retire")?, "status")?, "failed")?
  let detail2 = opt_str_at(map_at(accepted2, "retire")?, "detail")? ?? ""
  assert_true("run.json keeps the retirement detail", "docker run --rm -v /lane:/fix" in detail2)?
  assert_true("worktree still exists after failed retirement", r2.lane.is_dir() ?? false)?
  let remote_ref = invoke(p"/bin/sh", ["-c", "git " + shell_quote("--git-dir=" + r2.origin.display()) + " show-ref --verify --quiet refs/heads/feat/lane"], accept_rig_env(r2, {}))?
  assert_true("remote branch was deleted after the merge", remote_ref.code != 0)?
  Ok()
}

proc test_accept_host_uses_ssh(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = accept_fixture(scratch, "accept_host", launcher.parent().parent().parent().parent().parent())?
  install_fake_ssh_local(r.fake_bin)?
  let ssh_log = fp"{r.root}/ssh.log"
  let remote_dir = f"{r.lane.display()}/.work/tmp/agent-run/host-run"
  mkdir_p(Path(remote_dir))?
  fp"{remote_dir}/exit_code".write("0\n")?
  write_default_view(r)?
  write_accept_record(r.run_dir, r.lane.display(), "codex", "buildbox", remote_dir, "agent-run-host-run", "succeeded", 0)?
  let res = run_accept(launcher, r, ["--dry-run"], {FAKE_SSH_LOG: ssh_log.display()})?
  assert_eq_int("host dry run passes", res.code, 0)?
  let calls = ssh_log.read_text()?
  assert_true("host checks went over ssh", "SSH_HOST=buildbox" in calls)?
  assert_true("host plan names the remote prefix", "ssh buildbox git" in res.stdout)?
  Ok()
}


proc test_accept_repo_and_branch_safety(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = accept_fixture(scratch, "accept_repo_branch", launcher.parent().parent().parent().parent().parent())?
  write_default_view(r)?
  write_succeeded_local_run(r)?
  let git_env = accept_rig_env(r, {})

  let _ = git_checked(git_env, ["-C", r.lane.display(), "checkout", "-q", "--detach", "HEAD"])?
  let detached = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a detached HEAD", detached.code, 3)?
  assert_true("detached HEAD is named", "detached HEAD" in detached.stderr)?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "checkout", "-q", "feat/lane"])?

  write_gh_files_full(r, r.head_sha, r.base_sha, "OPEN", false, "MERGEABLE", ACCEPT_PASSING_CHECKS, "feat/other", false, "owner/repo", "main")?
  let branch_mismatch = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a branch name mismatch", branch_mismatch.code, 3)?
  assert_true("branch mismatch is named", "does not match PR head branch feat/other" in branch_mismatch.stderr)?

  write_gh_files_full(r, r.head_sha, r.base_sha, "OPEN", false, "MERGEABLE", ACCEPT_PASSING_CHECKS, r.branch, true, "owner/repo", "main")?
  let cross = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a cross-repository PR", cross.code, 3)?
  assert_true("cross-repository refusal is named", "cross-repository" in cross.stderr)?

  write_gh_files_full(r, r.head_sha, r.base_sha, "OPEN", false, "MERGEABLE", ACCEPT_PASSING_CHECKS, r.branch, false, "fork/repo", "main")?
  let head_repo = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a head repository mismatch", head_repo.code, 3)?
  assert_true("head repository mismatch is named", "PR head repository fork/repo does not match origin owner/repo" in head_repo.stderr)?

  let _ = git_checked(git_env, ["-C", r.lane.display(), "remote", "set-url", "origin", "https://example.com/owner/repo.git"])?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "config", "--add", "url." + r.origin.display() + ".insteadOf", "https://example.com/owner/repo.git"])?
  let wrong_host = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses an origin on another host", wrong_host.code, 3)?
  assert_true("origin host mismatch is named", "origin host example.com is not github.com" in wrong_host.stderr)?
  let wrong_host_forge = run_accept(launcher, r, [], {GH_HOST: "forge.example"})?
  assert_eq_int("accept refuses another host even when a forge is configured", wrong_host_forge.code, 3)?
  assert_true("configured forge is named in the refusal", "origin host example.com is not github.com or the configured forge forge.example" in wrong_host_forge.stderr)?

  write_default_view(r)?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "remote", "set-url", "origin", "https://forge.example/owner/repo.git"])?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "config", "--add", "url." + r.origin.display() + ".insteadOf", "https://forge.example/owner/repo.git"])?
  let forge_origin = run_accept(launcher, r, ["--dry-run"], {GH_HOST: "forge.example"})?
  assert_eq_int("accept allows the configured forge origin", forge_origin.code, 0)?
  let unconfigured_forge = run_accept(launcher, r, ["--dry-run"], {})?
  assert_eq_int("accept refuses the forge origin when GH_HOST is unset", unconfigured_forge.code, 3)?
  assert_true("unconfigured forge origin is named", "origin host forge.example is not github.com" in unconfigured_forge.stderr)?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "remote", "set-url", "origin", "https://forge.example/other/repo.git"])?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "config", "--add", "url." + r.origin.display() + ".insteadOf", "https://forge.example/other/repo.git"])?
  let wrong_repo = run_accept(launcher, r, ["--dry-run"], {GH_HOST: "forge.example"})?
  assert_eq_int("accept refuses a forge origin naming another repository", wrong_repo.code, 3)?
  assert_true("forge repository mismatch is named", "does not match origin other/repo" in wrong_repo.stderr)?
  let _ = git_checked(git_env, ["-C", r.lane.display(), "remote", "set-url", "origin", "https://github.com/owner/repo.git"])?

  write_gh_files_full(r, r.head_sha, r.base_sha, "OPEN", false, "MERGEABLE", ACCEPT_PASSING_CHECKS, r.branch, false, "owner/repo", "feat/lane")?
  let base_branch = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses to delete the PR base branch", base_branch.code, 3)?
  assert_true("base branch refusal is named", "PR base branch" in base_branch.stderr)?

  write_gh_files_full(r, "not-a-sha", r.base_sha, "OPEN", false, "MERGEABLE", ACCEPT_PASSING_CHECKS, r.branch, false, "owner/repo", "main")?
  let bad_head = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a non-object-id PR head SHA", bad_head.code, 3)?
  assert_true("invalid head SHA is named", "PR head SHA is not a valid object id" in bad_head.stderr)?
  write_gh_files_full(r, r.head_sha, "not-a-sha", "OPEN", false, "MERGEABLE", ACCEPT_PASSING_CHECKS, r.branch, false, "owner/repo", "main")?
  let bad_base = run_accept(launcher, r, [], {})?
  assert_eq_int("accept refuses a non-object-id PR base SHA", bad_base.code, 3)?
  assert_true("invalid base SHA is named", "PR base SHA is not a valid object id" in bad_base.stderr)?


  write_default_view(r)?
  let repo_slug = run_accept(launcher, r, [], {FAKE_GH_REPO_SLUG: "other/repo"})?
  assert_eq_int("accept refuses a GitHub repository slug mismatch", repo_slug.code, 3)?
  assert_true("repository slug mismatch is named", "GitHub repository other/repo does not match origin owner/repo" in repo_slug.stderr)?
  let default_branch = run_accept(launcher, r, [], {FAKE_GH_DEFAULT_BRANCH: "feat/lane"})?
  assert_eq_int("accept refuses to delete the default branch", default_branch.code, 3)?
  assert_true("default branch refusal is named", "repository default branch" in default_branch.stderr)?
  assert_true("no merge ran for repository or branch refusals", !("[pr][merge]" in r.gh_log.read_text()?))?
  Ok()
}

proc test_accept_checks_empty_unknown_and_ignore_case(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let r = accept_fixture(scratch, "accept_checks_edge", launcher.parent().parent().parent().parent().parent())?
  write_succeeded_local_run(r)?

  write_gh_files(r, r.head_sha, "OPEN", false, "MERGEABLE", "[]")?
  let empty = run_accept(launcher, r, [], {})?
  assert_eq_int("no checks pending exits 5", empty.code, 5)?
  assert_true("no checks is named as pending", "no checks were reported" in empty.stderr)?
  let allowed = run_accept(launcher, r, ["--allow-no-checks", "--dry-run", "--json"], {})?
  assert_eq_int("--allow-no-checks accepts no checks", allowed.code, 0)?
  let allowed_report = json.decode(allowed.stdout)?.require(Map[Any])?
  assert_true("no-checks report ok", bool_at(allowed_report, "ok")? and list_at(allowed_report, "checks")?.len() == 0)?

  write_gh_files(r, r.head_sha, "OPEN", false, "UNKNOWN", ACCEPT_PASSING_CHECKS)?
  let unknown = run_accept(launcher, r, [], {})?
  assert_eq_int("mergeable UNKNOWN is retryable", unknown.code, 5)?
  assert_true("mergeable UNKNOWN is named", "UNKNOWN" in unknown.stderr)?

  let mixed_case_checks = """[{"__typename":"CheckRun","name":"macOS-Arm","status":"QUEUED","conclusion":""},{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"SUCCESS"}]"""
  write_gh_files(r, r.head_sha, "OPEN", false, "MERGEABLE", mixed_case_checks)?
  let case_mismatch = run_accept(launcher, r, ["--dry-run", "--json", "--ignore-check", "MACOS-ARM"], {})?
  assert_eq_int("--ignore-check does not match a check name that differs in case", case_mismatch.code, 5)?
  let exact = run_accept(launcher, r, ["--dry-run", "--json", "--ignore-check", "macOS-Arm"], {})?
  assert_eq_int("--ignore-check matches the exact check name", exact.code, 0)?
  let exact_report = json.decode(exact.stdout)?.require(Map[Any])?
  var saw_ignored = false
  for item in list_at(exact_report, "checks")? {
    let table = item.require(Map[Any])?
    if str_at(table, "name")? == "macOS-Arm" and bool_at(table, "ignored")? { saw_ignored = true }
  }
  assert_true("exactly named ignored check is recorded as ignored", saw_ignored)?
  let not_exact_case = run_accept(launcher, r, ["--dry-run", "--ignore-check", "macos"], {})?
  assert_eq_int("--ignore-check still requires the full name", not_exact_case.code, 5)?
  Ok()
}

proc test_accept_merge_race_and_failure_paths(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let usr_root = launcher.parent().parent().parent().parent().parent()

  let r_move = accept_fixture(scratch, "accept_head_moved", usr_root)?
  write_default_view(r_move)?
  write_succeeded_local_run(r_move)?
  let git_env_move = accept_rig_env(r_move, {})
  let record_move_before = fp"{r_move.run_dir}/run.json".read_text()?
  let moved = run_accept(launcher, r_move, [], {FAKE_GH_ADVANCE_ON_MERGE: "1"})?
  assert_eq_int("a head moved before merge refuses the merge", moved.code, 1)?
  assert_true("moved head is reported as still OPEN", "still OPEN" in moved.stderr and "Head branch was modified" in moved.stderr)?
  assert_true("merge used --match-head-commit", "[--match-head-commit][" + r_move.head_sha + "]" in r_move.gh_log.read_text()?)?
  let branch_after_move = invoke(p"/bin/sh", ["-c", "git --git-dir=" + shell_quote(r_move.origin.display()) + " show-ref --verify --quiet refs/heads/feat/lane"], git_env_move)?
  assert_true("moved-head refusal keeps the remote branch", branch_after_move.code == 0)?
  assert_true("moved-head refusal keeps the worktree", r_move.lane.is_dir() ?? false)?
  assert_eq_str("moved-head refusal does not touch run.json", fp"{r_move.run_dir}/run.json".read_text()?, record_move_before)?

  let r_head = accept_fixture(scratch, "accept_post_head_mismatch", usr_root)?
  write_default_view(r_head)?
  write_succeeded_local_run(r_head)?
  let other_sha = "2222222222222222222222222222222222222222"
  patch_file(fp"{r_head.gh_dir}/view-merged.json", "\"headRefOid\":\"" + r_head.head_sha + "\"", "\"headRefOid\":\"" + other_sha + "\"")?
  let record_head_before = fp"{r_head.run_dir}/run.json".read_text()?
  let head_mismatch = run_accept(launcher, r_head, [], {})?
  let head_merge_sha = fp"{r_head.gh_dir}/merge-sha".read_text()?.trim()
  assert_eq_int("a merged head mismatch fails", head_mismatch.code, 1)?
  assert_true("merged head mismatch is named", "does not equal the checked head" in head_mismatch.stderr)?
  assert_true("post-merge failure prints the human summary with merge sha", f"accept owner/repo#7: merged {head_merge_sha}" in head_mismatch.stdout)?
  assert_eq_str("merged head mismatch does not record accept", fp"{r_head.run_dir}/run.json".read_text()?, record_head_before)?
  let branch_head = invoke(p"/bin/sh", ["-c", "git --git-dir=" + shell_quote(r_head.origin.display()) + " show-ref --verify --quiet refs/heads/feat/lane"], accept_rig_env(r_head, {}))?
  assert_true("merged head mismatch keeps the branch", branch_head.code == 0)?
  assert_true("merged head mismatch keeps the worktree", r_head.lane.is_dir() ?? false)?

  let r_open = accept_fixture(scratch, "accept_merge_open", usr_root)?
  write_default_view(r_open)?
  write_succeeded_local_run(r_open)?
  let record_open_before = fp"{r_open.run_dir}/run.json".read_text()?
  let merge_open = run_accept(launcher, r_open, [], {FAKE_GH_MERGE_RESULT: "fail-open"})?
  assert_eq_int("a failed merge that stays OPEN exits 1", merge_open.code, 1)?
  assert_true("failed merge reports auto-merge or queue distinctly", "still OPEN" in merge_open.stderr and "auto-merge" in merge_open.stderr)?
  assert_true("failed merge prints no merged summary", merge_open.stdout == "")?
  assert_eq_str("failed merge does not touch run.json", fp"{r_open.run_dir}/run.json".read_text()?, record_open_before)?
  let branch_open = invoke(p"/bin/sh", ["-c", "git --git-dir=" + shell_quote(r_open.origin.display()) + " show-ref --verify --quiet refs/heads/feat/lane"], accept_rig_env(r_open, {}))?
  assert_true("failed merge does not delete the branch", branch_open.code == 0)?
  assert_true("failed merge does not retire the worktree", r_open.lane.is_dir() ?? false)?

  let r_after = accept_fixture(scratch, "accept_merge_timeout", usr_root)?
  write_default_view(r_after)?
  write_succeeded_local_run(r_after)?
  let fail_after = run_accept(launcher, r_after, [], {FAKE_GH_MERGE_RESULT: "fail-after-merge"})?
  assert_eq_int("a failed merge call that actually merged continues", fail_after.code, 0)?
  assert_true("timeout-then-merged retires the worktree", !r_after.lane.exists()?)?
  let rec_after = read_json_map(fp"{r_after.run_dir}/run.json")?
  let accept_after = map_at(rec_after, "accept")?
  assert_eq_str("timeout-then-merged records the merge sha", str_at(accept_after, "merge_sha")?, fp"{r_after.gh_dir}/merge-sha".read_text()?.trim())?

  let r_deleted = accept_fixture(scratch, "accept_delete_on_merge", usr_root)?
  write_default_view(r_deleted)?
  write_succeeded_local_run(r_deleted)?
  let deleted_on_merge = run_accept(launcher, r_deleted, [], {FAKE_GH_DELETE_ON_MERGE: "1"})?
  assert_eq_int("an already-deleted remote branch after merge is not a failure", deleted_on_merge.code, 0)?
  assert_true("already-deleted remote branch still retires", !r_deleted.lane.exists()?)?

  let r_later = accept_fixture(scratch, "accept_later_push", usr_root)?
  write_default_view(r_later)?
  write_succeeded_local_run(r_later)?
  let later = run_accept(launcher, r_later, [], {FAKE_GH_ADVANCE_AFTER_MERGE: "1"})?
  assert_eq_int("a later remote push is not deleted by the lease", later.code, 1)?
  let later_sha = fp"{r_later.gh_dir}/later-sha".read_text()?.trim()
  let later_merge_sha = fp"{r_later.gh_dir}/merge-sha".read_text()?.trim()
  assert_true("later push failure is reported", "failed to delete remote branch" in later.stderr)?
  assert_true("later push failure still prints the merge summary", f"accept owner/repo#7: merged {later_merge_sha}" in later.stdout)?
  let branch_later = git_checked(accept_rig_env(r_later, {}), ["--git-dir=" + r_later.origin.display(), "rev-parse", "refs/heads/feat/lane"])?
  assert_eq_str("later push keeps the remote branch at the later tip", branch_later, later_sha)?
  assert_true("later tip is not the reviewed head", later_sha != r_later.head_sha)?

  let r_base = accept_fixture(scratch, "accept_moved_base", usr_root)?
  write_succeeded_local_run(r_base)?
  let git_env_base = accept_rig_env(r_base, {})
  let seed = fp"{r_base.root}/seed"
  fp"{seed}/moved.txt".write("moved base\n")?
  let _ = git_checked(git_env_base, ["-C", seed.display(), "add", "moved.txt"])?
  let _ = git_checked(git_env_base, ["-C", seed.display(), "commit", "-q", "-m", "moved base"])?
  let _ = git_checked(git_env_base, ["-C", seed.display(), "push", "-q", "origin", "main"])?
  let new_base = git_checked(git_env_base, ["-C", seed.display(), "rev-parse", "HEAD"])?
  write_gh_files_full(r_base, r_base.head_sha, new_base, "OPEN", false, "MERGEABLE", ACCEPT_PASSING_CHECKS, r_base.branch, false, "owner/repo", "main")?
  let base_before = invoke(p"/bin/sh", ["-c", "git -C " + shell_quote(r_base.lane.display()) + " cat-file -e " + shell_quote(new_base + "^{commit}")], git_env_base)?
  assert_true("moved base starts absent from the lane clone", base_before.code != 0)?
  let moved_base = run_accept(launcher, r_base, ["--dry-run"], {})?
  assert_eq_int("accept fetches a moved base before diff --check", moved_base.code, 0)?
  let base_after = invoke(p"/bin/sh", ["-c", "git -C " + shell_quote(r_base.lane.display()) + " cat-file -e " + shell_quote(new_base + "^{commit}")], git_env_base)?
  assert_true("moved base object is present after the check", base_after.code == 0)?

  let r_placeholder = accept_fixture(scratch, "accept_placeholder_branch", usr_root)?
  write_succeeded_local_run(r_placeholder)?
  let git_env_ph = accept_rig_env(r_placeholder, {})
  let placeholder_branch = "feat/@DIFF_RANGE@"
  let _ = git_checked(git_env_ph, ["-C", r_placeholder.lane.display(), "branch", "-m", placeholder_branch])?
  let _ = git_checked(git_env_ph, ["-C", r_placeholder.lane.display(), "push", "-q", "origin", placeholder_branch])?
  write_gh_files_full(r_placeholder, r_placeholder.head_sha, r_placeholder.base_sha, "OPEN", false, "MERGEABLE", ACCEPT_PASSING_CHECKS, placeholder_branch, false, "owner/repo", "main")?
  let placeholder = run_accept(launcher, r_placeholder, ["--dry-run"], {})?
  assert_eq_int("placeholder-like branch text is substituted in one pass", placeholder.code, 0)?
  Ok()
}


proc test_accept_pending_checks_arm(launcher: Path, scratch: Path) -> Result[Unit, Error] {
  let usr_root = launcher.parent().parent().parent().parent().parent()
  let pending_checks = """[{"__typename":"CheckRun","name":"build","status":"IN_PROGRESS","conclusion":""}]"""

  let r = accept_fixture(scratch, "accept_arm", usr_root)?
  write_succeeded_local_run(r)?
  write_gh_files(r, r.head_sha, "OPEN", false, "MERGEABLE", pending_checks)?
  let api_dir = fp"{r.root}/api"
  let api = start_api(api_dir, usr_root)?
  defer { let _ = api.child.cancel(kill_after: 100ms) }
  write_api_query(api_dir, 0, r.head_sha, {}, {})?
  write_api_mutation(api_dir)?
  let api_env: Map[Str] = {GITHUB_API_URL: api.url, GITHUB_ENTERPRISE_TOKEN: "test"}
  let armed = invoke(launcher, ["accept", r.run_dir.display(), "--pr", "owner/repo#7", "--json"], accept_rig_env(r, api_env))?
  assert_eq_int(f"pending checks arm exits 5: {armed.stderr}", armed.code, 5)?
  let report = json.decode(armed.stdout)?.require(Map[Any])?
  assert_eq_str("report armed", opt_str_at(report, "armed")? ?? "", "armed")?
  assert_true("pending checks named", "checks pending: build" in armed.stderr)?
  assert_true("armed note names the checked head", "auto-merge armed at " + r.head_sha in armed.stderr)?
  assert_true("nothing retired while pending", r.lane.is_dir() ?? false)?
  assert_true("gh pr merge was not called", !("[pr][merge]" in r.gh_log.read_text()?))?
  let log = (api_dir / "requests.log").read_text()?
  assert_true("mutation pinned the checked head", "\"head\":\"" + r.head_sha + "\"" in log)?
  assert_true("mutation used squash", "SQUASH" in log)?

  let r_already = accept_fixture(scratch, "accept_arm_already", usr_root)?
  write_succeeded_local_run(r_already)?
  write_gh_files(r_already, r_already.head_sha, "OPEN", false, "MERGEABLE", pending_checks)?
  let api_already_dir = fp"{r_already.root}/api"
  let api_already = start_api(api_already_dir, usr_root)?
  defer { let _ = api_already.child.cancel(kill_after: 100ms) }
  write_api_query(api_already_dir, 0, r_already.head_sha, {autoMergeRequest: {enabledAt: "2027-01-01T00:00:00Z", mergeMethod: "SQUASH"}}, {})?
  let already = invoke(launcher, ["accept", r_already.run_dir.display(), "--pr", "owner/repo#7", "--json"], accept_rig_env(r_already, {GITHUB_API_URL: api_already.url, GITHUB_ENTERPRISE_TOKEN: "test"}))?
  assert_eq_int(f"already armed exits 5: {already.stderr}", already.code, 5)?
  let already_report = json.decode(already.stdout)?.require(Map[Any])?
  assert_eq_str("already armed report", opt_str_at(already_report, "armed")? ?? "", "already-armed")?
  assert_true("already armed note", "auto-merge already armed at " + r_already.head_sha in already.stderr)?
  assert_true("already armed never mutates", !("enablePullRequestAutoMerge" in (api_already_dir / "requests.log").read_text()?))?

  let r_disabled = accept_fixture(scratch, "accept_arm_disabled", usr_root)?
  write_succeeded_local_run(r_disabled)?
  write_gh_files(r_disabled, r_disabled.head_sha, "OPEN", false, "MERGEABLE", pending_checks)?
  let api_disabled_dir = fp"{r_disabled.root}/api"
  let api_disabled = start_api(api_disabled_dir, usr_root)?
  defer { let _ = api_disabled.child.cancel(kill_after: 100ms) }
  write_api_query(api_disabled_dir, 0, r_disabled.head_sha, {}, {autoMergeAllowed: false})?
  let disabled = invoke(launcher, ["accept", r_disabled.run_dir.display(), "--pr", "owner/repo#7", "--json"], accept_rig_env(r_disabled, {GITHUB_API_URL: api_disabled.url, GITHUB_ENTERPRISE_TOKEN: "test"}))?
  assert_eq_int(f"disabled arm exits 5: {disabled.stderr}", disabled.code, 5)?
  let disabled_report = json.decode(disabled.stdout)?.require(Map[Any])?
  assert_eq_str("disabled arm report", opt_str_at(disabled_report, "armed")? ?? "", "refused")?
  assert_true("disabled reason named", "auto-merge refused: auto_merge_disabled" in disabled.stderr)?

  let r_fail = accept_fixture(scratch, "accept_arm_failed_checks", usr_root)?
  write_succeeded_local_run(r_fail)?
  let failed_checks = """[{"__typename":"CheckRun","name":"build","status":"COMPLETED","conclusion":"FAILURE"}]"""
  write_gh_files(r_fail, r_fail.head_sha, "OPEN", false, "MERGEABLE", failed_checks)?
  let api_fail_dir = fp"{r_fail.root}/api"
  let api_fail = start_api(api_fail_dir, usr_root)?
  defer { let _ = api_fail.child.cancel(kill_after: 100ms) }
  write_api_query(api_fail_dir, 0, r_fail.head_sha, {}, {})?
  write_api_mutation(api_fail_dir)?
  let failed = invoke(launcher, ["accept", r_fail.run_dir.display(), "--pr", "owner/repo#7", "--json"], accept_rig_env(r_fail, {GITHUB_API_URL: api_fail.url, GITHUB_ENTERPRISE_TOKEN: "test"}))?
  assert_eq_int("failed checks refuse without arming", failed.code, 3)?
  assert_true("no API request on a failed check", !((api_fail_dir / "requests.log").exists()?))?
  Ok()
}

proc run_suite(argv: List[Str]) -> Result[Unit, Error] {
  if argv.len() < 2 { return fail("expected ROOT LAUNCHER") }
  let launcher = Path(argv[1])
  let tmp_base = Path(env.get("TMPDIR") ?? "/tmp")
  let temp = fs.tempdir_in(tmp_base)?
  defer { let _ = temp.close() }
  let scratch = temp.host_path()?.resolve()?

  test_codex_tier_and_config_bypass(launcher, scratch)?
  print "ok: codex tier resolution, config bypass, evidence, status, wait"
  test_codex_failure_refusal_unknown_and_resume(launcher, scratch)?
  print "ok: codex failure, provider refusal, unknown, and resume"
  test_one_lane_per_run_directory(launcher, scratch)?
  print "ok: a run directory keeps its one lane, and a running lane is not resumed"
  test_wait_ends_with_a_resource_warning(launcher, scratch)?
  print "ok: a local lane registers its launcher, and wait ends early with a resource warning"
  test_wait_on_tmux_lanes_ends_with_a_resource_warning(launcher, scratch)?
  print "ok: a tmux lane registers its script, and wait asks the host that runs it"
  test_agy_tier_profile_evidence_failure_and_resume(launcher, scratch)?
  print "ok: agy tier resolution, profile, evidence, failure, and resume"
  test_local_status_during_run(launcher, scratch)?
  print "ok: local status during a run, a resume, and after a dead launcher"
  test_policy_prohibitions_and_validation(launcher, scratch)?
  print "ok: policy prohibitions and argument validation"
  test_remote_ssh_tmux(launcher, scratch)?
  print "ok: remote ssh + detached tmux run and wait"
  test_claude_tiers_and_record(launcher, scratch)?
  print "ok: claude tiers from policy, observed model, unverified effort, localhost tmux"
  test_claude_only_mcp(launcher, scratch)?
  print "ok: claude with only MCP tools: flags on every turn, other or missing tools fail the lane"
  test_claude_remote_host(launcher, scratch)?
  print "ok: claude on an ssh host: remote paths in the record and a digest of the stream"
  test_claude_slots(launcher, scratch)?
  print "ok: claude slot pool: atomic reservation, full pool, list, release and re-reservation"
  test_claude_end_of_turn_guard(launcher, scratch)?
  print "ok: claude end-of-turn guard: background process, waiting phrase, continue, auto-continue"
  test_claude_failures_and_refusals(launcher, scratch)?
  print "ok: claude failure, crash, unknown, and resume refusals"
  test_claude_resume_admission(launcher, scratch)?
  print "ok: claude resume against a full pool stays resumable and uncounted"
  test_claude_turn_events_are_separate(launcher, scratch)?
  print "ok: claude turns read only their own events"
  test_claude_slot_lock_errors(launcher, scratch)?
  print "ok: claude slot lock errors skip the slot and are named"
  test_claude_record_before_start(launcher, scratch)?
  print "ok: claude record exists before the lane starts"
  test_claude_run_directory_lock(launcher, scratch)?
  print "ok: claude run-directory lock around load, ssh and save"
  test_claude_long_run_names(launcher, scratch)?
  print "ok: claude long run names keep distinct sessions"
  test_claude_concurrent_auto_continue(launcher, scratch)?
  print "ok: concurrent waiters continue a waiting lane once"
  test_claude_concurrent_waiters_after_crashed_owner(launcher, scratch)?
  print "ok: concurrent waiters after a crashed lock owner continue once"
  test_claude_flag_hygiene(launcher, scratch)?
  print "ok: claude and codex refuse flags they would ignore"
  test_claude_real_tmux_resume(launcher, scratch)?
  print "ok: claude resume on real tmux keeps background work and per-turn state"
  test_claude_real_tmux_exact_session(launcher, scratch)?
  print "ok: claude status matches the tmux session by exact name"
  test_claude_policy_and_validation(launcher, scratch, Path(argv[0]))?
  print "ok: claude policy pins, prohibited models, and argument validation"
  test_remote_exact_session(launcher, scratch)?
  print "ok: remote status matches the tmux session by exact name"
  test_accept_run_state_refusals(launcher, scratch)?
  print "ok: accept refuses runs that are live, failed, or ended with background work"
  test_accept_worktree_refusals(launcher, scratch)?
  print "ok: accept refuses dirty worktrees and reports ignored files"
  test_accept_branch_and_diff_refusals(launcher, scratch)?
  print "ok: accept refuses head, origin, and diff --check mismatches"
  test_accept_pr_and_check_refusals(launcher, scratch)?
  print "ok: accept refuses PR state, draft, conflicts, failed and pending checks, and honors ignore-check"
  test_accept_dry_run_mutates_nothing(launcher, scratch)?
  print "ok: accept --dry-run checks and plans without mutation"
  test_accept_pending_merge_and_reruns(launcher, scratch)?
  print "ok: accept exits 5 on a pending auto-merge, closes out an already-merged PR, and ignores prefix sibling branches"
  test_accept_success_path(launcher, scratch)?
  print "ok: accept merges with --merge, retires the worktree, deletes the branch, and records run.json"
  test_accept_claim_missing_and_retire_failure(launcher, scratch)?
  print "ok: accept reports a missing fleet command and container-ownership retirement failures"
  test_accept_host_uses_ssh(launcher, scratch)?
  print "ok: accept runs host checks over bounded ssh helpers"
  test_accept_repo_and_branch_safety(launcher, scratch)?
  print "ok: accept refuses detached/mismatched branches, cross-repository PRs, repo mismatches, and protected branches"
  test_accept_checks_empty_unknown_and_ignore_case(launcher, scratch)?
  print "ok: accept treats empty checks and UNKNOWN as retryable and matches ignore-check names exactly"
  test_accept_merge_race_and_failure_paths(launcher, scratch)?
  print "ok: accept guards head races, re-reads after failed merges, leases branch deletes, fetches moved bases, and substitutes placeholders once"
  test_accept_pending_checks_arm(launcher, scratch)?
  print "ok: accept arms auto-merge at the checked head when checks are pending and never arms on failure"
  Ok()
}

match run_suite(args) {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"FAIL: {failure.message}"
    exit 1
  }
}
