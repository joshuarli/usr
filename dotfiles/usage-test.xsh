use xsh_test

let source = p".".resolve()?
const LAUNCHER = "dotfiles/base/.local/bin/usage"
const IMPLEMENTATION = "tools/usage/src/usage.xsh"
const FOOTER = "Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"
const NAMES = ["claude", "codex", "muse", "dsh", "agy", "opencode", "openrouter", "vercel", "openai", "xfx", "xfx-subscription"]
const DROPPED = ["NO_COLOR", "DEEPSEEK_API_KEY", "OPENROUTER_API_KEY", "OPENROUTER_MANAGEMENT_API_KEY", "AI_GATEWAY_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", "VERCEL_OIDC_TOKEN", "USAGE_AUTO_GATEWAY", "CLAUDE_CONFIG_DIR", "CLAUDE_SECURESTORAGE_CONFIG_DIR", "USAGE_COLOR_OUT", "USAGE_COLOR_ERR", "USAGE_RPC_TIMEOUT_SECONDS", "USAGE_ROOT", "XFX_STATE_HOME", "FX_HOME", "XD_STATE_HOME", "XDG_STATE_HOME", "XFX_XD_DIR"]
const FUTURE_MS = "7258118400000"
const FUTURE_ISO = "2200-01-01T00:00:00.000Z"
const IDLE = "#!/bin/sh\nexit 0\n"
const CURL = r"""#!/bin/sh
url=""
for last in "$@"; do url=$last; done
{ printf 'URL %s\n' "$url"; cat; printf 'END\n'; } >> "$UD_LOG"
case "$url" in
  https://openrouter.ai/api/v1/key) f=openrouter-key ;;
  https://openrouter.ai/api/v1/credits) f=openrouter-credits ;;
  https://api.openai.com/*) f=openai$(printf '%s' "${url#https://api.openai.com/v1/organization}" | sed 's/start_time=[0-9]*/start/' | tr -c 'A-Za-z0-9_\n' '-') ;;
  *) f=$(printf '%s' "$url" | sed 's|^https://||; s|/.*$||') ;;
esac
status=200
[ ! -f "$UD_FIX/$f.status" ] || status=$(cat "$UD_FIX/$f.status")
if [ -f "$UD_FIX/$f.json" ]; then cat "$UD_FIX/$f.json"; else printf '{}'; fi
printf '\n%s' "$status"
"""
const RPC_HEAD = r"""while IFS= read -r line; do
  case "$line" in
    *'"id":1'*) printf '%s\n' '{"jsonrpc":"2.0","id":1,"result":{}}' ;;
    *'"id":2'*) sleep """
const RPC_TAIL = r"""; printf '%s\n%s\n' '{"jsonrpc":"2.0","method":"progress","params":{}}' "{\"jsonrpc\":\"2.0\",\"id\":2,\"result\":$(cat "$UD_FIX/rpc.json")}" ;;
  esac
done
"""
const MUSE_HEAD = r"""#!/bin/sh
case "$1" in
  usage)
    n=0
    [ ! -f "$UD_FIX/usage.count" ] || n=$(cat "$UD_FIX/usage.count")
    n=$((n + 1))
    echo "$n" > "$UD_FIX/usage.count"
    if [ -f "$UD_FIX/muse.fail" ]; then echo 'command failed' >&2; exit 3; fi
    if [ -f "$UD_FIX/muse.$n.json" ]; then cat "$UD_FIX/muse.$n.json"; else cat "$UD_FIX/muse.last.json"; fi ;;
  serve)
    echo called >> "$UD_FIX/serve.log"
"""
const MUSE_TAIL = "\n    ;;\nesac\n"
const CODEX_INFO = "{\"rateLimitsByLimitId\":{\"codex\":{\"planType\":\"pro\",\"primary\":{\"usedPercent\":12,\"windowDurationMins\":300,\"resetsAt\":7258118400},\"secondary\":{\"usedPercent\":72.25,\"windowDurationMins\":10080,\"resetsAt\":7258118400}}}}"
const GAP = "{\"allowance\":null,\"reason\":\"server_sent_no_usage\",\"hint\":null}"

pure allowance(percent: Int) -> Str {
  "{\"allowance\":{\"tier\":\"Muse Code Everyday Usage\",\"window\":{\"usedPercent\":0,\"resetsAtMs\":" + FUTURE_MS + "},\"weekly\":{\"usedPercent\":" + f"{percent}" + ",\"resetsAtMs\":" + FUTURE_MS + "}},\"reason\":null,\"hint\":null}"
}

type Rig = {root: Path, home: Path, stubs: Path, fix: Path, log: Path}

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

proc sh_in(dir: Path, script: Str) -> Result[xsh_test.Run, Error] {
  let result = xsh_test.exec(["sh", "-c", "set -eu; " + script], dir, limit: 60s)?
  xsh_test.same_int(f"{script}: {result.err}", result.code, 0)?
  Ok(result)
}

proc stub(rig: Rig, name: Str, body: Str) -> Result[Unit, Error] {
  xsh_test.write_exec(fp"{rig.stubs}/{name}", body)
}

proc fixture(rig: Rig, name: Str, text: Str) -> Result[Unit, Error] {
  fp"{rig.fix}/{name}".write(text)
}

proc make_rig(scratch: Path) -> Result[Rig, Error] {
  let rig = Rig(root: scratch, home: fp"{scratch}/home", stubs: fp"{scratch}/stubs", fix: fp"{scratch}/fix", log: fp"{scratch}/log")
  rig.home.mkdir(parents: true)?
  rig.stubs.mkdir(parents: true)?
  rig.fix.mkdir(parents: true)?
  rig.log.write("")?
  let sums = process.which("sha256sum")?
  let _ = sh_in(scratch, f"ln -s '{sums.display()}' '{rig.stubs}/sha256sum'")?
  stub(rig, "curl", CURL)?
  fixture(rig, "rpc.json", "{}")?
  Ok(rig)
}

proc base_overlay(rig: Rig) -> Map[Str] {
  var overlay = xsh_test.single("PATH", f"{rig.stubs}:/usr/bin:/bin")
  overlay["HOME"] = rig.home.display()
  overlay["SYNC_XSH_CACHE"] = xsh_cache()
  overlay["UD_FIX"] = rig.fix.display()
  overlay["UD_LOG"] = rig.log.display()
  overlay
}

proc run_with(rig: Rig, argv: List[Str], overlay: Map[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(["sh", f"{source}/{LAUNCHER}"] + argv, rig.root, overlay: overlay, drop: unset_names(overlay), limit: 120s)
}

proc run_usage(rig: Rig, argv: List[Str]) -> Result[xsh_test.Run, Error] {
  run_with(rig, argv, base_overlay(rig))
}

proc fixture_root(rig: Rig, policy: Str) -> Result[Path, Error] {
  let root = fp"{rig.root}/fixture-root"
  fp"{root}/dotfiles/base/.local/bin".mkdir(parents: true)?
  fp"{root}/tools/policy".mkdir(parents: true)?
  fp"{root}/{LAUNCHER}".write(fp"{source}/{LAUNCHER}".read_text()?)?
  let _ = sh_in(rig.root, f"ln -s '{source}/bootstrap' '{root}/bootstrap'")?
  let _ = sh_in(rig.root, f"ln -s '{source}/tools/usage' '{root}/tools/usage'")?
  let _ = sh_in(rig.root, f"ln -s '{source}/tools/session' '{root}/tools/session'")?
  let _ = sh_in(rig.root, f"ln -s '{source}/tools/xfx-telemetry' '{root}/tools/xfx-telemetry'")?
  fp"{root}/tools/policy/policy.generated.json".write(policy)?
  Ok(root)
}

proc run_root_usage(rig: Rig, root: Path, argv: List[Str]) -> Result[xsh_test.Run, Error] {
  let overlay = base_overlay(rig)
  xsh_test.exec(["sh", f"{root}/{LAUNCHER}"] + argv, rig.root, overlay: overlay, drop: unset_names(overlay), limit: 120s)
}

pure unset_names(overlay: Map[Str]) -> List[Str] {
  [name for name in DROPPED if name not in overlay]
}

pure overlay_bytes(overlay: Map[Str]) -> Map[Bytes] {
  {key: bytes.from_text(value) for {key, value} in overlay}
}

type Terminal = {text: Str, err: Str, code: Int}

proc run_on_terminal(rig: Rig, argv: List[Str], overlay: Map[Str]) -> Result[Terminal, Error] {
  let pty = unix.open_pty()?
  let errors = fp"{rig.root}/terminal-stderr"
  let words = ["env"] + [word for name in unset_names(overlay) for word in ["-u", name]] + ["sh", f"{source}/{LAUNCHER}"] + argv
  let child = spawn process.command_argv("/usr/bin/env", words, cwd: rig.root, env: overlay_bytes(overlay), stdin: p"/dev/null", stdout: fp"{pty.name}", stderr: errors)?
  unix.close_fd(pty.replica)?
  let output = xsh_test.pty_read(pty.master, "", 600)?
  let status = xsh_test.reaped([child], 30s)?
  let _ = unix.close_fd(pty.master)
  xsh_test.expect(output.closed, "the terminal never closed")?
  Ok(Terminal(text: output.text.replace("\r\n", with: "\n"), err: errors.read_text()?, code: status.exit_code()?))
}

pure escape_character() -> Str {
  match bytes.from_ints([27]) {
    Ok(raw) => match raw.utf8() {
      Ok(text) => text
      Err(_) => ""
    }
    Err(_) => ""
  }
}

proc operating_system() -> Str {
  let name = run.text uname -s
  name.trim()
}

proc claude_login(rig: Rig, credentials: Str) -> Result[Unit, Error] {
  stub(rig, "claude", IDLE)?
  if operating_system() == "Darwin" {
    stub(rig, "security", f"#!/bin/sh\nprintf '%s\\n' \"$*\" >> \"$UD_FIX/security.log\"\nprintf '%s\\n' '{credentials}'\n")?
  } else {
    let directory = fp"{rig.home}/.claude"
    directory.mkdir(parents: true)?
    fp"{directory}/.credentials.json".write(credentials)?
  }
  Ok()
}

proc muse_stub(rig: Rig, serve: Str) -> Result[Unit, Error] {
  stub(rig, "muse", MUSE_HEAD + serve + MUSE_TAIL)
}

proc rpc_loop(delay: Str) -> Str { RPC_HEAD + delay + RPC_TAIL }

proc codex_stub(rig: Rig, body: Str) -> Result[Unit, Error] {
  stub(rig, "codex", "#!/bin/sh\n" + body)
}

proc count_of(rig: Rig, name: Str) -> Result[Str, Error] {
  if !fp"{rig.fix}/{name}".exists()? { return Ok("0") }
  Ok(fp"{rig.fix}/{name}".read_text()?.trim())
}

proc seconds_since(started: Int) -> Result[Int, Error] {
  Ok((time.monotonic()? - started) / 1000000000)
}

proc child_is_gone(rig: Rig, label: Str) -> Result[Unit, Error] {
  let pid = fp"{rig.fix}/child.pid".read_text()?.trim()
  for _ in range(60) {
    let probe = xsh_test.exec(["kill", "-0", pid], rig.root)?
    return Ok() when probe.code != 0
    time.sleep(50ms)?
  }
  let _ = xsh_test.exec(["kill", "-9", pid], rig.root)
  Err(xsh_test.TestError.Failed(f"{label}: child {pid} was left running"))
}

proc help_footer_and_examples(rig: Rig) -> Result[Unit, Error] {
  let result = run_usage(rig, ["--help"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("examples", result.out, "\nExamples:\n")?
  xsh_test.has("example line", result.out, "\n  usage ")?
  let parts = result.out.split("\nExamples:\n")
  for line in parts[1].split("\n") {
    if !line.starts_with("  usage ") { continue }
    for word in line.split(" ") {
      if word.starts_with("--") { xsh_test.has("documented option", parts[0], word.split("=")[0])? }
    }
  }
  xsh_test.expect(result.out.trim().ends_with(FOOTER), f"help does not end with the footer: {json.encode(result.out)?}")
}

proc version_flag_and_subcommand_share_one_response(rig: Rig) -> Result[Unit, Error] {
  let text = fp"{source}/{IMPLEMENTATION}".read_text()?
  let version = text.split("const VERSION = \"")[1].split("\"")[0]
  let line = f"usage {version} (source tree)\n"
  xsh_test.expect(FOOTER.starts_with("Maintained by Joshua Li: https://github.com/joshuarli/usr\n"), "footer")?
  for argv in [["--version"], ["version"]] {
    let label = argv.join(separator: " ")
    let plain = run_usage(rig, argv)?
    xsh_test.same_int(f"{label} exit", plain.code, 0)?
    xsh_test.same(f"{label} output", plain.out, line)?
    xsh_test.same(f"{label} stderr", plain.err, "")?
    let terminal = run_on_terminal(rig, argv, base_overlay(rig))?
    xsh_test.same_int(f"{label} terminal exit", terminal.code, 0)?
    xsh_test.same(f"{label} terminal stderr", terminal.err, "")?
    xsh_test.same(f"{label} terminal output", terminal.text, line + "\n" + FOOTER + "\n")?
    xsh_test.same_int(f"{label} footer count", terminal.text.split("Maintained by Joshua Li").len() - 1, 1)?
  }
  Ok()
}

proc version_is_a_documented_command(rig: Rig) -> Result[Unit, Error] {
  let result = run_usage(rig, ["--help"])?
  xsh_test.has("subcommand", result.out, "usage version")?
  xsh_test.has("flag", result.out, "--version")
}

proc provider_help_points_to_the_reference(rig: Rig) -> Result[Unit, Error] {
  for name in NAMES {
    let result = run_usage(rig, [name, "-h"])?
    xsh_test.same_int(f"{name} exit ({result.err})", result.code, 0)?
    xsh_test.has(name, result.out, "usage -h")?
  }
  Ok()
}

proc documented_examples_parse(rig: Rig) -> Result[Unit, Error] {
  let help = run_usage(rig, ["--help"])?
  let examples = help.out.split("\nExamples:\n")[1]
  var seen = 0
  for line in examples.split("\n") {
    if !line.starts_with("  usage ") { continue }
    seen += 1
    let pieces = line.trim().split(" ")
    let words = pieces[1..]
    let result = run_usage(rig, words)?
    xsh_test.expect(result.code == 0 or result.code == 1, f"{line}: exit {result.code}, {result.err}")?
    xsh_test.lacks(line, result.err, "Options:")?
  }
  xsh_test.same_int("examples seen", seen, NAMES.len() + 2)
}

proc bad_arguments_and_missing_providers_are_reported(rig: Rig) -> Result[Unit, Error] {
  for argv in [["nonsense"], ["claude", "codex"], ["routing", "codex"], ["--bogus"]] {
    let label = argv.join(separator: " ")
    let result = run_usage(rig, argv)?
    xsh_test.same_int(f"{label} exit", result.code, 2)?
    xsh_test.has(f"{label} help", result.err, "usage: usage [claude|codex|muse|dsh|agy|opencode|openrouter|vercel|openai|xfx|xfx-subscription|routing]")?
    xsh_test.same(f"{label} stdout", result.out, "")?
  }
  let named = run_usage(rig, ["claude"])?
  xsh_test.same_int("named exit", named.code, 1)?
  xsh_test.same("named", named.err, "usage: claude is not installed\n")?
  let none = run_usage(rig, [])?
  xsh_test.same_int("none exit", none.code, 1)?
  xsh_test.same("none", none.err, "usage: no supported usage CLI or gateway credentials found\n")
}

proc a_transient_server_gap_retries_and_recovers(rig: Rig) -> Result[Unit, Error] {
  muse_stub(rig, "exit 1")?
  fixture(rig, "muse.1.json", GAP)?
  fixture(rig, "muse.last.json", allowance(26))?
  let started = time.monotonic()?
  let result = run_usage(rig, ["muse"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("usage calls", count_of(rig, "usage.count")?, "2")?
  xsh_test.expect(seconds_since(started)? >= 2, "the retry did not wait")?
  xsh_test.has("title", result.out, "Muse Code")?
  xsh_test.has("plan", result.out, "plan: Muse Code Everyday Usage")?
  xsh_test.has("weekly", result.out, "26.0% used")?
  xsh_test.same("no fallback", count_of(rig, "serve.log")?, "0")
}

proc a_persistent_server_gap_reports_a_transient_error(rig: Rig) -> Result[Unit, Error] {
  muse_stub(rig, rpc_loop("0"))?
  fixture(rig, "muse.last.json", GAP)?
  let result = run_usage(rig, ["muse"])?
  xsh_test.same_int("exit", result.code, 1)?
  xsh_test.has("message", result.err, "transient")?
  xsh_test.lacks("raw reason", result.err, "server_sent_no_usage")?
  xsh_test.same("usage calls", count_of(rig, "usage.count")?, "2")?
  xsh_test.same("stdout", result.out, "")
}

proc a_primary_failure_still_uses_the_last_observed_usage(rig: Rig) -> Result[Unit, Error] {
  muse_stub(rig, rpc_loop("0"))?
  fixture(rig, "muse.fail", "")?
  fixture(rig, "rpc.json", "{\"usage\":{\"tier\":\"cached\"}}")?
  let result = run_usage(rig, ["muse"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("plan", result.out, "plan: cached")?
  xsh_test.has("marker", result.out, "(last observed)")?
  xsh_test.same("usage calls", count_of(rig, "usage.count")?, "1")
}

proc the_fast_path_makes_no_extra_calls(rig: Rig) -> Result[Unit, Error] {
  muse_stub(rig, "exit 1")?
  fixture(rig, "muse.last.json", allowance(26))?
  let result = run_usage(rig, ["muse"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("usage calls", count_of(rig, "usage.count")?, "1")?
  xsh_test.same("serve calls", count_of(rig, "serve.log")?, "0")?
  xsh_test.has("tier", result.out, "plan: Muse Code Everyday Usage")
}

proc results_stream_in_completion_order(rig: Rig) -> Result[Unit, Error] {
  muse_stub(rig, "exit 1")?
  fixture(rig, "muse.last.json", allowance(26))?
  codex_stub(rig, rpc_loop("1"))?
  fixture(rig, "rpc.json", CODEX_INFO)?
  let result = run_usage(rig, [])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("fast", result.out, "Muse Code")?
  xsh_test.has("slow", result.out, "Codex")?
  xsh_test.has("slow plan", result.out, "plan: pro")?
  xsh_test.has("fast first", result.out.split("Codex")[0], "Muse Code")?
  xsh_test.lacks("plain output", result.out, escape_character())?
  xsh_test.same("stderr", result.err, "")
}

const ID1 = "'{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{}}'"
const ID2 = "\"{\\\"jsonrpc\\\":\\\"2.0\\\",\\\"id\\\":2,\\\"result\\\":$(cat \"$UD_FIX/rpc.json\")}\""

proc show_codex(rig: Rig, result: xsh_test.Run) -> Result[Unit, Error] {
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("title", result.out, "Codex")?
  xsh_test.has("plan", result.out, "plan: pro")?
  xsh_test.has("five hour", result.out, "5h:")?
  xsh_test.has("weekly", result.out, "7d:")
}

proc an_rpc_notification_and_response_arrive_in_one_write(rig: Rig) -> Result[Unit, Error] {
  codex_stub(rig, rpc_loop("0"))?
  fixture(rig, "rpc.json", CODEX_INFO)?
  show_codex(rig, run_usage(rig, ["codex"])?)
}

proc several_json_lines_in_one_write_survive_two_reads(rig: Rig) -> Result[Unit, Error] {
  codex_stub(rig, "echo $$ > \"$UD_FIX/child.pid\"\nIFS= read -r line\nprintf '%s\\n%s\\n' " + ID1 + " " + ID2 + "\nexec sleep 30\n")?
  fixture(rig, "rpc.json", CODEX_INFO)?
  let started = time.monotonic()?
  let result = run_usage(rig, ["codex"])?
  show_codex(rig, result)?
  xsh_test.expect(seconds_since(started)? < 25, "the tool waited for the child")?
  child_is_gone(rig, "buffered responses")
}

proc a_fragmented_line_is_reassembled(rig: Rig) -> Result[Unit, Error] {
  let body = "IFS= read -r line\nprintf '%s\\n' " + ID1 + "\nwhile IFS= read -r line; do\n  case \"$line\" in\n    *'\"id\":2'*) printf '%s' '{\"jsonrpc\":\"2.0\",\"id\":2,\"res'; sleep 0.3; printf '%s\\n' \"ult\\\":$(cat \"$UD_FIX/rpc.json\")}\"; break ;;\n  esac\ndone\n"
  codex_stub(rig, body)?
  fixture(rig, "rpc.json", CODEX_INFO)?
  show_codex(rig, run_usage(rig, ["codex"])?)
}

proc a_child_that_stays_alive_does_not_block_the_read(rig: Rig) -> Result[Unit, Error] {
  let body = "echo $$ > \"$UD_FIX/child.pid\"\nwhile IFS= read -r line; do\n  case \"$line\" in\n    *'\"id\":1'*) printf '%s\\n' " + ID1 + " ;;\n    *'\"id\":2'*) printf '%s\\n' " + ID2 + "; exec sleep 30 ;;\n  esac\ndone\n"
  codex_stub(rig, body)?
  fixture(rig, "rpc.json", CODEX_INFO)?
  let started = time.monotonic()?
  let result = run_usage(rig, ["codex"])?
  show_codex(rig, result)?
  xsh_test.expect(seconds_since(started)? < 25, "the tool waited for the child")?
  child_is_gone(rig, "live child")
}

proc a_silent_child_times_out(rig: Rig) -> Result[Unit, Error] {
  codex_stub(rig, "echo $$ > \"$UD_FIX/child.pid\"\nexec sleep 30\n")?
  var overlay = base_overlay(rig)
  overlay["USAGE_RPC_TIMEOUT_SECONDS"] = "1"
  let started = time.monotonic()?
  let result = run_with(rig, ["codex"], overlay)?
  xsh_test.same_int("exit", result.code, 1)?
  xsh_test.has("message", result.err, "Codex: ")?
  xsh_test.has("timeout", result.err, "timed out")?
  xsh_test.same("stdout", result.out, "")?
  xsh_test.expect(seconds_since(started)? < 25, "the tool waited for the child")?
  child_is_gone(rig, "silent child")
}

proc the_rpc_round_trip_survives_a_coalesced_notification(rig: Rig) -> Result[Unit, Error] {
  codex_stub(rig, rpc_loop("0"))?
  fixture(rig, "rpc.json", "{\"windows\":[]}")?
  let result = run_usage(rig, ["codex"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("empty", result.out, "no subscription quota returned")
}

proc a_closed_rpc_stream_is_reported(rig: Rig) -> Result[Unit, Error] {
  codex_stub(rig, "IFS= read -r line\nexit 0\n")?
  let result = run_usage(rig, ["codex"])?
  xsh_test.same_int("exit", result.code, 1)?
  xsh_test.has("message", result.err, "Codex: ")?
  xsh_test.has("closed", result.err, "closed")
}

const SESSION = "{\"claudeAiOauth\":{\"accessToken\":\"tok-abc\\\"q\",\"subscriptionType\":\"max\"}}"
const WINDOWS = "{\"five_hour\":{\"utilization\":10,\"resets_at\":\"2200-01-01T00:00:00+00:00\"},\"seven_day\":{\"utilization\":20,\"resets_at\":\"2200-01-01T00:00:00+00:00\"}}"

proc claude_requests_escape_the_token_and_render_windows(rig: Rig) -> Result[Unit, Error] {
  claude_login(rig, SESSION)?
  fixture(rig, "api.anthropic.com.json", WINDOWS)?
  let result = run_usage(rig, ["claude"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("plan", result.out, "plan: max")?
  xsh_test.has("five hour", result.out, "5h:")?
  xsh_test.has("weekly", result.out, "7d:")?
  let sent = rig.log.read_text()?
  xsh_test.has("url", sent, "URL https://api.anthropic.com/api/oauth/usage\n")?
  xsh_test.has("escaped token", sent, "header = \"Authorization: Bearer tok-abc\\\"q\"\n")?
  xsh_test.has("beta header", sent, "header = \"anthropic-beta: oauth-2025-04-20\"\n")
}

proc a_token_with_a_newline_is_refused_before_any_request(rig: Rig) -> Result[Unit, Error] {
  claude_login(rig, "{\"claudeAiOauth\":{\"accessToken\":\"a\\nb\",\"subscriptionType\":\"max\"}}")?
  let result = run_usage(rig, ["claude"])?
  xsh_test.same_int("exit", result.code, 1)?
  xsh_test.has("message", result.err, "invalid header characters")?
  xsh_test.same("no request", rig.log.read_text()?, "")
}

proc http_failures_map_to_messages(rig: Rig) -> Result[Unit, Error] {
  claude_login(rig, SESSION)?
  for pair in [["401", "{}", "rejected the OAuth token"], ["403", "{}", "rejected the OAuth token"], ["429", "{}", "rate-limited"], ["500", "{}", "returned HTTP 500"], ["200", "not json", "invalid usage JSON"], ["200", "{\"unknown\":true}", "no recognized quota windows"]] {
    fixture(rig, "api.anthropic.com.status", pair[0])?
    fixture(rig, "api.anthropic.com.json", pair[1])?
    let result = run_usage(rig, ["claude"])?
    xsh_test.same_int(f"{pair[0]} exit", result.code, 1)?
    xsh_test.has(f"{pair[0]} message", result.err, pair[2])?
  }
  Ok()
}

proc the_keychain_service_follows_the_config_directory(rig: Rig) -> Result[Unit, Error] {
  if operating_system() != "Darwin" { return Ok() }
  claude_login(rig, SESSION)?
  fixture(rig, "api.anthropic.com.json", WINDOWS)?
  let plain = run_usage(rig, ["claude"])?
  xsh_test.same_int(f"plain exit ({plain.err})", plain.code, 0)?
  var overlay = base_overlay(rig)
  overlay["CLAUDE_CONFIG_DIR"] = "/work/claude-alt"
  let configured = run_with(rig, ["claude"], overlay)?
  xsh_test.same_int(f"configured exit ({configured.err})", configured.code, 0)?
  var secure = base_overlay(rig)
  secure["CLAUDE_CONFIG_DIR"] = "/work/claude-alt"
  secure["CLAUDE_SECURESTORAGE_CONFIG_DIR"] = "/work/claude-secure"
  let preferred = run_with(rig, ["claude"], secure)?
  xsh_test.same_int(f"secure exit ({preferred.err})", preferred.code, 0)?
  xsh_test.same("services", fp"{rig.fix}/security.log".read_text()?, "find-generic-password -s Claude Code-credentials -w\nfind-generic-password -s Claude Code-credentials-8b895361 -w\nfind-generic-password -s Claude Code-credentials-51f357b3 -w\n")
}

proc opencode_prefers_the_active_account(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "opencode", "#!/bin/sh\nif [ \"$1 $2\" = \"auth export\" ]; then printf '%s\\n' '[{\"integrationID\":\"other\",\"value\":{\"access\":\"x\"}},{\"integrationID\":\"opencode\",\"active\":false,\"value\":{\"access\":\"inactive\",\"metadata\":{\"email\":\"b@x\"}}},{\"integrationID\":\"opencode\",\"active\":true,\"value\":{\"access\":\"tok-oc\",\"metadata\":{\"email\":\"me@example.com\",\"orgName\":\"Acme\"}}}]'; fi\n")?
  fixture(rig, "opencode.ai.json", "{\"usage\":{\"rolling\":{\"percent\":12.34,\"status\":\"ok\",\"resetsAt\":\"2200-01-01T00:00:00+00:00\"},\"weekly\":{\"percent\":85,\"status\":\"warn\",\"resetsAt\":\"2200-01-01T00:00:00+00:00\"}}}")?
  let result = run_usage(rig, ["opencode"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("account", result.out, "account: me@example.com (Acme)")?
  xsh_test.has("status", result.out, "[warn]")?
  let sent = rig.log.read_text()?
  xsh_test.has("active token", sent, "Bearer tok-oc\"")?
  xsh_test.lacks("inactive token", sent, "inactive")
}

proc fan_out_forwards_the_terminal_color(rig: Rig) -> Result[Unit, Error] {
  muse_stub(rig, "exit 1")?
  fixture(rig, "muse.last.json", allowance(26))?
  codex_stub(rig, rpc_loop("0"))?
  fixture(rig, "rpc.json", CODEX_INFO)?
  let terminal = run_on_terminal(rig, [], base_overlay(rig))?
  xsh_test.same_int(f"exit ({terminal.err})", terminal.code, 0)?
  xsh_test.has("color on a terminal", terminal.text, escape_character() + "[")?
  xsh_test.has("muse", terminal.text, "Muse Code")?
  xsh_test.has("codex", terminal.text, "Codex")?
  var quiet = base_overlay(rig)
  quiet["NO_COLOR"] = "1"
  let plain = run_on_terminal(rig, [], quiet)?
  xsh_test.same_int(f"quiet exit ({plain.err})", plain.code, 0)?
  xsh_test.lacks("no color with NO_COLOR", plain.text, escape_character() + "[")
}

proc openrouter_spend_and_credits(rig: Rig) -> Result[Unit, Error] {
  fixture(rig, "openrouter-key.json", "{\"data\":{\"usage\":12.5,\"usage_daily\":0.25,\"usage_weekly\":2,\"usage_monthly\":5,\"limit\":10,\"limit_remaining\":5,\"limit_reset\":\"monthly\",\"effective_budget\":{\"scope\":\"workspace\",\"limit_usd\":8,\"remaining_usd\":0,\"reset_interval\":\"weekly\",\"resets_at\":\"2200-01-01T00:00:00.000Z\"},\"byok_usage\":1,\"byok_usage_daily\":0.1,\"byok_usage_weekly\":0.2,\"byok_usage_monthly\":1,\"free_model_daily_requests\":{\"limit\":1000,\"remaining\":998}}}")?
  fixture(rig, "openrouter-credits.json", "{\"data\":{\"total_credits\":100,\"total_usage\":60}}")?
  var overlay = base_overlay(rig)
  overlay["OPENROUTER_API_KEY"] = "router-fixture"
  overlay["OPENROUTER_MANAGEMENT_API_KEY"] = "management-fixture"
  let result = run_with(rig, ["openrouter"], overlay)?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("daily", result.out, "today: USD 0.2500")?
  xsh_test.has("monthly cap", result.out, "key cap (monthly): USD 10.0000; remaining: USD 5.0000")?
  xsh_test.has("account", result.out, "account credits remaining: USD 40.0000")?
  xsh_test.has("effective budget", result.out, "effective budget (workspace, weekly): USD 0.0000 remaining of USD 8.0000")?
  xsh_test.has("external spend", result.out, "external BYOK spend (separate)")?
  xsh_test.has("free counter", result.out, "998 / 1000")?
  xsh_test.has("separate credential", result.out, "separate management credential")?
  xsh_test.has("credential", rig.log.read_text()?, "Bearer management-fixture")?
  xsh_test.lacks("secret", result.out + result.err, "fixture")?
  fixture(rig, "openrouter-credits.status", "403")?
  let partial = run_with(rig, ["openrouter"], overlay)?
  xsh_test.same_int("partial exit", partial.code, 0)?
  xsh_test.has("partial spend", partial.out, "today: USD 0.2500")?
  xsh_test.has("partial balance", partial.out, "account credits: unavailable")?
  fixture(rig, "openrouter-key.status", "429")?
  let failed = run_with(rig, ["openrouter"], overlay)?
  xsh_test.same_int("rate limited exit", failed.code, 1)?
  xsh_test.has("rate limited", failed.err, "rate-limited")
}

proc vercel_credits_and_token_pass(rig: Rig) -> Result[Unit, Error] {
  fixture(rig, "ai-gateway.vercel.sh.json", "{\"balance\":\"95.50\",\"total_used\":\"4.50\",\"token_pass\":{\"remaining\":\"12.34\",\"resets_at\":\"2200-01-01T00:00:00.000Z\",\"window\":{\"limit\":\"4.00\",\"used\":\"1.25\",\"resets_at\":\"2200-01-01T00:00:00.000Z\"}}}")?
  var overlay = base_overlay(rig)
  overlay["VERCEL_TOKEN_PASS_API_KEY"] = "pass-fixture"
  overlay["AI_GATEWAY_API_KEY"] = "ordinary-fixture"
  let result = run_with(rig, [], overlay)?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("credits", result.out, "team credits remaining: USD 95.5000")?
  xsh_test.has("pass", result.out, "Token Pass remaining: USD 12.3400")?
  xsh_test.has("window", result.out, "Token Pass 5h window: USD 1.2500 / USD 4.0000")?
  xsh_test.has("percentage", result.out, "% used")?
  xsh_test.has("credential", rig.log.read_text()?, "Bearer pass-fixture")?
  xsh_test.lacks("secret", result.out + result.err, "pass-fixture")?
  xsh_test.lacks("ordinary key not used", rig.log.read_text()?, "ordinary-fixture")?
  fixture(rig, "ai-gateway.vercel.sh.json", "{\"balance\":\"0\",\"token_pass\":{\"remaining\":\"0\",\"window\":{\"limit\":\"4\",\"used\":\"0\",\"started_at\":null,\"resets_at\":null}},\"total_used\":\"4.50\"}")?
  let idle = run_with(rig, ["vercel"], overlay)?
  xsh_test.same_int("inactive window", idle.code, 0)?
  xsh_test.has("inactive window", idle.out, "5h window inactive; starts on first eligible request")?
  xsh_test.has("zero allowance", idle.out, "Token Pass remaining: USD 0.0000")?
  fixture(rig, "ai-gateway.vercel.sh.json", "{\"balance\":\"0\",\"total_used\":\"4.50\",\"token_pass\":null}")?
  let normal = run_with(rig, ["vercel"], overlay)?
  xsh_test.same_int("ordinary credits", normal.code, 0)?
  xsh_test.lacks("no pass", normal.out, "Token Pass")?
  fixture(rig, "ai-gateway.vercel.sh.json", "{\"unexpected\":true}")?
  let invalid = run_with(rig, ["vercel"], overlay)?
  xsh_test.same_int("invalid response exit", invalid.code, 1)?
  xsh_test.has("invalid response", invalid.err, "no recognized credit information")
}

proc openai_key_budget(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "vault", "#!/bin/sh\ncase \"$1 $2\" in\n  'get OPENAI_ADMIN_KEY') printf '%s' sk-admin-fixture ;;\n  'get CODEX_API_KEY') printf '%s' sk-proj-fixture-wxyz ;;\n  *) exit 1 ;;\nesac\n")?
  let costs = "openai-costs-start-limit-31-group_by-project_id-group_by-api_key_id"
  fixture(rig, "openai-projects-limit-100.json", r"""{"data":[{"id":"proj_other","name":"Other"}],"has_more":true,"last_id":"proj_other"}""")?
  fixture(rig, "openai-projects-limit-100-after-proj_other.json", r"""{"data":[{"id":"proj_bridge","name":"Bridge"}],"has_more":false}""")?
  fixture(rig, "openai-projects-proj_other-api_keys-limit-100.json", r"""{"data":[{"id":"key_other","name":"other","redacted_value":"sk-proj-********abcd","status":"active","spend_limit":null},{"id":"key_old","name":"retired","redacted_value":"sk-proj-********efgh","status":"inactive"}],"has_more":false}""")?
  fixture(rig, "openai-projects-proj_bridge-api_keys-limit-100.json", r"""{"data":[{"id":"key_bridge","name":"bridge","redacted_value":"sk-proj-...wxyz","status":"active","expires_at":7258118400,"spend_limit":{"threshold_amount":2000,"currency":"USD","interval":"month","enforcement":{"status":"inactive"}}}],"has_more":false}""")?
  fixture(rig, "openai-admin_api_keys-limit-100.json", r"""{"data":[{"id":"key_admin","name":"reader","redacted_value":"sk-admin-****ture","expires_at":1000000000}],"has_more":false}""")?
  fixture(rig, "openai-projects-proj_bridge-spend_limit.json", r"""{"threshold_amount":500,"currency":"USD","interval":"month","enforcement":{"status":"enforcing"}}""")?
  fixture(rig, "openai-spend_limit.status", "404")?
  fixture(rig, f"{costs}.json", r"""{"data":[{"results":[{"amount":{"value":1.5,"currency":"usd"},"project_id":"proj_bridge","api_key_id":"key_bridge"},{"amount":{"value":4,"currency":"usd"},"project_id":"proj_bridge","api_key_id":"key_second"}]}],"has_more":true,"next_page":"page_two"}""")?
  fixture(rig, f"{costs}-page-page_two.json", r"""{"data":[{"results":[]},{"results":[{"amount":{"value":"0.25","currency":"usd"},"project_id":"proj_bridge","api_key_id":"key_bridge"},{"amount":{"value":10,"currency":"usd"},"project_id":"proj_other","api_key_id":"key_other"}]}],"has_more":false,"next_page":null}""")?
  let result = run_usage(rig, ["openai"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("key", result.out, "is key \"bridge\" of project \"Bridge\"")?
  xsh_test.has("key budget", result.out, "key this month (UTC): USD 1.7500 recorded of USD 20.0000; estimated remaining: USD 18.2500\n")?
  xsh_test.has("project budget", result.out, "project this month (UTC): USD 5.7500 recorded of USD 5.0000; estimated remaining: USD 0.0000; blocking requests now")?
  xsh_test.has("no organization limit", result.out, "organization this month (UTC): USD 15.7500 recorded; no spend limit")?
  xsh_test.has("key expiry", result.out, "of project \"Bridge\": expires 2")?
  xsh_test.has("tightest limit", result.out, "can spend about USD 0.0000 more before the project limit; the month ends in ")?
  xsh_test.has("other key", result.out, "other key \"other\" of project \"Other\" this month (UTC): USD 10.0000 recorded; no spend limit")?
  xsh_test.lacks("inactive key", result.out, "retired")?
  xsh_test.has("admin key expiry", result.out, "OPENAI_ADMIN_KEY is key \"reader\": expired 2001-09-0")?
  let sent = rig.log.read_text()?
  xsh_test.has("admin credential", sent, "Bearer sk-admin-fixture")?
  xsh_test.lacks("the worker key stays in vault", sent, "fixture-wxyz")?
  xsh_test.lacks("secret", result.out + result.err, "fixture")?
  fixture(rig, "openai-projects-proj_bridge-api_keys-limit-100.json", r"""{"data":[{"id":"key_bridge","name":"bridge","redacted_value":"sk-proj-...wxyz","spend_limit":null}],"has_more":false}""")?
  fixture(rig, "openai-projects-proj_bridge-spend_limit.status", "404")?
  fixture(rig, "openai-admin_api_keys-limit-100.status", "403")?
  let uncapped = run_usage(rig, ["openai"])?
  xsh_test.same_int(f"uncapped exit ({uncapped.err})", uncapped.code, 0)?
  xsh_test.has("uncapped", uncapped.out, "no known hard cap")?
  xsh_test.has("no expiry", uncapped.out, "of project \"Bridge\": never expires")?
  xsh_test.has("admin key unread", uncapped.out, "OPENAI_ADMIN_KEY: details unavailable")?
  fixture(rig, "openai-projects-proj_other-api_keys-limit-100.json", r"""{"data":[{"id":"key_other","name":"other","redacted_value":"sk-...wxyz"}],"has_more":false}""")?
  let ambiguous = run_usage(rig, ["openai"])?
  xsh_test.same_int("ambiguous exit", ambiguous.code, 1)?
  xsh_test.has("ambiguous key", ambiguous.err, "2 keys")?
  fixture(rig, "openai-projects-limit-100.status", "401")?
  let refused = run_usage(rig, ["openai"])?
  xsh_test.has("refused", refused.err, "rejected the credential")?
  stub(rig, "vault", IDLE)?
  let missing = run_usage(rig, ["openai"])?
  xsh_test.same_int("missing exit", missing.code, 1)?
  xsh_test.has("missing admin key", missing.err, "at https://platform.openai.com/settings/organization/admin-keys and store it with `vault set OPENAI_ADMIN_KEY`")
}

proc gateway_vault_fallback(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "vault", "#!/bin/sh\ncase \"$1 $2\" in\n  'get OPENROUTER_API_KEY') echo call >> \"$UD_FIX/router-vault-calls\"; printf '%s' router-vault-fixture ;;\n  *) exit 1 ;;\nesac\n")?
  fixture(rig, "openrouter-key.json", "{\"data\":{\"usage\":0,\"limit\":null}}")?
  fixture(rig, "openrouter-credits.status", "403")?
  let result = run_usage(rig, [])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("router", result.out, "OpenRouter")?
  xsh_test.has("vault token", rig.log.read_text()?, "Bearer router-vault-fixture")?
  xsh_test.lacks("unconfigured", result.out + result.err, "Vercel AI Gateway")?
  xsh_test.same("vault read once", fp"{rig.fix}/router-vault-calls".read_text()?, "call\n")?
  stub(rig, "vault", IDLE)?
  let missing = run_usage(rig, [])?
  xsh_test.same_int("all skipped exit", missing.code, 1)?
  xsh_test.has("all skipped", missing.err, "no supported usage CLI or gateway credentials found")?
  let explicit = run_usage(rig, ["openrouter"])?
  xsh_test.same_int("explicit missing exit", explicit.code, 1)?
  xsh_test.has("explicit missing", explicit.err, "unlock its vault entry")
}

const ROUTING_POLICY = r"""{"schema_version":1,"harnesses":{"subagent-bridge":true},"tiers":["scout","worker","expert"],"rootRoutes":{"scout":[{"executor":"xfx","provider":"opencode-go","model":"deepseek-v4.1-flash","effort":"low","runtimeVersion":"0.0.21"},{"executor":"fx","provider":"opencode-go","model":"deepseek-v4.1-flash","effort":"low","runtimeVersion":"0.0.21"},{"executor":"pi","providerID":"opencode-go","model":"deepseek-v4.1-flash","effort":"low"}],"worker":[],"expert":[{"executor":"codex","model":"gpt-6.1-terra","effort":"high"}]}}"""
const ROUTING_POLICY_XFX = r"""{"schema_version":1,"harnesses":{"subagent-bridge":false,"xfx":true},"tiers":["scout","worker"],"xfxWorker":{"tiers":{"scout":{"provider":"opencode-go","model":"m","effort":"low"},"worker":{"provider":"opencode-go","model":"m","effort":"high"}}},"rootRoutes":{"scout":[],"worker":[]}}"""
const ROUTING_POLICY_NATIVE = r"""{"schema_version":1,"harnesses":{"subagent-bridge":false,"xfx":false},"tiers":["scout","worker"],"rootRoutes":{"scout":[],"worker":[]}}"""

proc routing_prints_policy_order(rig: Rig) -> Result[Unit, Error] {
  let root = fixture_root(rig, ROUTING_POLICY)?
  let result = run_root_usage(rig, root, ["routing"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("stdout", result.out, "Subagent Bridge\n  scout  xfx opencode-go/deepseek-v4.1-flash (low) -> fx opencode-go/deepseek-v4.1-flash (low) -> pi opencode-go/deepseek-v4.1-flash (low)\n  worker disabled\n  expert codex gpt-6.1-terra (high)\n")?
  xsh_test.same("stderr", result.err, "")?
  let committed = run_usage(rig, ["routing"])?
  xsh_test.same_int(f"committed policy exit ({committed.err})", committed.code, 0)?
  xsh_test.has("committed policy routing", committed.out, "XFX native subagents\n")?
  # The retirement branch's shipped candidate disables the bridge and delegates through XFX-native tier pins.
  xsh_test.same("committed policy routing", committed.out, "XFX native subagents\n  scout    xfx opencode-go/deepseek-v4.1-flash (low)\n  mechanic xfx opencode-go/deepseek-v4.1-flash (high)\n  worker   xfx opencode-go/deepseek-v4.1-flash (high)\n  expert   xfx opencode-go/deepseek-v4.1-flash (max)\n")?
  let policy_path = fp"{root}/tools/policy/policy.generated.json"
  policy_path.write(ROUTING_POLICY_XFX)?
  let native_result = run_root_usage(rig, root, ["routing"])?
  xsh_test.same_int(f"xfx native exit ({native_result.err})", native_result.code, 0)?
  xsh_test.same("xfx native stdout", native_result.out, "XFX native subagents\n  scout  xfx opencode-go/m (low)\n  worker xfx opencode-go/m (high)\n")?
  policy_path.write(ROUTING_POLICY_NATIVE)?
  let off_result = run_root_usage(rig, root, ["routing"])?
  xsh_test.same_int(f"native exit ({off_result.err})", off_result.code, 0)?
  xsh_test.same("native stdout", off_result.out, "Native subagents\n  scout  native\n  worker native\n")?
  policy_path.write(ROUTING_POLICY)?
  let help = run_root_usage(rig, root, ["routing", "-h"])?
  xsh_test.same_int(f"routing help exit ({help.err})", help.code, 0)?
  xsh_test.has("routing help", help.out, "usage routing")?
  let plain = run_root_usage(rig, root, [])?
  xsh_test.same_int("no providers exit", plain.code, 1)?
  xsh_test.same("plain routing", plain.out, result.out)?
  xsh_test.has("no providers stderr", plain.err, "no supported usage CLI or gateway credentials found")?
  Ok()
}

proc default_usage_prints_routing_before_providers(rig: Rig) -> Result[Unit, Error] {
  let root = fixture_root(rig, ROUTING_POLICY)?
  muse_stub(rig, "exit 1")?
  fixture(rig, "muse.last.json", allowance(26))?
  let result = run_root_usage(rig, root, [])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("routing", result.out, "Subagent Bridge\n")?
  xsh_test.has("muse", result.out, "Muse Code")?
  xsh_test.has("routing first", result.out.split("Muse Code")[0], "  expert codex gpt-6.1-terra (high)")?
  xsh_test.same("stderr", result.err, "")?
}

proc routing_rejects_broken_policy(rig: Rig) -> Result[Unit, Error] {
  let root = fixture_root(rig, "{")?
  let broken = run_root_usage(rig, root, ["routing"])?
  xsh_test.same_int("broken exit", broken.code, 1)?
  xsh_test.has("broken message", broken.err, "invalid JSON")?
  xsh_test.same("broken stdout", broken.out, "")?
  let policy = fp"{root}/tools/policy/policy.generated.json"
  policy.remove()?
  let missing = run_root_usage(rig, root, ["routing"])?
  xsh_test.same_int("missing exit", missing.code, 1)?
  xsh_test.has("missing message", missing.err, "cannot read")?
  policy.write("{\"tiers\":[\"scout\"],\"rootRoutes\":{\"scout\":[{\"executor\":\"fx\",\"model\":\"m\",\"effort\":\"low\"}]}}")?
  let incomplete = run_root_usage(rig, root, ["routing"])?
  xsh_test.same_int("incomplete exit", incomplete.code, 1)?
  xsh_test.has("incomplete message", incomplete.err, "rootRoutes.scout[0] is missing provider")?
  policy.write("{\"tiers\":[\"scout\"],\"rootRoutes\":{\"scout\":[{\"executor\":\"bogus\",\"model\":\"m\",\"effort\":\"low\"}]}}")?
  let unknown = run_root_usage(rig, root, ["routing"])?
  xsh_test.same_int("unknown executor exit", unknown.code, 1)?
  xsh_test.has("unknown executor message", unknown.err, "rootRoutes.scout[0] has unknown executor bogus")?
  Ok()
}

const XFX_PARENT = "a1b2c3d4e5f60718293a4b5c6d7e8f90"
const XFX_RESUMED = "b1b2c3d4e5f60718293a4b5c6d7e8f91"
const XFX_UNKNOWN_SESSION = "c1b2c3d4e5f60718293a4b5c6d7e8f92"

const XFX_STUB = r"""#!/bin/sh
printf 'args=%s home=%s\n' "$*" "$HOME" >> "$UD_FIX/xfx.log"
if [ "$1" = "subscription" ]; then
  if [ -f "$UD_FIX/subscription.fail" ]; then cat "$UD_FIX/subscription.fail" >&2; exit 1; fi
  if [ -f "$UD_FIX/subscription.json" ]; then cat "$UD_FIX/subscription.json"; else printf '%s' '{"account":null,"configured":false,"entitlement":{"cached":false,"expired":true,"expires_at":null,"fetched_at":null,"model_count":null},"host_id":null,"limits":{"known":false,"last_event":null},"plan_usage":false}'; fi
  exit 0
fi
id=""
while [ $# -gt 0 ]; do
  case "$1" in
    --session) shift; id="$1" ;;
  esac
  shift
done
file="$UD_FIX/sessions/$id.json"
if [ ! -f "$file" ]; then printf 'session not found: %s\n' "$id" >&2; exit 1; fi
cat "$file"
"""

const XFX_PROMPT_ENTRY = r"""{"turn_id":1,"status":null,"role":"user","kind":"message","text":"PROMPT-MARKER-DO-NOT-PRINT token=ghp_abcdefghijklmnop","text_digest":null,"truncated":false,"timestamp":null,"committed":true,"origin":"model","tool":null,"call_id":null}"""

const XFX_UNKNOWN_ROW = r"""{"request_id":"req-unknown","model":null,"effort":null,"purpose":"primary","turn_id":null,"timestamp":null,"input_tokens":null,"output_tokens":null,"reasoning_tokens":null,"cache_read_tokens":null,"cache_write_tokens":null,"cache_epoch":null,"status":"completed","unknown":["model","effort","input_tokens","output_tokens","reasoning_tokens","cache_read_tokens","cache_write_tokens"]}"""

proc xfx_session(rig: Rig, id: Str, document: Str) -> Result[Unit, Error] {
  fp"{rig.fix}/sessions".mkdir(parents: true)?
  fp"{rig.fix}/sessions/{id}.json".write(document)?
  fp"{rig.home}/.local/state/xfx/sessions/v2/{id}".mkdir(parents: true)?
  Ok()
}

proc xfx_usage_row(request_id: Str?, purpose: Str, status: Str, input: Str, output: Str, reasoning: Str, cache_read: Str, cache_write: Str, unknown: List[Str]) -> Str {
  let id_text = if request_id == null { "null" } else { "\"" + (request_id ?? "") + "\"" }
  let unknown_text = ["\"" + name + "\"" for name in unknown].join(separator: ",")
  let head = "{\"request_id\":" + id_text + ",\"model\":\"plan-model\",\"effort\":\"high\",\"purpose\":\"" + purpose + "\",\"turn_id\":1,\"timestamp\":null,"
  let tokens = "\"input_tokens\":" + input + ",\"output_tokens\":" + output + ",\"reasoning_tokens\":" + reasoning + ",\"cache_read_tokens\":" + cache_read + ",\"cache_write_tokens\":" + cache_write + ",\"cache_epoch\":\"epoch-1\",\"status\":\"" + status + "\",\"unknown\":[" + unknown_text + "]}"
  head + tokens
}

proc xfx_document(id: Str, resumed: Str, entries: Str, usage: List[Str]) -> Str {
  r"""{"schema":"session.observe/v1","version":1,"session":{"id":"@ID@","store_root":"/state/xfx","provenance":"xfx","workspace":{"cwd":"/repo","worktree":null},"lineage":{"parent_id":null,"relation":null,"resumed_from":@RESUMED@},"producer":{"harness":"xfx","version":"0.0.21"},"created_at":null,"updated_at":null},"entries":@ENTRIES@,"usage":@USAGE@,"tool_calls":[],"skills":[],"lifecycle":[],"xd":[],"xd_error":null}"""
    .replace("@ID@", with: id)
    .replace("@RESUMED@", with: resumed)
    .replace("@ENTRIES@", with: entries)
    .replace("@USAGE@", with: "[" + usage.join(separator: ",") + "]")
}

proc xfx_reports_inclusive_receipt_totals(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "xfx", XFX_STUB)?
  let primary1 = xfx_usage_row("req-primary-1", "primary", "completed", "100", "20", "5", "800", "100", [])
  let aux1 = xfx_usage_row("req-aux-1", "auxiliary", "completed", "40", "4", "0", "0", "0", [])
  let compact1 = xfx_usage_row("req-compact-1", "compaction", "completed", "500", "60", "null", "200", "300", ["reasoning_tokens"])
  let abort1 = xfx_usage_row("req-abort-1", "aborted", "aborted", "50", "0", "null", "400", "0", ["reasoning_tokens"])
  let interrupt1 = xfx_usage_row("req-interrupt-1", "interrupted", "interrupted", "60", "null", "3", "null", "null", ["output_tokens", "cache_read_tokens", "cache_write_tokens"])
  let parent_doc = xfx_document(XFX_PARENT, "null", "[" + XFX_PROMPT_ENTRY + "]", [primary1, aux1, compact1, abort1, interrupt1])
  let primary2 = xfx_usage_row("req-primary-2", "primary", "completed", "10", "2", "1", "0", "0", [])
  let noid = xfx_usage_row(null, "primary", "completed", "7", "null", "null", "null", "null", ["output_tokens", "reasoning_tokens", "cache_read_tokens", "cache_write_tokens"])
  let resumed_doc = xfx_document(XFX_RESUMED, "\"" + XFX_PARENT + "\"", "[]", [primary1, aux1, primary2, noid])
  let unknown_doc = xfx_document(XFX_UNKNOWN_SESSION, "null", "[]", [XFX_UNKNOWN_ROW])
  xfx_session(rig, XFX_PARENT, parent_doc)?
  xfx_session(rig, XFX_RESUMED, resumed_doc)?
  xfx_session(rig, XFX_UNKNOWN_SESSION, unknown_doc)?
  let result = run_usage(rig, ["xfx"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("stderr", result.err, "")?
  let expected = "XFX\n  sessions: 3\n  requests: 8 (primary 4, auxiliary 1, compaction 1, aborted 1, interrupted 1)\n  statuses: completed 6, aborted 1, interrupted 1, failed 0\n  input_tokens: 767 (1 unknown)\n  output_tokens: 86 (3 unknown)\n  reasoning_tokens: 9 (4 unknown)\n  cache_read_tokens: 1400 (3 unknown)\n  cache_write_tokens: 400 (3 unknown)\n  duplicate requests collapsed: 2\n  requests without request_id: 1\n"
  xsh_test.same("output", result.out, expected)?
  xsh_test.lacks("prompt marker", result.out + result.err, "PROMPT-MARKER-DO-NOT-PRINT")?
  xsh_test.lacks("credential", result.out + result.err, "ghp_abcdefghijklmnop")?
  let plain = run_usage(rig, [])?
  xsh_test.same_int(f"plain exit ({plain.err})", plain.code, 0)?
  xsh_test.has("plain routing", plain.out, "XFX native subagents\n")?
  xsh_test.has("plain xfx", plain.out, "XFX\n  sessions: 3\n")?
  xsh_test.same("plain stderr", plain.err, "")
}

proc xfx_unknown_totals_stay_unknown(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "xfx", XFX_STUB)?
  xfx_session(rig, XFX_UNKNOWN_SESSION, xfx_document(XFX_UNKNOWN_SESSION, "null", "[]", [XFX_UNKNOWN_ROW]))?
  let result = run_usage(rig, ["xfx"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.has("requests", result.out, "  requests: 1 (primary 1, auxiliary 0, compaction 0, aborted 0, interrupted 0)\n")?
  xsh_test.has("input", result.out, "  input_tokens: unknown (1)\n")?
  xsh_test.has("output", result.out, "  output_tokens: unknown (1)\n")?
  xsh_test.has("reasoning", result.out, "  reasoning_tokens: unknown (1)\n")?
  xsh_test.has("cache read", result.out, "  cache_read_tokens: unknown (1)\n")?
  xsh_test.has("cache write", result.out, "  cache_write_tokens: unknown (1)\n")?
  xsh_test.lacks("no inferred zero", result.out, "_tokens: 0\n")
}

proc xfx_conflicting_duplicate_request_is_refused(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "xfx", XFX_STUB)?
  let first = xfx_usage_row("req-conflict", "primary", "completed", "10", "2", "1", "0", "0", [])
  let second = xfx_usage_row("req-conflict", "primary", "completed", "20", "2", "1", "0", "0", [])
  xfx_session(rig, XFX_PARENT, xfx_document(XFX_PARENT, "null", "[]", [first]))?
  xfx_session(rig, XFX_RESUMED, xfx_document(XFX_RESUMED, "null", "[]", [second]))?
  let result = run_usage(rig, ["xfx"])?
  xsh_test.same_int("exit", result.code, 1)?
  xsh_test.same("stdout", result.out, "")?
  xsh_test.has("prefix", result.err, "XFX: ")?
  xsh_test.has("conflict", result.err, "conflicting duplicate request_id req-conflict")
}

proc xfx_without_session_store_reports_zero_sessions(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "xfx", XFX_STUB)?
  let result = run_usage(rig, ["xfx"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("stderr", result.err, "")?
  xsh_test.has("zero sessions", result.out, "  sessions: 0\n")?
  xsh_test.has("no requests", result.out, "  requests: 0 (primary 0, auxiliary 0, compaction 0, aborted 0, interrupted 0)\n")?
  xsh_test.has("no inferred tokens", result.out, "  input_tokens: -\n")?
  xsh_test.lacks("no inferred zero", result.out, "  input_tokens: 0\n")?
  let plain = run_usage(rig, [])?
  xsh_test.same_int(f"plain exit ({plain.err})", plain.code, 0)?
  xsh_test.has("plain xfx", plain.out, "XFX\n  sessions: 0\n")?
  xsh_test.same("plain stderr", plain.err, "")
}

proc xfx_subscription_without_sign_in_reports_unknown(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "xfx", XFX_STUB)?
  fixture(rig, "subscription.json", "{\"account\":{\"subject\":\"CANARY-SUBJECT\",\"email\":\"CANARY-EMAIL\",\"client_id\":\"CANARY-CLIENT\",\"issuer\":\"CANARY-ISSUER\"},\"configured\":false,\"entitlement\":{\"cached\":false,\"expired\":true,\"expires_at\":null,\"fetched_at\":null,\"model_count\":null},\"host_id\":\"CANARY-HOST\",\"limits\":{\"known\":false,\"last_event\":null},\"plan_usage\":false,\"tokens\":{\"access_token\":\"CANARY-ACCESS-TOKEN\",\"refresh_token\":\"CANARY-REFRESH-TOKEN\"}}")?
  let result = run_usage(rig, ["xfx-subscription"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("stderr", result.err, "")?
  xsh_test.same("output", result.out, "XFX subscription (plan limits)\n  configured: no\n  plan usage: no\n  entitlement: uncached\n  limits: unknown\n")?
  xsh_test.lacks("no zero fill", result.out, "0")?
  xsh_test.lacks("no currency", result.out, "USD")?
  xsh_test.lacks("no dollar", result.out, "$")?
  for canary in ["CANARY-SUBJECT", "CANARY-EMAIL", "CANARY-CLIENT", "CANARY-ISSUER", "CANARY-HOST", "CANARY-ACCESS-TOKEN", "CANARY-REFRESH-TOKEN"] {
    xsh_test.lacks(f"no {canary}", result.out + result.err, canary)?
  }
  let log = fp"{rig.fix}/xfx.log".read_text()?
  xsh_test.has("stub invocation", log, "args=subscription status --json home=" + rig.home.display() + "\n")?
  Ok()
}

proc xfx_subscription_reports_plan_limits_and_event(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "xfx", XFX_STUB)?
  fixture(rig, "subscription.json", "{\"account\":{\"subject\":\"CANARY-SUBJECT\",\"email\":\"CANARY-EMAIL\",\"client_id\":\"CANARY-CLIENT\",\"issuer\":\"CANARY-ISSUER\"},\"configured\":true,\"entitlement\":{\"cached\":true,\"expired\":false,\"expires_at\":7258118400000,\"fetched_at\":1,\"model_count\":7},\"expires_at\":7258118400000,\"expired\":false,\"host_id\":\"CANARY-HOST\",\"limits\":{\"known\":true,\"last_event\":{\"code\":\"subscription_sharing_usage_limit_exceeded\",\"kind\":\"plan_limit\",\"status\":429,\"timestamp\":7258118400000}},\"plan_usage\":true,\"scopes\":[\"CANARY-SCOPE\"],\"tokens\":{\"access_token\":\"CANARY-ACCESS-TOKEN\",\"refresh_token\":\"CANARY-REFRESH-TOKEN\"}}")?
  let result = run_usage(rig, ["xfx-subscription"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("stderr", result.err, "")?
  let expected = "XFX subscription (plan limits)\n  configured: yes\n  plan usage: yes\n  entitlement: cached (fresh)\n  limits: known\n  last plan-limit event: subscription_sharing_usage_limit_exceeded (plan_limit)\n"
  xsh_test.same("output", result.out, expected)?
  xsh_test.lacks("no model internals", result.out, "models")?
  xsh_test.lacks("no currency", result.out, "USD")?
  xsh_test.lacks("no dollar", result.out, "$")?
  for canary in ["CANARY-SUBJECT", "CANARY-EMAIL", "CANARY-CLIENT", "CANARY-ISSUER", "CANARY-HOST", "CANARY-SCOPE", "CANARY-ACCESS-TOKEN", "CANARY-REFRESH-TOKEN"] {
    xsh_test.lacks(f"no {canary}", result.out + result.err, canary)?
  }
  Ok()
}

proc xfx_subscription_unknown_limits_stay_unknown(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "xfx", XFX_STUB)?
  fixture(rig, "subscription.json", "{\"configured\":true,\"entitlement\":{\"cached\":true,\"expired\":true,\"model_count\":null},\"limits\":{\"known\":false,\"last_event\":null},\"plan_usage\":false}")?
  let result = run_usage(rig, ["xfx-subscription"])?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("stderr", result.err, "")?
  xsh_test.same("output", result.out, "XFX subscription (plan limits)\n  configured: yes\n  plan usage: no\n  entitlement: cached (expired)\n  limits: unknown\n")?
  xsh_test.lacks("no zero fill", result.out, "0")?
  xsh_test.lacks("no known", result.out, "limits: known")?
  fixture(rig, "subscription.json", "{\"configured\":true,\"entitlement\":{\"cached\":true,\"expired\":false},\"limits\":{\"known\":false,\"last_event\":{\"code\":\"subscription_sharing_usage_limit_exceeded\",\"kind\":\"plan_limit\",\"status\":429,\"timestamp\":1}},\"plan_usage\":true}")?
  let event = run_usage(rig, ["xfx-subscription"])?
  xsh_test.same_int(f"event exit ({event.err})", event.code, 0)?
  xsh_test.has("limits remain unknown", event.out, "  limits: unknown\n  last plan-limit event: subscription_sharing_usage_limit_exceeded (plan_limit)\n")?
  xsh_test.lacks("still no zero fill", event.out, "limits: 0")?
  Ok()
}

proc xfx_subscription_rejects_malformed_status(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "xfx", XFX_STUB)?
  let cases = [
    ["{", "invalid JSON"],
    ["[]", "invalid response"],
    ["{\"configured\":true,\"account\":{\"email\":\"CANARY-MALFORMED\"},\"tokens\":{\"access_token\":\"CANARY-MALFORMED-TOKEN\"}}", "plan_usage"],
    ["{\"configured\":true,\"plan_usage\":false,\"entitlement\":{\"cached\":false,\"expired\":true},\"limits\":[]}", "missing limits"],
    ["{\"configured\":true,\"plan_usage\":false,\"entitlement\":{\"cached\":false,\"expired\":true},\"limits\":{\"known\":false,\"last_event\":{\"code\":\"bad code\",\"kind\":\"plan_limit\"}}}", "invalid limits.last_event code"],
  ]
  for item in cases {
    fixture(rig, "subscription.json", item[0])?
    let result = run_usage(rig, ["xfx-subscription"])?
    xsh_test.same_int(f"{item[1]} exit", result.code, 1)?
    xsh_test.same("stdout", result.out, "")?
    xsh_test.has(f"{item[1]} message", result.err, item[1])?
    xsh_test.lacks("no canary", result.out + result.err, "CANARY-MALFORMED")?
  }
  Ok()
}

proc xfx_subscription_failure_stderr_is_not_echoed(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "xfx", XFX_STUB)?
  fixture(rig, "subscription.fail", "xfx: subscription status failed: CANARY-FAIL account CANARY-FAIL-TOKEN\n")?
  let result = run_usage(rig, ["xfx-subscription"])?
  xsh_test.same_int("failure exit", result.code, 1)?
  xsh_test.same("failure stdout", result.out, "")?
  xsh_test.has("failure message", result.err, "XFX subscription status exited with status 1")?
  xsh_test.lacks("no canary", result.out + result.err, "CANARY-FAIL")?
  Ok()
}

proc xfx_subscription_is_skipped_when_xfx_is_missing(rig: Rig) -> Result[Unit, Error] {
  muse_stub(rig, "exit 1")?
  fixture(rig, "muse.last.json", allowance(26))?
  let plain = run_usage(rig, [])?
  xsh_test.same_int(f"plain exit ({plain.err})", plain.code, 0)?
  xsh_test.has("muse", plain.out, "Muse Code\n")?
  xsh_test.lacks("no skipped subscription", plain.out, "XFX subscription")?
  let selected = run_usage(rig, ["xfx-subscription"])?
  xsh_test.same_int("selected exit", selected.code, 1)?
  xsh_test.same("selected stdout", selected.out, "")?
  xsh_test.same("selected stderr", selected.err, "usage: xfx is not installed\n")?
  Ok()
}

proc xfx_subscription_stays_separate_from_api_billing(rig: Rig) -> Result[Unit, Error] {
  stub(rig, "xfx", XFX_STUB)?
  fixture(rig, "subscription.json", "{\"configured\":true,\"entitlement\":{\"cached\":true,\"expired\":false},\"limits\":{\"known\":false,\"last_event\":null},\"plan_usage\":true}")?
  fixture(rig, "openrouter-key.json", "{\"data\":{\"usage\":12.5,\"limit\":10,\"limit_remaining\":5}}")?
  fixture(rig, "openrouter-credits.json", "{\"data\":{\"total_credits\":100,\"total_usage\":60}}")?
  var overlay = base_overlay(rig)
  overlay["OPENROUTER_API_KEY"] = "router-fixture"
  let result = run_with(rig, [], overlay)?
  xsh_test.same_int(f"exit ({result.err})", result.code, 0)?
  xsh_test.same("stderr", result.err, "")?
  let expected_sub = "XFX subscription (plan limits)\n  configured: yes\n  plan usage: yes\n  entitlement: cached (fresh)\n  limits: unknown\n"
  xsh_test.has("subscription section", result.out, expected_sub)?
  xsh_test.has("api billing section", result.out, "OpenRouter\n")?
  xsh_test.has("api credits", result.out, "account credits remaining: USD 40.0000")?
  xsh_test.has("token accounting section", result.out, "XFX\n  sessions: 0\n")?
  xsh_test.same_int("one billing total", result.out.split("USD 40.0000").len() - 1, 1)?
  for line in result.out.split("\n") {
    xsh_test.expect(!("USD" in line and ("plan" in line or "limits" in line or "XFX subscription" in line)), f"mixed line: {line}")?
    xsh_test.expect(!("sessions:" in line and "limits" in line), f"mixed line: {line}")?
  }
  let readme = fp"{source}/tools/usage/README.md".read_text()?
  xsh_test.has("readme separation", readme, "not summed")?
  xsh_test.has("readme subscription", readme, "XFX subscription")?
  xsh_test.has("readme unknown", readme, "unknown, not zero")?
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = make_rig(scratch.host_path()?)?
  match name {
    "help-footer-and-examples" => help_footer_and_examples(rig)
    "version-flag-and-subcommand-share-one-response" => version_flag_and_subcommand_share_one_response(rig)
    "version-is-a-documented-command" => version_is_a_documented_command(rig)
    "provider-help-points-to-the-reference" => provider_help_points_to_the_reference(rig)
    "documented-examples-parse" => documented_examples_parse(rig)
    "bad-arguments-and-missing-providers-are-reported" => bad_arguments_and_missing_providers_are_reported(rig)
    "a-transient-server-gap-retries-and-recovers" => a_transient_server_gap_retries_and_recovers(rig)
    "a-persistent-server-gap-reports-a-transient-error" => a_persistent_server_gap_reports_a_transient_error(rig)
    "a-primary-failure-still-uses-the-last-observed-usage" => a_primary_failure_still_uses_the_last_observed_usage(rig)
    "the-fast-path-makes-no-extra-calls" => the_fast_path_makes_no_extra_calls(rig)
    "results-stream-in-completion-order" => results_stream_in_completion_order(rig)
    "an-rpc-notification-and-response-arrive-in-one-write" => an_rpc_notification_and_response_arrive_in_one_write(rig)
    "several-json-lines-in-one-write-survive-two-reads" => several_json_lines_in_one_write_survive_two_reads(rig)
    "a-fragmented-line-is-reassembled" => a_fragmented_line_is_reassembled(rig)
    "a-child-that-stays-alive-does-not-block-the-read" => a_child_that_stays_alive_does_not_block_the_read(rig)
    "a-silent-child-times-out" => a_silent_child_times_out(rig)
    "the-rpc-round-trip-survives-a-coalesced-notification" => the_rpc_round_trip_survives_a_coalesced_notification(rig)
    "a-closed-rpc-stream-is-reported" => a_closed_rpc_stream_is_reported(rig)
    "claude-requests-escape-the-token-and-render-windows" => claude_requests_escape_the_token_and_render_windows(rig)
    "a-token-with-a-newline-is-refused-before-any-request" => a_token_with_a_newline_is_refused_before_any_request(rig)
    "http-failures-map-to-messages" => http_failures_map_to_messages(rig)
    "the-keychain-service-follows-the-config-directory" => the_keychain_service_follows_the_config_directory(rig)
    "opencode-prefers-the-active-account" => opencode_prefers_the_active_account(rig)
    "fan-out-forwards-the-terminal-color" => fan_out_forwards_the_terminal_color(rig)
    "openrouter-spend-and-credits" => openrouter_spend_and_credits(rig)
    "vercel-credits-and-token-pass" => vercel_credits_and_token_pass(rig)
    "openai-key-budget" => openai_key_budget(rig)
    "gateway-vault-fallback" => gateway_vault_fallback(rig)
    "routing-prints-policy-order" => routing_prints_policy_order(rig)
    "default-usage-prints-routing-before-providers" => default_usage_prints_routing_before_providers(rig)
    "routing-rejects-broken-policy" => routing_rejects_broken_policy(rig)
    "xfx-reports-inclusive-receipt-totals" => xfx_reports_inclusive_receipt_totals(rig)
    "xfx-unknown-totals-stay-unknown" => xfx_unknown_totals_stay_unknown(rig)
    "xfx-conflicting-duplicate-request-is-refused" => xfx_conflicting_duplicate_request_is_refused(rig)
    "xfx-without-session-store-reports-zero-sessions" => xfx_without_session_store_reports_zero_sessions(rig)
    "xfx-subscription-without-sign-in-reports-unknown" => xfx_subscription_without_sign_in_reports_unknown(rig)
    "xfx-subscription-reports-plan-limits-and-event" => xfx_subscription_reports_plan_limits_and_event(rig)
    "xfx-subscription-unknown-limits-stay-unknown" => xfx_subscription_unknown_limits_stay_unknown(rig)
    "xfx-subscription-rejects-malformed-status" => xfx_subscription_rejects_malformed_status(rig)
    "xfx-subscription-failure-stderr-is-not-echoed" => xfx_subscription_failure_stderr_is_not_echoed(rig)
    "xfx-subscription-is-skipped-when-xfx-is-missing" => xfx_subscription_is_skipped_when_xfx_is_missing(rig)
    "xfx-subscription-stays-separate-from-api-billing" => xfx_subscription_stays_separate_from_api_billing(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "help-footer-and-examples",
  "version-flag-and-subcommand-share-one-response",
  "version-is-a-documented-command",
  "provider-help-points-to-the-reference",
  "documented-examples-parse",
  "bad-arguments-and-missing-providers-are-reported",
  "a-transient-server-gap-retries-and-recovers",
  "a-persistent-server-gap-reports-a-transient-error",
  "a-primary-failure-still-uses-the-last-observed-usage",
  "the-fast-path-makes-no-extra-calls",
  "results-stream-in-completion-order",
  "an-rpc-notification-and-response-arrive-in-one-write",
  "several-json-lines-in-one-write-survive-two-reads",
  "a-fragmented-line-is-reassembled",
  "a-child-that-stays-alive-does-not-block-the-read",
  "a-silent-child-times-out",
  "the-rpc-round-trip-survives-a-coalesced-notification",
  "a-closed-rpc-stream-is-reported",
  "claude-requests-escape-the-token-and-render-windows",
  "a-token-with-a-newline-is-refused-before-any-request",
  "http-failures-map-to-messages",
  "the-keychain-service-follows-the-config-directory",
  "opencode-prefers-the-active-account",
  "fan-out-forwards-the-terminal-color",
  "openrouter-spend-and-credits",
  "vercel-credits-and-token-pass",
  "openai-key-budget",
  "gateway-vault-fallback",
  "routing-prints-policy-order",
  "default-usage-prints-routing-before-providers",
  "routing-rejects-broken-policy",
  "xfx-reports-inclusive-receipt-totals",
  "xfx-unknown-totals-stay-unknown",
  "xfx-conflicting-duplicate-request-is-refused",
  "xfx-without-session-store-reports-zero-sessions",
  "xfx-subscription-without-sign-in-reports-unknown",
  "xfx-subscription-reports-plan-limits-and-event",
  "xfx-subscription-unknown-limits-stay-unknown",
  "xfx-subscription-rejects-malformed-status",
  "xfx-subscription-failure-stderr-is-not-echoed",
  "xfx-subscription-is-skipped-when-xfx-is-missing",
  "xfx-subscription-stays-separate-from-api-billing",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
