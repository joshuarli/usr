##! Provider credentials, the OpenRouter admission gate, the contributor rule and the worker environment, against fixture commands and a loopback server.

use xsh_test

type Answer = {status: Int, body: Str}
type Seen = {path: Str, authorization: Str}
type Funded = {changes: Map[Any], budget: Float}
type Refused = {answers: List[Answer], message: Str}
type Gate = {ran: xsh_test.Run, seen: List[Seen]}

const CASES = [
  "direct-key-requires-unlocked-vault",
  "keys-come-from-the-environment-or-the-vault", "the-opencode-login-is-reused", "the-gate-admits-a-funded-key", "the-gate-refuses-everything-else",
  "the-key-goes-only-to-the-key-check", "a-repository-can-refuse-contributor-models", "workers-get-no-coordinator-authority", "only-a-chatgpt-login-counts",
]
const ROUTER_KEY = "sk-or-v1-test-key-value"
const MODEL = "deepseek/deepseek-v4.1-flash-1214"
const NAMES = ["OPENROUTER_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY", "OPENCODE_API_KEY", "USR_CONTRIBUTOR_MODE", "USR_BRIDGE_PARENT_ID", "GIT_DIR", "GIT_WORK_TREE"]
const PROBE = r"""use provider_access as access

match args[0] {
  "direct" => print (access.direct_key() == "sk-fixture")
  "keys" => print (json.encode({openrouter: access.openrouter_key(), token_pass: access.token_pass_key(), opencode: access.opencode_key()})?)
  "gate" => print (json.encode(access.openrouter_preflight(if args.len() > 2 { args[2] } else { null }, url: args[1])?)?)
  "contributor" => print access.contributor_allowed(fp"{args[1]}")
  "model" => print access.contributor_model(args[1])
  "environment" => print (json.encode({name: value.decode_lossy() for {key: name, value} in access.worker_environment()?})?)
  "codex" => print access.codex_signed_in()
  else => exit 2
}
"""

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
let bin = fp"{temp}/bin"

proc command(name: Str, text: Str) -> Result[Unit, Error] {
  xsh_test.write_exec(bin / name, "#!/bin/sh\n" + text)
}

proc words(given: List[Str]) -> Result[List[Str], Error] {
  Ok([applet.current_exe()?.display(), f"{temp}/probe.xsh", @given])
}

pure setting(overlay: Map[Str]) -> Map[Str] {
  var variables = overlay
  variables["XSH_MODULE_PATH"] = f"{source}/tools/subagent-bridge/src:{source}/tools/policy"
  variables["PATH"] = f"{bin}:/usr/bin:/bin"
  variables
}

proc probe(given: List[Str], overlay: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(words(given)?, temp, overlay: setting(overlay), drop: [name for name in NAMES if name not in overlay])
}

proc shows(label: Str, given: List[Str], want: Str, overlay: Map[Str] = {}) -> Result[Unit, Error] {
  let ran = probe(given, overlay:)?
  xsh_test.same_int(f"{label}: {ran.err}", ran.code, 0)?
  xsh_test.same(label, ran.out.trim(), want)
}

proc keys_come_from_the_environment_or_the_vault() -> Result[Unit, Error] {
  command("opencode", "exit 1\n")?
  command("vault", "exit 1\n")?
  let none = r"""{"opencode":null,"openrouter":null,"token_pass":null}"""
  shows("no vault entry", ["keys"], none)?
  shows("a general gateway key", ["keys"], none, overlay: {AI_GATEWAY_API_KEY: "metered"})?
  shows("malformed keys", ["keys"], none, overlay: {OPENROUTER_API_KEY: "not-a-key", VERCEL_TOKEN_PASS_API_KEY: "two words"})?
  shows("a key that is too long", ["keys"], none, overlay: {OPENROUTER_API_KEY: "sk-or-v1-" + "a".repeat(5000)?})?
  shows("the environment", ["keys"], r"""{"opencode":"oc","openrouter":"sk-or-v1-a_b-1","token_pass":"tp"}""",
        overlay: {OPENROUTER_API_KEY: "sk-or-v1-a_b-1", VERCEL_TOKEN_PASS_API_KEY: "tp", OPENCODE_API_KEY: "oc"})?
  command("vault", "[ \"$1\" = get ] || exit 9\ncase $2 in OPENROUTER_API_KEY) echo sk-or-v1-stored ;; VERCEL_TOKEN_PASS_API_KEY) echo stored ;; esac\n")?
  shows("the vault", ["keys"], r"""{"opencode":null,"openrouter":"sk-or-v1-stored","token_pass":"stored"}""")?
  command("vault", "echo secret-on-stderr >&2; printf 'one\\ntwo\\n'\n")?
  let ran = probe(["keys"])?
  xsh_test.same("more than one line", ran.out.trim(), none)?
  xsh_test.lacks("the vault's error text", ran.err, "secret-on-stderr")?
  command("vault", "sleep 20\n")?
  let before = time.monotonic()?
  shows("a vault that waits", ["keys"], r"""{"opencode":null,"openrouter":"sk-or-v1-a","token_pass":null}""", overlay: {OPENROUTER_API_KEY: "sk-or-v1-a"})?
  xsh_test.expect(time.monotonic()? - before < 19000000000, "the vault is given up after its limits")
}

proc the_opencode_login_is_reused() -> Result[Unit, Error] {
  command("vault", "exit 1\n")?
  let cases = [
    [r"""[{"integrationID":"opencode","active":false,"value":{"type":"oauth","access":"old"}},{"integrationID":"opencode","active":true,"value":{"type":"oauth","access":"live"}}]""", "live"],
    [r"""[{"integrationID":"other","active":true,"value":{"type":"oauth","access":"other"}}]""", ""],
    [r"""[{"integrationID":"opencode","active":true,"value":{"type":"api","access":"api"}}]""", ""],
    [r"""[{"integrationID":"opencode","active":true,"value":{"type":"oauth","access":""}}]""", ""],
    [r"""[null,7,{"integrationID":"opencode","active":true}]""", ""], [r"""{"access":"live"}""", ""], ["not json", ""],
  ]
  for entry in cases {
    command("opencode", f"[ \"$1 $2\" = 'auth export' ] || exit 9\ncat <<'LOGINS'\n{entry[0]}\nLOGINS\n")?
    let access = if entry[1] == "" { null } else { entry[1] }
    shows(entry[0], ["keys"], json.encode({openrouter: null, token_pass: null, opencode: access})?)?
  }
}

proc read_head(conn: TcpConnection) -> Result[Str, Error] {
  var head = b""
  while !head.decode_lossy().ends_with("\r\n\r\n") {
    let more = conn.recv(8192, timeout: 10s)?
    return Err(xsh_test.TestError.Failed("a request ended early")) when more.is_empty()
    head = bytes.concat([head, more])
  }
  head.utf8()
}

proc answer(conn: TcpConnection, reply: Answer) -> Result[Seen, Error] {
  let lines = read_head(conn)?.split("\r\n")
  let sent = [line for line in lines if line.lower().starts_with("authorization:")]
  let body = bytes.from_text(reply.body)
  let head = f"HTTP/1.1 {reply.status} Fixture\r\ncontent-type: application/json\r\nlocation: /elsewhere\r\ncontent-length: {body.len()}\r\nconnection: close\r\n\r\n"
  conn.send(bytes.concat([bytes.from_text(head), body]), timeout: 10s)?
  conn.close()?
  Ok(Seen(path: lines[0].split(" ")[1], authorization: if sent.len() == 0 { "" } else { sent[0]["authorization:".count_chars()..].trim() }))
}

# Runs the gate against a server that gives each answer once.
proc gate(answers: List[Answer], key: Str = ROUTER_KEY) -> Result[Gate, Error] {
  let listener = net.listen("127.0.0.1", 0)?
  defer { listener.close()? }
  let out = fp"{temp}/gate.out"
  let err = fp"{temp}/gate.err"
  let given = words(["gate", f"http://127.0.0.1:{listener.port}/api/v1", @if key == "" { [] } else { [key] }])?
  let variables = {name: bytes.from_text(value) for {key: name, value} in setting({})}
  let child = spawn process.command_argv(given[0], given, cwd: temp, env: variables, stdin: p"/dev/null", stdout: out, stderr: err)?
  var seen: List[Seen] = []
  var code: Int? = null
  while code == null {
    match listener.accept(timeout: 20ms) {
      Ok(conn) => {
        let reply = if seen.len() < answers.len() { answers[seen.len()] } else { Answer(status: 500, body: "") }
        seen += [answer(conn, reply)?]
      }
      Err(NetError.Timeout {..}) => {}
      Err(failure) => { return Err(failure) }
    }
    if let ended = process.wait_timeout([child], 1ms)? { code = ended.status.exit_code()? }
  }
  Ok(Gate(ran: xsh_test.Run(code: code ?? -1, out: out.read_text()?, err: err.read_text()?), seen:))
}

proc inventory(entries: List[Any]) -> Result[Answer, Error] {
  Ok(Answer(status: 200, body: json.encode({data: entries})?))
}

proc eligible() -> Result[Answer, Error] {
  inventory([{model_id: "other/model", safety_retention: false}, {model_id: MODEL, safety_retention: false}, {model_id: MODEL, safety_retention: true}])
}

pure key_fields() -> Map[Any] {
  {is_management_key: false, is_provisioning_key: false, expires_at: "2099-01-15T00:00:00.000Z", limit_remaining: 10, effective_budget: {remaining_usd: 2.5}}
}

proc key_answer(changes: Map[Any]) -> Result[Answer, Error] {
  var key = key_fields()
  for {key: name, value} in changes { key[name] = value }
  Ok(Answer(status: 200, body: json.encode({data: key})?))
}

proc the_gate_admits_a_funded_key() -> Result[Unit, Error] {
  let cases: List[Funded] = [
    Funded(changes: {}, budget: 2.5), Funded(changes: {effective_budget: {remaining_usd: 10}}, budget: 10.0),
    Funded(changes: {effective_budget: null}, budget: 10.0), Funded(changes: {expires_at: "2099-01-15T00:00:00+00:00"}, budget: 2.5),
  ]
  for {changes, budget} in cases {
    let found = gate([eligible()?, key_answer(changes)?])?
    xsh_test.same_int(found.ran.err, found.ran.code, 0)?
    let state = json.decode(found.ran.out)?.require(Map[Any])?
    xsh_test.same("endpoints", json.encode(state["zdrEndpoints"])?, "1")?
    xsh_test.expect(state["limitRemainingUsd"].require(Float)? == budget, f"expected a budget of {budget}, got {found.ran.out}")?
  }
}

proc the_gate_refuses_everything_else() -> Result[Unit, Error] {
  let refusals = [
    Refused(answers: [Answer(status: 500, body: "{}")], message: "ZDR inventory request failed (HTTP 500)"),
    Refused(answers: [Answer(status: 302, body: "{}"), eligible()?], message: "ZDR inventory request failed (HTTP 302)"),
    Refused(answers: [Answer(status: 200, body: "null")], message: "ZDR inventory response is malformed"),
    Refused(answers: [Answer(status: 200, body: r"""{"nope":true}""")], message: "ZDR inventory response is malformed"),
    Refused(answers: [inventory([{id: MODEL, endpoints: [{safety_retention: false}]}])?], message: "ZDR inventory response is malformed"),
    Refused(answers: [inventory([])?], message: "No ZDR endpoint with Safety Retention disabled serves"),
    Refused(answers: [inventory([{model_id: MODEL, safety_retention: true}, {model_id: MODEL}])?], message: "No ZDR endpoint"),
    Refused(answers: [inventory([{model_id: "deepseek/deepseek-v4.1-flash", safety_retention: false}])?], message: "No ZDR endpoint"),
    Refused(answers: [eligible()?, Answer(status: 401, body: "{}")], message: "key metadata request failed (HTTP 401)"),
    Refused(answers: [eligible()?, Answer(status: 307, body: "{}"), key_answer({})?], message: "key metadata request failed (HTTP 307)"),
    Refused(answers: [eligible()?, Answer(status: 200, body: "[]")], message: "key metadata response is malformed"),
    Refused(answers: [eligible()?, key_answer({is_management_key: true})?], message: "management/provisioning keys"),
    Refused(answers: [eligible()?, key_answer({is_provisioning_key: true})?], message: "management/provisioning keys"),
    Refused(answers: [eligible()?, key_answer({expires_at: "2026-01-01T00:00:00.000Z"})?], message: "expired or carries no expiry"),
    Refused(answers: [eligible()?, key_answer({expires_at: null})?], message: "expired or carries no expiry"),
    Refused(answers: [eligible()?, key_answer({expires_at: "2099-13-45T00:00:00Z"})?], message: "expired or carries no expiry"),
    Refused(answers: [eligible()?, key_answer({effective_budget: {remaining_usd: 0}})?], message: "no verified remaining budget"),
    Refused(answers: [eligible()?, key_answer({effective_budget: {remaining_usd: -1.5}})?], message: "no verified remaining budget"),
    Refused(answers: [eligible()?, key_answer({effective_budget: null, limit_remaining: "10"})?], message: "no verified remaining budget"),
  ]
  for refusal in refusals {
    let found = gate(refusal.answers)?
    xsh_test.expect(found.ran.code != 0 and found.ran.out == "", f"admitted although {refusal.message}: {found.ran.out}")?
    xsh_test.has("refusal", found.ran.err, refusal.message)?
    xsh_test.lacks("refusal", found.ran.err, ROUTER_KEY)?
  }
  let garbled = gate([Answer(status: 200, body: "<html>")])?
  xsh_test.expect(garbled.ran.code != 0, "admitted on text that is not JSON")?
  let keyless = gate([], key: "")?
  xsh_test.has("no key", keyless.ran.err, "vault set OPENROUTER_API_KEY")?
  xsh_test.same_int("requests without a key", keyless.seen.len(), 0)
}

proc the_key_goes_only_to_the_key_check() -> Result[Unit, Error] {
  let found = gate([eligible()?, key_answer({})?])?
  xsh_test.same("requests", json.encode(found.seen)?, json.encode([Seen(path: "/api/v1/endpoints/zdr", authorization: ""),
                Seen(path: "/api/v1/auth/key", authorization: f"Bearer {ROUTER_KEY}")])?)
}

proc a_repository_can_refuse_contributor_models() -> Result[Unit, Error] {
  let root = fp"{temp}/repository"
  let linked = fp"{root}/.work/wt/worker"
  root.mkdir()?
  for argv in [["init", "-q", "."], ["-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "--allow-empty", "-m", "start"],
               ["worktree", "add", "-q", linked.display()]] {
    let ran = xsh_test.exec(["git", @argv], root, drop: NAMES)?
    xsh_test.same_int(ran.err, ran.code, 0)?
  }
  shows("a linked worktree", ["contributor", linked.display()], "true")?
  shows("the operator's refusal", ["contributor", linked.display()], "false", overlay: {USR_CONTRIBUTOR_MODE: "deny"})?
  shows("no repository", ["contributor", "/"], "false")?
  shows("no directory", ["contributor", f"{temp}/missing"], "false")?
  fp"{linked}/.agents".mkdir()?
  fp"{linked}/.agents/no-contributor".write("")?
  shows("a marker in the worktree only", ["contributor", linked.display()], "true")?
  fp"{root}/.agents".mkdir()?
  fp"{root}/.agents/no-contributor".write("")?
  shows("the repository's marker", ["contributor", linked.display()], "false")?
  shows("a contributor model", ["model", "meta/Muse-spark-1.3-Contributor"], "true")?
  shows("another model", ["model", "deepseek-v4.1-flash"], "false")
}

proc workers_get_no_coordinator_authority() -> Result[Unit, Error] {
  let ran = probe(["environment"], overlay: {USR_BRIDGE_PARENT_ID: "claude:coordinator", OPENCODE_API_KEY: "fixture-provider-key"})?
  xsh_test.same_int(ran.err, ran.code, 0)?
  let given = json.decode(ran.out)?.require(Map[Str])?
  xsh_test.expect("USR_BRIDGE_PARENT_ID" not in given and "XSH_MODULE_PATH" not in given, "a worker inherits the bridge's own variables")?
  xsh_test.same("the worker marker", given.get("USR_SCOPED_WORKER") ?? "", "1")?
  xsh_test.same("a provider setting", given.get("OPENCODE_API_KEY") ?? "", "fixture-provider-key")
}

proc only_a_chatgpt_login_counts() -> Result[Unit, Error] {
  let cases = [
    {script: "echo 'Logged in using ChatGPT' >&2", want: "true"}, {script: "echo 'Logged in using ChatGPT'", want: "true"},
    {script: "echo 'Logged in using an API key'", want: "false"}, {script: "echo 'Logged in using ChatGPT'; exit 1", want: "false"},
    {script: r"""[ -z "${OPENAI_API_KEY+x}${CODEX_API_KEY+x}" ] && echo 'Logged in using ChatGPT'""", want: "true"},
    {script: "sleep 20", want: "false"},
  ]
  for entry in cases {
    command("codex", f"[ \"$1 $2\" = 'login status' ] || exit 9\n{entry.script}\n")?
    shows(entry.script, ["codex"], entry.want, overlay: {OPENAI_API_KEY: "a", CODEX_API_KEY: "b"})?
  }
  xsh_test.write_exec(bin / "codex", "#!/nonexistent/interpreter\n")?
  shows("a Codex command that cannot start", ["codex"], "false")
}

proc direct_key() -> Result[Unit, Error] {
  let inherited: Map[Str] = {CODEX_API_KEY: "sk-fixture", OPENAI_API_KEY: "sk-ambient", NODE_OPTIONS: "forbidden"}
  for response in ["exit 1", "printf 'sk-fixture'; exit 1", "printf 'malformed'", "printf 'sk-pi-codex-api-placeholder'"] {
    command("vault", response)?
    shows(response, ["direct"], "false", overlay: inherited)?
  }
  command("vault", r"""[ "$*" = 'get CODEX_API_KEY' ] && [ -z "$CODEX_API_KEY$OPENAI_API_KEY$NODE_OPTIONS" ] || exit 1
printf 'sk-fixture\n'
""")?
  shows("vault only", ["direct"], "true", overlay: inherited)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "direct-key-requires-unlocked-vault" => direct_key()
    "keys-come-from-the-environment-or-the-vault" => keys_come_from_the_environment_or_the_vault()
    "the-opencode-login-is-reused" => the_opencode_login_is_reused()
    "the-gate-admits-a-funded-key" => the_gate_admits_a_funded_key()
    "the-gate-refuses-everything-else" => the_gate_refuses_everything_else()
    "the-key-goes-only-to-the-key-check" => the_key_goes_only_to_the_key_check()
    "a-repository-can-refuse-contributor-models" => a_repository_can_refuse_contributor_models()
    "workers-get-no-coordinator-authority" => workers_get_no_coordinator_authority()
    "only-a-chatgpt-login-counts" => only_a_chatgpt_login_counts()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

bin.mkdir()?
fp"{temp}/probe.xsh".write(PROBE)?
let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
