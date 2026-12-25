##! Starting, resuming and stopping FX workers from a copied checkout, with a fake FX command that the copy's policy pins.

use bridge_checkout
use xsh_test

type Lab = {root: Path, checkout: Path, work: Path, logs: Path}

const CASES = [
  "a-writer-runs-pinned-and-resumes", "a-scout-gets-no-shell", "an-unapproved-hook-starts-nothing", "a-changed-continuation-is-refused",
  "a-session-saved-without-the-hook-resumes", "only-the-pinned-runtime-is-available", "a-supervisor-that-is-switched-off-starts-nothing", "a-gateway-key-stays-in-a-private-file", "fx-sees-no-credential-of-the-caller",
  "a-worktree-outside-home-is-refused", "a-repository-can-refuse-contributor-models", "a-planned-run-records-its-pid", "a-cancelled-run-resumes", "cancel-needs-a-proven-process",
]
const PROBE = r"""use fx_run
use fx_worker
use host_admission as admission
use process_table
use session_record

type Given = {directory: Str, logs: Str, provider: Str, model: Str, effort: Str, runtime: Str, read_only: Bool, resume: Str?, output: Str?}

let given = json.decode(args[1])?.require(Given)?
let target = session_record.Target(executor: .Fx, provider: given.provider, model: given.model, effort: given.effort, runtime: given.runtime)
let planned = if let output = given.output { admission.Planned(output:, errors: f"{output}.err", started_at: "2026-01-02T03:04:05.000Z") } else { null }
let request = fx_worker.Request(directory: fp"{given.directory}", logs: fp"{given.logs}", prompt: "do work", target:, read_only: given.read_only, resume: given.resume, planned:)
let ran: process_table.Run? = if args.len() > 2 { json.decode(args[2])?.require(process_table.Run)? } else { null }
match args[0] {
  "start" => match fx_worker.start(request) {
    Ok(run_) => print (json.encode(run_)?)
    Err(failure) => print (json.encode({refused: failure.message, unapproved: failure is fx_worker.FxError.NotApproved})?)
  }
  "preflight" => match fx_worker.preflight_resume(request) {
    Ok(_) => print "ok"
    Err(failure) => print (failure.message)
  }
  "available" => print (fx_worker.available(target))
  "outcome" => print (json.encode(fx_run.outcome(ran.require()?, target))?)
  "token" => print (fx_run.continuation(ran.require()?, target)? ?? "")
  "cancel" => print (fx_worker.cancel(ran.require()?, fp"{given.directory}"))
  else => exit 2
}
"""
const FAKE = r"""#!/bin/sh
here='ROOT'
mode=$(cat "$here/mode")
case "$1" in
  --version) echo 0.0.21; exit 0 ;;
  hook) [ "$mode" != unapproved ] || { echo "not trusted" >&2; exit 1; }; printf '%s\n' "$*" "$PWD" >"$FX_HOME/hooks-trust.json"; exit 0 ;;
esac
printf '%s\n' "$@" >"$here/args"
env >"$here/env"
while [ "$#" -gt 0 ]; do
  case "$1" in --provider) FIXTURE_PROVIDER=$2 ;; --model) FIXTURE_MODEL=$2 ;; --log-file) log=$2 ;; esac
  shift
done
export FIXTURE_PROVIDER FIXTURE_MODEL
exec sh 'FIXTURE' "$mode" "$log" "$FX_HOME"
"""
const FX_SHELL = rx"(FxTarget\([^)]*shell: \x22)[^\x22]*"
const DIGEST = rx"(binarySha256: \x22)[0-9a-f]{64}"

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?

# The text of a value inside decoded JSON; the JSON of anything but text, and nothing when it is missing.
proc at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else if found == null { "" } else { json.encode(found) ?? "" }
}

proc mode(lab: Lab, name: Str) -> Result[Unit, Error] {
  (lab.root / "mode").write(name)?
  Ok()
}

proc switched(lab: Lab, name: Str, value: Bool) -> Result[Unit, Error] {
  let location = lab.checkout / "harnesses.json"
  location.write(json.encode(json.set(json.read(location)?, [name], value)?)?)?
  Ok()
}

proc new_lab(name: Str) -> Result[Lab, Error] {
  let root = temp / name
  let lab = Lab(root:, checkout: root / "checkout", work: root / "work", logs: root / "logs")
  for directory in [lab.checkout, lab.work, lab.logs, root / ".local/bin"] { directory.mkdir(parents: true)? }
  bridge_checkout.install(source, lab.checkout)?
  for id in ["fx", "opencode-go"] { switched(lab, id, true)? }
  let fake = FAKE.replace("ROOT", with: root.display()).replace("FIXTURE'", with: f"{source}/tools/subagent-bridge/test/fx-acp-fixture.sh'")
  xsh_test.write_exec(root / ".local/bin/fx", fake)?
  let policy = lab.checkout / "tools/policy/policy_data.xsh"
  policy.write(DIGEST.replace(policy.read_text()?, with: r"""${1}""" + bytes.from_text(fake).sha256().hex()))?
  (root / "probe.xsh").write(PROBE)?
  mode(lab, "end-turn")?
  Ok(lab)
}

proc probe(lab: Lab, operation: Str, given: Map[Any] = {}, ran: Str? = null, changes: Map[Str] = {}) -> Result[Str, Error] {
  var request: Map[Any] = {
    directory: lab.work.display(), logs: lab.logs.display(), provider: "opencode-go", model: "deepseek-v4.1-flash", effort: "high", runtime: "0.0.21",
    read_only: false, resume: null, output: null,
  }
  for {key, value} in given { request[key] = value }
  var overlay: Map[Str] = {
    HOME: lab.root.display(), USR_ADMISSION: "off", XSH_MODULE_PATH: f"{lab.checkout}/tools/subagent-bridge/src:{lab.checkout}/tools/policy",
    SYNC_XSH_CACHE: env.get("SYNC_XSH_CACHE") ?? f"{env.get("XDG_CACHE_HOME") ?? f"{env.get("HOME")?}/.cache"}/usr-xsh",
  }
  for {key, value} in changes { overlay[key] = value }
  let words = [applet.current_exe()?.display(), f"{lab.root}/probe.xsh", operation, json.encode(request)?]
  let dropped = [name for name in [@bridge_checkout.MARKERS, "VERCEL_TOKEN_PASS_API_KEY", "USR_CONTRIBUTOR_MODE"] if name not in changes]
  let done = xsh_test.exec(if ran == null { words } else { [@words, ran] }, lab.work, overlay:, drop: dropped)?
  xsh_test.same_int(f"{operation}: {done.err}", done.code, 0)?
  Ok(done.out.trim())
}

proc ended(lab: Lab, ran: Str, given: Map[Any] = {}) -> Result[Any, Error] {
  for _ in range(200) {
    let outcome = json.decode(probe(lab, "outcome", given:, ran:)?)?
    return Ok(outcome) when at(outcome, ["state"]) != "running"
    time.sleep(20ms)?
  }
  Err(xsh_test.TestError.Failed("the worker did not end"))
}

proc eventually(location: Path) -> Result[Str, Error] {
  for _ in range(500) {
    let text = location.read_text() ?? ""
    return Ok(text) when text != ""
    time.sleep(20ms)?
  }
  Err(xsh_test.TestError.Failed(f"{location} did not appear"))
}

proc job(ran: Str) -> Result[Any, Error] {
  json.read(fp"{at(json.decode(ran)?, ["output"])}.job.json")
}

proc succeeded(lab: Lab, given: Map[Any] = {}, changes: Map[Str] = {}) -> Result[Str, Error] {
  let ran = probe(lab, "start", given:, changes:)?
  xsh_test.expect("refused" not in ran, ran)?
  let outcome = ended(lab, ran, given:)?
  xsh_test.expect(at(outcome, ["state"]) == "succeeded" and at(outcome, ["text"]) == "PROOF fixture\nACCEPTANCE: met", json.encode(outcome)?)?
  Ok(ran)
}

proc files(directory: Path) -> Result[Str, Error] {
  let names = [entry.name for entry in fs.children(directory)?] |> sort
  Ok(names.join(" "))
}

proc writer() -> Result[Unit, Error] {
  let lab = new_lab("writer")?
  let ran = succeeded(lab)?
  let first = job(ran)?
  let home = at(first, ["fxHome"])
  xsh_test.same("the arguments", (lab.root / "args").read_text()?.trim().lines().join(" "),
                f"acp --provider opencode-go --model deepseek-v4.1-flash --effort high --log-file {at(json.decode(ran)?, ["output"])}.acp.log")?
  let settings = fp"{home}/settings.json".read_text()?
  let decoded = json.decode(settings)?
  xsh_test.expect("\"permission\":{\"*\":\"deny\"," in settings, "the catch-all permission rule is not the first")?
  xsh_test.same("the shell permissions", [at(decoded, ["permission", name]) for name in ["bash", "shell", "terminal", "edit", "subagent", "web_fetch"]].join(" "), "ask ask ask allow deny deny")?
  xsh_test.expect(at(decoded, ["experimental", "hooks"]) == "true" and at(decoded, ["max_agent_steps"]) == "1000" and at(decoded, ["providers", "opencode-go", "protocol"]) != "", settings)?
  xsh_test.same("the approved hooks", fp"{home}/hooks.json".read_text()?, (source / "dotfiles/base/.fx/hooks.json").read_text()?)?
  xsh_test.same("the approval", fp"{home}/hooks-trust.json".read_text()?, f"hook trust --json\n{lab.logs}\n")?
  for name in ["settings.json", "hooks.json"] { xsh_test.same_int(name, fs.stat(fp"{home}/{name}", follow_symlinks: false)?.mode.bit_and(0o777), 0o600)? }
  xsh_test.same_int("the private home", fs.stat(fp"{home}", follow_symlinks: false)?.mode.bit_and(0o777), 0o700)?
  xsh_test.same("the budget", at(first, ["wallMs"]), "14400000")?
  let token = probe(lab, "token", ran:)?
  xsh_test.expect(token.starts_with("fx:0.0.21:"), f"the token is {token}")?
  xsh_test.same("the preflight", probe(lab, "preflight", given: {resume: token})?, "ok")?
  let again = succeeded(lab, given: {resume: token})?
  let second = job(again)?
  xsh_test.expect(at(second, ["fxHome"]) == home and at(second, ["resume"]) == "acp-native", "the resumed run left its session")?
  xsh_test.same("the resumed token", probe(lab, "token", ran: again)?, token)
}

proc scout() -> Result[Unit, Error] {
  let lab = new_lab("scout")?
  let first = job(succeeded(lab, given: {read_only: true})?)?
  let home = fp"{at(first, ["fxHome"])}"
  let settings = json.read(home / "settings.json")?
  xsh_test.same("the permissions", [at(settings, ["permission", name]) for name in ["bash", "shell", "terminal", "edit", "read"]].join(" "), "deny deny deny deny allow")?
  xsh_test.expect(at(settings, ["experimental"]) == "" and !(home / "hooks.json").exists()?, "a scout got the shell hook")?
  xsh_test.same("the supervisor's shell approval", at(first, ["approve_shell"]), "false")
}

proc unapproved() -> Result[Unit, Error] {
  let lab = new_lab("unapproved")?
  mode(lab, "unapproved")?
  let answer = json.decode(probe(lab, "start")?)?
  xsh_test.expect(at(answer, ["unapproved"]) == "true" and "did not approve the worker's shell hook: not trusted" in at(answer, ["refused"]), json.encode(answer)?)?
  xsh_test.expect(".job.json" not in files(lab.logs)? and !(lab.root / "args").exists()?, "an unapproved worker started")
}

proc changed() -> Result[Unit, Error] {
  let lab = new_lab("changed")?
  let ran = succeeded(lab)?
  let token = probe(lab, "token", ran:)?
  let home = fp"{at(job(ran)?, ["fxHome"])}"
  let other = lab.root / "other"
  other.mkdir()?
  let identity = "FX resume identity/worktree/pin mismatch"
  xsh_test.same("another worktree", probe(lab, "preflight", given: {resume: token, directory: other.display()})?, identity)?
  xsh_test.same("another effort", probe(lab, "preflight", given: {resume: token, effort: "low"})?, identity)?
  xsh_test.same("another state directory", probe(lab, "preflight", given: {resume: token, logs: other.display()})?, identity)?
  xsh_test.same("another release", probe(lab, "preflight", given: {resume: token.replace("0.0.21", with: "0.0.20")})?, "Unsupported FX resume token")?
  xsh_test.same("a writer resumed as a scout", probe(lab, "preflight", given: {resume: token, read_only: true})?, "FX saved configuration changed; refusing to resume")?
  let settings = json.read(home / "settings.json")?
  (home / "settings.json").write(json.encode(json.set(settings, ["permission", "web_fetch"], "allow")?)?)?
  xsh_test.same("a loosened permission", probe(lab, "preflight", given: {resume: token})?, "FX saved configuration changed; refusing to resume")?
  (home / "settings.json").remove()?
  xsh_test.same("no configuration", probe(lab, "preflight", given: {resume: token})?, "FX saved configuration is missing; refusing to resume")?
  let before = files(lab.logs)?
  let answer = json.decode(probe(lab, "start", given: {resume: token})?)?
  xsh_test.expect("refusing to resume" in at(answer, ["refused"]) and files(lab.logs)? == before, "a refused continuation left files")
}

proc hookless() -> Result[Unit, Error] {
  let lab = new_lab("hookless")?
  let ran = succeeded(lab)?
  let token = probe(lab, "token", ran:)?
  let home = fp"{at(job(ran)?, ["fxHome"])}"
  let settings = json.remove(json.read(home / "settings.json")?, ["experimental"])?
  (home / "settings.json").write(json.encode(settings, pretty: true)?)?
  (home / "hooks.json").remove()?
  let _ = succeeded(lab, given: {resume: token})?
  Ok()
}

proc available() -> Result[Unit, Error] {
  let lab = new_lab("available")?
  xsh_test.same("the pinned runtime", probe(lab, "available")?, "true")?
  let refused: Map[Any] = {
    "an earlier release": {runtime: "0.0.20"}, "a prohibited model": {model: "openai/gpt-6.1-astra-high"}, "another provider": {provider: "codex"},
    "a gateway without its key": {provider: "gateway"},
  }
  for {key, value} in refused { xsh_test.same(key, probe(lab, "available", given: value.require(Map[Any])?, changes: {PATH: "/usr/bin:/bin"})?, "false")? }
  xsh_test.same("a native session", probe(lab, "available", changes: {USR_DELEGATION: "native"})?, "false")?
  for id in ["opencode-go", "fx"] {
    switched(lab, id, false)?
    xsh_test.same(f"without {id}", probe(lab, "available")?, "false")?
    let answer = json.decode(probe(lab, "start")?)?
    xsh_test.expect("is disabled in harnesses.json" in at(answer, ["refused"]), json.encode(answer)?)?
    switched(lab, id, true)?
  }
  let policy = lab.checkout / "tools/policy/policy_data.xsh"
  let pinned = policy.read_text()?
  policy.write(FX_SHELL.replace(pinned, with: r"""${1}/missing/sh"""))?
  xsh_test.same("without the shell that FX runs commands with", probe(lab, "available")?, "false")?
  policy.write(pinned)?
  let binary = lab.root / ".local/bin/fx"
  xsh_test.write_exec(binary, binary.read_text()? + "\n")?
  xsh_test.same("another binary", probe(lab, "available")?, "false")?
  let answer = json.decode(probe(lab, "start")?)?
  xsh_test.same("the refusal", at(answer, ["refused"]), "Pinned FX binary/provider unavailable")?
  xsh_test.same("the files of refused starts", files(lab.logs)?, "")
}

proc switched_off() -> Result[Unit, Error] {
  let lab = new_lab("switched-off")?
  let marker = lab.root / "spawned"
  let xsh = applet.current_exe()?.display()
  let modules: Map[Str] = {XSH_MODULE_PATH: f"{lab.checkout}/tools/policy"}
  let reasons: Map[Str] = {fx: "FX is disabled", "opencode-go": "OpenCode Go is disabled", "subagent-bridge": "subagent-bridge is disabled"}
  for {key: id, value: reason} in reasons {
    switched(lab, id, false)?
    for script in ["process_supervisor.xsh", "fx_acp_supervisor.xsh"] {
      let program = f"{lab.checkout}/tools/subagent-bridge/src/{script}"
      let stem = lab.logs / f"{id}-{script}"
      fp"{stem}.job".write(json.encode({
        nonce: "off", executable: "/bin/sh", args: ["-c", f": >{marker}"], cwd: lab.work.display(), env: {}, env_files: {FIXTURE_SECRET: "/absent/secret"}, wallMs: 1000,
        output: f"{stem}.out", errors: f"{stem}.err", prompt: "fixture", acp_log: f"{stem}.acp", events: f"{stem}.events",
        selection: {provider: "fixture", model: "fixture", effort: "high"}, ungated_tools: [],
      })?)?
      let label = f"{script} without {id}"
      xsh_test.same_int(label, xsh_test.exec([xsh, program, f"{stem}.job"], lab.work, overlay: modules, drop: bridge_checkout.MARKERS)?.code, 1)?
      let receipt = json.read(fp"{stem}.out")?
      xsh_test.same(label, at(receipt, ["reason"]) + at(receipt, ["child_pid"]), "spawn")?
      xsh_test.has(label, at(receipt, ["stderr"]), reason)?
      xsh_test.expect(!fp"{stem}.err".exists()?, f"{label}: the error log was opened")?
    }
    let orphan = xsh_test.exec([xsh, f"{lab.checkout}/tools/subagent-bridge/src/fx_acp_supervisor.xsh", "--orphan", "/bin/sh", "-c", f": >{marker}"], lab.work, overlay: modules, drop: bridge_checkout.MARKERS)?
    xsh_test.same_int(f"an orphan without {id}", orphan.code, 1)?
    xsh_test.has(f"an orphan without {id}", orphan.err, reason)?
    switched(lab, id, true)?
  }
  xsh_test.expect(!marker.exists()?, "a command was started")
}

proc gateway() -> Result[Unit, Error] {
  let lab = new_lab("gateway")?
  let secret = "token-pass-fixture"
  let ran = succeeded(lab, given: {provider: "gateway", model: "deepseek/deepseek-v4.1-flash-1214"}, changes: {VERCEL_TOKEN_PASS_API_KEY: secret, AI_GATEWAY_API_KEY: "metered"})?
  let record = job(ran)?
  xsh_test.expect(secret not in json.encode(record)?, "the job record holds the key")?
  let location = fp"{at(record, ["env_files", "AI_GATEWAY_API_KEY"])}"
  xsh_test.expect(location.read_text()? == secret and fs.stat(location, follow_symlinks: false)?.mode.bit_and(0o777) == 0o600, "the key file is wrong")?
  xsh_test.expect(f"AI_GATEWAY_API_KEY={secret}\n" in (lab.root / "env").read_text()?, "FX did not get the key")?
  xsh_test.same("a connection that would replace the built-in gateway", at(json.read(fp"{at(record, ["fxHome"])}/settings.json")?, ["providers"]), "")
}

proc clean() -> Result[Unit, Error] {
  let lab = new_lab("clean")?
  let _ = succeeded(lab, changes: {OPENAI_API_KEY: "secret-a", GITHUB_TOKEN: "secret-b", USR_BRIDGE_PARENT_ID: "parent", GIT_DIR: "/absent"})?
  let seen = (lab.root / "env").read_text()?
  for name in ["OPENAI_API_KEY", "GITHUB_TOKEN", "USR_BRIDGE_PARENT_ID", "GIT_DIR", "XSH_MODULE_PATH"] { xsh_test.expect(f"{name}=" not in seen, f"FX saw {name}")? }
  for line in ["USR_SCOPED_WORKER=1", "FX_AUTO_UPGRADE=0", "FX_DISABLE_KEYCHAIN=1", "GIT_EDITOR=:", f"HOME={lab.root}"] { xsh_test.expect(f"{line}\n" in seen, f"FX lacks {line}")? }
  Ok()
}

proc outside() -> Result[Unit, Error] {
  let lab = new_lab("outside")?
  let elsewhere = temp / "outside-worktree"
  elsewhere.mkdir()?
  for directory in [elsewhere, lab.root] {
    xsh_test.same(directory.display(), at(json.decode(probe(lab, "start", given: {directory: directory.display()})?)?, ["refused"]), "An FX worktree must be beneath the user's home")?
  }
  Ok()
}

proc contributor() -> Result[Unit, Error] {
  let lab = new_lab("contributor")?
  let made = xsh_test.exec(["git", "init", "-q", lab.work.display()], lab.root)?
  xsh_test.same_int(made.err, made.code, 0)?
  let given: Map[Any] = {model: "fixture-contributor"}
  let refused = "Contributor-model data-use policy forbids this FX worker"
  xsh_test.same("a denied mode", at(json.decode(probe(lab, "start", given:, changes: {USR_CONTRIBUTOR_MODE: "deny"})?)?, ["refused"]), refused)?
  (lab.work / ".agents").mkdir()?
  (lab.work / ".agents/no-contributor").write("")?
  xsh_test.same("a marked repository", at(json.decode(probe(lab, "start", given:)?)?, ["refused"]), refused)
}

proc planned() -> Result[Unit, Error] {
  let lab = new_lab("planned")?
  let output = f"{lab.logs}/planned.fx.json"
  let ran = json.decode(succeeded(lab, given: {output})?)?
  xsh_test.expect(at(ran, ["output"]) == output and at(ran, ["started_at"]) == "2026-01-02T03:04:05.000Z", "the planned run was not used")?
  xsh_test.same("the recorded PID", eventually(fp"{output}.pid")?.trim(), at(ran, ["pid"]))
}

proc held(lab: Lab) -> Result[Str, Error] {
  mode(lab, "hold")?
  let ran = probe(lab, "start")?
  let _ = eventually(fp"{at(json.decode(ran)?, ["output"])}.native.json")?
  Ok(ran)
}

proc cancelled() -> Result[Unit, Error] {
  let lab = new_lab("cancelled")?
  let ran = held(lab)?
  xsh_test.same("the cancellation", probe(lab, "cancel", ran:)?, "true")?
  xsh_test.same("the outcome", at(ended(lab, ran)?, ["state"]), "cancelled")?
  let token = probe(lab, "token", ran:)?
  mode(lab, "end-turn")?
  let _ = succeeded(lab, given: {resume: token})?
  Ok()
}

proc proven() -> Result[Unit, Error] {
  let lab = new_lab("proven")?
  let ran = held(lab)?
  let record = json.decode(ran)?
  xsh_test.same("another start time", probe(lab, "cancel", ran: json.encode(json.set(record, ["proc_start"], "another")?)?)?, "false")?
  xsh_test.same("no start time", probe(lab, "cancel", ran: json.encode(json.set(record, ["proc_start"], null)?)?)?, "false")?
  xsh_test.same("another worktree", probe(lab, "cancel", given: {directory: lab.root.display()}, ran:)?, "false")?
  xsh_test.same("the run", at(json.decode(probe(lab, "outcome", ran:)?)?, ["state"]), "running")?
  xsh_test.same("the cancellation", probe(lab, "cancel", ran:)?, "true")?
  let _ = ended(lab, ran)?
  xsh_test.same("a second cancellation", probe(lab, "cancel", ran:)?, "false")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "a-writer-runs-pinned-and-resumes" => writer()
    "a-scout-gets-no-shell" => scout()
    "an-unapproved-hook-starts-nothing" => unapproved()
    "a-changed-continuation-is-refused" => changed()
    "a-session-saved-without-the-hook-resumes" => hookless()
    "only-the-pinned-runtime-is-available" => available()
    "a-supervisor-that-is-switched-off-starts-nothing" => switched_off()
    "a-gateway-key-stays-in-a-private-file" => gateway()
    "fx-sees-no-credential-of-the-caller" => clean()
    "a-worktree-outside-home-is-refused" => outside()
    "a-repository-can-refuse-contributor-models" => contributor()
    "a-planned-run-records-its-pid" => planned()
    "a-cancelled-run-resumes" => cancelled()
    "cancel-needs-a-proven-process" => proven()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
