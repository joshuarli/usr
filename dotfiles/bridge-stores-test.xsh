##! The files bridge processes share: the session lock, the worktree lease and the record of exhausted routes.

use xsh_test

type Step = List[Any]

const CASES = [
  "a-session-lock-has-one-holder", "a-dead-holder-loses-the-session-lock", "a-late-reclaim-leaves-a-new-holder-alone",
  "a-damaged-session-lock-is-left-alone",
  "a-worktree-lease-has-one-owner", "a-damaged-lease-fails-closed",
  "a-stated-reset-becomes-a-deadline", "an-absolute-reset-cannot-drift", "a-hold-is-not-extended", "credit-ends-a-whole-account", "go-entitlement-cuts-off-shared-pool",
  "a-limit-source-names-its-pool", "retry-headers-become-deadlines", "one-worker-probes-an-expired-route",
  "a-stale-store-lock-is-reclaimed", "a-held-store-lock-is-refused", "concurrent-records-all-survive", "a-damaged-store-is-refused",
]
const PROBE = r"""use exhaustion
use session_lock
use session_record
use worktree_lease

let home = fp"{args[0]}"
let steps = json.decode(args[1])?.require(List[List[Any]])?
var held: Map[session_lock.Held] = {}

pure target(name: Str) -> session_record.Target {
  let part = name.split(" ")
  let provider = if part[0] == "codex" { null } else { part[1] }
  let executor: session_record.Executor = match part[0] { "codex" => .Codex, "fx" => .Fx, "xfx" => .Xfx, else => .Pi }
  session_record.Target(executor:, provider:, model: part[-1], effort: "high", runtime: null)
}

proc step(words: List[Any]) -> Result[Str, Error] {
  let name = words[0].require(Str)?
  let first = words[1].require(Str)?
  match name {
    "lock" => { held[first] = session_lock.acquire(home / first)? }
    "unlock" => session_lock.release(held[first])?
    "until" => { while !(home / first).exists()? { time.sleep(10ms)? } }
    "holder" => { return Ok(worktree_lease.holder(home, first)? ?? "free") }
    "claim" => worktree_lease.claim(home, first, words[2].require(Str)?)?
    "ensure" => worktree_lease.ensure(home, first, words[2].require(Str)?)?
    "free" => { return Ok(f"{worktree_lease.release(home, first, words[2].require(Str)?)?}") }
    "go-entitlement" => { return Ok(f"{exhaustion.go_entitlement_error(target(first).provider, words[2].require(Str)?)}") }
    "record" => { return Ok(f"{exhaustion.record(home, target(first), words[2].require(Str)?, words[3].require(Int)?)?.until}") }
    "active" => {
      let entry = exhaustion.active(home, target(first), words[2].require(Int)?)?
      return Ok(if entry == null { "open" } else { f"{entry.until}" })
    }
    "expired" => { return Ok(f"{exhaustion.expired(home, target(first), words[2].require(Int)?)?}") }
    "probe" => { return Ok(f"{exhaustion.acquire_probe(home, target(first), words[2].require(Int)?)?}") }
    "unprobe" => exhaustion.release_probe(home, target(first))?
    "delay" => { return Ok(f"{exhaustion.reset_delay(first) ?? 0}") }
    else => exit 2
  }
  Ok("ok")
}

for words in steps {
  match step(words) {
    Ok(said) => print (said)
    Err(failure) => print f"refused: {failure.message}"
  }
}
"""
const NOW = 1795478400000
const HOUR = 3600000
const DAY = 86400000
const FIRST = "usrw_00000000-0000-4000-8000-000000000001"
const SECOND = "usrw_00000000-0000-4000-8000-000000000002"
const GO = "pi opencode-go deepseek-v4.1-flash"
const ROUTER = "pi openrouter deepseek/deepseek-v4.1-flash-1214"

let source = p".".resolve()?
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?.resolve()?
(temp / "probe.xsh").write(PROBE)?

proc home(name: Str) -> Result[Path, Error] {
  let made = temp / name
  made.mkdir()?
  Ok(made)
}

proc command(place: Path, steps: List[Step]) -> Result[List[Str], Error] {
  Ok([applet.current_exe()?.display(), f"{temp}/probe.xsh", place.display(), json.encode(steps)?])
}

proc said(place: Path, steps: List[Step]) -> Result[List[Str], Error] {
  let done = xsh_test.exec(command(place, steps)?, place, overlay: {XSH_MODULE_PATH: f"{source}/tools/subagent-bridge/src:{source}/tools/policy"})?
  xsh_test.same_int(done.err, done.code, 0)?
  Ok(done.out.lines())
}

proc says(place: Path, steps: List[Step], want: List[Str]) -> Result[Unit, Error] {
  xsh_test.same(json.encode(steps)?, said(place, steps)?.join("\n"), want.join("\n"))
}

proc refuses(place: Path, step: Step, reason: Str) -> Result[Unit, Error] {
  let answer = said(place, [step])?[0]
  xsh_test.expect(answer.starts_with("refused: "), f"{json.encode(step)?}: {answer}")?
  xsh_test.has(json.encode(step)?, answer, reason)
}

proc one_holder() -> Result[Unit, Error] {
  let place = home("lock")?
  let answers = said(place, [["lock", "a"], ["lock", "a"], ["lock", "b"], ["unlock", "a"], ["lock", "a"]])?
  xsh_test.same("first", answers[0], "ok")?
  xsh_test.has("second", answers[1], "holds")?
  xsh_test.same("the rest", answers[2..].join(" "), "ok ok ok")?
  let holder = json.read(place / "a")?.require(Map[Any])?
  xsh_test.same("fields", ([key for {key} in holder] |> sort-by .).join(" "), "pid proc_start token")?
  let left = [entry for entry in fs.walk(place, gitignore: false)? if entry.path.display().ends_with(".tmp") or entry.path.display().ends_with(".dead")]
  xsh_test.same_int("staged files", left.len(), 0)
}

proc dead_holder() -> Result[Unit, Error] {
  let place = home("dead")?
  (place / "gone").write(r"""{"pid":2147483647,"proc_start":"x","token":"t"}""")?
  (place / "reused").write(json.encode({pid: process.current_pid()?, proc_start: "another start", token: "t"})?)?
  (place / "live").write(json.encode({pid: process.current_pid()?, proc_start: null, token: "t"})?)?
  says(place, [["lock", "gone"], ["lock", "reused"]], ["ok", "ok"])?
  refuses(place, ["lock", "live"], "holds")
}

const HOLD = r"""
proc hold(name: Str) -> Result[Unit, Error] {
  let place = fp"{env.get("BRIDGE_TEST_HOLD") ?? { |_| return Ok() }}"
  (place / name).write("")?
  while !(place / f"go-{name}").exists()? { time.sleep(10ms)? }
  Ok()
}
"""

proc appears(location: Path) -> Result[Unit, Error] {
  for _ in range(1000) {
    return Ok() when location.exists()?
    time.sleep(10ms)?
  }
  Err(xsh_test.TestError.Failed(f"{location.name()} did not appear"))
}

# A process that saw a dead holder stops there until another one has the lock, and again while it reclaims. A third must not get in.
proc late_reclaim() -> Result[Unit, Error] {
  let place = home("late-reclaim")?
  let modules = home("late-reclaim-modules")?
  let text = fp"{source}/tools/subagent-bridge/src/session_lock.xsh".read_text()?
  let seeing = "      reclaim(file, holder.token)?\n"
  let judging = "  let seen = holder_of("
  for anchor in [seeing, judging] { xsh_test.has("where a holder is judged", text, anchor)? }
  (modules / "session_lock.xsh").write(text.replace(seeing, with: "      hold(\"seen\")?\n" + seeing).replace(judging, with: "  hold(\"judging\")?\n" + judging) + HOLD)?
  (place / "s").write(json.encode({pid: 2147483647, proc_start: null, token: "t"})?)?
  let overlay: Map[Bytes] = {XSH_MODULE_PATH: bytes.from_text(f"{modules}:{source}/tools/subagent-bridge/src:{source}/tools/policy")}
  let slow = command(place, [["lock", "s"]])?
  let late = spawn process.command_argv(slow[0], slow, cwd: place, env: overlay.set("BRIDGE_TEST_HOLD", bytes.from_text(place.display())), stdout: place / "late")?
  appears(place / "seen")?
  let quick = command(place, [["lock", "s"], ["until", "done"]])?
  let first = spawn process.command_argv(quick[0], quick, cwd: place, env: overlay, stdout: place / "first")?
  # The file is missing for a moment, between the end of the dead lock and the new one.
  for _ in range(1000) {
    break when "2147483647" not in ((place / "s").read_text() ?? "2147483647")
    time.sleep(10ms)?
  }
  (place / "go-seen").write("")?
  appears(place / "judging")?
  let third = refuses(place, ["lock", "s"], "holds")
  (place / "go-judging").write("")?
  let _ = xsh_test.reaped([late], 30s)?
  third?
  xsh_test.has("the late process", (place / "late").read_text()?, "refused: ")?
  (place / "done").write("")?
  let _ = xsh_test.reaped([first], 30s)?
  xsh_test.same("the holder", (place / "first").read_text()?, "ok\nok\n")
}

proc damaged_lock() -> Result[Unit, Error] {
  let place = home("damaged-lock")?
  let damaged: Map[Str] = {empty: "", number: "7", bare: r"""{"pid":1}""", zero: r"""{"pid":0,"proc_start":null,"token":"t"}"""}
  for {key: name, value: text} in damaged {
    (place / name).write(text)?
    refuses(place, ["lock", name], "names no holder")?
    xsh_test.same(name, (place / name).read_text()?, text)?
  }
}

proc one_owner() -> Result[Unit, Error] {
  let place = home("lease")?
  says(place, [["holder", "/a"], ["claim", "/a", FIRST], ["holder", "/a"], ["ensure", "/a", FIRST], ["claim", "/b", SECOND], ["free", "/a", SECOND], ["holder", "/a"]],
       ["free", "ok", FIRST, "ok", "ok", "false", FIRST])?
  refuses(place, ["claim", "/a", SECOND], "already has active worker")?
  refuses(place, ["ensure", "/a", SECOND], "active for worker")?
  refuses(place, ["claim", "/c", "someone"], "Invalid worker session ID")?
  says(place, [["free", "/a", FIRST], ["free", "/a", FIRST], ["ensure", "/a", SECOND], ["holder", "/a"], ["holder", "/b"]], ["true", "false", "ok", SECOND, SECOND])
}

proc damaged_lease() -> Result[Unit, Error] {
  let place = home("damaged-lease")?
  let lease = place / f".active-worktree-{bytes.from_text("/a").sha256().hex()}"
  lease.mkdir()?
  refuses(place, ["claim", "/a", FIRST], "Incomplete worktree admission lease")?
  (lease / "owner.json").write("not-json")?
  refuses(place, ["holder", "/a"], "Incomplete worktree admission lease")?
  refuses(place, ["free", "/a", FIRST], "Incomplete worktree admission lease")?
  (lease / "owner.json").write(json.encode({version: 1, cwd: "/b", session_id: FIRST})?)?
  refuses(place, ["holder", "/a"], "Invalid worktree admission lease")?
  lease.remove()?
  (place / "elsewhere").mkdir()?
  lease.symlink(to: place / "elsewhere")?
  refuses(place, ["holder", "/a"], "Unrecognized worktree lease path")
}

proc stated() -> Result[Unit, Error] {
  let place = home("stated")?
  says(place, [
    ["delay", "opencode API error (429): GoUsageLimitError - monthly, resets in 5d"], ["delay", "quota exhausted, resets in about 6 days"],
    ["delay", "429 GoUsageLimitError - monthly, resets in 14d 3h"], ["delay", "rate limited; retry_after_s: 45"], ["delay", "insufficient credits"],
    ["delay", "resets in 99999999999999999999 days"],
  ], [f"{5 * DAY}", f"{6 * DAY}", f"{14 * DAY + 3 * HOUR}", "45000", "0", f"{30 * DAY}"])?
  says(place, [
    ["record", "codex a", "429 quota exhausted", NOW], ["record", GO, "429 GoUsageLimitError - monthly, resets in 5d", NOW],
    ["active", "codex a", NOW], ["active", "codex b", NOW], ["active", "codex a", NOW + HOUR + 1], ["active", GO, NOW + HOUR + 1],
    ["active", "pi opencode-go other", NOW], ["active", GO, NOW + 5 * DAY],
  ], [f"{NOW + HOUR}", f"{NOW + 5 * DAY}", f"{NOW + HOUR}", "open", "open", f"{NOW + 5 * DAY}", "open", "open"])
}

proc absolute() -> Result[Unit, Error] {
  let route = "fx gateway deepseek/deepseek-v4.1-flash"
  let error = "provider quota exhaustion: FX reported a quota failure; resets at 2026-11-29T00:00:00.000Z"
  for days in [0, 4, 5, 6] {
    let seen = NOW + days * DAY
    says(home(f"absolute-{days}")?, [["record", route, error, seen], ["active", route, seen]],
         [f"{NOW + 5 * DAY}", if days < 5 { f"{NOW + 5 * DAY}" } else { "open" }])?
  }
  says(home("absolute-far")?, [["record", route, "quota; resets at 2099-01-01T00:00:00.000Z", NOW]], [f"{NOW + 30 * DAY}"])?
  says(home("absolute-bad")?, [["record", route, "quota; resets at 2026-99-99T00:00:00.000Z", NOW]], [f"{NOW + HOUR}"])
}

proc held() -> Result[Unit, Error] {
  says(home("held")?, [["record", GO, "429 resets in 5d", NOW], ["record", GO, "429 resets in 10d", NOW + 1]], [f"{NOW + 5 * DAY}", f"{NOW + 5 * DAY}"])
}

proc credit() -> Result[Unit, Error] {
  let place = home("credit")?
  let cut = f"{NOW + DAY}"
  says(place, [
    ["record", "pi openai gpt-6-luna", "429 Retry-After: 60", NOW], ["active", "codex gpt-6-luna", NOW],
    ["record", "pi openai gpt-6.1-terra", "insufficient credits", NOW], ["active", "pi openai gpt-6.3-astra", NOW],
    ["active", "pi openrouter other", NOW], ["active", "codex gpt-6.1-terra", NOW],
    ["record", "codex a", "Error: Insufficient credits for Codex.\nBuy extra usage or upgrade", NOW], ["active", "codex b", NOW], ["active", GO, NOW],
    ["record", GO, "account billing limit reached; add a payment method", NOW], ["active", "pi opencode-go other", NOW], ["active", "pi devin swe", NOW],
    ["active", "codex b", NOW + DAY - 1], ["active", "codex b", NOW + DAY + 1],
  ], [f"{NOW + 60000}", "open", cut, cut, "open", "open", cut, cut, "open", cut, cut, "open", cut, "open"])
}

proc go_entitlement() -> Result[Unit, Error] {
  let place = home("go-entitlement")?
  let cut = f"{NOW + DAY}"
  let failure = "403 An active OpenCode Go subscription is required to use this model."
  says(place, [
    ["go-entitlement", GO, failure], ["go-entitlement", GO, "403 Forbidden"], ["go-entitlement", GO, "refusal"],
    ["go-entitlement", ROUTER, failure],
    ["record", "xfx opencode-go model", failure, NOW],
    ["active", GO, NOW], ["active", "fx opencode-go other", NOW], ["active", "xfx opencode-go other", NOW],
    ["active", ROUTER, NOW], ["active", "fx gateway other", NOW],
    ["active", GO, NOW + DAY + 1],
  ], ["true", "false", "false", "false", cut, cut, cut, cut, "open", "open", "open"])
}

pure limited(source_name: Str) -> Str {
  json.encode({error: {message: "insufficient credits right now", metadata: {limit_source: source_name}}})?
}

proc pools() -> Result[Unit, Error] {
  let daily = home("daily")?
  says(daily, [["record", ROUTER, limited("openrouter_free_tier_daily"), NOW + 1], ["active", "pi openrouter other", NOW + 1], ["active", GO, NOW + 1]],
       [f"{NOW + DAY}", f"{NOW + DAY}", "open"])?
  says(home("minute")?, [["record", ROUTER, "HTTP 429\nRetry-After: 120\n" + limited("openrouter_free_tier_per_minute"), NOW], ["active", "pi openrouter other", NOW]],
       [f"{NOW + 120000}", f"{NOW + 120000}"])?
  says(home("flight")?, [["record", ROUTER, limited("openrouter_in_flight_budget"), NOW], ["active", "pi openrouter other", NOW]], [f"{NOW + 60000}", "open"])?
  says(home("upstream")?, [["record", ROUTER, limited("upstream_provider_shared_pool"), NOW], ["active", "pi openrouter other", NOW]], [f"{NOW + HOUR}", "open"])?
  says(home("key")?, [["record", ROUTER, limited("openrouter_key_limit"), NOW], ["active", "pi openrouter other", NOW]], [f"{NOW + DAY}", f"{NOW + DAY}"])
}

proc headers() -> Result[Unit, Error] {
  var index = 0
  for {key: text, value: delay} in {
    ["429\nRetry-After: Tue, 24 Nov 2026 00:01:30 GMT"]: 90000, ["Retry-After: 30"]: 30000, [f"x-ratelimit-reset: {NOW + 42000}"]: 42000,
    [f"x-ratelimit-reset: {NOW / 1000 + 42}"]: 42000, ["Retry-After: Mon, 23 Nov 2026 00:00:00 GMT"]: HOUR,
  } {
    index += 1
    says(home(f"header-{index}")?, [["record", ROUTER, text, NOW]], [f"{NOW + delay}"])?
  }
}

proc probes() -> Result[Unit, Error] {
  let later = NOW + HOUR + 1
  says(home("probes")?, [
    ["record", ROUTER, "429 resets in 1h", NOW], ["expired", ROUTER, NOW], ["expired", ROUTER, later], ["probe", ROUTER, later], ["probe", ROUTER, later],
    ["unprobe", ROUTER], ["probe", ROUTER, later], ["probe", ROUTER, later + 120001],
  ], [f"{NOW + HOUR}", "false", "true", "true", "false", "ok", "true", "true"])
}

proc held_by(place: Path, pid: Int) -> Result[Path, Error] {
  let lock = place / "exhaustion.json.lock"
  lock.write(json.encode({pid: pid, proc_start: null, token: "t"})?)?
  Ok(lock)
}

proc stale() -> Result[Unit, Error] {
  let place = home("stale")?
  let lock = held_by(place, 2147483647)?
  says(place, [["record", "codex a", "resets in 1h", NOW]], [f"{NOW + HOUR}"])?
  xsh_test.expect(!lock.exists()?, "the lock stayed")
}

proc busy_store() -> Result[Unit, Error] {
  let place = home("busy")?
  let _ = held_by(place, process.current_pid()?)?
  refuses(place, ["record", "codex a", "resets in 1h", NOW], "store is locked")?
  xsh_test.expect(!(place / "exhaustion.json").exists()?, "the store was written")
}

proc concurrent() -> Result[Unit, Error] {
  let place = home("concurrent")?
  let overlay: Map[Bytes] = {XSH_MODULE_PATH: bytes.from_text(f"{source}/tools/subagent-bridge/src:{source}/tools/policy")}
  var children: List[ProcessHandle] = []
  for index in range(6) {
    let words = command(place, [["record", f"codex m{index}", "resets in 1h", NOW]])?
    children += [spawn process.command_argv(words[0], words, cwd: place, env: overlay, stdout: p"/dev/null")?]
  }
  for child in children { let _ = xsh_test.reaped([child], 30s)? }
  let routes = json.read(place / "exhaustion.json")?.require(Map[Any])?["routes"].require(Map[Any])?
  xsh_test.same_int("routes", routes.len(), 6)
}

proc damaged_store() -> Result[Unit, Error] {
  let place = home("damaged-store")?
  for text in [r"""{"schema_version":2,"routes":{}}""", "{not json", "[]", r"""{"schema_version":1,"routes":{"a":{"until":"soon"}}}""", r"""{"schema_version":1,"routes":{},"probes":7}"""] {
    (place / "exhaustion.json").write(text)?
    refuses(place, ["active", "codex a", NOW], "Invalid provider exhaustion store")?
    refuses(place, ["record", "codex a", "resets in 1h", NOW], "Invalid provider exhaustion store")?
    xsh_test.same("the store", (place / "exhaustion.json").read_text()?, text)?
  }
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "a-session-lock-has-one-holder" => one_holder()
    "a-dead-holder-loses-the-session-lock" => dead_holder()
    "a-late-reclaim-leaves-a-new-holder-alone" => late_reclaim()
    "a-damaged-session-lock-is-left-alone" => damaged_lock()
    "a-worktree-lease-has-one-owner" => one_owner()
    "a-damaged-lease-fails-closed" => damaged_lease()
    "a-stated-reset-becomes-a-deadline" => stated()
    "an-absolute-reset-cannot-drift" => absolute()
    "a-hold-is-not-extended" => held()
    "credit-ends-a-whole-account" => credit()
    "go-entitlement-cuts-off-shared-pool" => go_entitlement()
    "a-limit-source-names-its-pool" => pools()
    "retry-headers-become-deadlines" => headers()
    "one-worker-probes-an-expired-route" => probes()
    "a-stale-store-lock-is-reclaimed" => stale()
    "a-held-store-lock-is-refused" => busy_store()
    "concurrent-records-all-survive" => concurrent()
    "a-damaged-store-is-refused" => damaged_store()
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
