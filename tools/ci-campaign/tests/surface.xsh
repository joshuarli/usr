use cmdline
use harness

const FETCH_RUN = 100

proc split_words(line: Str) -> Result[List[Str], Error] {
  var words: List[Str] = []
  var current = ""
  var started = false
  var quote = ""
  for ch in line.split("") {
    if quote != "" {
      if ch == quote { quote = "" } else { current += ch }
    } else if ch == "'" or ch == "\"" {
      quote = ch
      started = true
    } else if ch == " " {
      if started { words = words.push(current) }
      current = ""
      started = false
    } else {
      current += ch
      started = true
    }
  }
  if quote != "" { return Err(harness.failure("unterminated quote in example: " + line)) }
  if started { words = words.push(current) }
  Ok(words)
}

proc example_lines(text: Str) -> List[Str] {
  let prefix = "Example: ci-campaign "
  [line.byte_slice(prefix.byte_len(), line.byte_len() - prefix.byte_len()) for line in text.lines() if line.starts_with(prefix)]
}

proc test_synced_launcher_runs_from_another_directory(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "surface-launcher")?
  let launcher = fp"{ctx.tmp}/ci-campaign"
  let linked = run.capture --text ln -s $suite.root/dotfiles/base/.local/bin/ci-campaign $launcher
  harness.eq_int("ln", linked.status.exit_code()?, 0)?
  cd (ctx.tmp) {
    let res = run.capture --text --timeout=60s $launcher version
    harness.eq_int("launcher exit: " + res.stderr, res.status.exit_code()?, 0)?
    let reference = harness.invoke(ctx, ["--version"])?
    harness.eq_str("launcher version equals --version", res.stdout, reference.stdout)?
    let shape = regex.compile("^ci-campaign [0-9]+\\.[0-9]+\\.[0-9]+ \\(jstack git [a-f0-9]{40}\\)\n$")?
    harness.check("version shape: " + res.stdout, shape.matches(res.stdout))?
    return harness.finish(ctx)
  }
  harness.fail("launcher did not run")
}

proc test_all_help_pages_include_examples_that_parse(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "surface-help")?
  let listing = harness.invoke(ctx, [])?
  harness.exited("listing", listing, 0)?
  let long_form = harness.invoke(ctx, ["--help"])?
  harness.eq_str("bare equals --help", listing.stdout, long_form.stdout)?
  harness.eq_int("footer count", listing.stdout.split("Maintained by Joshua Li:").len() - 1, 1)?
  let examples = example_lines(listing.stdout)
  harness.check("more than ten examples", examples.len() > 10)?
  for example in examples {
    let words = split_words(example)?
    let name = words[0]
    let page = harness.invoke(ctx, [name, "-h"])?
    harness.exited("help " + name, page, 0)?
    harness.has("example on page " + name, page.stdout, "Example: ci-campaign " + name)?
    let parsed = cmdline.parse(words, 78)?
    harness.check("example parses: " + example, parsed.outcome == cmdline.Dispatch)?
  }
  let invalid = harness.invoke(ctx, ["collect", "--unexpected"])?
  harness.exited("unexpected option", invalid, 2)?
  harness.has("usage hint", invalid.stderr, "ci-campaign collect -h")?
  harness.finish(ctx)
}

proc test_bad_record_encoding_is_reported_as_invalid_input(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "surface-encoding")?
  let target = fp"{ctx.tmp}/record.json"
  let written = process.run(process.command_argv("/usr/bin/printf", ["printf", "{\"campaign\":\"\\377\"}"], stdout: target))?
  harness.eq_int("printf", written.exit_code()?, 0)?
  let res = harness.invoke(ctx, ["status", "--record", target.display()])?
  harness.exited("status", res, 2)?
  harness.has("invalid JSON", res.stderr, "invalid JSON")?
  harness.has("path named", res.stderr, target.display())?
  harness.lacks("no traceback", res.stderr, "Traceback")?
  harness.finish(ctx)
}

proc test_help_layout_follows_the_terminal_width(suite: harness.Suite) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "surface-width")?
  for width in ["12", "40"] {
    let expected = fp"{suite.root}/tools/ci-campaign/tests/fixtures/help-{width}.txt".read_text()?
    let page = harness.invoke_in(suite, ctx.tmp, ["--help"], {COLUMNS: width})?
    harness.exited("help at " + width, page, 0)?
    harness.eq_str("help at width " + width, page.stdout, expected)?
  }
  harness.finish(ctx)
}

proc wait_for_listener(port: Int, streams: Path) -> Result[Unit, Error] {
  for attempt in range(200) {
    let probe = process.run(process.command_argv("/bin/sh", ["sh", "-c", "nc -z 127.0.0.1 \"$0\"", f"{port}"], stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null"))?
    if probe.exit_code()? == 0 { return Ok() }
    time.sleep(50ms)?
  }
  let errors = fp"{streams}/server.err".read_text() ?? ""
  harness.fail(f"the server never listened on port {port}: {errors}")
}

proc wait_for_request(log: Path, streams: Path) -> Result[Unit, Error] {
  for attempt in range(200) {
    if log.exists()? and log.read_text()?.byte_len() > 0 { return Ok() }
    time.sleep(50ms)?
  }
  let fetch_errors = fp"{streams}/stderr.txt".read_text() ?? ""
  let server_errors = fp"{streams}/server.err".read_text() ?? ""
  harness.fail(f"the fetch never reached the server: fetch: {fetch_errors} server: {server_errors}")
}

proc interrupt_fetch(suite: harness.Suite, name: Str, signal: Str, number: Int, port: Int) -> Result[Unit, Error] {
  let ctx = harness.context(suite, "surface-" + name)?
  let scratch = fp"{ctx.tmp}/scratch"
  let streams = fp"{ctx.tmp}/streams"
  scratch.mkdir(parents: true)?
  streams.mkdir(parents: true)?
  let request_log = fp"{streams}/request.txt"
  let server = spawn process.command_argv("/bin/sh", ["sh", "-c", "sleep 30 | nc -lk 127.0.0.1 \"$0\" > \"$1\"", f"{port}", request_log.display()], stdin: p"/dev/null", stdout: fp"{streams}/server.out", stderr: fp"{streams}/server.err", new_session: true)?
  defer { let _ = process.kill_group(server.pid, "TERM") }
  wait_for_listener(port, streams)?
  let script = f"{suite.root}/tools/ci-campaign/src/ci_campaign.xsh"
  let environment: Map[Bytes] = {
    PATH: bytes.from_text(scratch.display()),
    GH_HOST: bytes.from_text(""),
    GITHUB_API_URL: bytes.from_text(f"http://127.0.0.1:{port}"),
    XSH_MODULE_PATH: bytes.from_text(f"{suite.root}/tools/sync:{suite.root}/tools/ci-campaign/src"),
  }
  let command = process.command_argv("/bin/sh", ["sh", "-c", "ulimit -c 0; exec \"$@\"", "sh", suite.xsh, script, "fetch", "--repo", harness.REPO, "--run-id", f"{FETCH_RUN}", "--out", f"{scratch}/receipt.json"], cwd: scratch, env: environment, stdin: p"/dev/null", stdout: fp"{streams}/stdout.txt", stderr: fp"{streams}/stderr.txt")
  let child = spawn command?
  if let Err(failure) = wait_for_request(request_log, streams) {
    let _ = process.kill(child.pid, "KILL")
    let _ = wait child
    return Err(failure)
  }
  process.kill(child.pid, signal)?
  let status = wait child?
  let stderr = fp"{streams}/stderr.txt".read_text()?
  harness.check(f"{name} died by a signal: {stderr}", status.signaled())?
  harness.eq_int(name + " signal", status.signal_number()?, number)?
  harness.has(name + " message", stderr, "interrupted")?
  harness.eq_str(name + " stdout", fp"{streams}/stdout.txt".read_text()?, "")?
  let entries = run.capture --text ls -A $scratch
  harness.eq_str(name + " scratch entries", entries.stdout, "")?
  harness.finish(ctx)
}

proc test_interrupted_fetch_dies_by_signal_without_writing_a_receipt(suite: harness.Suite) -> Result[Unit, Error] {
  interrupt_fetch(suite, "sigint", "INT", 2, 10000 + time.now() % 2000)?
  interrupt_fetch(suite, "sigterm", "TERM", 15, 12000 + time.now() % 2000)?
  interrupt_fetch(suite, "sighup", "HUP", 1, 14000 + time.now() % 2000)?
  interrupt_fetch(suite, "sigquit", "QUIT", 3, 16000 + time.now() % 2000)
}

proc main_tests(suite: harness.Suite) -> Int {
  var failures = 0
  failures += harness.report("synced launcher runs from another directory", test_synced_launcher_runs_from_another_directory(suite))
  failures += harness.report("all help pages include examples that parse", test_all_help_pages_include_examples_that_parse(suite))
  failures += harness.report("help layout follows the terminal width", test_help_layout_follows_the_terminal_width(suite))
  failures += harness.report("bad record encoding is reported as invalid input", test_bad_record_encoding_is_reported_as_invalid_input(suite))
  failures += harness.report("interrupted fetch dies by signal without writing a receipt", test_interrupted_fetch_dies_by_signal_without_writing_a_receipt(suite))
  failures
}

match harness.open_suite(args) {
  Ok(suite) => {
    let failures = main_tests(suite)
    exit if failures == 0 { 0 } else { 1 }
  }
  Err(failure) => {
    eprint f"FAIL: {failure.message}"
    exit 1
  }
}
