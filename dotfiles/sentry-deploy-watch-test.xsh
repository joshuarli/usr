use xsh_test

type Fixture = {root: Path, bin: Path, work: Path, script: Path, state: Path}

const LABEL = "system-token fallback reads"
const GUARD_LABEL = "sentry#135022 store guard"
const PIN_ANCHOR = "const PINS: List[Pin] = [\n"
const PIN_ENTRY = "  {repo: \"acme/widgets\", sha: \"0123456789abcdef0123\", branch: \"master\", label: \"widgets pin\"},\n"

let source = p".".resolve()?
let shipped = Path(env.get_or("DEPLOY_WATCH_SCRIPT", f"{source}/dotfiles/base/.agents/skills/sentry-deploy-watch/scripts/deploy_watch.xsh")?)
let xsh = applet.current_exe()?
let NOW = time.now() / 1000

let pup_stub = r"""#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_DIR/pup.calls"
if [ -f "$FAKE_DIR/pup.fail" ]; then
    echo "pup boom" >&2
    exit 3
fi
cat "$FAKE_DIR/pup.json"
"""
let gh_stub = r"""#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_DIR/gh.calls"
if [ -f "$FAKE_DIR/gh.fail" ]; then
    echo "gh boom" >&2
    exit 4
fi
case "$1" in
    pr) cat "$FAKE_DIR/pr.json" ;;
    api) cat "$FAKE_DIR/compare.txt" ;;
esac
"""
let osascript_stub = r"""#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_DIR/notifications"
"""

## The pup answer for the us region: twelve nonzero points in the last quarter hour.
proc active_us() -> Str {
  let points = [f"[{(NOW - 60 * step) * 1000}, 1000.0]" for step in range(12)]
  "{\"data\": {\"series\": [{\"scope\": \"region:us,source:store\", \"pointlist\": [" + points.join(", ") + "]}]}}"
}

## Three small nonzero points: active, but under both resume thresholds.
proc trickle_us() -> Str {
  let points = [f"[{(NOW - 60 * step) * 1000}, 100.0]" for step in range(3)]
  "{\"data\": {\"series\": [{\"scope\": \"region:us,source:store\", \"pointlist\": [" + points.join(", ") + "]}]}}"
}

## The us series is present but carries only zeros: quiet.
proc quiet_us() -> Str {
  "{\"data\": {\"series\": [{\"scope\": \"region:us,source:store\", \"pointlist\": [[" + f"{NOW * 1000}" + ", 0.0]]}]}}"
}

proc fixture(root: Path, pinned: Bool = false) -> Result[Fixture, Error] {
  let bin = fp"{root}/bin"
  let work = fp"{root}/work"
  bin.mkdir()?
  work.mkdir()?
  xsh_test.write_exec(fp"{bin}/pup", pup_stub)?
  xsh_test.write_exec(fp"{bin}/gh", gh_stub)?
  xsh_test.write_exec(fp"{bin}/osascript", osascript_stub)?
  var text = shipped.read_text()?
  if pinned {
    xsh_test.has("pin anchor", text, PIN_ANCHOR)?
    text = text.replace(PIN_ANCHOR, with: PIN_ANCHOR + PIN_ENTRY)
  }
  let script = fp"{work}/deploy_watch.xsh"
  script.write(text)?
  fp"{root}/pr.json".write("{\"isDraft\": false, \"state\": \"OPEN\"}\n")?
  fp"{root}/compare.txt".write("ahead\n")?
  Ok(Fixture(root: root, bin: bin, work: work, script: script, state: fp"{work}/deploy-watch-state.json"))
}

proc set_pup(f: Fixture, body: Str) -> Result[Unit, Error] {
  fp"{f.root}/pup.json".write(body)
}

proc set_pr(f: Fixture, state: Str) -> Result[Unit, Error] {
  fp"{f.root}/pr.json".write(f"{{\"isDraft\": false, \"state\": \"{state}\"}}\n")
}

proc set_flag(f: Fixture, name: Str, on: Bool) -> Result[Unit, Error] {
  let flag = fp"{f.root}/{name}"
  if on { flag.write("")? } else if flag.exists()? { flag.remove()? }
  Ok()
}

proc watch(f: Fixture) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([xsh.display(), f.script.display()], f.work,
    overlay: {PATH: f"{f.bin}:{env.get_or("PATH", "")?}", FAKE_DIR: f.root.display()}, limit: 60s)
}

proc notes(f: Fixture) -> Result[Str, Error] {
  let log = fp"{f.root}/notifications"
  if log.exists()? { log.read_text() } else { Ok("") }
}

proc calls(f: Fixture, tool: Str) -> Result[Str, Error] {
  fp"{f.root}/{tool}.calls".read_text()
}

proc occurrences(text: Str, needle: Str) -> Int {
  text.split(needle).len() - 1
}

## A state file in the shape the retired Python watcher wrote it (indent=1).
proc legacy_state(f: Fixture, us_status: Str, last_remind: Int) -> Result[Unit, Error] {
  f.state.write(f"""{{
 "{LABEL}:us": {{
  "status": "{us_status}",
  "last_ts": 1.0,
  "last_remind": {last_remind},
  "baseline_total": 12000.0,
  "flip_notified": false
 }},
 "guard:getsentry/sentry#135022": {{
  "isDraft": false,
  "state": "OPEN"
 }},
 "_health": {{
  "last_run": 1,
  "last_success": 1,
  "failing": false,
  "failures": []
 }}
}}""")
}

proc succeeded(label: Str, result: xsh_test.Run) -> Result[Unit, Error] {
  xsh_test.same_int(f"{label} exit ({result.err}{result.out})", result.code, 0)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = scratch.host_path()?
  match name {
    "first-run-seeds-a-silent-baseline" => {
      let f = fixture(root)?
      set_pup(f, active_us())?
      let first = watch(f)?
      succeeded("first", first)?
      xsh_test.expect(first.out.starts_with("BASELINE SEEDED\n"), f"missing seed banner: {first.out}")?
      xsh_test.has("us line", first.out, f"{LABEL} [us]: active (pts=12 total=12000 residual=100% last=")?
      xsh_test.has("unseen group", first.out, f"{LABEL} [de]: unknown (pts=0 total=0 residual=0% last=--:--Z)")?
      xsh_test.has("guard line", first.out, f"guard {GUARD_LABEL}: {{'isDraft': False, 'state': 'OPEN'}}")?
      xsh_test.has("health line", first.out, "health: failing=False")?
      xsh_test.same_int("report printed once", occurrences(first.out, "health: failing"), 1)?
      xsh_test.same("no notification", notes(f)?, "")?
      xsh_test.has("state keeps the baseline", f.state.read_text()?, "\"baseline_total\": 12000")?
      let second = watch(f)?
      succeeded("second", second)?
      xsh_test.lacks("seed banner only once", second.out, "BASELINE SEEDED")?
      xsh_test.same("still silent", notes(f)?, "")
    }
    "pup-and-gh-are-called-with-the-same-arguments" => {
      let f = fixture(root, pinned: true)?
      set_pup(f, active_us())?
      succeeded("run", watch(f)?)?
      xsh_test.has("pup", calls(f, "pup")?, "metrics query --query=sum:sentry.options.store.get.count{source:store AND key:sentry:system-token} by {region}.as_count() --from=3h --to=now\n")?
      xsh_test.has("guard", calls(f, "gh")?, "pr view 135022 --repo getsentry/sentry --json state,isDraft\n")?
      xsh_test.has("pin", calls(f, "gh")?, "api repos/acme/widgets/compare/0123456789abcdef0123...master --jq .status\n")
    }
    "active-to-quiet-notifies-cut-over" => {
      let f = fixture(root)?
      set_pup(f, active_us())?
      succeeded("seed", watch(f)?)?
      set_pup(f, quiet_us())?
      let quiet = watch(f)?
      succeeded("quiet", quiet)?
      xsh_test.has("line", quiet.out, f"{LABEL} [us]: quiet (pts=0 ")?
      xsh_test.has("notification", notes(f)?, f"{LABEL}: us quiet for 45m — looks cut over.")?
      xsh_test.has("title", notes(f)?, "with title \"Deploy watch\" sound name \"Glass\"")?
      xsh_test.same_int("one notification", occurrences(notes(f)?, "looks cut over"), 1)?
      succeeded("stays quiet", watch(f)?)?
      xsh_test.same_int("quiet notifies once", occurrences(notes(f)?, "looks cut over"), 1)
    }
    "quiet-to-active-above-thresholds-notifies-resumed" => {
      let f = fixture(root)?
      set_pup(f, quiet_us())?
      succeeded("seed", watch(f)?)?
      xsh_test.same("seeded silently", notes(f)?, "")?
      set_pup(f, active_us())?
      succeeded("resume", watch(f)?)?
      xsh_test.has("notification", notes(f)?, f"{LABEL}: us resumed (12 pts, 12000 in 45m) — regression?")
    }
    "quiet-to-active-below-thresholds-stays-silent" => {
      let f = fixture(root)?
      set_pup(f, quiet_us())?
      succeeded("seed", watch(f)?)?
      set_pup(f, trickle_us())?
      succeeded("trickle", watch(f)?)?
      xsh_test.same("no resume notice", notes(f)?, "")
    }
    "failing-pup-marks-the-watcher-blind-once-and-recovered-once" => {
      let f = fixture(root)?
      set_pup(f, active_us())?
      succeeded("seed", watch(f)?)?
      set_flag(f, "pup.fail", true)?
      let blind = watch(f)?
      xsh_test.same_int("blind exit", blind.code, 1)?
      xsh_test.has("failed line", blind.out, f"{LABEL}: FAILED (pup failed rc=3: pup boom) — keeping last good state")?
      xsh_test.has("health", blind.out, f"health: failing=True ['{LABEL}: pup failed rc=3: pup boom']")?
      xsh_test.has("blind notice", notes(f)?, f"Watcher failing (blind): {LABEL}: pup failed rc=3: pup boom")?
      xsh_test.has("last good state kept", f.state.read_text()?, f"\"{LABEL}:us\"")?
      xsh_test.same_int("still failing", watch(f)?.code, 1)?
      xsh_test.same_int("blind once", occurrences(notes(f)?, "Watcher failing (blind)"), 1)?
      xsh_test.same_int("no recovery yet", occurrences(notes(f)?, "Watcher recovered"), 0)?
      set_flag(f, "pup.fail", false)?
      succeeded("recovery", watch(f)?)?
      xsh_test.same_int("recovered once", occurrences(notes(f)?, "Watcher recovered — all sources responding again."), 1)?
      succeeded("healthy again", watch(f)?)?
      xsh_test.same_int("recovered still once", occurrences(notes(f)?, "Watcher recovered"), 1)?
      xsh_test.same_int("blind still once", occurrences(notes(f)?, "Watcher failing (blind)"), 1)
    }
    "failing-gh-marks-the-watcher-blind" => {
      let f = fixture(root)?
      set_pup(f, active_us())?
      succeeded("seed", watch(f)?)?
      set_flag(f, "gh.fail", true)?
      let blind = watch(f)?
      xsh_test.same_int("exit", blind.code, 1)?
      xsh_test.has("guard line", blind.out, f"guard {GUARD_LABEL}: FAILED (gh failed rc=4: gh boom)")?
      xsh_test.has("blind notice", notes(f)?, f"Watcher failing (blind): {GUARD_LABEL}: gh failed rc=4: gh boom")
    }
    "guard-state-change-notifies" => {
      let f = fixture(root)?
      set_pup(f, active_us())?
      succeeded("seed", watch(f)?)?
      succeeded("unchanged", watch(f)?)?
      xsh_test.same("unchanged is silent", notes(f)?, "")?
      set_pr(f, "MERGED")?
      let merged = watch(f)?
      succeeded("merged", merged)?
      xsh_test.has("line", merged.out, f"guard {GUARD_LABEL}: {{'isDraft': False, 'state': 'MERGED'}}")?
      xsh_test.has("notification", notes(f)?, f"{GUARD_LABEL} changed: state=MERGED draft=False. MERGED — check its gates NOW.")?
      set_pr(f, "CLOSED")?
      succeeded("closed", watch(f)?)?
      xsh_test.has("closed notice", notes(f)?, f"{GUARD_LABEL} changed: state=CLOSED draft=False. Re-check gates.")
    }
    "pin-containment-change-notifies" => {
      let f = fixture(root, pinned: true)?
      set_pup(f, active_us())?
      let seed = watch(f)?
      succeeded("seed", seed)?
      xsh_test.has("pin line", seed.out, "pin widgets pin: contained=True")?
      xsh_test.same("seeded silently", notes(f)?, "")?
      fp"{f.root}/compare.txt".write("diverged\n")?
      let lost = watch(f)?
      succeeded("lost", lost)?
      xsh_test.has("lost line", lost.out, "pin widgets pin: contained=False")?
      xsh_test.has("lost notice", notes(f)?, "widgets pin: required commit NO LONGER contained — investigate!")?
      fp"{f.root}/compare.txt".write("equal\n")?
      succeeded("landed", watch(f)?)?
      xsh_test.has("landed notice", notes(f)?, "widgets pin: required commit now contained in master.")?
      xsh_test.same_int("two pin notices", occurrences(notes(f)?, "widgets pin:"), 2)
    }
    "state-file-from-the-python-watcher-keeps-working" => {
      let f = fixture(root)?
      legacy_state(f, "active", NOW)?
      set_pup(f, quiet_us())?
      let result = watch(f)?
      succeeded("legacy", result)?
      xsh_test.lacks("not a first run", result.out, "BASELINE SEEDED")?
      xsh_test.has("notification", notes(f)?, f"{LABEL}: us quiet for 45m — looks cut over.")?
      xsh_test.same_int("only the one notice", notes(f)?.lines().len(), 1)
    }
    "still-active-reminds-after-four-hours-only" => {
      let f = fixture(root)?
      legacy_state(f, "active", NOW - 5 * 3600)?
      set_pup(f, active_us())?
      succeeded("stale", watch(f)?)?
      xsh_test.has("reminder", notes(f)?, f"{LABEL}: us still active (12 pts in 45m, last ")?
      succeeded("again", watch(f)?)?
      xsh_test.same_int("reminded once", occurrences(notes(f)?, "still active"), 1)
    }
    "decay-below-ten-percent-of-baseline-flips-once" => {
      let f = fixture(root)?
      legacy_state(f, "active", NOW)?
      set_pup(f, trickle_us())?
      succeeded("flip", watch(f)?)?
      xsh_test.has("notice", notes(f)?, f"{LABEL}: us flipping — residual 2% of baseline, draining.")?
      succeeded("again", watch(f)?)?
      xsh_test.same_int("flips once", occurrences(notes(f)?, "flipping"), 1)
    }
    "series-appearing-after-unknown-notifies" => {
      let f = fixture(root)?
      set_pup(f, "{\"data\": {\"series\": []}}")?
      succeeded("seed", watch(f)?)?
      xsh_test.same("seeded silently", notes(f)?, "")?
      set_pup(f, active_us())?
      succeeded("appeared", watch(f)?)?
      xsh_test.has("notice", notes(f)?, f"{LABEL}: us series appeared (12 pts, 12000 in 45m) — was unobservable.")
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "first-run-seeds-a-silent-baseline", "pup-and-gh-are-called-with-the-same-arguments", "active-to-quiet-notifies-cut-over",
  "quiet-to-active-above-thresholds-notifies-resumed", "quiet-to-active-below-thresholds-stays-silent",
  "failing-pup-marks-the-watcher-blind-once-and-recovered-once", "failing-gh-marks-the-watcher-blind", "guard-state-change-notifies",
  "pin-containment-change-notifies", "state-file-from-the-python-watcher-keeps-working", "still-active-reminds-after-four-hours-only",
  "decay-below-ten-percent-of-baseline-flips-once", "series-appearing-after-unknown-notifies",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
