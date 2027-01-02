##! One durable XD driver call: opens the store, admits the root turn task once, drives it with the XFX xd_driver and writes the Report as one JSON line.
##!
##! The usr bridge runs one short process per drive call, holding the store's single-owner lock.

use config.identity as identity
use mcp.children
use permission.mode as pmode
use permission.rules as permission
use time
use turn.step
use xd.model
use xd.runtime as xdrt
use xd_driver

type Spec = {
  home: Str, session: Str, task: Str, prompt: Str, url: Str, provider: Str, model: Str, effort: Str, steps: Int, timeout_ms: Int,
  workspace: Str, tools: List[Str], policy: Map[Any],
}
type Knobs = {stop_on_idle: Bool, store_path: Str?}
type Ran = {generation: Int, submitted: Bool, status: Str, point: Str?, verdict: Str?, outcome: Any, due: Int?}

const OPEN_WAIT_MS = 30000

# The bridge launches this owner as an xd.worker and closes its own delegation owner session right after the
# launch settles; wait for that session to release the store instead of failing on the first Held.
proc open_owner(store: Path) -> Result[xdrt.Owner, Error] {
  let deadline = time.now() + OPEN_WAIT_MS
  loop {
    match xdrt.open(store, xd_driver.kinds()) {
      Ok(found) => return Ok(found),
      Err(failure) => {
        if !(failure is model.XdError.Held) or time.now() >= deadline { return Err(failure) }
        let _ = time.sleep(20ms)
      }
    }
  }
  fail "unreachable"
}

proc spec_of(location: Path) -> Result[Spec, Error] {
  json.decode(location.read_text()?)?.require(Spec)
}

proc options_of(knobs: Knobs) -> xd_driver.Options {
  let path: Path? = if knobs.store_path == null { null } else { fp"{knobs.store_path ?? ""}" }
  xd_driver.Options(crash_at: null, crash_operation: null, stop_on_idle: knobs.stop_on_idle, store_path: path, permission_timeout_ms: null)
}

pure route_for(provider: Str) -> identity.Route {
  match provider {
    "opencode-go" => identity.Go
    "omlx" => identity.Local
    else => identity.Configured
  }
}

proc ask_of(spec: Spec) -> Result[identity.Ask, Error] {
  let rules = permission.decode(spec.policy.get("read") ?? "deny")
  Ok(identity.Ask(home: fp"{spec.home}", provider: spec.provider, route: route_for(spec.provider), url: spec.url, model: spec.model,
    effort: identity.effort_of(spec.effort)?, prompt: spec.prompt, mode: identity.Acp, resume: spec.session, save: false,
    steps: spec.steps, timeout: time.millis(spec.timeout_ms), timeout_ms: spec.timeout_ms, rules:, policy: spec.policy,
    permission_mode: pmode.Ask, workspace: spec.workspace, mcp_limit: 8, system: "", tools: spec.tools))
}

proc run_turn(store: Path, spec: Spec, knobs: Knobs) -> Result[Ran, Error] {
  let parent = store.parent()
  if !(parent.exists() ?? false) {
    parent.mkdir(parents: true)?
    parent.chmod(0o700)?
  }
  let owner = open_owner(store)?
  let generation = owner.generation
  var submitted = false
  if xdrt.inspect(owner.db, spec.task)? == null {
    let ask = ask_of(spec)?
    let host = children.prepare([], 8)?
    let config = step.config_of(ask, spec.session, spec.workspace, children.schemas(host), "")?
    children.close(host)
    let input = xd_driver.turn_input(spec.session, spec.prompt, fp"{spec.home}", config)?
    let root = model.Child(name: spec.task, kind: xd_driver.KIND, version: xd_driver.VERSION, input: input)
    let admitted = xdrt.submit(owner.db, root, time.now())?
    fail "the root task was not admitted" unless admitted == xdrt.Admitted
    submitted = true
  }
  let report = cd (fp"{spec.workspace}") { xd_driver.drive(owner, spec.task, options_of(knobs)) }?
  let _ = xdrt.close(owner)
  let verdict = if let found = report.verdict { f"{found}" } else { null }
  let point = if let found = report.point { f"{found}" } else { null }
  Ok(Ran(generation:, submitted:, status: f"{report.status}", point:, verdict:, outcome: report.outcome, due: report.due))
}

match args {
  [store, spec_file, knobs_file, out_file] => {
    let ran = run_turn(fp"{store}", spec_of(fp"{spec_file}")?, json.decode(fp"{knobs_file}".read_text()?)?.require(Knobs)?)?
    let text = json.encode(ran)? + "\n"
    fp"{out_file}".write(text, mode: 0o600)?
    print (json.encode(ran)?)
  }
  else => {
    eprint "usage: xd_owner.xsh STORE SPEC KNOBS OUT"
    exit 2
  }
}
