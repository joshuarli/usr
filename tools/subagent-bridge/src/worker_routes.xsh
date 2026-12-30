##! The routes a session may take, in the order the policy gives them, and the search for the first one that can run it now.

use exhaustion
use fx_worker
use json_record as records
use xfx_worker
use pi_worker
use policy_data as data
use provider_access as access
use session_record
use worker_launch
use worker_record

## No route took the session, so nothing started; the message names what stood in the way of each.
export error RouteError = NoneAdmitted

const REASON_LIMIT = 120
const DETAIL_LIMIT = 2000

pure present(targets: List[session_record.Target?]) -> List[session_record.Target] {
  var found: List[session_record.Target] = []
  for target in targets {
    if target != null { found += [target] }
  }
  found
}

pure after(targets: List[session_record.Target], passed: session_record.Target) -> List[session_record.Target] {
  for index in range(targets.len()) { return targets[index + 1..] when targets[index] == passed }
  []
}

## The switches of harnesses.json.
export proc switches() -> Result[List[data.SwitchState], Error] {
  data.parse_switches(((module.path() ?? p"worker_routes.xsh").parent() / "../../../harnesses.json").read_text()?)
}

pure xfx_key(provider: data.XfxProvider) -> Str {
  match provider {
    data.XfxGo => "xfx"
    data.XfxGateway => "xfxGateway"
    data.XfxOpenRouter => "xfxOpenRouter"
    data.XfxSubscriptionProvider => "subscription"
  }
}

## The plan of a tier in the form that a session record holds.
export pure plan(tier: Str, switches: List[data.SwitchState]) -> Result[Map[Any], Error] {
  let pinned = match data.plan_of(tier) {
    data.PiOnly(only) => {
      var fields: Map[Any] = {kind: "xfx-fallback", pi: [@only.pi, only.terminal]}
      var has_xfx = false
      for route in data.routes_of(data.plan_of(tier), switches) {
        if let .XfxRoute(pin) = route {
          has_xfx = true
          fields[xfx_key(pin.provider)] = pin
        }
      }
      if has_xfx { json.encode(fields)? } else { json.encode({kind: "pi-only", pi: only.pi, terminal: only.terminal})? }
    }
    data.CodexLast(ladder) => if data.xfx_worker_enabled(switches) {
      var fields: Map[Any] = {kind: "xfx-fallback", fx: ladder.fx, fxGateway: ladder.fxGateway, codex: ladder.codex, pi: [@ladder.pi, ladder.terminal]}
      for route in data.routes_of(data.plan_of(tier), switches) {
        if let .XfxRoute(pin) = route { fields[xfx_key(pin.provider)] = pin }
      }
      json.encode(fields)?
    } else if data.fx_worker_enabled(switches) {
      json.encode({kind: "fx-fallback", fx: ladder.fx, fxGateway: ladder.fxGateway, codex: ladder.codex, pi: [@ladder.pi, ladder.terminal]})?
    } else {
      json.encode({kind: "codex-last", pi: ladder.pi, codex: ladder.codex, fx: ladder.fx, fxGateway: ladder.fxGateway, terminal: ladder.terminal})?
    }
  }
  let record = json.decode(pinned)?.require(Map[Any])?
  if data.pi_provider_enabled(.DirectApiProvider, switches) {
    Ok(record.set("directApi", session_record.direct_api_model(tier)))
  } else { Ok(record) }
}

## The remaining routes after PASSED. Older plans have no direct route and keep their original order.
export pure ladder(admitted: session_record.Plan, passed: session_record.Target?) -> List[session_record.Target] {
  let original = match admitted.kind {
    "fx-fallback" => present([admitted.fx, admitted.gateway, admitted.codex]) + admitted.pi
    "xfx-fallback" => present([admitted.xfx, admitted.xfxGateway, admitted.xfxOpenRouter, admitted.subscription, admitted.fx, admitted.gateway, admitted.codex]) + admitted.pi
    else => admitted.pi + present([admitted.codex, admitted.fx, admitted.gateway, admitted.terminal])
  }
  let all = if admitted.directApi == null { original } else {
    [target for target in original if target.provider != "openrouter"] + present([admitted.directApi]) +
      [target for target in original if target.provider == "openrouter"]
  }
  if passed == null { return all }
  if admitted.kind == "pi-only" {
    return [] when admitted.directApi == null or passed.provider == "openrouter"
    return present([if session_record.direct(passed) { null } else { admitted.directApi }, admitted.terminal])
  }
  return [] when admitted.kind not in ["fx-fallback", "codex-last", "xfx-fallback"]
  if admitted.kind == "codex-last" and passed.executor == .Codex { return present([admitted.fx]) + admitted.pi + present([admitted.directApi, admitted.terminal]) }
  if admitted.kind == "codex-last" and passed.executor == .Fx { return present([admitted.directApi, admitted.terminal]) }
  after(all, passed)
}

pure provider_on(provider: Str, switches: List[data.SwitchState]) -> Bool {
  match provider {
    "openai" => data.pi_provider_enabled(.DirectApiProvider, switches)
    "opencode-go" => data.pi_provider_enabled(.GoProvider, switches)
    "openrouter" => data.pi_provider_enabled(.OpenRouterProvider, switches)
    "vercel-ai-gateway" => data.pi_provider_enabled(.GatewayProvider, switches)
    else => false
  }
}

## Whether the switches let a new run go to TARGET.
export pure enabled(target: session_record.Target, switches: List[data.SwitchState]) -> Bool {
  match target.executor {
    session_record.Codex => data.on(switches, .Codex) and data.on(switches, .CodexBridgeWorker)
    session_record.Fx => data.fx_worker_enabled(switches) and (target.provider != "gateway" or data.on(switches, .VercelTokenPass))
    session_record.Xfx => {
      let provider = target.provider ?? ""
      data.xfx_worker_enabled(switches) and (provider == "opencode-go" or
        (provider == "gateway" and data.on(switches, .VercelTokenPass)) or
        (provider == "openrouter" and data.on(switches, .OpenRouter)) or
        (provider == "subscription" and data.on(switches, .XfxSubscription)))
    }
    session_record.Pi => provider_on(target.provider ?? "", switches)
  }
}

## Whether the switches let an admitted session go on. One on FX does even after new work stopped going there.
export pure continuable(target: session_record.Target, switches: List[data.SwitchState]) -> Bool {
  if target.executor == .Xfx {
    let provider = target.provider ?? ""
    data.on(switches, .Xfx) and data.on(switches, .OpenCodeGo) and (provider == "opencode-go" or
      (provider == "gateway" and data.on(switches, .VercelTokenPass)) or
      (provider == "openrouter" and data.on(switches, .OpenRouter)) or
      (provider == "subscription" and data.on(switches, .XfxSubscription)))
  } else if target.executor == .Fx {
    data.on(switches, .Fx) and data.on(switches, .OpenCodeGo)
  } else { enabled(target, switches) }
}

## A target as messages name it.
export pure name_of(target: session_record.Target) -> Str {
  if target.executor == .Codex { "codex" } else { f"{target.provider ?? ""}/{target.model}" }
}

## Why a provider's limit keeps a target out, or null.
export proc limited(directory: Path, target: session_record.Target) -> Result[Str?, Error] {
  guard let entry = exhaustion.active(directory, target, time.now())? else { return Ok(null) }
  let reason = records.head(entry.reason.split("\n")[0], REASON_LIMIT)
  Ok(f"{name_of(target)} (exhausted until {records.iso(entry.until)?}{if reason == "" { "" } else { f": {reason}" }})")
}

pure on_openrouter(target: session_record.Target) -> Bool {
  target.executor == .Pi and target.provider == "openrouter"
}

# After OpenRouter has cut the account off, one worker at a time may try it again.
proc openrouter_obstacle(directory: Path, target: session_record.Target) -> Str? {
  let _ = access.openrouter_preflight(access.openrouter_key()) ?? { |failure| return failure.message }
  let now = time.now()
  let probing = exhaustion.expired(directory, target, now) ?? false
  if probing and !(exhaustion.acquire_probe(directory, target, now) ?? false) { return "another worker is trying it" }
  return null when pi_worker.available([target])[0]
  if probing { let _ = exhaustion.release_probe(directory, target) }
  "unavailable"
}

## Which of these targets can run now, by name. OpenRouter is left out, because only an admission may ask it.
export proc serving(targets: List[session_record.Target]) -> List[Str] {
  let on_pi = [target for target in targets if target.executor == .Pi and !on_openrouter(target)]
  let answers = if on_pi == [] { [] } else { pi_worker.available(on_pi) }
  var found = [name_of(on_pi[index]) for index in range(on_pi.len()) if answers[index]]
  for target in targets {
    if (target.executor == .Codex and access.codex_signed_in()) or (target.executor == .Fx and fx_worker.available(target)) or
       (target.executor == .Xfx and xfx_worker.available(target)) { found += [f"{target.executor}:{name_of(target)}"] }
  }
  found
}

## Whether a target is among those that `serving` named.
export pure serves(served: List[Str], target: session_record.Target) -> Bool {
  (if target.executor == .Pi { name_of(target) } else { f"{target.executor}:{name_of(target)}" }) in served
}

## Whether a Codex, FX or Pi target can run now.
export proc available(target: session_record.Target) -> Bool {
  serves(serving([target]), target)
}

pure cause(passed: session_record.Target?) -> Str {
  if passed == null { return "Earlier enabled routes are unavailable" }
  match passed.executor {
    session_record.Codex => "Codex provider/model unavailable"
    session_record.Fx => "FX provider/model exhausted or unavailable"
    session_record.Xfx => "XFX provider/model exhausted or unavailable"
    session_record.Pi => "Pi provider/model unavailable during execution"
  }
}

pure continued_on(target: session_record.Target) -> Str {
  match target.executor {
    session_record.Codex => "Codex"
    session_record.Fx => if target.provider == "gateway" { "FX Vercel Token Pass" } else { "FX" }
    session_record.Xfx => "XFX"
    session_record.Pi => if on_openrouter(target) { "the terminal OpenRouter route" } else { "an approved Pi provider" }
  }
}

proc obstacle(job: worker_record.Job, target: session_record.Target, served: List[Str]) -> Str? {
  if target.executor == .Pi and access.contributor_model(target.model) and !access.contributor_allowed(fp"{job.session.cwd}") {
    return "contributor models disallowed by repository or environment policy"
  }
  return openrouter_obstacle(job.directory, target) when on_openrouter(target)
  if serves(served, target) { null } else { "unavailable" }
}

proc launched(job: worker_record.Job, target: session_record.Target, passed: session_record.Target?, detail: Str?, first: Bool, deadline: Int?) -> Result[worker_record.Job, Error] {
  var members: Map[Any] = {attempts: 1}
  if !first { members["fallback_reason"] = f"{cause(passed)}; continued on {continued_on(target)} before edits." }
  if detail != null { members["fallback_detail"] = records.head(detail, DETAIL_LIMIT) }
  let started = worker_launch.fresh(job, target, members, deadline)
  if on_openrouter(target) { let _ = exhaustion.release_probe(job.directory, target) }
  started
}

## Starts a session on the first of ROUTES that can run it now. PASSED is the target whose run failed with DETAIL, or null for a new session.
export proc admit(job: worker_record.Job, routes: List[session_record.Target], passed: session_record.Target?, detail: Str?, deadline: Int?) -> Result[worker_record.Job, Error] {
  var refused: List[Str] = []
  var open: List[session_record.Target] = []
  for target in routes {
    let limit = limited(job.directory, target) ?? { |failure| return Err(RouteError.NoneAdmitted(f"the record of exhausted routes cannot be read: {failure.message}")) }
    if limit == null { open += [target] } else { refused += [limit] }
  }
  var served: List[Str] = []
  var asked_pi = false
  for target in open {
    if target.executor != .Pi or session_record.direct(target) { served += serving([target]) } else if !asked_pi and !on_openrouter(target) {
      served += serving([each for each in open if each.executor == .Pi and !session_record.direct(each)])
      asked_pi = true
    }
    if let reason = obstacle(job, target, served) {
      refused += [f"{name_of(target)} ({reason})"]
      continue
    }
    return launched(job, target, passed, detail, passed == null and target == routes[0], deadline)
  }
  Err(RouteError.NoneAdmitted(if refused == [] { "no approved route remains" } else { refused.join("; ") }))
}
