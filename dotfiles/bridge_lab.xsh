##! A copied checkout with one repository and one lane worktree, whose workers run on fake Codex, Pi and FX commands that a test scripts.

use bridge_checkout
use bridge_pi
use xsh_test

## Where a lab keeps its files. WORK is the lane worktree and STATE the bridge's records.
export type Lab = {source: Path, root: Path, checkout: Path, repository: Path, work: Path, state: Path}

## A provider's answer when its allowance is used up.
export const QUOTA = "You have hit your usage limit. Try again in 3 hours."

const SECRETS = ["OPENROUTER_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY", "OPENCODE_API_KEY", "USR_CONTRIBUTOR_MODE",
  "USR_BRIDGE_PARENT_ID", "USR_BRIDGE_OWNER_ID", "USR_BRIDGE_OWNER_GENERATION", "XFX_BROKER_KEY", "XFX_STATE_HOME"]
const ROUTES = ["codex", "codex-bridge-worker", "fx", "fx-worker", "opencode-go", "openrouter", "pi-codex-api", "vercel-token-pass", "xfx", "xfx-worker", "xfx-subscription"]
# A turn runs the script steps/RUNNER.TURN, or steps/RUNNER when its number has none.
const TURN = r"""here='ROOT'
begin() {
  n=$(($(cat "$here/$1.turns" 2>/dev/null || echo 0) + 1))
  echo "$n" >"$here/$1.turns"
  echo $$ >"$here/$1.$n.pid"
  step=$here/steps/$1.$n
  [ -f "$step" ] || step=$here/steps/$1
}
hold() { exec sleep 60; }
"""
const CODEX = r"""if [ "$1" = login ]; then
  echo asked >>"$here/logins"
  cat "$here/login"
  exit 0
fi
begin codex
printf '%s\n' "$@" >"$here/codex.$n.args"
echo '{"type":"thread.started","thread_id":"thread-1"}'
say() { printf '{"type":"item.completed","item":{"type":"agent_message","text":"%s"}}\n{"type":"turn.completed","usage":{"input_tokens":3}}\n' "$1"; exit 0; }
fail() { printf '{"type":"turn.failed","error":{"message":"%s"}}\n' "$1"; exit 1; }
. "$step"
"""
const PI = r"""begin pi
env >"$here/pi.$n.env"
ready
begin_run
printf '%s\n' "$dispatched" >"$here/pi.$n.job"
admit
say() { finish true "\"$1\"" null; }
fail() { finish false null "\"$1\""; }
. "$step"
"""
const FX = r"""case "$1" in
  --version) echo 0.0.21; exit 0 ;;
  hook) printf '%s\n' "$*" "$PWD" >"$FX_HOME/hooks-trust.json"; exit 0 ;;
esac
begin fx
while [ "$#" -gt 0 ]; do
  case "$1" in --provider) FIXTURE_PROVIDER=$2 ;; --model) FIXTURE_MODEL=$2 ;; --log-file) log=$2 ;; esac
  shift
done
export FIXTURE_PROVIDER FIXTURE_MODEL
exec sh 'FIXTURE' "$(cat "$step")" "$log" "$FX_HOME"
"""
const DIGEST = rx"(binarySha256: \x22)[0-9a-f]{64}"

## The text of a value inside decoded JSON; the JSON of anything but text, and nothing when it is missing.
export proc at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else if found == null { "" } else { json.encode(found) ?? "" }
}

## Says what the workers of RUNNER do from now on, or on one TURN of theirs.
export proc step(lab: Lab, runner: Str, script: Str, turn: Int = 0) -> Result[Unit, Error] {
  (lab.root / "steps" / (if turn == 0 { runner } else { f"{runner}.{turn}" })).write(script + "\n")?
  Ok()
}

## Turns these routes on and every other one off, for Pi's agents too.
export proc routes(lab: Lab, enabled: List[Str]) -> Result[Unit, Error] {
  let location = lab.checkout / "harnesses.json"
  var switches = json.read(location)?.require(Map[Any])?
  for name in ROUTES { switches[name] = name in enabled }
  location.write(json.encode(switches)?)?
  bridge_pi.project(lab.source, lab.checkout, lab.root)
}

## Moves these routes, by their names in `bridge-route-order`, ahead of the others.
export proc prefer(lab: Lab, first: List[Str]) -> Result[Unit, Error] {
  let location = lab.checkout / "harnesses.json"
  let config = json.read(location)?
  let order = json.get(config, ["bridge-route-order"])?.require(List[Str])?
  location.write(json.encode(json.set(config, ["bridge-route-order"], first + [name for name in order if name not in first])?)?)?
}

## Names the Pi providers that can serve: OpenCode Go through a login of Pi's own, the gateway unless Pi has another login for it.
export proc serve(lab: Lab, providers: List[Str]) -> Result[Unit, Error] {
  var keys: Map[Str] = {}
  if "opencode-go" in providers { keys["opencode-go"] = "go-fixture" }
  if "vercel-ai-gateway" not in providers { keys["vercel-ai-gateway"] = "metered-fixture" }
  bridge_pi.logins(lab.root, keys)
}

## Makes a lab below TEMP whose only route is Codex, which meets its proof on every turn.
export proc create(source: Path, temp: Path, name: Str) -> Result[Lab, Error] {
  let root = temp / name
  let repository = root / "repository"
  let lab = Lab(source:, root:, checkout: root / "checkout", repository:, work: repository / ".work/wt/a", state: repository / ".work/worker-bridge")
  let commands = root / ".local/bin"
  for directory in [lab.checkout, repository, commands, root / "steps"] { directory.mkdir(parents: true)? }
  bridge_checkout.install(source, lab.checkout)?
  bridge_pi.install(source, root)?
  let package = lab.checkout / "tools/subagent-bridge/node_modules/@earendil-works/pi-coding-agent"
  package.mkdir(parents: true)?
  (package / "package.json").write("{}")?
  let head = "#!/bin/sh\n" + TURN.replace("ROOT", with: root.display())
  let fx = head + FX.replace("FIXTURE'", with: f"{source}/tools/subagent-bridge/test/fx-acp-fixture.sh'")
  let nothing = "#!/bin/sh\nexit 1\n"
  let scripts: Map[Str] = {codex: head + CODEX, node: head + bridge_pi.FAKE + PI, fx, vault: nothing, opencode: nothing}
  for {key: command, value: script} in scripts {
    xsh_test.write_exec(commands / command, script)?
  }
  let policy = lab.checkout / "tools/policy/policy_data.xsh"
  policy.write(DIGEST.replace(policy.read_text()?, with: r"""${1}""" + bytes.from_text(fx).sha256().hex()))?
  (root / "login").write("Logged in using ChatGPT\n")?
  serve(lab, [])?
  routes(lab, ["codex", "codex-bridge-worker"])?
  step(lab, "codex", "say 'proof\\nACCEPTANCE: met'")?
  let _ = bridge_checkout.git(repository, ["init", "-q", "."])?
  (repository / ".gitignore").write(".work/\n")?
  (repository / "kept").write("base\n")?
  let _ = bridge_checkout.git(repository, ["add", "."])?
  let _ = bridge_checkout.git(repository, ["commit", "-qm", "init"])?
  let _ = add_lane(lab, "a")?
  Ok(lab)
}

## Adds a lane worktree and returns its path.
export proc add_lane(lab: Lab, name: Str) -> Result[Path, Error] {
  let work = lab.repository / ".work/wt" / name
  let _ = bridge_checkout.git(lab.repository, ["worktree", "add", "-qb", f"lane-{name}", work.display()])?
  Ok(work)
}

## The environment of a bridge command in this lab, with CHANGES.
export proc environment(lab: Lab, changes: Map[Str] = {}) -> Result[Map[Str], Error] {
  var overlay: Map[Str] = {
    HOME: lab.root.display(), PATH: f"{lab.root}/.local/bin:{env.get("PATH")?}", USR_ADMISSION: "off",
    SYNC_XSH_CACHE: env.get("SYNC_XSH_CACHE") ?? f"{env.get("XDG_CACHE_HOME") ?? f"{env.get("HOME")?}/.cache"}/usr-xsh",
  }
  for {key, value} in changes { overlay[key] = value }
  Ok(overlay)
}

## The variables of the caller that no command of a lab may see.
export pure hidden(changes: Map[Str] = {}) -> List[Str] {
  [name for name in [@bridge_checkout.MARKERS, @SECRETS] if name not in changes]
}

## Runs a bridge command.
export proc run_bridge(lab: Lab, argv: List[Str], changes: Map[Str] = {}, input: Str = "") -> Result[xsh_test.Run, Error] {
  xsh_test.exec([bridge_checkout.launcher(lab.checkout), @argv], lab.repository, overlay: environment(lab, changes:)?, drop: hidden(changes:), input:)
}

## Runs the Claude Code hook guard of the lab's copied checkout.
export proc run_guard(lab: Lab, argv: List[Str] = [], changes: Map[Str] = {}, input: Str = "") -> Result[xsh_test.Run, Error] {
  xsh_test.exec([f"{lab.checkout}/dotfiles/base/.local/bin/claude-agent-guard", @argv], lab.repository, overlay: environment(lab, changes:)?, drop: hidden(changes:), input:)
}

## Runs a bridge command that succeeds and returns its answer.
export proc ask(lab: Lab, argv: List[Str], changes: Map[Str] = {}) -> Result[Any, Error] {
  let ran = run_bridge(lab, argv, changes:)?
  xsh_test.same_int(f"{argv.join(" ")}: {ran.err}", ran.code, 0)?
  json.decode(ran.out)
}

## Fails unless a bridge command is refused for REASON.
export proc refuses(lab: Lab, label: Str, argv: List[Str], reason: Str, changes: Map[Str] = {}) -> Result[Unit, Error] {
  let ran = run_bridge(lab, argv, changes:)?
  xsh_test.expect(ran.code == 1, f"{label}: exit {ran.code}: {ran.out}{ran.err}")?
  xsh_test.has(label, ran.err, reason)
}

## The words of a start in WORK. SCOPE changes members of a writer's scope.
export proc start_words(lab: Lab, work: Path, tier: Str = "worker", scope: Map[Any] = {}) -> Result[List[Str], Error] {
  var given: Map[Any] = {
    base_revision: bridge_checkout.git(work, ["rev-parse", "HEAD"])?, writable_paths: if tier == "scout" { [] } else { ["src/"] },
    acceptance_proof: "make check exits 0", attempt_limit: 1, stop_on: "scope expansion; new dependency",
  }
  for {key, value} in scope { given[key] = value }
  let file = lab.root / "scope.json"
  file.write(json.encode(given)?)?
  let brief = lab.root / "brief.txt"
  brief.write("build the thing\n")?
  Ok(["start", work.display(), "Lane", tier, file.display(), brief.display()])
}

## Starts a worker and returns its session ID.
export proc start(lab: Lab, tier: Str = "worker", scope: Map[Any] = {}, changes: Map[Str] = {}) -> Result[Str, Error] {
  let answer = ask(lab, start_words(lab, lab.work, tier:, scope:)?, changes:)?
  xsh_test.same("the admission", at(answer, ["status"]), "admitted")?
  Ok(at(answer, ["session_id"]))
}

## A command about a session, with its TEXT in a file when it takes one.
export proc about(lab: Lab, command: Str, id: Str, text: Str? = null, more: List[Str] = []) -> Result[List[Str], Error] {
  if text == null { return Ok([command, lab.repository.display(), id, @more]) }
  let file = lab.root / f"{command}.txt"
  file.write(text)?
  Ok([command, lab.repository.display(), id, file.display(), @more])
}

## The status of a session as worker_status answers it.
export proc status(lab: Lab, id: Str, changes: Map[Str] = {}) -> Result[Any, Error] {
  ask(lab, about(lab, "status", id)?, changes:)
}

## The status of a session once no worker of it runs.
export proc ended(lab: Lab, id: Str, changes: Map[Str] = {}) -> Result[Any, Error] {
  for _ in range(200) {
    let found = status(lab, id, changes:)?
    return Ok(found) when at(found, ["state"]) not in ["running", "queued"]
    time.sleep(20ms)?
  }
  Err(xsh_test.TestError.Failed("the worker did not end"))
}

## Fails unless the named members of a status hold these values as text.
export proc shows(label: Str, status: Any, wanted: Map[Str]) -> Result[Unit, Error] {
  for {key: name, value} in wanted {
    let found = at(status, [name])
    xsh_test.expect(found == value, f"{label}: {name} is [{found}], not [{value}]: {json.encode(status)?}")?
  }
  Ok()
}

## How many turns RUNNER has had.
export proc turns(lab: Lab, runner: Str) -> Int {
  ((lab.root / f"{runner}.turns").read_text() ?? "0").trim().parse_int() ?? 0
}

## What a file of the lab holds, once it holds something.
export proc written(lab: Lab, name: Str) -> Result[Str, Error] {
  for _ in range(500) {
    let text = (lab.root / name).read_text() ?? ""
    return Ok(text) when text.trim() != ""
    time.sleep(20ms)?
  }
  Err(xsh_test.TestError.Failed(f"{name} did not appear"))
}

## Whether a session or worktree lease is left in the bridge's records.
export proc records(lab: Lab) -> Result[List[Str], Error] {
  return Ok([]) when !lab.state.exists()?
  let names = [entry.name for entry in fs.children(lab.state)? if entry.name.starts_with("usrw_") or entry.name.starts_with(".active-worktree-")]
  Ok(names |> sort)
}

## Whether some session holds a worktree.
export proc leased(lab: Lab) -> Result[Bool, Error] {
  Ok(records(lab)? |> any { |name| name.starts_with(".active-worktree-") })
}

## Changes members of a session's record; null removes one.
export proc rewrite(lab: Lab, id: Str, members: Map[Any]) -> Result[Unit, Error] {
  let location = lab.state / f"{id}.json"
  var record = json.read(location)?.require(Map[Any])?
  for {key, value} in members {
    if value == null { record = record.remove(key) } else { record[key] = value }
  }
  location.write(json.encode(record)?)?
  Ok()
}

## Whether a process runs.
export proc alive(pid: Str) -> Result[Bool, Error] {
  let wanted = pid.trim().parse_int()?
  Ok(process.list()? |> any { |entry| entry.pid == wanted and !entry.status.starts_with("Z") })
}
