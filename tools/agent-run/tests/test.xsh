error TestError = Failed

type CliResult = {code: Int, stdout: Str, stderr: Str}

proc fail(message: Str) -> Result[Unit, Error] {
  Err(TestError.Failed(message))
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
model_ev="${FAKE_CODEX_RESOLVED_MODEL:-gpt-6.2-sol}"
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
cid="${FAKE_AGY_CONV:-conv-agy-1}"
model_ev="${FAKE_AGY_RESOLVED_MODEL:-gemini-4-neon-medium}"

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
    exit 0
    ;;
  has-session)
    exit 1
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
    *) break ;;
  esac
done
host="$1"
shift
printf 'SSH_HOST=%s\n' "$host" >> "${FAKE_SSH_LOG:?}"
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
  assert_true("codex worker model from policy", "[-m][gpt-6.2-sol]" in logged1)?
  assert_true("codex worker effort from policy", "[-c][model_reasoning_effort=medium]" in logged1)?
  assert_true("codex omits bypass when config is trusted", !("--dangerously-bypass-approvals-and-sandbox" in logged1))?
  assert_true("codex reads stdin -", "[--json][-o]" in logged1 and "[-]\n" in logged1)?
  assert_true("codex received brief on stdin", "STDIN=implement feature x" in logged1)?

  let rec1 = read_json_map(fp"{out1}/run.json")?
  assert_eq_str("harness", str_at(rec1, "harness")?, "codex")?
  assert_eq_str("tier", opt_str_at(rec1, "tier")? ?? "", "worker")?
  assert_eq_str("requested.model", str_at(map_at(rec1, "requested")?, "model")?, "gpt-6.2-sol")?
  assert_eq_str("requested.effort", opt_str_at(map_at(rec1, "requested")?, "effort")? ?? "", "medium")?
  assert_eq_str("ids.thread_id", opt_str_at(map_at(rec1, "ids")?, "thread_id")? ?? "", "thread-codex-1")?
  let ev1 = map_at(rec1, "model_evidence")?
  assert_eq_str("model_evidence.level", str_at(ev1, "level")?, "resolved")?
  assert_eq_str("model_evidence.resolved", opt_str_at(ev1, "resolved")? ?? "", "gpt-6.2-sol")?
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
  assert_true("provider-refused note mentions agy Neon Medium", "agy Neon Medium" in note and "cannot be resumed" in note)?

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

  let env1 = base_env(fake_bin, home_dir, {FAKE_AGY_LOG: log.display(), FAKE_AGY_MODE: "success", FAKE_AGY_CONV: "conv-123", FAKE_AGY_RESOLVED_MODEL: "gemini-4-neon-medium"})
  let r1 = invoke(launcher, ["run", "agy", "--tier", "expert", "--cwd", work_dir.display(), "--brief", brief.display(), "--out", out1.display()], env1)?
  assert_eq_int("agy expert exit", r1.code, 0)?
  let logged1 = log.read_text()?
  assert_true("agy runs inside cwd", f"PWD={work_dir.resolve()?.display()}" in logged1)?
  assert_true("agy model from policy", "[--model][gemini-4-neon-medium]" in logged1)?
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
  assert_eq_str("agy resolved model", opt_str_at(ev1, "resolved")? ?? "", "gemini-4-neon-medium")?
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
  let r2 = invoke(launcher, ["run", "agy", "--model", "gemini-4-neon-low", "--profile", "usr-worker", "--cwd", work_dir.display(), "--brief", brief.display(), "--out", out2.display()], env2)?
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

  for banned in ["gemini-4-carbon", "gemini-4-carbon-high", "gpt-6-astra", "gpt-6.1-astra", "gpt-6.2-astra", "gpt-6.1-terra", "claude-fable", "fable"] {
    let harness = if "gemini" in banned { "agy" } else { "codex" }
    let res = invoke(launcher, ["run", harness, "--model", banned, "--cwd", work_dir.display(), "--brief", brief.display()], env0)?
    assert_eq_int(f"banned model {banned} refused", res.code, 2)?
    assert_true(f"banned model {banned} message", "prohibited" in res.stderr)?
  }

  let r_eff = invoke(launcher, ["run", "agy", "--model", "gemini-4-neon-medium", "--effort", "medium", "--cwd", work_dir.display(), "--brief", brief.display()], env0)?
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
    FAKE_AGY_RESOLVED_MODEL: "gemini-4-neon-low",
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
  test_agy_tier_profile_evidence_failure_and_resume(launcher, scratch)?
  print "ok: agy tier resolution, profile, evidence, failure, and resume"
  test_local_status_during_run(launcher, scratch)?
  print "ok: local status during a run, a resume, and after a dead launcher"
  test_policy_prohibitions_and_validation(launcher, scratch)?
  print "ok: policy prohibitions and argument validation"
  test_remote_ssh_tmux(launcher, scratch)?
  print "ok: remote ssh + detached tmux run and wait"
  Ok()
}

match run_suite(args) {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"FAIL: {failure.message}"
    exit 1
  }
}
