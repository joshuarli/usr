##! Tests for the Code Mode startup classifier and its PTY driver, which runs against fake CLIs and never types.

use admission
use rig
use xsh_test

const CONFIRMATION = "CodeMode(experimental)\nInCodeMode,ClaudeworksbywritingandrunningJavaScriptthatcallsitstools.\n❯No,startwithoutit\nYes,turnonCodeMode\nEntertoconfirm·Esctostartwithoutit"
const DECLINED = "Claude Codev2.1.337 ⚠Code Mode (experimental) is off for this session, as you chose."

proc expect_state(label: Str, screen: Str, want: admission.State) -> Result[Unit, Error] {
  let found = admission.classify(screen)?
  guard let seen = found else { return Err(xsh_test.TestError.Failed(f"{label}: nothing classified")) }
  xsh_test.expect(seen.state == want, f"{label}: expected {json.encode(want)?}, got {json.encode(seen.state)?}")
}

proc test_states() -> Result[Unit, Error] {
  expect_state("on", "⚠ Code Mode (experimental) is on · this session can be resumed only with Code Mode on", .On)?
  expect_state("restart", "Code Mode (experimental) will be on after you quit and start Claude Code again the same way.", .Restart)?
  expect_state("needs-confirmation", CONFIRMATION, .NeedsConfirmation)?
  expect_state("declined", DECLINED, .Declined)?
  xsh_test.expect(admission.classify("Claude Codev2.1.337 ❯")? == null, "an unrelated screen classifies as nothing")
}

proc test_unavailable_keeps_its_reason() -> Result[Unit, Error] {
  let screen = "⚠Code Mode (experimental) isn't available: it isn't offered yet through a gateway or proxy⚠other"
  let found = admission.classify(screen)?
  guard let seen = found else { return Err(xsh_test.TestError.Failed("nothing classified")) }
  xsh_test.expect(seen.state == .Unavailable, "unavailable state")?
  xsh_test.has("reason", seen.detail, "gatewayorproxy")?
  xsh_test.lacks("reason", seen.detail, "other")
}

proc test_ansi_and_cursor_moves_are_removed() -> Result[Unit, Error] {
  let esc = "\x1b"
  let raw = bytes.from_text(f"{esc}[2J{esc}[HCode{esc}[1CMode{esc}[1C(experimental){esc}[1Cis{esc}[1Con{esc}]0;title\x07")
  expect_state("stripped", admission.text_of(raw)?, .On)
}

proc fake_cli(base: Path, name: Str, script: Str) -> Result[Path, Error] {
  let location = fp"{base}/fake-claude-{name}"
  xsh_test.write_exec(location, "#!/bin/sh\n" + script)?
  Ok(location)
}

proc run_fake(base: Path, name: Str, script: Str, timeout_ms: Int) -> Result[admission.Probed, Error] {
  let location = fake_cli(base, name, script)?
  var overlay: Map[Str] = {}
  overlay["PATH"] = env.get("PATH") ?? "/usr/bin:/bin"
  admission.probe([location.display()], base, overlay, timeout_ms)
}

proc test_reports_confirmation_without_answering_it(base: Path) -> Result[Unit, Error] {
  let probed = run_fake(base, "confirm", "printf 'Yes, turn on Code Mode\\n'\nread line\necho ANSWERED\nsleep 60\n", 10000)?
  xsh_test.expect(probed.admission.state == .NeedsConfirmation, "the confirmation is reported")?
  xsh_test.expect(probed.admission.seconds < 10.0, f"the probe took {probed.admission.seconds}s")?
  xsh_test.lacks("screen", probed.screen, "ANSWERED")
}

proc test_a_child_that_floods_output_is_still_reaped(base: Path) -> Result[Unit, Error] {
  let script = "trap '' TERM\nprintf 'Code Mode (experimental) is on\\n'\nwhile :; do head -c 65536 /dev/zero | tr '\\\\0' x; done\n"
  let probed = run_fake(base, "flood", script, 5000)?
  xsh_test.expect(probed.admission.state == .On, "the banner is classified before the flood")
}

proc silent_terminal() -> admission.Terminal {
  admission.Terminal(master: -1, pid: 0, first: [], first_held: 0, chunks: [], held: 0, gap: false, exited: false)
}

proc flooded(start: admission.Terminal, chunks: Int) -> admission.Terminal {
  var terminal = start
  let filler = bytes.from_text(["x" for _ in range(65536)].join(""))
  for _ in range(chunks) { terminal = admission.append(terminal, filler) }
  terminal
}

proc test_the_banner_outlives_a_flood_beyond_the_retained_window() -> Result[Unit, Error] {
  let whole = bytes.from_text("Code Mode (experimental) is on é")
  var terminal = admission.append(silent_terminal(), whole.slice(0, whole.len() - 1))
  terminal = admission.append(terminal, whole.slice(whole.len() - 1, whole.len()))
  terminal = flooded(terminal, 200)
  xsh_test.expect(terminal.gap, "the flood dropped output between the first read and the most recent")?
  xsh_test.expect(terminal.held <= 4194304 + 65536, f"the recent output is bounded, held {terminal.held}")?
  expect_state("after the flood", admission.screen_of(terminal)?, .On)
}

proc test_a_short_session_keeps_every_read_whole() -> Result[Unit, Error] {
  let whole = bytes.from_text("Code Mode (experimental) is on é")
  var terminal = admission.append(silent_terminal(), whole.slice(0, whole.len() - 1))
  terminal = admission.append(terminal, whole.slice(whole.len() - 1, whole.len()))
  xsh_test.expect(!terminal.gap, "nothing was dropped")?
  xsh_test.same("screen", admission.screen_of(terminal)?, "Code Mode (experimental) is on é")
}

proc test_no_banner_times_out(base: Path) -> Result[Unit, Error] {
  let probed = run_fake(base, "silent", "sleep 60\n", 1000)?
  xsh_test.expect(probed.admission.state == .NoBanner, "silence classifies as no banner")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let base = scratch.host_path()?
  match name {
    "states" => test_states()
    "unavailable-keeps-its-reason" => test_unavailable_keeps_its_reason()
    "ansi-and-cursor-moves-are-removed" => test_ansi_and_cursor_moves_are_removed()
    "reports-confirmation-without-answering-it" => test_reports_confirmation_without_answering_it(base)
    "a-child-that-floods-output-is-still-reaped" => test_a_child_that_floods_output_is_still_reaped(base)
    "the-banner-outlives-a-flood-beyond-the-retained-window" => test_the_banner_outlives_a_flood_beyond_the_retained_window()
    "a-short-session-keeps-every-read-whole" => test_a_short_session_keeps_every_read_whole()
    "no-banner-times-out" => test_no_banner_times_out(base)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

const CASES = ["states", "unavailable-keeps-its-reason", "ansi-and-cursor-moves-are-removed", "reports-confirmation-without-answering-it",
  "a-child-that-floods-output-is-still-reaped", "the-banner-outlives-a-flood-beyond-the-retained-window",
  "a-short-session-keeps-every-read-whole", "no-banner-times-out"]

let selected = if args.len() > 1 { args[1..] } else { CASES }
var failures = 0
for name in selected {
  if !rig.run_named(name, run_case(name)) { failures += 1 }
}
exit rig.finish(failures, selected.len())
