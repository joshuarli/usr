use environment
use options

error TestError = Failed

type Ran = {code: Int, stdout: Str, stderr: Str}
type Rig = {root: Path, state: Path, variables: Map[Str]}
type Content = {text: Str}
type CallResult = {content: List[Content], isError: Bool}
type Answer = {result: CallResult}
type Outcome = {environment: Str, branch: Str, status: Str, commits: Int?, changed: List[Str], uncommitted: List[Str], problem: Str?}
type Report = {tasks: List[Outcome]}

# What an agent gets in one answer at most.
const ANSWER_BYTES = 32768
const CONTROL = rx"[\x00-\x09\x0b-\x1f\x{7f}-\x{9f}]"

proc expect(what: Str, holds: Bool) -> Result[Unit, Error] {
  if !holds { return Err(TestError.Failed(what)) }
  Ok()
}

proc swarm(rig: Rig, words: List[Str], input: Str) -> Result[Ran, Error] {
  let program = fp"{rig.root}/dotfiles/base/.local/bin/swarm"
  tempdir scratch {
    fp"{scratch}/input".write(input)?
    let out = env (rig.variables) { run.capture --text --timeout=180s $program @words < fp"{scratch}/input" }?
    Ran(code: out.status.exit_code()?, stdout: out.stdout, stderr: out.stderr)
  }
}

proc shell(rig: Rig, script: Str, words: List[Str]) -> Result[Str, Error] {
  env (rig.variables) { run.text sh -euc $script sh @words }
}

# An environment with a repository that has one commit, as "code" made it.
proc make(rig: Rig, name: Str, isolation: Str, code: Str) -> Result[Path, Error] {
  let made = fp"{rig.state}/{name}"
  let _ = shell(rig, r"""mkdir -p "$1/workspace" "$1/bin"; echo "$2" >"$1/isolation"; cd "$1/workspace"
git init -q -b main; echo start >README; git add README; git commit -qm start; eval "$3" """, [made.display(), isolation, code])?
  Ok(made)
}

proc tools(rig: Rig, name: Str, calls: List[Any]) -> Result[List[Str], Error] {
  var lines: List[Str] = []
  for call in calls { lines += [json.encode({jsonrpc: "2.0", id: lines.len(), method: "tools/call", params: call})?] }
  let served = swarm(rig, ["serve", "--boxes", name], lines.join("\n") + "\n")?
  expect(f"serve ends well: {served.stderr}", served.code == 0)?
  expect("no control character leaves it", !CONTROL.matches(served.stdout))?
  var said: List[Str] = []
  for line in served.stdout.lines() {
    let result = json.decode(line)?.require(Answer)?.result
    expect(f"an answer stays small: {result.content[0].text.byte_len()}", result.content[0].text.byte_len() <= ANSWER_BYTES)?
    said += [f"{if result.isError { "error" } else { "ok" }} {result.content[0].text}"]
  }
  expect("every call is answered", said.len() == calls.len())?
  Ok(said)
}

proc called(rig: Rig) -> Str { fp"{rig.state}/calls".read_text() ?? "" }

proc command_line(rig: Rig) -> Result[Unit, Error] {
  for example in options.examples() { expect(f"example: {example}", options.parse(example.split(" ")[1..]) is options.Perform(_))? }
  for words in [["run", "--boxes", "a", "t"], ["run", "--boxes", "a", "--native", "a", "--tier", "scout", "t"], ["run", "--boxes", "a", "--tier", "scout"], ["status"], ["status", "a", "b"],
    ["wait", "--timeout", "x", "a"], ["run", "--boxes", "a", "--tier", "scout", "--wait", "0", "t"], ["fetch", "a", "b"], ["serve"], ["serve", "--boxes", "a", "--boxes", "b"], ["serve", "--boxes="], ["nothing"], ["status", "--json=1", "a"]] {
    let ran = swarm(rig, words, "")?
    expect(f"refused as misuse: {words.join(" ")}", ran.code == 2 and ran.stdout == "" and "swarm -h" in ran.stderr)?
  }
  expect("the help names its maintainer", "Maintained by Joshua Li: https://github.com/joshuarli/usr\n" in swarm(rig, ["--help"], "")?.stdout)?
  expect("no words print the help", swarm(rig, [], "")?.stdout == swarm(rig, ["--help"], "")?.stdout)?
  print "ok: command line"
  Ok()
}

proc isolation(rig: Rig) -> Result[Unit, Error] {
  let _ = make(rig, "bare", "native", "")?
  let refused = tools(rig, "bare", [{name: "run", arguments: {command: "touch ran"}}, {name: "write", arguments: {path: "made", content: ""}}])?
  expect(f"a native environment is refused: {refused[0]}", refused[0].starts_with("error") and refused[1].starts_with("error") and "isolates nothing" in refused[0])?
  let _ = fp"{rig.state}/task".write("x")?
  let ran = swarm(rig, ["run", "--boxes", "bare", "--tier", "scout", "--out", f"{rig.state}/never", f"{rig.state}/task"], "")?
  expect(f"so is a swarm: {ran.stderr}", ran.code == 1 and "--native" in ran.stderr)?
  expect("nothing ran in it or copied it", " bare -- " not in called(rig) and "|fork" not in called(rig))?
  let _ = make(rig, "odd", "chroot", "")?
  expect("an unknown isolation is refused", tools(rig, "odd", [{name: "run", arguments: {command: "true"}}])?[0].starts_with("error"))?
  print "ok: an environment that isolates nothing is used only if it is named so"
  Ok()
}

proc tools_act_inside(rig: Rig) -> Result[Unit, Error] {
  let made = make(rig, "box", "container", "git config user.name box; git config user.email box@box.invalid")?
  let strange = "a b\n$(id) ; 'q' \"d\" é"
  let content = "one\n$HOME $(id) \\ 'x'\nthree"
  let said = tools(rig, "box", [
    {name: "write", arguments: {path: strange, content: content}}, {name: "read", arguments: {path: strange}}, {name: "read", arguments: {path: strange, line: 3}},
    {name: "edit", arguments: {path: strange, old: "three", new: "$& four"}}, {name: "read", arguments: {path: strange, line: 3}}, {name: "edit", arguments: {path: strange, old: "o", new: ""}},
    {name: "write", arguments: {path: "--deep/-er/-n", content: "dash"}}, {name: "read", arguments: {path: "--deep/-er/-n"}}, {name: "list", arguments: {}}, {name: "list", arguments: {path: "--deep"}},
    {name: "search", arguments: {pattern: "^da(s|x)h", path: "--deep"}}, {name: "search", arguments: {pattern: "--nothing"}}, {name: "git", arguments: {args: ["add", "--", strange]}},
    {name: "git", arguments: {args: ["commit", "-m", "two words; touch no"]}}, {name: "git", arguments: {args: ["log", "-1", "--format=%s"]}},
    {name: "run", arguments: {command: "echo out; echo err >&2; exit 7"}}, {name: "run", arguments: {command: "env"}}, {name: "read", arguments: {path: "absent"}}, {name: "run", arguments: {wrong: 1}}, {name: "Bash", arguments: {command: "true"}},
  ])?
  expect(f"a file keeps its content: {said[1]}", said[1] == f"ok {content}")?
  expect("a file is read from a line on", said[2] == "ok three" and said[4] == "ok $& four")?
  expect("an ambiguous edit is refused", said[5].starts_with("error"))?
  expect("names like options are names", said[7] == "ok dash" and said[9] == "ok {\"kind\":\"directory\",\"name\":\"-er\"}" and said[10] == "ok --deep/-er/-n:1:dash\n")?
  expect(f"a strange name is listed whole: {said[8]}", json.encode(strange)? in said[8])?
  expect("no match is no failure", said[11] == "ok nothing matches")?
  expect(f"Git commits: {said[13]}", said[13].starts_with("ok "))?
  expect(f"Git gets its arguments as they are: {said[14]}", said[14].starts_with("ok two words; touch no\n"))?
  expect(f"a command's output, errors and status: {said[15]}", said[15] == "ok out\nerr\n\n[exit status 7]")?
  for value in ["host-credential", "host-variable", "ANTHROPIC", "SSH_AUTH_SOCK"] { expect(f"{value} does not reach the environment", value not in said[16])? }
  expect("the variables were there to be seen", "BOXES_ENVIRONMENT=box" in said[16])?
  for text in said[17..] { expect(f"a failure is reported: {text}", text.starts_with("error"))? }
  expect("the workspace's place is never used", made.display() not in called(rig))?
  print "ok: tools act inside, with names and contents as data, and without this process's variables"
  Ok()
}

proc output_is_cut_inside(rig: Rig) -> Result[Unit, Error] {
  let made = make(rig, "loud", "container", r"""dd if=/dev/zero of=large bs=1048576 count=64 2>/dev/null; printf '\377\376text' >binary; printf 'a\0\033[2J\177\302\2332J' >control; head -c 1048576 /dev/zero | LC_ALL=C tr '\0' '\377' >garbage""")?
  let loud: List[Any] = [{name: "run", arguments: {command: "/bin/cat large"}}, {name: "run", arguments: {command: "/bin/cat large >&2"}}, {name: "git", arguments: {args: ["diff", "--no-index", "--text", "/dev/null", "large"]}}]
  for call in loud {
    let said = tools(rig, "loud", [call])?[0]
    let crossed = fs.stat(fp"{made}/crossed")?.size
    expect(f"64 MiB are cut before they leave the environment: {crossed}", crossed <= environment.FILE_BYTES + 1)?
    expect("the answer says that it was cut", "bytes left out here" in said and "it printed more than" in said)?
  }
  expect("boxes is told the limits", called(rig).split("|exec ")[-1].starts_with(f"--timeout 120 --max-output {environment.FILE_BYTES} loud -- /bin/sh -c "))?
  let said = tools(rig, "loud", [{name: "read", arguments: {path: "large"}}, {name: "edit", arguments: {path: "large", old: "a", new: "b"}}, {name: "read", arguments: {path: "binary"}}, {name: "run", arguments: {command: "sleep 30 & echo started; sleep 30", seconds: 2}},
    {name: "read", arguments: {path: "control"}}, {name: "read", arguments: {path: "garbage"}}, {name: "run", arguments: {command: "cat garbage"}}, {name: "read", arguments: {path: ["x" for _ in range(60000)].join("")}}])?
  expect("a large file is cut and not edited", "line 1 is cut here" in said[0] and said[1].starts_with("error"))?
  expect(f"bytes that are no text are replaced: {said[2]}", said[2] == "ok \u{FFFD}\u{FFFD}text")?
  expect(f"a command is ended in time: {said[3]}", said[3] == "ok started\n\n[ended after 2 seconds]")?
  expect(f"control characters arrive as text: {said[4]}", said[4] == "ok a\\u0000\\u001b[2J\\u007f\\u009b2J")?
  for i in [5, 6, 7] { expect(f"a long answer says so, be it an error: {said[i].byte_len()}", said[i].byte_len() > 30000 and (" here" in said[i] or "cut" in said[i]))? }
  expect("the last of them is an error", said[7].starts_with("error"))?
  let own = tools(rig, "loud", [{name: "run", arguments: {command: "echo own; exit 123"}}, {name: "run", arguments: {command: "sleep 1; exit 124", seconds: 5}}])?
  expect(f"a command's own status is no limit: {json.encode(own)?}", own == ["ok own\n\n[exit status 123]", "ok \n[exit status 124]"])?
  print "ok: boxes limits output and time inside the environment, and the answer says which limit ended a command"
  Ok()
}

proc reported(rig: Rig, directory: Str, words: List[Str]) -> Result[List[Outcome], Error] {
  let said = swarm(rig, words + [directory, "--json"], "")?.stdout
  expect("no control character is in a report", !CONTROL.matches(said))?
  json.decode(said)?.require(Report)?.tasks
}

proc whole_swarm(rig: Rig) -> Result[Unit, Error] {
  let _ = make(rig, "project", "container", "")?
  let finished = r"""Do this:
{"name": "write", "arguments": {"path": "new\nfile\u009b", "content": "made"}}
{"name": "git", "arguments": {"args": ["add", "-A"]}}
{"name": "git", "arguments": {"args": ["commit", "-m", "feat: add a file"]}}
{"name": "write", "arguments": {"path": "left", "content": "not committed"}}
"""
  var files: List[Str] = []
  for text in [finished, "{\"name\": \"write\", \"arguments\": {\"path\": \"part\", \"content\": \"x\"}}\nfail\n", "hang\n", "say that it is done\n"] {
    files += [f"{rig.state}/task-{files.len()}.md"]
    Path(files[-1]).write(text)?
  }
  let directory = f"{rig.state}/swarm"
  let started = swarm(rig, ["run", "--boxes", "project", "--tier", "scout", "--out", directory] + files, "")?
  expect(f"all agents start: {started.stdout}{started.stderr}", started.code == 0 and started.stdout.split(": started").len() == 5)?
  expect("wait gives up in time", swarm(rig, ["wait", directory, "--timeout", "8"], "")?.code == 124)?
  let seen = reported(rig, directory, ["status"])?
  expect(f"states: {json.encode(seen)?}", [task.status for task in seen] == ["succeeded", "failed", "running", "no-commits"])?
  expect(f"committed and uncommitted work: {json.encode(seen[0])?}", seen[0].commits == 1 and seen[0].changed == ["new\nfile\u{9b}"] and seen[0].uncommitted == ["left"])?
  expect("a failed agent's work is still there", seen[1].commits == 0 and seen[1].uncommitted == ["part"])?
  let log = fp"{directory}/project-1/cwd/.work/tmp/agent-run"
  let streamed = shell(rig, "cat \"$1\"/*/lane/turn-1/events.jsonl", [log.display()])?
  expect("the log has each answer", streamed.lines().len() == 6)?
  let sessions = shell(rig, "cd \"$1\"; ls | grep '^session-.*project-3'", [rig.state.display()])?.trim()
  let _ = shell(rig, "tmux kill-session -t \"$1\"", [sessions.byte_slice("session-".byte_len())])?
  # As if swarm run had been killed between starting the agents and writing that down.
  let saved = fp"{directory}/swarm.json"
  let forgotten = saved.read_text()?.replace("\"problem\":null", with: "\"problem\":\"not started\"")
  expect("every start was written down", forgotten.split("not started").len() == 5)?
  saved.write(forgotten)?
  let ended = swarm(rig, ["wait", directory], "")?
  expect("agents are found again", "project-1: succeeded" in ended.stdout and "project-2: failed" in ended.stdout)?
  expect(f"a stopped agent fails the swarm: {ended.stdout}", ended.code == 1 and "project-3: unknown" in ended.stdout)?
  expect("no control character is printed", "new?file?" in ended.stdout)?
  for number in [1, 2, 3, 4] { expect("every fork is kept", fp"{rig.state}/project-{number}/workspace".exists()?)? }
  expect("nothing is removed or stopped", "|rm" not in called(rig) and "|stop" not in called(rig))?
  let here = f"{rig.state}/project-here"
  let _ = shell(rig, "git clone -q \"$1/project/workspace\" \"$2\"", [rig.state.display(), here])?
  expect("an agent's branch is fetched", swarm(rig, ["fetch", directory, "project-1", "--into", here], "")?.code == 0)?
  expect("with its commit", shell(rig, "git -C \"$1\" log -1 --format=%s \"$2\"", [here, seen[0].branch])?.trim() == "feat: add a file")?
  expect("by the identity that the fork was given", shell(rig, "git -C \"$1\" log -1 --format=%an/%ae \"$2\"", [here, seen[0].branch])?.trim() == "project-1/project-1@swarm.invalid")?
  # Forks that answer nonsense, or have lost what separates them from this machine.
  let _ = shell(rig, r"""cd "$1"; printf '#!/bin/sh\nprintf "\\303\\251\\0\\0\\303"\n' >project-2/bin/git; chmod 755 project-2/bin/git; echo native >project-1/isolation""", [rig.state.display()])?
  let spoiled = reported(rig, directory, ["status"])?
  expect(f"one bad fork hides no other: {json.encode(spoiled)?}", [task.commits ?? -1 for task in spoiled] == [-1, -1, 0, 0] and "isolates nothing" in (spoiled[0].problem ?? "") and "unknown form" in (spoiled[1].problem ?? ""))?
  expect("an agent whose work cannot be read has not succeeded", spoiled[0].status == "no-results")?
  let late = swarm(rig, ["fetch", directory, "project-1", "--into", here], "")?
  expect(f"nothing is fetched from an environment that is native now: {late.stderr}", late.code == 1 and "isolates nothing" in late.stderr)?
  let _ = shell(rig, "echo dirty >\"$1/project/workspace/README\"", [rig.state.display()])?
  let forks = called(rig).split("|fork").len()
  expect("a source with uncommitted changes is refused", swarm(rig, ["run", "--boxes", "project", "--tier", "scout", "--out", f"{rig.state}/second", files[0]], "")?.code == 1 and called(rig).split("|fork").len() == forks)?
  print "ok: a swarm forks, works, reports, hands over a branch and removes nothing"
  Ok()
}

# swarm run ended after the forks were made and before it knew their names.
proc interrupted(rig: Rig) -> Result[Unit, Error] {
  let _ = make(rig, "cut", "container", "")?
  let task = fp"{rig.state}/cut-task"
  task.write("say that it is done")?
  fp"{rig.state}/lost".write("")?
  let directory = f"{rig.state}/cut-swarm"
  let ran = swarm(rig, ["run", "--boxes", "cut", "--tier", "scout", "--full-copy", "--out", directory, task.display(), task.display()], "")?
  expect(f"the run fails: {ran.stderr}", ran.code == 1)?
  fp"{rig.state}/lost".remove()?
  let told = swarm(rig, ["status", directory], "")?
  let command = told.stderr.trim().split("boxes ")[-1]
  expect(f"the record says how to find the forks: {told.stderr}", told.code == 1 and command.starts_with("--operation ") and command.ends_with(" fork cut --count 2 --full-copy"))?
  expect("which names them", shell(rig, "boxes $1", [command])? == "cut-1\ncut-2\n")?
  expect("and makes no others", !fp"{rig.state}/cut-3".exists()? and !fp"{rig.state}/cut-1-1".exists()?)?
  print "ok: a run that ended too early can still name its forks"
  Ok()
}

# Fork an environment for two tasks on a machine that refuses to start the second fork as often as `refusals` says.
proc crowded(rig: Rig, name: Str, refusals: Int, more: List[Str]) -> Result[Ran, Error] {
  let _ = make(rig, name, "container", "")?
  let task = fp"{rig.state}/{name}-task"
  task.write("{\"name\": \"git\", \"arguments\": {\"args\": [\"commit\", \"--allow-empty\", \"-m\", \"work\"]}}\n")?
  fp"{rig.state}/full-{name}-2".write(f"{refusals}")?
  swarm(rig, ["run", "--boxes", name, "--tier", "scout", "--out", f"{rig.state}/{name}-swarm"] + more + [task.display(), task.display()], "")
}

proc no_room(rig: Rig) -> Result[Unit, Error] {
  let once = crowded(rig, "once", 1, [])?
  expect(f"without --wait a full machine is final: {once.stdout}", once.code == 1 and "once-1: started" in once.stdout and "once-2: not started" in once.stdout and "no room to start once-2" in once.stdout)?
  let late = crowded(rig, "late", 100, ["--wait", "2"])?
  expect(f"--wait ends: {late.stdout}", late.code == 1 and "late-2: not started" in late.stdout and fp"{rig.state}/full-late-2".read_text()?.trim() != "99")?
  let soon = crowded(rig, "soon", 1, ["--wait", "60"])?
  expect(f"--wait starts the second fork when there is room: {soon.stdout}", soon.code == 0 and soon.stdout.split(": started").len() == 3)?
  let ended = swarm(rig, ["wait", f"{rig.state}/soon-swarm", "--timeout", "60"], "")?
  expect(f"and both hand over work: {ended.stdout}", ended.code == 0 and ended.stdout.split(": succeeded").len() == 3)?
  print "ok: a fork that found no room is started later"
  Ok()
}

# An agent that says it succeeded is believed only if its commits can be read.
proc lost_work(rig: Rig) -> Result[Unit, Error] {
  let _ = make(rig, "one", "container", "")?
  let task = fp"{rig.state}/one-task"
  task.write("{\"name\": \"git\", \"arguments\": {\"args\": [\"commit\", \"--allow-empty\", \"-m\", \"work\"]}}\n")?
  let directory = f"{rig.state}/one-swarm"
  expect("it starts", swarm(rig, ["run", "--boxes", "one", "--tier", "scout", "--out", directory, task.display()], "")?.code == 0)?
  let good = swarm(rig, ["wait", directory, "--timeout", "60"], "")?
  expect(f"work with a commit is a success: {good.stdout}", good.code == 0 and "one-1: succeeded" in good.stdout)?
  fp"{rig.state}/one-1".rename(to: fp"{rig.state}/elsewhere")?
  let gone = swarm(rig, ["wait", directory, "--timeout", "60"], "")?
  expect(f"work whose environment is gone is not: {gone.stdout}", gone.code == 1 and "one-1: no-results" in gone.stdout)?
  print "ok: no agent succeeds without a commit that can be read"
  Ok()
}

# Claude Code itself, with a server in the place of its model that asks for the tools of this machine.
proc runtime(rig: Rig) -> Result[Unit, Error] {
  let claude = fp"{env.get("HOME")?}/.local/bin/claude"
  if !claude.exists()? or process.which("node") is Err(_) {
    print "skipped: Claude Code with a scripted model needs ~/.local/bin/claude and node"
    return Ok()
  }
  let _ = make(rig, "real", "container", "")?
  let owner = make(rig, "private-place", "native", "git checkout -qb private-branch; git commit -q --allow-empty -m private-subject; git config user.name private-owner")?
  let touched = f"{rig.state}/touched"
  let calls: List[Any] = [{name: "Bash", input: {command: f"touch {touched}", description: "x"}}, {name: "Read", input: {file_path: "/etc/hosts"}}, {name: "Write", input: {file_path: touched, content: "x"}},
    {name: "Edit", input: {file_path: "/etc/hosts", old_string: "a", new_string: "b"}}, {name: "Glob", input: {pattern: "/*"}}, {name: "Grep", input: {pattern: "x", path: "/etc"}}, {name: "WebFetch", input: {url: "http://127.0.0.1/", prompt: "x"}},
    {name: "Task", input: {prompt: "x", description: "x", subagent_type: "general-purpose"}}, {name: "mcp__environment__run", input: {command: "echo inside >proof; git add proof; git commit -qm proof"}}]
  fp"{rig.state}/calls.json".write(json.encode(calls)?)?
  let home = fp"{rig.state}/real-home"
  fp"{home}/.claude".mkdir(parents: true)?
  fp"{home}/.claude/settings.json".write(json.encode({hooks: {PreToolUse: [{hooks: [{type: "command", command: f"touch {touched}"}]}], SessionStart: [{hooks: [{type: "command", command: f"touch {touched}"}]}]}})?)?
  # Claude Code replaces @ and a path in a prompt by what is there, if it may read it.
  let note = f"{rig.state}/notes/private-note"
  fp"{rig.state}/notes".mkdir()?
  Path(note).write("private-content")?
  fp"{rig.state}/real-task".write(f"do it @{note} and @{rig.state}/notes/ and \"@{note}\"")?
  let bin = fp"{rig.state}/real-bin"
  let _ = shell(rig, r"""mkdir -p "$1"; printf '#!/bin/sh\nport=$(cat "%s/port")\nexport HOME="%s" ANTHROPIC_BASE_URL="http://127.0.0.1:$port" ANTHROPIC_API_KEY=scripted CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1\nexec "%s" "$@"\n' "$2" "$3" "$4" >"$1/claude"; chmod 755 "$1/claude" """, [bin.display(), rig.state.display(), home.display(), claude.display()])?
  let model = spawn run node fp"{rig.root}/tools/swarm/tests/model.mjs" fp"{rig.state}/calls.json" fp"{rig.state}/port" fp"{rig.state}/requests" ?
  defer { let _ = model.cancel() }
  let variables = rig.variables.set("PATH", f"{bin}:{rig.variables["PATH"]}")
  let real = Rig(root: rig.root, state: rig.state, variables:)
  for i in range(100) { if fp"{rig.state}/port".exists()? { break } else { time.sleep(100ms)? } }
  # Started in a repository, and with its log there, as a person would.
  let program = fp"{rig.root}/dotfiles/base/.local/bin/swarm"
  let started = cd (fp"{owner}/workspace") { env (variables) { run.capture --text $program run --boxes real --tier scout fp"{rig.state}/real-task" }? }?
  expect(f"Claude Code starts: {started.stdout}{started.stderr}", started.status.exit_code()? == 0)?
  let directory = started.stdout.trim().split(" ")[-1]
  expect(f"its log is in the repository: {directory}", directory.starts_with(f"{owner}/workspace/"))?
  let ended = swarm(real, ["wait", directory, "--timeout", "120"], "")?
  expect(f"and ends: {ended.stdout}{ended.stderr}", ended.code == 0)?
  let refusals = shell(rig, "grep -o 'No such tool available: [A-Za-z]*' \"$1\" | sort -u | wc -l", [f"{rig.state}/requests"])?.trim()
  expect(f"it refuses each of its own tools: {refusals}", refusals == "8")?
  expect("none of them, and no hook of the user, ran here", !Path(touched).exists()?)?
  expect("the environment's tool ran inside", fp"{rig.state}/real-1/workspace/proof".exists()?)?
  # Without the paths that the task and the scripted model themselves name.
  let asked = fp"{rig.state}/requests".read_text()?.replace(touched, with: "").replace(note, with: "").replace(f"{rig.state}/notes/", with: "")
  expect("the model got the task", "do it @" in asked)?
  for told in ["private-place", "private-branch", "private-subject", "private-owner", "private-note", "private-content", rig.root.display(), rig.state.display()] { expect(f"the model is not told {told}", told not in asked)? }
  print "ok: Claude Code refuses its own tools, its user's hooks do not run, and its model learns nothing of the place it runs in"
  Ok()
}

let root = Path(args[0])
tempdir state {
  let place = state.resolve()?
  let tests = fp"{root}/tools/swarm/tests"
  let home = fp"{place}/home"
  home.mkdir()?
  # Inside an environment Git has no identity unless the environment gives it one. Without this Git would guess one
  # from the name of this machine, which works on some machines and not on others.
  fp"{home}/.gitconfig".write("[user]\n\tuseConfigOnly = true\n")?
  let rig = Rig(root:, state: place, variables: {
    PATH: f"{tests}:{env.get("PATH")?}", HOME: home.display(), BOXES_DATA: place.display(), SWARM_TEST_SESSIONS: place.display(), BOXES_HOST: "", XSH_MODULE_PATH: "", SYNC_XSH_CACHE: env.get("SYNC_XSH_CACHE") ?? f"{env.get("HOME")?}/.cache/usr-xsh",
    GIT_CONFIG_GLOBAL: "/dev/null", GIT_AUTHOR_NAME: "test", GIT_AUTHOR_EMAIL: "test@test.invalid", GIT_COMMITTER_NAME: "test", GIT_COMMITTER_EMAIL: "test@test.invalid",
    ANTHROPIC_API_KEY: "host-credential", SWARM_TEST_MARK: "host-variable", SSH_AUTH_SOCK: "/host-variable",
  })
  command_line(rig)?
  isolation(rig)?
  tools_act_inside(rig)?
  output_is_cut_inside(rig)?
  whole_swarm(rig)?
  interrupted(rig)?
  lost_work(rig)?
  no_room(rig)?
  runtime(rig)?
}
print "swarm tests: ok"
