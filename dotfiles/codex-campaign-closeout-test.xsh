error ParityError = Mismatch

type Block = {decision: Str, reason: Str}
type Allowance = {head: Str, branch: Str, reason: Str}
type Allowed = {allowed: Map[Allowance]}
type Run = {code: Int, out: Str, err: Str}

let source = p".".resolve()?
let executable = if args.len() > 0 { Path(args[0]).resolve()? } else { fp"{source}/dotfiles/base/.local/bin/codex-campaign-closeout" }
let name = executable.basename()
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?
let input = fp"{temp}/stdin"
let output = fp"{temp}/stdout"
let errors = fp"{temp}/stderr"

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(ParityError.Mismatch(detail)) when !condition
  Ok()
}

proc capture(cwd: Path, argv: List[Str], data: Str) -> Result[Run, Error] {
  input.write(data)?
  let status = process.run(process.command_argv(argv[0], argv, cwd: cwd, stdin: input,
                                              stdout: output, stderr: errors, timeout: 30s))?
  Ok(Run(code: status.exit_code()?, out: output.read_text()?, err: errors.read_text()?))
}

proc git(root: Path, argv: List[Str]) -> Result[Str, Error] {
  let ran = capture(root, ["git", "-c", "user.name=Test", "-c", "user.email=test@example.com",
                          "-c", "core.hooksPath=/dev/null"] + argv, "")?
  expect(ran.code == 0, f"git {argv.join(separator: " ")}: {ran.err}")?
  Ok(ran.out)
}

proc repository(case_name: Str, exclude: Str, tracked: Bool = true) -> Result[Path, Error] {
  let root = fp"{temp}/{case_name}"
  root.mkdir()?
  let _ = git(root, ["init", "-b", "main"])?
  if tracked {
    fp"{root}/.gitignore".write(".work/\n")?
    let _ = git(root, ["add", ".gitignore"])?
  }
  fp"{root}/.git/info/exclude".write(exclude)?
  let _ = git(root, ["commit", "--allow-empty", "-m", "initial"])?
  Ok(root)
}

proc with_lanes(case_name: Str, names: List[Str]) -> Result[Path, Error] {
  let root = repository(case_name, "/.work/\n")?
  let origin = fp"{root}/.work/origin.git"
  fp"{root}/.work".mkdir()?
  let _ = git(root, ["init", "--bare", "-b", "main", origin.display()])?
  let _ = git(root, ["remote", "add", "origin", origin.display()])?
  let _ = git(root, ["push", "origin", "refs/heads/main"])?
  for lane in names {
    let _ = git(root, ["worktree", "add", "-b", lane, f".work/wt/{lane}"])?
  }
  Ok(root)
}

pure marker(root: Path) -> Path { fp"{root}/.work/codex-campaign-closeout.json" }

pure lane_at(root: Path, lane: Str) -> Str { f"{root}/.work/wt/{lane}" }

proc command(root: Path, argv: List[Str], code: Int = 0, stderr: Str = "") -> Result[Str, Error] {
  let ran = capture(root, [executable.display()] + argv, "")?
  expect(ran.code == code, f"{argv.join(separator: " ")}: expected exit {code}, got {ran.code} stdout={ran.out} stderr={ran.err}")?
  expect(if stderr == "" { ran.err == "" } else { stderr in ran.err and ran.out == "" }, f"{argv.join(separator: " ")}: {ran.code} stdout={ran.out} stderr={ran.err}")?
  Ok(ran.out)
}

proc stop(root: Path, active: Bool = false, working: Str = "") -> Result[Str, Error] {
  let cwd = if working == "" { root.display() } else { working }
  let ran = capture(root, [executable.display(), "hook"], json.encode({cwd: cwd, hook_event_name: "Stop", stop_hook_active: active})?)?
  expect(ran.code == 0 and ran.err == "", f"Stop hook: {ran.code} stdout={ran.out} stderr={ran.err}")?
  Ok(ran.out)
}

proc blocked(root: Path, reason: Str) -> Result[Unit, Error] {
  let result = json.decode(stop(root)?)?.require(Block)?
  expect(result.decision == "block" and reason in result.reason, f"expected {reason} in {result.reason}")
}

proc published(root: Path, lane: Str) -> Result[Str, Error] {
  let head = git(Path(lane_at(root, lane)), ["rev-parse", "HEAD"])?.trim()
  expect(command(root, ["publish", "--path", lane_at(root, lane)])? == f"Published origin refs/heads/{lane} {head}\n", "publication stdout")?
  Ok(head)
}

proc help_and_usage() -> Result[Unit, Error] {
  let help = command(source, ["-h"])?
  expect(help == command(source, ["--help"])? and help == command(source, [])?, "bare invocation and help differ")?
  expect(f"{name} publish --path" in help and "Examples:\n" in help and "Maintained by Joshua Li:" in help, "primary help")?
  for entry in ["begin", "publish", "allow", "check", "cancel", "hook"] {
    expect(f"{name} {entry}" in command(source, [entry, "-h"])?, f"help for {entry}")?
  }
  let _ = command(source, ["allow", "--path", "."], code: 2, stderr: "--reason")?
  let _ = command(source, ["unknown"], code: 2, stderr: "unknown")?
  let _ = command(source, ["hook", "--path", "."], code: 2, stderr: "--path")?
  Ok()
}

proc local_exclude() -> Result[Unit, Error] {
  for existing in [false, true] {
    var index = 0
    for exclude in ["/.work/\n", "", "/.work/\n!/.work/\n", "/.work/keep\n",
                    "/.work/*\n!/.work/codex-campaign-closeout.json\n"] {
      let root = repository(f"exclude-{existing}-{index}", exclude)?
      let directory = fp"{root}/.work"
      let keep = fp"{directory}/keep"
      if existing {
        directory.mkdir()?
        keep.write("preserved")?
      }
      if index == 0 {
        let _ = command(root, ["begin"])?
        expect(marker(root).is_file()?, "accepted local exclude")?
      } else {
        let _ = command(root, ["begin"], code: 1, stderr: ".git/info/exclude")?
        expect(!marker(root).exists()? and directory.exists()? == existing, "refused exclude mutated .work")?
      }
      expect(fp"{root}/.gitignore".read_text()? == ".work/\n", "tracked exclude changed")?
      if existing { expect(keep.read_text()? == "preserved", "preserve existing work")? }
      index = index + 1
    }
  }
  let root = repository("unignored", "", tracked: false)?
  let _ = command(root, ["begin"], code: 1, stderr: ".work must be ignored before campaign closeout starts")?
  Ok()
}

proc scope_and_state() -> Result[Unit, Error] {
  let root = with_lanes("scope", ["integration", "finished", "retained", "unrelated"])?
  let integration = Path(lane_at(root, "integration"))
  let finished = lane_at(root, "finished")
  let retained = lane_at(root, "retained")
  let unrelated = lane_at(root, "unrelated")
  fp"{unrelated}/live-input".write("in use")?
  for invalid in [root.display(), integration.display(), lane_at(root, "unknown")] {
    let _ = command(integration, ["begin", "--path", invalid], code: 1,
            stderr: if invalid.ends_with("/unknown") { "not a registered worktree" } else { "primary or integration checkout" })?
    expect(!marker(integration).exists()?, "invalid begin created marker")?
  }
  let begin = command(integration, ["begin", "--path", retained, "--path", finished, "--path", retained])?
  expect(begin == f"Campaign closeout is active in {integration} (tracking 2 lane(s))\n", "begin stdout")?
  expect(command(integration, ["begin"])? == f"Campaign closeout is already active in {integration} (tracking 2 lane(s))\n", "repeat begin")?
  let _ = command(integration, ["begin", "--path", finished], code: 1, stderr: "already has a different lane list")?
  let quoted_root = json.encode(integration.display())?
  let quoted_finished = json.encode(finished)?
  let quoted_retained = json.encode(retained)?
  let expected = "{\"allowed\": {}, \"integration_root\": " + quoted_root +
    ", \"lanes\": [" + quoted_finished + ", " + quoted_retained + "], \"published\": {}, \"schema\": 2}\n"
  expect(marker(integration).read_text()? == expected, "schema 2 marker bytes")?
  expect(marker(integration).metadata()?.mode % 512 == 384, "private marker mode")?
  expect(fp"{integration}/.work/.codex-campaign-closeout.lock".metadata()?.mode % 512 == 384, "private lock mode")?
  let _ = command(integration, ["allow", "--path", unrelated, "--reason", "test"], code: 1, stderr: "was not named")?
  Ok()
}

proc retention_and_hook() -> Result[Unit, Error] {
  let root = with_lanes("retention", ["finished", "retained", "unrelated"])?
  let finished = lane_at(root, "finished")
  let retained = lane_at(root, "retained")
  let unrelated = lane_at(root, "unrelated")
  fp"{unrelated}/live-input".write("in use")?
  let inactive = command(root, ["check", "--json"])?
  expect(inactive == "{\"schema\": 1, \"active\": false, \"clean\": true, \"remaining\": []}\n", "inactive JSON")?
  let _ = command(root, ["begin", "--path", retained, "--path", finished])?
  let pending = json.decode(command(root, ["check", "--json"], code: 1)?)?
  expect(json.encode(pending)? == json.encode({schema: 1, active: true, clean: false, lanes: 2,
         remaining: [f"'{finished}' (still registered)", f"'{retained}' (still registered)"]})?, "pending JSON")?
  expect(command(root, ["check"], code: 1)? == f"Campaign closeout is unresolved:\n- '{finished}' (still registered)\n- '{retained}' (still registered)\n", "pending text")?
  let head = published(root, "retained")?
  let _ = published(root, "finished")?
  let _ = command(root, ["allow", "--path", retained, "--reason", " "], code: 1, stderr: "allow reason is required")?
  expect(command(root, ["allow", "--path", retained, "--reason", "  for review "])? ==
         f"Recorded retained worktree {retained}\n", "allow stdout")?
  let first = json.decode(stop(root)?)?.require(Block)?
  let reason = "Review the recorded campaign lanes below. Confirm ownership and that a lane has stopped before running " +
    f"{name} publish --path <path> and retiring it. If a clean lane must stay, name it in the campaign handoff and run " +
    f"{name} allow --path <path> --reason <reason>. Unaccounted campaign lanes:\n- '{finished}' (still registered)"
  expect(first.decision == "block" and first.reason == reason, "first Stop hook JSON")?
  let continuation = json.decode(stop(root, active: true)?)?
  expect(json.encode(continuation)? == json.encode({systemMessage: "Campaign closeout remains active. " + reason})?, "continuation JSON")?
  expect(marker(root).exists()?, "unresolved Stop consumed marker")?
  let _ = git(root, ["worktree", "remove", finished])?
  let draft = fp"{retained}/draft"
  draft.write("unsaved")?
  blocked(root, "retained checkout has uncommitted or untracked files")?
  draft.remove()?
  let _ = git(Path(retained), ["switch", "--detach"])?
  blocked(root, "retained HEAD or branch changed")?
  let _ = git(Path(retained), ["switch", "retained"])?
  let _ = git(Path(retained), ["commit", "--allow-empty", "-m", "moved HEAD"])?
  blocked(root, "retained HEAD or branch changed")?
  let _ = git(Path(retained), ["reset", "--hard", head])?
  let clean = command(root, ["check", "--json"])?
  expect(clean == "{\"schema\": 1, \"active\": true, \"clean\": true, \"lanes\": 2, \"remaining\": []}\n", "clean JSON")?
  expect(marker(root).exists()?, "read-only check consumed marker")?
  expect(stop(root, active: true)? == "" and !marker(root).exists()?, "clean Stop did not consume marker silently")?
  expect(fp"{unrelated}/live-input".read_text()? == "in use" and Path(retained).is_dir()?, "unowned data or retained lane altered")?
  Ok()
}

proc publication() -> Result[Unit, Error] {
  let root = with_lanes("publication", ["lane", "unrelated"])?
  let lane = lane_at(root, "lane")
  let local = Path(lane)
  let origin = fp"{root}/.work/origin.git"
  let _ = command(root, ["begin", "--path", lane])?
  let _ = command(root, ["allow", "--path", lane, "--reason", "review"], code: 1, stderr: "not published")?
  let _ = command(root, ["publish", "--path", lane_at(root, "unrelated")], code: 1, stderr: "was not named")?
  fp"{lane}/draft".write("dirty")?
  let _ = command(root, ["publish", "--path", lane], code: 1, stderr: "uncommitted or untracked")?
  fp"{lane}/draft".remove()?
  let _ = git(local, ["switch", "--detach"])?
  let _ = command(root, ["publish", "--path", lane], code: 1, stderr: "no publishable named branch")?
  let _ = git(local, ["switch", "lane"])?
  let _ = git(root, ["remote", "set-url", "--push", "origin", f"{root}/.work/other.git"])?
  let _ = command(root, ["publish", "--path", lane], code: 1, stderr: "identical fetch and push")?
  let _ = git(root, ["remote", "set-url", "--push", "origin", origin.display()])?
  let _ = git(root, ["push", "origin", "refs/heads/lane"])?
  let _ = git(origin, ["symbolic-ref", "HEAD", "refs/heads/lane"])?
  let _ = command(root, ["publish", "--path", lane], code: 1, stderr: "default origin branch")?
  let _ = git(origin, ["symbolic-ref", "HEAD", "refs/heads/main"])?
  let _ = git(local, ["commit", "--allow-empty", "-m", "published checkpoint"])?
  let head = published(root, "lane")?
  expect(git(root, ["ls-remote", "--refs", "origin", "refs/heads/lane"])? == f"{head}\trefs/heads/lane\n", "remote exact SHA")?
  expect(git(root, ["ls-remote", "--refs", "origin", "refs/heads/unrelated"])? == "", "unrelated branch pushed")?
  let _ = git(local, ["reset", "--hard", "HEAD^"])?
  let _ = git(local, ["commit", "--allow-empty", "-m", "divergent checkpoint"])?
  let _ = command(root, ["publish", "--path", lane], code: 1, stderr: "push failed")?
  let _ = command(root, ["allow", "--path", lane, "--reason", "review"], code: 1, stderr: "not published")?
  let _ = git(root, ["worktree", "remove", lane])?
  blocked(root, "branch changed after publication")
}

proc remote_verification() -> Result[Unit, Error] {
  let root = with_lanes("remote-verification", ["lane"])?
  let lane = lane_at(root, "lane")
  let origin = fp"{root}/.work/origin.git"
  let receive = fp"{origin}/hooks/post-receive"
  receive.write("#!/bin/sh\nexec git update-ref refs/heads/lane refs/heads/main\n", mode: 0o700)?
  let _ = git(Path(lane), ["commit", "--allow-empty", "-m", "different from origin main"])?
  let _ = command(root, ["begin", "--path", lane])?
  let _ = command(root, ["publish", "--path", lane], code: 1, stderr: "origin did not report the exact published commit")?
  let state = json.decode(marker(root).read_text()?)?
  expect(json.encode(json.get(state, ["published"])?)? == "{}", "unverified push produced a receipt")?
  let _ = command(root, ["allow", "--path", lane, "--reason", "review"], code: 1, stderr: "not published")?
  let _ = git(root, ["worktree", "remove", lane])?
  blocked(root, "retired without verified publication")
}

proc retirement() -> Result[Unit, Error] {
  let root = with_lanes("retirement", ["lane", "unrelated"])?
  let lane = lane_at(root, "lane")
  let _ = command(root, ["begin", "--path", lane])?
  let _ = git(root, ["worktree", "remove", lane])?
  blocked(root, "retired without verified publication")?
  expect(command(root, ["cancel"])? == "Campaign closeout is cancelled\n", "cancel stdout")?
  expect(command(root, ["cancel"])? == "Campaign closeout is not active\n", "repeat cancel stdout")?
  expect(command(root, ["begin"])? == f"Campaign closeout is active in {root} (no lanes tracked)\n", "unscoped begin")?
  expect(stop(root)? == "" and !marker(root).exists()?, "empty scope consumes marker")?
  expect(Path(lane_at(root, "unrelated")).is_dir()?, "unrelated checkout remains")?
  let _ = git(root, ["worktree", "add", lane, "lane"])?
  let _ = command(root, ["begin", "--path", lane])?
  let _ = git(root, ["worktree", "move", lane, lane_at(root, "moved")])?
  Path(lane).mkdir()?
  fp"{lane}/preserve".write("local")?
  blocked(root, "path still exists without a Git registration")?
  expect(fp"{lane}/preserve".read_text()? == "local", "unregistered data changed")
}

proc bad_markers_and_events() -> Result[Unit, Error] {
  let root = with_lanes("bad-marker", ["unrelated"])?
  let state = marker(root)
  for sample in [
    {value: "{", issue: "cannot read"},
    {value: "[]", issue: "unsupported format"},
    {value: "{\"schema\":1}", issue: "predates explicit lane ownership"},
    {value: "{\"schema\":2,\"integration_root\":null}", issue: "invalid integration root"},
    {value: "{\"schema\":2,\"integration_root\":\"/\"}", issue: "different integration worktree"}
  ] {
    state.write(sample.value)?
    blocked(root, sample.issue)?
    let _ = command(root, ["check", "--json"], code: 2, stderr: sample.issue)?
    let _ = command(root, ["begin"], code: 1, stderr: sample.issue)?
    expect(state.read_text()? == sample.value, "bad marker altered")?
  }
  let _ = command(root, ["cancel"])?
  let _ = command(root, ["begin"])?
  for event in [{body: "?", issue: "cannot read the Stop hook event"},
                {body: "[]", issue: "Stop hook event is not an object"},
                {body: "{\"stop_hook_active\":true}", issue: "Stop hook event has no working directory"}] {
    let got = capture(root, [executable.display(), "hook"], event.body)?
    expect(got.code == 0 and got.err == "" and event.issue in got.out and state.exists()?, f"bad event: {got.code} stdout={got.out} stderr={got.err}")?
  }
  let missing = json.decode(stop(root, working: f"{root}/missing")?)?.require(Block)?
  expect(missing.decision == "block" and "cannot resolve the repository root" in missing.reason, "failed git root must block")?
  state.remove()?
  state.mkdir()?
  blocked(root, "must be a regular file")?
  state.remove()?
  let directory = fp"{root}/.work"
  let linked = fp"{root}/external"
  directory.rename(to: linked)?
  directory.symlink(to: linked)?
  expect(stop(root)? == "", "symlinked .work without marker should be silent")?
  fp"{linked}/codex-campaign-closeout.json".write("{}")?
  blocked(root, "marker is under a symlinked .work directory")?
  let _ = command(root, ["cancel"], code: 1, stderr: "must not be a symlink")?
  Ok()
}

proc lock_and_concurrent_allow() -> Result[Unit, Error] {
  let root = with_lanes("concurrent", ["first", "second"])?
  let first = lane_at(root, "first")
  let second = lane_at(root, "second")
  let _ = command(root, ["begin", "--path", first, "--path", second])?
  let head = published(root, "first")?
  let _ = published(root, "second")?
  let lock = fs.lock(fp"{root}/.work/.codex-campaign-closeout.lock")?
  let one = spawn process.command_argv(executable.display(), [executable.display(), "allow", "--path", first, "--reason", "first"],
                                       cwd: root, stdin: p"/dev/null", stdout: output, stderr: errors, timeout: 10s)?
  let two = spawn process.command_argv(executable.display(), [executable.display(), "allow", "--path", second, "--reason", "second"],
                                       cwd: root, stdin: p"/dev/null", stdout: fp"{temp}/second-out",
                                       stderr: fp"{temp}/second-err", timeout: 10s)?
  time.sleep(300ms)?
  expect(output.read_text()? == "" and fp"{temp}/second-out".read_text()? == "", "a writer bypassed the existing flock")?
  fs.unlock(lock)?
  let first_status = wait one?
  let second_status = wait two?
  expect(first_status.exited_with(0) and second_status.exited_with(0), "concurrent allow failed")?
  let record = json.decode(marker(root).read_text()?)?.require(Allowed)?
  expect(record.allowed.get(first)?.head == head and record.allowed.get(first)?.reason == "first" and
         record.allowed.get(second)?.reason == "second", "an allowance was lost or did not pin branch and HEAD")?
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "help-and-usage" => help_and_usage()
    "local-exclude" => local_exclude()
    "scope-and-state" => scope_and_state()
    "retention-and-hook" => retention_and_hook()
    "publication" => publication()
    "remote-verification" => remote_verification()
    "retirement" => retirement()
    "bad-markers-and-events" => bad_markers_and_events()
    "lock-and-concurrent-allow" => lock_and_concurrent_allow()
    else => Err(ParityError.Mismatch(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 1 { args[1..] } else { [
  "help-and-usage", "local-exclude", "scope-and-state", "retention-and-hook",
  "publication", "remote-verification", "retirement", "bad-markers-and-events", "lock-and-concurrent-allow",
] }
for case_name in cases {
  match run_case(case_name) {
    Ok(_) => { print f"PASS {case_name}" }
    Err(failure) => {
      eprint f"FAIL {case_name}: {failure.message}"
      exit 1
    }
  }
}
print f"{cases.len()} closeout parity cases passed"
