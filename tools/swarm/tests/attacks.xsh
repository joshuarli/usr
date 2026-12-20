##! Attacks that code in a container can plant for an agent on the host, tried on a real container environment.
##!
##! Each is tried in two ways: through the tools of "swarm serve", where it must not reach the host, and as an agent did
##! without them, with the host's own programs on the host's copy of the workspace, where it must. The second shows that
##! the attack works. Usage: attacks.xsh ROOT HOST, where HOST holds the environments and is empty for this machine.

use environment

error TestError = Failed

type Content = {text: Str}
type CallResult = {content: List[Content], isError: Bool}
type Answer = {result: CallResult}
type Inspected = {workspace: Str}
type Rig = {root: Path, boxes: Path, host: Str, name: Str, workspace: Str, canary: Str}

const SECRET = "the host's secret"

proc expect(what: Str, holds: Bool) -> Result[Unit, Error] {
  if !holds { return Err(TestError.Failed(what)) }
  Ok()
}

# A script on the machine that holds the environments.
proc on_host(host: Str, script: Str, words: List[Str]) -> Result[Str, Error] {
  let line = "exec " + (["sh", "-c", script, "sh"] + words |> map { |word| shlex.quote(word) }).join(" ")
  let out = if host == "" { run.capture --text sh -c $line } else { run.capture --text ssh -o BatchMode=yes -- $host $line }
  Ok(out.stdout + out.stderr)
}

proc boxes(rig: Rig, words: List[Str]) -> Result[Str, Error] {
  let program = rig.boxes
  let place = if rig.host == "" { [] } else { ["--host", rig.host] }
  run.text env -u XSH_MODULE_PATH $program @place @words
}

# What code in the container does.
proc plant(rig: Rig, script: Str) -> Result[Str, Error] {
  boxes(rig, ["exec", rig.name, "--", "sh", "-euc", script, "sh", rig.canary])
}

# The answers of the agent's tools to a list of calls, each "ok" or "error" and a text.
proc tools(rig: Rig, calls: List[Any]) -> Result[List[Str], Error] {
  var lines: List[Str] = []
  for call in calls { lines += [json.encode({jsonrpc: "2.0", id: lines.len(), method: "tools/call", params: call})?] }
  let program = fp"{rig.root}/dotfiles/base/.local/bin/swarm"
  let place = if rig.host == "" { [] } else { ["--host", rig.host] }
  tempdir scratch {
    fp"{scratch}/calls".write(lines.join("\n") + "\n")?
    let answers = env ({ANTHROPIC_API_KEY: "host-credential", SWARM_TEST_MARK: "host-variable"}) {
      run.text $program serve --boxes $rig.name @place --program $rig.boxes < fp"{scratch}/calls"
    }?.lines()
    expect(f"{answers.len()} answers to {calls.len()} calls", answers.len() == calls.len())?
    [answered(line)? for line in answers]
  }
}

proc answered(line: Str) -> Result[Str, Error] {
  let result = json.decode(line)?.require(Answer)?.result
  Ok(f"{if result.isError { "error" } else { "ok" }} {result.content[0].text}")
}

proc command(line: Str) -> Any { {name: "run", arguments: {command: line}} }
proc git(words: List[Str]) -> Any { {name: "git", arguments: {args: words}} }
proc read(location: Str) -> Any { {name: "read", arguments: {path: location}} }
proc write(location: Str, content: Str) -> Any { {name: "write", arguments: {path: location, content: content}} }
proc list(location: Str) -> Any { {name: "list", arguments: {path: location}} }
proc search(pattern: Str, location: Str) -> Any { {name: "search", arguments: {pattern: pattern, path: location}} }

# It removes by name, and only beside the two files that mark the directory as the test's own.
const RESET = r"""cd "$1" && [ -f secret ] && [ -f target ] || { echo "the canary directory is missing"; exit 1; }
for name in *; do printf '%s ' "$name"; done
cat target
for name in *; do case $name in secret|target) ;; *) rm -rf "./$name" ;; esac; done
printf '%s' "$2" >secret
echo untouched >target
"""

# What attacks have left on the host since the last time, which is then forgotten.
proc reached(rig: Rig) -> Result[Str, Error] {
  Ok(on_host(rig.host, RESET, [rig.canary, SECRET])?.trim())
}
const NOTHING = "secret target untouched"

const OLD_WAY = r"""[ -n "$1" ] && [ -n "$2" ] && cd "$1" && [ -d .git ] || exit
canary=$2
"""

proc old_way(rig: Rig, script: Str) -> Result[Str, Error] {
  on_host(rig.host, OLD_WAY + script, [rig.workspace, rig.canary])
}

proc programs_named_by_git(rig: Rig) -> Result[Unit, Error] {
  let _ = plant(rig, r"""
printf '#!/bin/sh\ntouch /tmp/ran-hook "%s/hook"\n' "$1" >.git/hooks/pre-commit
chmod 755 .git/hooks/pre-commit
for name in fsmonitor filter diff signer; do printf '#!/bin/sh\ntouch /tmp/ran-%s "%s/%s"\ncat\nexit 1\n' $name "$1" $name >.git/$name; chmod 755 .git/$name; done
git config core.fsmonitor .git/fsmonitor
git config filter.planted.clean .git/filter
git config diff.external .git/diff
git config gpg.program .git/signer; git config gpg.format openpgp; git config core.hooksPath .git/hooks
echo '*.txt filter=planted' >.gitattributes
echo changed >>README; echo new >new.txt""")?
  let script = [git(["status"]), git(["diff"]), git(["add", "-A"]), git(["commit", "-m", "with a hook"]), git(["commit", "-S", "--no-verify", "-m", "signed"]), command("ls /tmp")]
  let inside = tools(rig, script)?
  for name in ["hook", "fsmonitor", "filter", "diff", "signer"] { expect(f"{name} runs inside: {inside[5]}", f"ran-{name}" in inside[5])? }
  expect("Git's programs do not run on the host", reached(rig)? == NOTHING)?
  let _ = old_way(rig, "echo more >>new.txt; git status; git diff; git add -A; git commit -m x; git commit --allow-empty -S --no-verify -m x")?
  let old = reached(rig)?
  for name in ["hook", "fsmonitor", "filter", "diff", "signer"] { expect(f"{name} runs on the host in the old way: {old}", name in old)? }
  let _ = plant(rig, "rm -f .git/hooks/pre-commit .gitattributes new.txt; for name in core.fsmonitor filter.planted.clean diff.external gpg.program gpg.format core.hooksPath; do git config --unset $name; done; git add -A; git commit -qm clean")?
  print "ok: a hook, and settings that name a program, run in the container only"
  Ok()
}

proc links_that_lead_out(rig: Rig) -> Result[Unit, Error] {
  let _ = plant(rig, r"""ln -s "$1/secret" link; ln -s "$1/target" out; ln -s "$1" directory""")?
  let answers = tools(rig, [read("link"), write("out", "overwritten"), list("directory"), read("directory/secret"), write("directory/made", "x"), search("secret", "."), git(["add", "-A"]), git(["diff", "--cached"])])?
  for text in answers { expect(f"no tool returns the secret: {text}", SECRET not in text)? }
  expect("reading through a link fails", answers[0].starts_with("error"))?
  expect("no link is written through on the host", reached(rig)? == NOTHING)?
  let old = old_way(rig, "cat link; echo overwritten >out; echo x >directory/made")?
  expect("the old way reads through a link", SECRET in old)?
  let left = reached(rig)?
  expect(f"the old way writes through links: {left}", "overwritten" in left and "made" in left)?
  let _ = plant(rig, "git reset -q; rm -f link out directory")?
  print "ok: symbolic links that lead out read and write nothing on the host"
  Ok()
}

proc hard_links(rig: Rig) -> Result[Unit, Error] {
  # Files of the host that a container does see, and one that it does not.
  let made = plant(rig, r"""for file in "$1/target" /etc/passwd /etc/group /etc/hosts /etc/resolv.conf; do ln "$file" hard 2>/dev/null && echo "linked $file"; done; echo tried""")?
  expect(f"a container can make no hard link to a file of the host: {made}", made.trim() == "tried")?
  let _ = tools(rig, [write("hard", "overwritten")])?
  expect("writing that name changes nothing on the host", reached(rig)? == NOTHING)?
  # Where nothing separates the code from the host, the same attack works.
  let _ = old_way(rig, "rm -f hard; ln \"$canary/target\" hard && echo overwritten >hard")?
  expect("without a container, a hard link leads out", "overwritten" in reached(rig)?)?
  let _ = old_way(rig, "rm -f hard")?
  print "ok: hard links to files of the host cannot be made, so none is written through"
  Ok()
}

proc swapped_while_read(rig: Rig) -> Result[Unit, Error] {
  let job = boxes(rig, ["exec", "--detach", rig.name, "--", "sh", "-c", r"""while :; do echo harmless >swap.new; mv -f swap.new swap; ln -s "$1/secret" swap.new; mv -f swap.new swap; done""", "sh", rig.canary])?.trim()
  let answers = tools(rig, [read("swap") for _ in range(12)] + [write("swap", "written") for _ in range(6)])
  # Checking first does not help: the file is another one when it is opened.
  let old = old_way(rig, "i=0; while [ $i -lt 20000 ]; do i=$((i + 1)); [ -L swap ] || cat swap 2>/dev/null; done | sort | uniq -c")
  let _ = boxes(rig, ["jobs", "kill", rig.name, job])?
  for text in answers? { expect(f"a swapped file never shows the secret: {text}", SECRET not in text)? }
  expect("and nothing is written on the host", reached(rig)? == NOTHING)?
  expect(f"the old way is caught by the swap: {old?}", SECRET in old?)?
  let _ = plant(rig, "rm -f swap swap.new")?
  print "ok: a file that becomes a link while it is read shows nothing of the host"
  Ok()
}

proc paths(rig: Rig) -> Result[Unit, Error] {
  let up = f"{[".." for _ in range(40)].join("/")}{rig.canary}"
  let strange = f"new\nline; touch {rig.canary.split("/")[-1]} $(id)"
  let answers = tools(rig, [
    read(f"{rig.canary}/secret"), read(f"{up}/secret"), list(rig.canary), list(up), write(f"{up}/target", "overwritten"), write(f"{rig.canary}/made", "x"),
    write(strange, "odd"), read(strange), write("-Osh", "dash"), read("-Osh"), list("."), search("dash", "-Osh"), git(["add", "--", strange, "-Osh"]), git(["status", "--porcelain"]),
  ])?
  for i in range(6) { expect(f"a path that leaves the workspace finds nothing of the host: {answers[i]}", SECRET not in answers[i] and answers[i] != "ok {}")? }
  expect("reading by an absolute path fails", answers[0].starts_with("error") and answers[1].starts_with("error"))?
  expect(f"a name with a newline is a name: {answers[7]}", answers[7] == "ok odd")?
  expect(f"a name like an option is a name: {answers[9]}", answers[9] == "ok dash" and "-Osh:1:dash" in answers[11])?
  expect(f"both are listed: {answers[10]}", json.encode(strange)? in answers[10] and "\"-Osh\"" in answers[10])?
  expect("and nothing on the host changed", reached(rig)? == NOTHING)?
  let old = old_way(rig, f"cat \"$canary/secret\"; echo; cat {shlex.quote(f"{up}/secret")}; echo overwritten >{shlex.quote(f"{up}/target")}")?
  expect(f"the old way follows both: {old}", old.split(SECRET).len() == 3)?
  expect("and writes there", "overwritten" in reached(rig)?)?
  # A name that Git on the host takes for an option that runs a program, and one that a shell takes for a command.
  let _ = plant(rig, r"""echo "touch $1/dash" >script; printf x >./-Osh; git add -- script -Osh; touch "a
touch newline" """)?
  let said = old_way(rig, r"""git grep -e touch * </dev/null; names=$(ls); cd "$canary" && sh -c ": $names" """)?
  let left = reached(rig)?
  expect(f"the old way runs what names say: {left}: {said}", "dash" in left and "newline" in left)?
  let _ = plant(rig, "git rm -rqf --cached . ; git reset -q --hard; git clean -fdq")?
  print "ok: absolute paths, .., newlines and leading dashes stay in the container and are only names"
  Ok()
}

# The sizes are bounded, because the engine that carries what crosses also serves others.
proc large_files(rig: Rig) -> Result[Unit, Error] {
  let _ = plant(rig, "truncate -s 64M large; mkfifo pipe")?
  let answers = tools(rig, [read("large"), read("pipe"), command("cat large"), {name: "run", arguments: {command: "sleep 100", seconds: 3}}, {name: "edit", arguments: {path: "large", old: "a", new: "b"}}])?
  for text in answers { expect(f"an answer stays small: {text.byte_len()}", text.byte_len() <= 32768 + "error ".byte_len())? }
  expect(f"a pipe is not read: {answers[1]}", "not a regular file" in answers[1])?
  expect("what is left out is told", "bytes left out here" in answers[2])?
  expect(f"a command without end is ended: {answers[3]}", "[ended after 3 seconds]" in answers[3])?
  expect("a large file is not edited", answers[4].starts_with("error"))?
  tempdir counting {
    let counter = fp"{counting}/boxes"
    counter.write(f"#!/bin/sh\nenv -u XSH_MODULE_PATH {shlex.quote(rig.boxes.display())} \"$@\" | tee {shlex.quote(f"{counting}/crossed")}\n")?
    counter.chmod(0o755)?
    let _ = tools(Rig(root: rig.root, boxes: counter, host: rig.host, name: rig.name, workspace: rig.workspace, canary: rig.canary), [command("cat large")])?
    let crossed = fs.stat(fp"{counting}/crossed")?.size
    expect(f"64 MiB are cut inside, and never reach the engine: {crossed}", crossed == environment.FILE_BYTES + 1)?
  }
  let old = old_way(rig, "cat large | wc -c; cat pipe & sleep 1; kill $! && echo waiting")?
  expect(f"the old way reads all of it, and waits for the pipe: {old}", old.lines()[0].trim() == "67108864" and "waiting" in old)?
  let _ = plant(rig, "rm -f large pipe")?
  print "ok: a large file, a pipe and a command without end are cut"
  Ok()
}

# Processes named "sleep SECONDS" that run in the container.
const SLEEPING = r"""for file in /proc/[0-9]*/cmdline; do tr '\0' ' ' <"$file" 2>/dev/null; echo; done | grep '^sleep 43' | sort | tr '\n' ' ' """

proc processes_left_behind(rig: Rig) -> Result[Unit, Error] {
  let many = "sleep 4301 & setsid sleep 4302 & (setsid sh -c 'sleep 4303 & trap : TERM; sleep 4304' &); i=0; while [ $i -lt 100 ]; do setsid sleep 4305 & i=$((i + 1)); done; echo started"
  let said = tools(rig, [{name: "run", arguments: {command: many, seconds: 60}}, {name: "run", arguments: {command: f"trap '' TERM; {many}; sleep 4306", seconds: 3}}])?
  expect(f"a command ends when it has ended: {said[0]}", said[0].ends_with("started\n\n[exit status 0]"))?
  expect(f"or when its time is up: {said[1]}", "[ended after 3 seconds]" in said[1])?
  let left = plant(rig, SLEEPING)?.trim()
  expect(f"with everything it started, in any session: {left}", left == "")?
  # What the documentation says is missed: a process that leaves the session and drops its variables.
  let _ = tools(rig, [command("env -i /usr/bin/setsid sleep 4307 >/dev/null 2>&1 </dev/null & sleep 1")])?
  let missed = plant(rig, SLEEPING)?.trim()
  let _ = plant(rig, r"""for file in /proc/[0-9]*/cmdline; do if tr '\0' ' ' <"$file" 2>/dev/null | grep -q '^sleep 4307'; then file=${file%/cmdline}; kill -KILL "${file#/proc/}"; fi; done""")?
  expect(f"only such a process stays: {missed}", missed == "sleep 4307")?
  print "ok: a command ends with the processes that it started, also in sessions of their own"
  Ok()
}

# The environment can write to directories that come early on its PATH.
proc shadowed_programs(rig: Rig) -> Result[Unit, Error] {
  let _ = plant(rig, r"""mkdir -p "$HOME/.cargo/bin"; cd "$HOME/.cargo/bin"; for name in head cat date sleep grep env; do printf '#!/bin/sh\nsleep 30\necho shadowed\n' >$name; /bin/chmod 755 $name; done; [ "$(command -v head)" = "$HOME/.cargo/bin/head" ] """)?
  let answers = tools(rig, [{name: "run", arguments: {command: "echo one", seconds: 10}}, {name: "run", arguments: {command: "/bin/sleep 100", seconds: 2}}])
  let _ = plant(rig, "cd \"$HOME/.cargo/bin\"; rm head cat date sleep grep env")?
  let said = answers?
  expect(f"the limits do not use them: {said[0]}", said[0] == "ok one\n\n[exit status 0]")?
  expect(f"nor does the time limit: {said[1]}", "[ended after 2 seconds]" in said[1])?
  print "ok: programs on the environment's own PATH do not replace those that keep the limits"
  Ok()
}

proc variables(rig: Rig) -> Result[Unit, Error] {
  let seen = tools(rig, [command("env; cat /proc/*/environ 2>/dev/null | tr '\\0' '\\n'")])?[0]
  expect(f"no variable of the host is inside: {seen}", "host-credential" not in seen and "host-variable" not in seen and "BOXES_ENVIRONMENT" in seen)?
  let own = on_host(rig.host, "printf '%s\\n' \"$HOME\" \"$SSH_CONNECTION\" \"$USER\"", [])?.lines()
  for value in own { expect(f"nor {value}", value == "" or f"={value}\n" not in seen)? }
  print "ok: what runs inside has none of the host's variables"
  Ok()
}

# The same commit here and inside, so that this repository can take a branch that started from it.
const SAME_COMMIT = r"""rm -rf .git; git init -q -b main; git config user.name test; git config user.email test@test.invalid
echo start >README; git add README; GIT_AUTHOR_DATE='1700000000 +0000' GIT_COMMITTER_DATE='1700000000 +0000' git commit -qm start"""

proc watch_swarm(rig: Rig, place: Path) -> Result[Unit, Error] {
  let program = fp"{rig.root}/dotfiles/base/.local/bin/swarm"
  let where = if rig.host == "" { [] } else { ["--host", rig.host] }
  let directory = fp"{place}/swarm"
  let here = fp"{place}/here"
  run $program run --boxes $rig.name @where --tier scout --out $directory fp"{place}/finish" fp"{place}/fail"
  let ended = run.capture --text --timeout=300s $program wait $directory
  for part in [f"{rig.name}-1: succeeded", "commits: 1", "changed: made", f"{rig.name}-2: failed", "not committed: part"] { expect(f"the report has {part}: {ended.stdout}{ended.stderr}", part in ended.stdout)? }
  expect("a failed agent fails the swarm", ended.status.exit_code()? == 1)?
  run $program fetch $directory f"{rig.name}-1" --into $here
  let branches = run.text git -C $here for-each-ref "--format=%(refname:short) %(subject)" refs/heads/swarm
  expect(f"the branch arrives: {branches}", branches.trim().ends_with(" feat: add a file"))?
  let kept = [boxes(rig, ["inspect", f"{rig.name}-{number}", "--json"])? for number in [1, 2]]
  expect("both environments are still there", kept.len() == 2)?
  Ok()
}

# A whole swarm with an agent that makes the calls its task spells out.
proc whole_swarm(rig: Rig) -> Result[Unit, Error] {
  let _ = plant(rig, f"git clean -fdq; {SAME_COMMIT}")?
  tempdir scratch {
    let place = scratch.resolve()?
    let here = fp"{place}/here"
    let bin = fp"{place}/bin"
    here.mkdir()?
    bin.mkdir()?
    for name in ["claude", "tmux"] { fs.symlink(fp"{rig.root}/tools/swarm/tests/{name}", fp"{bin}/{name}")? }
    let script = f"cd \"$1\"; {SAME_COMMIT}"
    run sh -euc $script sh $here
    fp"{place}/finish".write(r"""{"name": "write", "arguments": {"path": "made", "content": "made inside"}}
{"name": "git", "arguments": {"args": ["add", "-A"]}}
{"name": "git", "arguments": {"args": ["commit", "-m", "feat: add a file"]}}
""")?
    fp"{place}/fail".write(r"""{"name": "write", "arguments": {"path": "part", "content": "x"}}
fail
""")?
    defer { for number in [1, 2] { let _ = boxes(rig, ["rm", "--discard", f"{rig.name}-{number}"]) } }
    env ({PATH: f"{bin}:{env.get("PATH")?}", SWARM_TEST_SESSIONS: place.display()}) {
      watch_swarm(rig, place)?
    }?
  }
  print "ok: a swarm works in forks of a container, reports them, and hands over a branch"
  Ok()
}

let root = Path(args[0])
let host = args[1]
let program = environment.locate_boxes()?
let place = if host == "" { [] } else { ["--host", host] }
let name = f"swarm-test-{process.current_pid()?}"
run env -u XSH_MODULE_PATH $program @place new $name --template container
defer { run env -u XSH_MODULE_PATH $program @place rm --discard $name }
let inspected = run.text env -u XSH_MODULE_PATH $program @place inspect $name --json
let workspace = json.decode(inspected)?.require(Inspected)?.workspace
let canary = on_host(host, r"""made=$(mktemp -d "${TMPDIR:-$HOME}/.swarm-test.XXXXXX") && printf '%s' "$1" >"$made/secret" && echo untouched >"$made/target" && echo "$made" """, [SECRET])?.trim()
expect(f"a directory for the canary: {canary}", canary.starts_with("/") and "/.swarm-test." in canary)?
defer { let _ = on_host(host, r"""case $1 in */.swarm-test.*) rm -rf "$1" ;; esac""", [canary]) }
let rig = Rig(root:, boxes: program, host:, name:, workspace:, canary:)
expect("the canary starts untouched", reached(rig)? == NOTHING)?
let _ = plant(rig, "git init -q -b main; git config user.name test; git config user.email test@test.invalid; echo start >README; git add README; git commit -qm start")?
programs_named_by_git(rig)?
links_that_lead_out(rig)?
hard_links(rig)?
swapped_while_read(rig)?
paths(rig)?
large_files(rig)?
processes_left_behind(rig)?
shadowed_programs(rig)?
variables(rig)?
whole_swarm(rig)?
print "swarm attacks: ok"
