use xsh_test

type Fixture = {tmp: Path, primary: Path, secondary: Path, state_dir: Path, claim_path: Path, env: Map[Str]}
type WrittenRecord = {schema_version: Int, area: Str, owner: Str, branch: Str?, worktree: Str, pid: Int, host: Str,
                      started: Str, started_epoch_ms: Int}
type SessionRequest = {ps_output: Str, start_pid: Int}
type EvaluateRequest = {record: Str, now: Int, bound: Int}
type VerdictLike = {stale: Bool, alive: Bool, age_ms: Int, host_matches: Bool, reasons: List[Str]}
type ParseReply = {ok: Bool, error: Str, record: Map[Any]}
type GateReply = {proceed: Bool, notices: List[Str]?}

const STALE_BOUND = 12 * 60 * 60 * 1000
const SOURCES = ["harnesses.json", "tools/policy/generate.ts", "tools/policy/claim-gate.ts", "tools/policy/claim.xsh",
  "tools/policy/claim_core.xsh", "tools/policy/claim.sh", "tools/policy/harness-context.ts", "tools/policy/contract-rules.ts",
  "tools/policy/orchestration.ts", "tools/policy/package.json", "tools/subagent-bridge/src/policy.ts",
  "tools/subagent-bridge/src/capabilities.ts", "tools/subagent-bridge/src/lane-contract.ts",
  "tools/subagent-bridge/src/harnesses.ts", "tools/subagent-bridge/src/tier-policy.ts",
  "tools/subagent-bridge/package.json", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"]
const DROP = ["USR_SESSION_ID", "CLAUDE_CODE_SESSION_ID", "PI_SESSION_ID", "CODEX_SESSION_ID", "OPENCODE_SESSION_ID",
  "DEVIN_SESSION_ID", "AGENT_SESSION_ID", "GIT_DIR", "GIT_WORK_TREE", "GIT_COMMON_DIR", "GIT_INDEX_FILE",
  "GIT_OBJECT_DIRECTORY", "GIT_ALTERNATE_OBJECT_DIRECTORIES", "GIT_CEILING_DIRECTORIES", "GIT_OPTIONAL_LOCKS"]
const ADAPTER = r"""
use claim_core as claim

type SessionRequest = {ps_output: Str, start_pid: Int}
type EvaluateRequest = {record: Str, now: Int, bound: Int}
type ParseError = {ok: Bool, error: Str}

let mode = args[0]
let payload = if args.len() > 1 { args[1] } else { "" }
match mode {
  "session-pid" => {
    let request = json.decode(payload)?.require(SessionRequest)?
    print (json.encode(claim.session_pid_from(request.ps_output, request.start_pid))?)
  }
  "parse-record" => {
    match claim.parse_record(payload) {
      Ok(record) => print (json.encode(record)?)
      Err(failure) => print (json.encode(ParseError(ok: false, error: failure.message))?)
    }
  }
  "owner" => {
    match claim.owner_identity() {
      Ok(owner) => print $owner
      Err(failure) => { eprint $failure.message; exit 1 }
    }
  }
  "evaluate" => {
    let request = json.decode(payload)?.require(EvaluateRequest)?
    let record = claim.parse_record(request.record)?
    print (json.encode(claim.evaluate(record, request.now, request.bound)?)?)
  }
  "pid-alive" => {
    let pid = payload.parse_int()?
    print (if claim.pid_alive(pid) { "true" } else { "false" })
  }
  else => {
    eprint f"unknown adapter mode: {mode}"
    exit 2
  }
}
"""

let source = p".".resolve()?
let xsh = applet.current_exe()?
let host = system.hostname()?
let adapter_root = fs.tempdir()?
defer { adapter_root.close()? }
let adapter_file = fp"{adapter_root.host_path()?}/adapter.xsh"
adapter_file.write(ADAPTER)?
let populate_script = fp"{adapter_root.host_path()?}/populate.ts"
populate_script.write(r"""
import { mkdirSync, writeFileSync } from "node:fs"
import { dirname, join } from "node:path"
import { pathToFileURL } from "node:url"
const source = process.argv[2]
const target = process.argv[3]
const { renderOutputs } = await import(pathToFileURL(join(source, "tools/policy/generate.ts")).href)
for (const output of renderOutputs(source)) {
  const full = join(target, output.path)
  mkdirSync(dirname(full), { recursive: true })
  writeFileSync(full, output.content)
}
""")?

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

proc merge(base: Map[Str], extra: Map[Str]) -> Map[Str] {
  var table: Map[Str] = {}
  for {key, value} in base { table[key] = value }
  for {key, value} in extra { table[key] = value }
  table
}

pure drop_for(overlay: Map[Str]) -> List[Str] {
  [name for name in DROP if name not in overlay]
}

proc base_env(home: Path) -> Map[Str] {
  var table: Map[Str] = {}
  table["PATH"] = env.get("PATH") ?? ""
  table["HOME"] = home.display()
  table["GIT_CONFIG_NOSYSTEM"] = "1"
  table["GIT_AUTHOR_NAME"] = "t"
  table["GIT_AUTHOR_EMAIL"] = "t@t"
  table["GIT_COMMITTER_NAME"] = "t"
  table["GIT_COMMITTER_EMAIL"] = "t@t"
  table["SYNC_XSH_CACHE"] = xsh_cache()
  table
}

proc matches(label: Str, text: Str, pattern: Str) -> Result[Unit, Error] {
  let re = regex.compile(pattern)?
  xsh_test.expect(re.matches(text), f"{label}: expected /{pattern}/ in {json.encode(text)?}")?
  Ok()
}

proc run_git(argv: List[Str], dir: Path, env: Map[Str], label: Str) -> Result[Str, Error] {
  let result = xsh_test.exec(["git"] + argv, dir, overlay: env, drop: drop_for(env), limit: 60s)?
  xsh_test.same_int(f"{label}: {result.err}", result.code, 0)?
  Ok(result.out.trim())
}

proc alive(pid: Int) -> Bool {
  match process.kill(pid, signal: "0") {
    Ok(_) => true
    Err(failure) => (failure.errno ?? 0) == 1
  }
}

proc dead_pid() -> Result[Int, Error] {
  let launched = xsh_test.exec_launched(["sh", "-c", "true"], source)?
  xsh_test.expect(launched.pid > 0, "dead process has no pid")?
  xsh_test.expect(!alive(launched.pid), f"pid {launched.pid} is still alive")?
  Ok(launched.pid)
}

proc fixture(tmp: Path) -> Result[Fixture, Error] {
  let env = base_env(tmp)
  let primary = fp"{tmp}/repo"
  let secondary = fp"{tmp}/repo-b"
  let _ = run_git(["init", "-q", "-b", "main", primary.display()], tmp, env, "git init")?
  let populated = xsh_test.exec(["node", populate_script.display(), source.display(), primary.display()], tmp,
                                overlay: env, drop: drop_for(env), limit: 120s)?
  xsh_test.same_int(f"populate: {populated.err}", populated.code, 0)?
  for relative in SOURCES {
    let from = fp"{source}/{relative}"
    let to = fp"{primary}/{relative}"
    to.dirname().mkdir(parents: true)?
    to.write(from.read_bytes()?)?
  }
  let _ = run_git(["-C", primary.display(), "add", "-A"], tmp, env, "git add")?
  let _ = run_git(["-C", primary.display(), "commit", "-q", "-m", "fixture"], tmp, env, "git commit")?
  let _ = run_git(["-C", primary.display(), "worktree", "add", "-q", "-b", "lane-b", secondary.display()], tmp, env, "git worktree")?
  let state_dir = fp"{primary}/.work/policy-claim"
  Ok(Fixture(tmp: tmp, primary: primary, secondary: secondary, state_dir: state_dir,
             claim_path: fp"{state_dir}/claim.json", env: env))
}

proc with_fixture(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let f = fixture(scratch.host_path()?)?
  let outcome = match name {
    "live-claim-blocks-other-worktree-generation" => live_claim_blocks_other(f)
    "generation-in-claiming-worktree-succeeds" => generation_in_claiming_worktree_succeeds(f)
    "stale-claim-is-reported-and-taken-over" => stale_claim_is_reported_and_taken_over(f)
    "dead-process-alone-is-not-stale-while-young" => dead_process_alone_is_not_stale_while_young(f)
    "releasing-claim-lets-other-worktree-proceed" => releasing_claim_lets_other_worktree_proceed(f)
    "release-refuses-other-live-claim-break-removes-it" => release_refuses_other_live_claim_break_removes_it(f)
    "check-mode-is-read-only-and-never-blocked" => check_mode_is_read_only_and_never_blocked(f)
    "recent-corrupt-claim-blocks-and-break-clears-it" => recent_corrupt_claim_blocks_and_break_clears_it(f)
    "status-reports-live-stale-and-empty-without-mutating" => status_reports_live_stale_and_empty_without_mutating(f)
    "repeated-claims-are-idempotent-and-keep-start-time" => repeated_claims_are_idempotent_and_keep_start_time(f)
    "parallel-claimants-are-serialized" => parallel_claimants_are_serialized(f)
    "gate-cannot-start-refuses-write-mode-generation" => gate_cannot_start_refuses_write_mode_generation(f)
    else => { return Err(xsh_test.TestError.Failed(f"unknown fixture case: {name}")) }
  }
  outcome?
  Ok()
}

proc generate(f: Fixture, worktree: Path, args: List[Str] = [], extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  let env = merge(f.env, extra)
  let argv: List[Str] = ["node", fp"{worktree}/tools/policy/generate.ts".display()] + args
  xsh_test.exec(argv, worktree, overlay: env, drop: drop_for(env), limit: 120s)
}

proc claim_cli(f: Fixture, worktree: Path, action: Str, extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  let env = merge(f.env, extra)
  let argv: List[Str] = ["sh", fp"{worktree}/tools/policy/claim.sh".display(), action]
  xsh_test.exec(argv, worktree, overlay: env, drop: drop_for(env), limit: 120s)
}

proc adapter(mode: Str, payload: Str = "", extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  var overlay = xsh_test.single("XSH_MODULE_PATH", fp"{source}/tools/policy".display())
  for {key, value} in extra { overlay[key] = value }
  var argv = [xsh.display(), adapter_file.display(), mode]
  if payload != "" { argv = argv.push(payload) }
  xsh_test.exec(argv, source, overlay: overlay, drop: drop_for(overlay), limit: 60s)
}

proc record_text(worktree: Str, pid: Int, started_ms: Int, record_host: Str,
                 owner: Str = "session:other", branch: Str? = "main") -> Result[Str, Error] {
  let started = time.format_ms(started_ms, "%Y-%m-%dT%H:%M:%S.%3NZ", utc: true)?
  let record = WrittenRecord(schema_version: 1, area: "policy", owner: owner, branch: branch, worktree: worktree,
                             pid: pid, host: record_host, started: started, started_epoch_ms: started_ms)
  Ok(json.encode(record, pretty: true, field_order: ["schema_version", "area", "owner", "branch", "worktree", "pid",
    "host", "started", "started_epoch_ms"])? + "\n")
}

proc write_record(f: Fixture, text: Str) -> Result[Unit, Error] {
  f.state_dir.mkdir(parents: true)?
  f.claim_path.write(text)?
  Ok()
}

proc claim_map(f: Fixture) -> Result[Map[Any], Error] {
  Ok(json.decode(f.claim_path.read_text()?)?.require(Map[Any])?)
}

proc claim_field(f: Fixture, key: Str) -> Result[Str, Error] {
  let fields = claim_map(f)?
  Ok(json.get(fields, [key], "").require(Str)?)
}

proc claim_number(f: Fixture, key: Str) -> Result[Int, Error] {
  let fields = claim_map(f)?
  Ok(json.get(fields, [key], 0).require(Int)?)
}

proc real_worktree(worktree: Path) -> Result[Str, Error] {
  Ok(worktree.resolve()?.display())
}

proc equal(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  xsh_test.same(label, got, want)
}

proc live_claim_blocks_other(f: Fixture) -> Result[Unit, Error] {
  let claimed = claim_cli(f, f.primary, "claim", xsh_test.single("USR_SESSION_ID", "session-alpha"))?
  xsh_test.same_int(f"claim: {claimed.err}", claimed.code, 0)?
  equal("branch", claim_field(f, "branch")?, "main")?
  equal("owner", claim_field(f, "owner")?, "session:session-alpha")?
  xsh_test.expect(claim_number(f, "pid")? > 0, "claim pid is positive")?
  let started = claim_field(f, "started")?
  let blocked = generate(f, f.secondary, [], xsh_test.single("USR_SESSION_ID", "session-beta"))?
  xsh_test.same_int(f"blocked: {blocked.out}\n{blocked.err}", blocked.code, 1)?
  xsh_test.has("conflict", blocked.err, "policy claim held by another live session")?
  xsh_test.has("owner", blocked.err, "session:session-alpha")?
  xsh_test.has("branch", blocked.err, "branch:   main")?
  xsh_test.has("start", blocked.err, started)?
  xsh_test.has("claims", blocked.err, "make policy-claims")?
  xsh_test.has("break", blocked.err, "claim.sh break")?
  xsh_test.lacks("projection", blocked.out, "policy.generated.json")?
  let own = generate(f, f.primary, [], xsh_test.single("USR_SESSION_ID", "session-alpha"))?
  xsh_test.same_int(f"own generation: {own.out}\n{own.err}", own.code, 0)
}

proc generation_in_claiming_worktree_succeeds(f: Fixture) -> Result[Unit, Error] {
  let claimed = claim_cli(f, f.primary, "claim")?
  xsh_test.same_int(f"claim: {claimed.err}", claimed.code, 0)?
  let checked = generate(f, f.primary)?
  xsh_test.same_int(f"generation: {checked.out}\n{checked.err}", checked.code, 0)
}

proc stale_claim_is_reported_and_taken_over(f: Fixture) -> Result[Unit, Error] {
  let dead = dead_pid()?
  let now = time.now()
  let started = now - STALE_BOUND - 60 * 60 * 1000
  write_record(f, record_text(real_worktree(f.primary)?, dead, started, host, "claude-code:abandoned")?)?
  let checked = generate(f, f.secondary, [], xsh_test.single("USR_SESSION_ID", "session-beta"))?
  xsh_test.same_int(f"generation: {checked.out}\n{checked.err}", checked.code, 0)?
  xsh_test.has("takeover", checked.err, "stale claim taken over")?
  xsh_test.has("loud", checked.err, "never silently")?
  xsh_test.has("gone", checked.err, f"pid {dead} is gone")?
  matches("age", checked.err, "exceeds the .* stale bound")?
  equal("worktree", claim_field(f, "worktree")?, real_worktree(f.secondary)?)?
  equal("owner", claim_field(f, "owner")?, "session:session-beta")?
  equal("branch", claim_field(f, "branch")?, "lane-b")
}

proc dead_process_alone_is_not_stale_while_young(f: Fixture) -> Result[Unit, Error] {
  let dead = dead_pid()?
  write_record(f, record_text(real_worktree(f.primary)?, dead, time.now(), host)?)?
  let checked = generate(f, f.secondary)?
  xsh_test.same_int(f"generation: {checked.out}\n{checked.err}", checked.code, 1)?
  matches("within bound", checked.err, "within the .* stale bound")
}

proc releasing_claim_lets_other_worktree_proceed(f: Fixture) -> Result[Unit, Error] {
  xsh_test.same_int("claim", claim_cli(f, f.primary, "claim")?.code, 0)?
  xsh_test.same_int("blocked", generate(f, f.secondary)?.code, 1)?
  let released = claim_cli(f, f.primary, "release")?
  xsh_test.same_int(f"release: {released.err}", released.code, 0)?
  xsh_test.has("released", released.out, "released")?
  let checked = generate(f, f.secondary)?
  xsh_test.same_int(f"generation: {checked.out}\n{checked.err}", checked.code, 0)
}

proc release_refuses_other_live_claim_break_removes_it(f: Fixture) -> Result[Unit, Error] {
  xsh_test.same_int("claim", claim_cli(f, f.primary, "claim",
    xsh_test.single("USR_SESSION_ID", "session-alpha"))?.code, 0)?
  let refused = claim_cli(f, f.secondary, "release")?
  xsh_test.same_int("refused", refused.code, 1)?
  xsh_test.has("conflict", refused.err, "another live session")?
  let broken = claim_cli(f, f.secondary, "break")?
  xsh_test.same_int(f"break: {broken.err}", broken.code, 0)?
  xsh_test.has("broken", broken.out, "broken")?
  xsh_test.has("owner", broken.out, "session:session-alpha")?
  xsh_test.same_int("after break", generate(f, f.secondary)?.code, 0)
}

proc check_mode_is_read_only_and_never_blocked(f: Fixture) -> Result[Unit, Error] {
  xsh_test.same_int("claim", claim_cli(f, f.primary, "claim")?.code, 0)?
  let before = f.claim_path.read_text()?
  let checked = generate(f, f.secondary, ["--check"])?
  xsh_test.same_int(f"check: {checked.out}\n{checked.err}", checked.code, 0)?
  xsh_test.lacks("check stderr", checked.err, "claim")?
  equal("check file", f.claim_path.read_text()?, before)?
  let exported = generate(f, f.secondary, ["--json"])?
  xsh_test.same_int(f"json: {exported.out}\n{exported.err}", exported.code, 0)?
  xsh_test.lacks("json stderr", exported.err, "claim")?
  equal("json file", f.claim_path.read_text()?, before)
}

proc recent_corrupt_claim_blocks_and_break_clears_it(f: Fixture) -> Result[Unit, Error] {
  write_record(f, "{ not json")?
  let blocked = generate(f, f.secondary)?
  xsh_test.same_int("blocked", blocked.code, 1)?
  xsh_test.has("corrupt", blocked.err, "corrupt")?
  xsh_test.has("break", blocked.err, "break")?
  let broken = claim_cli(f, f.secondary, "break")?
  xsh_test.same_int(f"break: {broken.err}", broken.code, 0)?
  xsh_test.same_int("after break", generate(f, f.secondary)?.code, 0)
}

proc status_reports_live_stale_and_empty_without_mutating(f: Fixture) -> Result[Unit, Error] {
  let empty = claim_cli(f, f.primary, "status")?
  xsh_test.same_int("empty", empty.code, 0)?
  xsh_test.has("none", empty.out, "none")?
  xsh_test.same_int("claim", claim_cli(f, f.primary, "claim")?.code, 0)?
  let before = f.claim_path.read_text()?
  let held = claim_cli(f, f.secondary, "status")?
  xsh_test.same_int("held", held.code, 0)?
  xsh_test.has("live", held.out, "held — live")?
  xsh_test.has("branch", held.out, "branch:   main")?
  equal("status read-only", f.claim_path.read_text()?, before)?
  let dead = dead_pid()?
  let started = time.now() - STALE_BOUND - 60 * 60 * 1000
  write_record(f, record_text(real_worktree(f.primary)?, dead, started, host)?)?
  let stale = claim_cli(f, f.secondary, "status")?
  xsh_test.same_int("stale", stale.code, 0)?
  xsh_test.has("stale head", stale.out, "held — stale")?
  xsh_test.has("gone", stale.out, f"pid {dead} is gone")
}

proc repeated_claims_are_idempotent_and_keep_start_time(f: Fixture) -> Result[Unit, Error] {
  xsh_test.same_int("claim", claim_cli(f, f.primary, "claim")?.code, 0)?
  let first = f.claim_path.read_text()?
  let again = claim_cli(f, f.primary, "claim")?
  xsh_test.same_int(f"again: {again.err}", again.code, 0)?
  xsh_test.has("already", again.out, "already held")?
  equal("same record", f.claim_path.read_text()?, first)
}

proc run_code(status: Status) -> Result[Int, Error] {
  if status.signaled() { return Ok(0 - status.signal_number()?) }
  Ok(status.exit_code()?)
}

proc parallel_claimants_are_serialized(f: Fixture) -> Result[Unit, Error] {
  let worktrees = [f.primary, f.secondary]
  var children: List[ProcessHandle] = []
  defer { for child in children { child.cancel("KILL")? } }
  for index in range(2) {
    let worktree = worktrees[index]
    let env = merge(f.env, xsh_test.single("USR_SESSION_ID", f"parallel-{index}"))
    let environment = {key: bytes.from_text(value) for {key, value} in env}
    let argv: List[Str] = ["sh", fp"{worktree}/tools/policy/claim.sh".display(), "claim"]
    children = children.push(spawn process.command_argv("sh", argv, cwd: worktree, env: environment,
                                                        stdin: p"/dev/null", stdout: fp"{f.tmp}/out-{index}",
                                                        stderr: fp"{f.tmp}/err-{index}")?)
  }
  var codes: List[Int] = []
  for index in range(2) {
    let status = xsh_test.reaped([children[index]], 120s)?
    codes = codes.push(run_code(status)?)
  }
  var winner = -1
  for index in range(2) {
    if codes[index] == 0 { winner = index }
  }
  xsh_test.expect(winner >= 0, f"no winner: {json.encode(codes)?}")?
  let loser = 1 - winner
  xsh_test.same_int("one winner", [code for code in codes if code == 0].len(), 1)?
  xsh_test.same_int("one loser", [code for code in codes if code == 1].len(), 1)?
  let loser_err = fp"{f.tmp}/err-{loser}".read_text()?
  xsh_test.has("conflict", loser_err, "policy claim held by another live session")?
  xsh_test.has("winner owner", loser_err, f"parallel-{winner}")?
  equal("held worktree", claim_field(f, "worktree")?, real_worktree(worktrees[winner])?)?
  xsh_test.same_int("loser blocked", generate(f, worktrees[loser])?.code, 1)?
  xsh_test.same_int(f"winner allowed: {worktrees[winner]}", generate(f, worktrees[winner])?.code, 0)
}

proc gate_cannot_start_refuses_write_mode_generation(f: Fixture) -> Result[Unit, Error] {
  let projection = fp"{f.primary}/tools/policy/policy.generated.json"
  let before = projection.read_bytes()?
  fp"{f.primary}/tools/policy/claim.sh".unlink()?
  let checked = generate(f, f.primary)?
  xsh_test.same_int(f"refuse: {checked.out}\n{checked.err}", checked.code, 1)?
  xsh_test.has("message", checked.err, "policy claim gate could not start")?
  xsh_test.same("no output", checked.out, "")?
  xsh_test.expect(projection.read_bytes()? == before, "projection changed while gate was unavailable")?
  Ok()
}

proc evaluate_record(record: Str, now: Int, bound: Int) -> Result[VerdictLike, Error] {
  let request = EvaluateRequest(record: record, now: now, bound: bound)
  let result = adapter("evaluate", json.encode(request)?)?
  xsh_test.same_int(f"evaluate: {result.err}", result.code, 0)?
  Ok(json.decode(result.out)?.require(VerdictLike)?)
}

proc parse_reply(text: Str) -> Result[ParseReply, Error] {
  let result = adapter("parse-record", text)?
  xsh_test.same_int(f"parse: {result.err}", result.code, 0)?
  let decoded = json.decode(result.out)?.require(Map[Any])?
  if "error" in decoded {
    let detail = json.get(decoded, ["error"], "").require(Str)?
    return Ok(ParseReply(ok: false, error: detail, record: decoded))
  }
  Ok(ParseReply(ok: true, error: "", record: decoded))
}

proc live_process_alone_keeps_claim_live_beyond_bound() -> Result[Unit, Error] {
  let now = time.now()
  let old = now - STALE_BOUND - 60 * 60 * 1000
  let current = process.current_pid()?
  let live = evaluate_record(record_text(real_worktree(source)?, current, old, host)?, now, STALE_BOUND)?
  xsh_test.expect(!live.stale and live.alive, f"live old record: {json.encode(live)?}")?
  let dead_pid_value = dead_pid()?
  let dead = evaluate_record(record_text(real_worktree(source)?, dead_pid_value, old, host)?, now, STALE_BOUND)?
  xsh_test.expect(dead.stale and !dead.alive, f"dead old record: {json.encode(dead)?}")?
  let young = evaluate_record(record_text(real_worktree(source)?, dead_pid_value, now, host)?, now, STALE_BOUND)?
  xsh_test.expect(!young.stale and !young.alive, f"dead young record: {json.encode(young)?}")?
  let foreign = evaluate_record(record_text(real_worktree(source)?, current, now, "another-host")?, now, STALE_BOUND)?
  xsh_test.expect(!foreign.stale and !foreign.alive and !foreign.host_matches, f"foreign young record: {json.encode(foreign)?}")?
  xsh_test.has("foreign reason", foreign.reasons.join(separator: "\n"), "recorded host another-host is not this host")?
  let foreign_old = evaluate_record(record_text(real_worktree(source)?, current, old, "another-host")?, now, STALE_BOUND)?
  xsh_test.expect(foreign_old.stale and !foreign_old.alive, f"foreign old record: {json.encode(foreign_old)?}")?
  let alive_run = adapter("pid-alive", f"{current}")?
  xsh_test.same("alive pid", alive_run.out.trim(), "true")?
  let dead_run = adapter("pid-alive", f"{dead_pid_value}")?
  xsh_test.same("dead pid", dead_run.out.trim(), "false")
}

proc gate_degrades_outside_git_without_blocking() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let tmp = scratch.host_path()?
  let nogit = fp"{tmp}/nogit"
  nogit.mkdir()?
  let env = merge(base_env(tmp), xsh_test.single("GIT_CEILING_DIRECTORIES", tmp.display()))
  let checked = xsh_test.exec(["sh", fp"{source}/tools/policy/claim.sh".display(), "gate", nogit.display()], tmp,
                              overlay: env, drop: drop_for(env), limit: 120s)?
  xsh_test.same_int(f"gate: {checked.err}", checked.code, 0)?
  let reply = json.decode(checked.out)?.require(GateReply)?
  xsh_test.expect(reply.proceed, f"gate blocked outside Git: {checked.out}")?
  let notices = reply.notices ?? []
  xsh_test.has("skip notice", notices.join(separator: "\n"), "policy claim check skipped")
}

pure shell_row(pid: Int, ppid: Int, command: Str) -> Str {
  f"  {pid} {ppid} {command}\n"
}

proc session_pid(ps_output: Str, start_pid: Int) -> Result[Int, Error] {
  let request = SessionRequest(ps_output: ps_output, start_pid: start_pid)
  let result = adapter("session-pid", json.encode(request)?)?
  xsh_test.same_int(f"session pid: {result.err}", result.code, 0)?
  result.out.trim().parse_int()
}

proc session_pid_tables() -> Result[Unit, Error] {
  let digest = "a4e65e170d4144d0b811db93de32e0640d46562e4268758a44078416871cdbe3"
  var harnessed = shell_row(1, 0, "/sbin/launchd")
  harnessed += shell_row(50, 1, "/usr/sbin/sshd")
  harnessed += shell_row(100, 50, "node /opt/pi/bin/pi.mjs")
  harnessed += shell_row(200, 100, "sh -c make policy-claim")
  harnessed += shell_row(300, 200, "make policy-claim")
  harnessed += shell_row(400, 300, "sh -c sh tools/policy/claim.sh claim")
  harnessed += shell_row(500, 400, "sh tools/policy/claim.sh claim")
  harnessed += shell_row(600, 500, f"{digest} tools/policy/claim.xsh claim")
  xsh_test.same_int("harnessed xsh", session_pid(harnessed, 600)?, 100)?
  xsh_test.same_int("harnessed launcher", session_pid(harnessed, 500)?, 100)?
  xsh_test.same_int("harnessed transient shell", session_pid(harnessed, 400)?, 100)?
  var interactive = shell_row(1, 0, "/sbin/launchd")
  interactive += shell_row(100, 1, "-zsh")
  interactive += shell_row(300, 100, "make policy-claim")
  interactive += shell_row(400, 300, "sh -c sh tools/policy/claim.sh claim")
  interactive += shell_row(500, 400, "xsh tools/policy/claim.xsh claim")
  xsh_test.same_int("interactive", session_pid(interactive, 500)?, 100)?
  var direct = shell_row(1, 0, "/sbin/launchd")
  direct += shell_row(100, 1, "zsh")
  direct += shell_row(500, 100, "xsh tools/policy/claim.xsh claim")
  xsh_test.same_int("direct", session_pid(direct, 500)?, 100)?
  xsh_test.same_int("direct shell", session_pid(direct, 100)?, 100)?
  var generator = shell_row(1, 0, "/sbin/launchd")
  generator += shell_row(100, 1, "node /opt/pi/bin/pi.mjs")
  generator += shell_row(200, 100, "sh -c make generate")
  generator += shell_row(300, 200, "make generate")
  generator += shell_row(400, 300, "node tools/policy/generate.ts")
  generator += shell_row(500, 400, f"{digest} tools/policy/claim.xsh gate")
  xsh_test.same_int("generator gate", session_pid(generator, 500)?, 100)?
  var direct_generator = shell_row(1, 0, "/sbin/launchd")
  direct_generator += shell_row(100, 1, "zsh")
  direct_generator += shell_row(400, 100, "node tools/policy/generate.ts")
  direct_generator += shell_row(500, 400, "xsh tools/policy/claim.xsh gate")
  xsh_test.same_int("direct generator", session_pid(direct_generator, 500)?, 100)?
  Ok()
}

proc owner_identity_cases() -> Result[Unit, Error] {
  let first = adapter("owner", "", xsh_test.single("USR_SESSION_ID", "abc 123"))?
  xsh_test.same_int(f"owner1: {first.err}", first.code, 0)?
  xsh_test.same("USR_SESSION_ID", first.out.trim(), "session:abc 123")?
  let second = adapter("owner", "", xsh_test.single("CLAUDE_CODE_SESSION_ID", "xyz"))?
  xsh_test.same_int("owner2", second.code, 0)?
  xsh_test.same("CLAUDE_CODE_SESSION_ID", second.out.trim(), "claude-code:xyz")?
  let third = adapter("owner", "", xsh_test.single("PI_SESSION_ID", "p"))?
  xsh_test.same_int("owner3", third.code, 0)?
  xsh_test.same("PI_SESSION_ID", third.out.trim(), "pi:p")?
  let fourth = adapter("owner", "")?
  xsh_test.same_int("owner4", fourth.code, 0)?
  matches("fallback", fourth.out.trim(), "^.+@.+$")
}

proc claim_record_validation() -> Result[Unit, Error] {
  let valid = record_text("/nonexistent", dead_pid()?, 1000000000000, host)?
  let good = parse_reply(valid)?
  xsh_test.expect(good.ok, f"valid record rejected: {good.error}")?
  equal("valid owner", json.get(good.record, ["owner"], "").require(Str)?, "session:other")?
  var fields = json.decode(valid)?.require(Map[Any])?
  let bad_cases: List[List[Any]] = [
    ["schema_version", 2], ["area", "other"], ["owner", ""], ["pid", -1], ["pid", "x"],
    ["started_epoch_ms", 0], ["branch", 3], ["worktree", ""],
  ]
  for pair in bad_cases {
    var copy = fields
    copy[pair[0].require(Str)?] = pair[1]
    let reply = parse_reply(json.encode(copy)?)?
    xsh_test.expect(!reply.ok, f"{json.encode(pair)?} was accepted")?
    xsh_test.has("message", reply.error, "claim")
  }
  let broken = parse_reply("{")?
  xsh_test.expect(!broken.ok and broken.error != "", f"malformed JSON accepted: {json.encode(broken)?}")?
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "fixture-live-claim-blocks-other-worktree-generation" => with_fixture("live-claim-blocks-other-worktree-generation")
    "fixture-generation-in-claiming-worktree-succeeds" => with_fixture("generation-in-claiming-worktree-succeeds")
    "fixture-stale-claim-is-reported-and-taken-over" => with_fixture("stale-claim-is-reported-and-taken-over")
    "fixture-dead-process-alone-is-not-stale-while-young" => with_fixture("dead-process-alone-is-not-stale-while-young")
    "fixture-releasing-claim-lets-other-worktree-proceed" => with_fixture("releasing-claim-lets-other-worktree-proceed")
    "fixture-release-refuses-other-live-claim-break-removes-it" => with_fixture("release-refuses-other-live-claim-break-removes-it")
    "fixture-check-mode-is-read-only-and-never-blocked" => with_fixture("check-mode-is-read-only-and-never-blocked")
    "fixture-recent-corrupt-claim-blocks-and-break-clears-it" => with_fixture("recent-corrupt-claim-blocks-and-break-clears-it")
    "fixture-status-reports-live-stale-and-empty-without-mutating" => with_fixture("status-reports-live-stale-and-empty-without-mutating")
    "fixture-repeated-claims-are-idempotent-and-keep-start-time" => with_fixture("repeated-claims-are-idempotent-and-keep-start-time")
    "fixture-parallel-claimants-are-serialized" => with_fixture("parallel-claimants-are-serialized")
    "fixture-gate-cannot-start-refuses-write-mode-generation" => with_fixture("gate-cannot-start-refuses-write-mode-generation")
    "live-process-alone-keeps-claim-live-beyond-the-age-bound" => live_process_alone_keeps_claim_live_beyond_bound()
    "generator-gate-degrades-outside-a-git-worktree" => gate_degrades_outside_git_without_blocking()
    "session-pid-detection-skips-transient-shells-make-launcher-xsh-and-node" => session_pid_tables()
    "owner-identity-prefers-session-variables-and-falls-back" => owner_identity_cases()
    "claim-record-validation-rejects-malformed-records" => claim_record_validation()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "fixture-live-claim-blocks-other-worktree-generation",
  "fixture-generation-in-claiming-worktree-succeeds",
  "fixture-stale-claim-is-reported-and-taken-over",
  "fixture-dead-process-alone-is-not-stale-while-young",
  "fixture-releasing-claim-lets-other-worktree-proceed",
  "fixture-release-refuses-other-live-claim-break-removes-it",
  "fixture-check-mode-is-read-only-and-never-blocked",
  "fixture-recent-corrupt-claim-blocks-and-break-clears-it",
  "fixture-status-reports-live-stale-and-empty-without-mutating",
  "fixture-repeated-claims-are-idempotent-and-keep-start-time",
  "fixture-parallel-claimants-are-serialized",
  "fixture-gate-cannot-start-refuses-write-mode-generation",
  "live-process-alone-keeps-claim-live-beyond-the-age-bound",
  "generator-gate-degrades-outside-a-git-worktree",
  "session-pid-detection-skips-transient-shells-make-launcher-xsh-and-node",
  "owner-identity-prefers-session-variables-and-falls-back",
  "claim-record-validation-rejects-malformed-records",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
