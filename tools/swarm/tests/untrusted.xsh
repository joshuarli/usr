##! What this machine does with what an environment sends. The stand-in for boxes here ignores every limit it is given.
##!
##! Usage: untrusted.xsh ROOT

use environment
use host_git
use incoming
use results
use text

error TestError = Failed

# "state" holds a repository "source" where hostile commits are made, "here" that receives them, and "other" that nobody names.
type Rig = {state: Path, base: Str, clean: Map[Str], hostile: Map[Str]}
type Case = {what: Str, make: Str, why: Str}

proc expect(what: Str, holds: Bool) -> Result[Unit, Error] {
  if !holds { return Err(TestError.Failed(what)) }
  Ok()
}

proc shell(rig: Rig, script: Str) -> Result[Str, Error] {
  env (rig.clean) { run.text sh -euc $script sh $rig.state }
}

# A program that takes the place of boxes, and what it does when it is to run something in an environment.
proc stand_in(rig: Rig, does: Str) -> Result[environment.Environment, Error] {
  let program = fp"{rig.state}/boxes"
  program.write(f"#!/bin/sh\nstate={rig.state.display()}\n{does}\n")?
  program.chmod(0o755)?
  Ok(environment.Environment(boxes: program, host: "", name: "fork"))
}

# The smallest set of commands that can make any commit. printf makes the names and contents, so that they can have any bytes.
const MAKE = r"""cd "$1/source"; git update-ref --no-deref HEAD refs/heads/main 2>/dev/null || :
blob() { printf "$1" | git hash-object -w --stdin; }
file() { printf "100644 blob $start\t$1\0"; }
link() { printf "120000 blob $(blob "$2")\t$1\0"; }
directory() { printf "040000 tree $2\t$1\0"; }
tree() { git mktree -z --missing; }
commit() { git update-ref refs/heads/swarm/x "$(git commit-tree "$1" -p "$(git rev-parse --verify -q refs/heads/swarm/x || git rev-parse main)" -m x)"; }
bundle() { git -c pack.window=0 bundle create -q "$1/bundle" refs/heads/swarm/x ^main; }
git update-ref -d refs/heads/swarm/x; rm -f "$1/bundle"
start=$(git rev-parse main:README) inner=$(file f | tree) empty=$(tree </dev/null)
"""

# What becomes of commits that a script makes: "" if they arrive, and otherwise why not.
proc brought(rig: Rig, make: Str) -> Result[Str, Error] {
  let _ = shell(rig, f"{MAKE}{make}\n[ -e \"$1/bundle\" ] || bundle \"$1\"")?
  let target = stand_in(rig, "exec cat \"$state/bundle\"")?
  let place = fp"{rig.state}/here"
  let held = r"""for name in here other; do git -C "$1/$name" for-each-ref; git -C "$1/$name" count-objects; git -C "$1/$name" status --porcelain; done; ls -A "$1/here" "$1/ran" """
  let before = shell(rig, held)?
  let outcome = env (rig.hostile) { results.fetch(target, "swarm/x", rig.base, place) }?
  match outcome {
    Ok(head) => {
      expect("what arrives is the commit that was made", shell(rig, "git -C \"$1/here\" rev-parse swarm/x; git -C \"$1/source\" rev-parse swarm/x")?.lines() == [head, head])?
      let _ = shell(rig, "git -C \"$1/here\" update-ref -d refs/heads/swarm/x; git -C \"$1/here\" reflog expire --expire=now --all; git -C \"$1/here\" prune --expire=now; git -C \"$1/here\" gc -q --prune=now")?
      Ok("")
    }
    Err(failure) => {
      expect(f"a refused bundle changes nothing: {failure.message}", shell(rig, held)? == before)?
      Ok(failure.message)
    }
  }
}

proc refused(rig: Rig, cases: List[Case]) -> Result[Unit, Error] {
  for case in cases {
    let said = brought(rig, case.make)?
    expect(f"{case.what} is refused because \"{case.why}\": {said}", case.why in said)?
  }
  Ok()
}

proc honest(rig: Rig) -> Result[Unit, Error] {
  for make in [
    "commit \"$({ file README; directory d \"$inner\"; } | tree)\"",
    "commit \"$({ file README; directory d \"$({ file f; link g f; link h ../README; link i ./f; link j ../d; } | tree)\"; link k d//f; } | tree)\"; commit \"$(file README | tree)\"",
    "commit \"$({ file HEAD; file README; directory objects \"$inner\"; } | tree)\"",
  ] { expect(f"arrives: {make}", brought(rig, make)? == "")? }
  print "ok: honest commits arrive, with links that stay inside"
  Ok()
}

proc wrong_bundles(rig: Rig) -> Result[Unit, Error] {
  refused(rig, [
    Case(what: "another history", make: "git update-ref refs/heads/swarm/x $(git commit-tree $empty -m x); git bundle create -q \"$1/bundle\" refs/heads/swarm/x", why: "no longer contains"),
    Case(what: "a second branch", make: "commit $empty; git update-ref refs/heads/extra swarm/x; git bundle create -q \"$1/bundle\" refs/heads/swarm/x refs/heads/extra ^main; git update-ref -d refs/heads/extra", why: "does not hold swarm/x alone"),
    Case(what: "what is no bundle", make: "git update-ref refs/heads/swarm/x main; echo garbage >\"$1/bundle\"", why: "objects, not between"),
    Case(what: "a false number of objects", make: "git update-ref refs/heads/swarm/x main; printf '# v2 git bundle\\n-%s x\\n%s refs/heads/swarm/x\\n\\nPACK\\0\\0\\0\\002\\177\\377\\377\\377' $(git rev-parse main main) >\"$1/bundle\"", why: "the bundle has 2147483647 objects, not between 1 and 100000"),
    Case(what: "a submodule", make: "commit \"$({ file README; printf \"160000 commit $(git rev-parse main)\\tmodule\\0\"; } | tree)\"", why: "module is neither a file, a directory nor a link"),
  ])?
  print "ok: only a bundle of the branch with files, directories and links is accepted"
  Ok()
}

# Names that some file system takes for .git, of each kind that Git knows. Each is three directories deep, and in a commit before the last.
proc repositories(rig: Rig) -> Result[Unit, Error] {
  for name in [".git", ".GIT", "git~1", ".git. .", ".g\\342\\200\\214it", ".git::$INDEX_ALLOCATION", ".."] {
    let said = brought(rig, f"commit \"$(directory a \"$(directory b \"$(directory '{name}' $inner | tree)\" | tree)\" | tree)\"; commit $empty")?
    expect(f"{name} is refused: {said}", "fsck error" in said)?
  }
  let named = "form of a Git repository"
  refused(rig, [
    Case(what: "a bare repository", make: "commit \"$(directory a \"$(directory b \"$({ file HEAD; file config; directory objects $inner; directory refs $inner; } | tree)\" | tree)\" | tree)\"; commit $empty", why: f"a/b has the {named}"),
    Case(what: "one in other letters", make: "commit \"$(directory a \"$({ file Head; directory OBJECTS $inner; directory rEfs $inner; } | tree)\" | tree)\"", why: named),
    Case(what: "one with invisible characters", make: "commit \"$(directory a \"$({ file 'HE\\342\\200\\214AD'; directory objects $inner; directory 're\\342\\200\\215fs' $inner; } | tree)\" | tree)\"", why: named),
    Case(what: "one whose objects are elsewhere", make: "commit \"$(directory a \"$({ file HEAD; file commondir; } | tree)\" | tree)\"", why: named),
    Case(what: "one made in two commits", make: "commit \"$(directory a \"$({ file HEAD; directory objects $inner; } | tree)\" | tree)\"; commit \"$(directory a \"$({ file HEAD; directory objects $inner; directory refs $inner; } | tree)\" | tree)\"", why: named),
    Case(what: "the repository itself as one", make: "commit \"$({ file HEAD; directory objects $inner; directory refs $inner; } | tree)\"", why: f"its top directory has the {named}"),
  ])?
  print "ok: nothing that Git would take for a repository is accepted, at any depth or in any commit"
  Ok()
}

proc links(rig: Rig) -> Result[Unit, Error] {
  for target in ["", "/", "/etc/passwd", "..", "../..", "../../x", ".", "./", "../x/../y", "x/..", "x/.", ".git\0x", "..\0x", "x\n", "x\u{1b}[2J", "x\u{7f}", "x\u{9b}2J"] {
    expect(f"{json.encode(target)?} is no link that stays in d", incoming.steps("d/l", bytes.from_text(target)) == null)?
  }
  expect("bytes that are no text are no link", incoming.steps("d/l", bytes.from_ints([120, 255])?) == null)?
  expect("a link leads through each directory on its way", incoming.steps("d/e/l", b".././/x/y/") == ["d/x", "d/x/y"] and incoming.steps("l", b"x") == ["x"])?
  let form = "only a plain relative path"
  let commands = "{ directory d $inner; link l %; } | tree"
  for case in [["'.git\\0x'", form], ["'/etc/passwd'", form],
    ["gone", "does not have"], ["d/f/g", "through d/f, which is no directory"], ["l", "through another link, l"], ["\"$(printf '%02000d' 0)\"", "longer than 1024 bytes"]] {
    let said = brought(rig, f"commit \"$({commands.replace("%", with: case[0])})\"; commit $empty")?
    expect(f"a link to {case[0]} is refused because \"{case[1]}\": {said}", case[1] in said)?
  }
  refused(rig, [
    Case(what: "a chain", make: "commit \"$({ directory d $inner; link m d; link l m/f; } | tree)\"", why: "the link l leads through another link, m"),
    Case(what: "a link whose way becomes a link", make: "commit \"$({ directory d $inner; directory e $inner; link l d/f; } | tree)\"; commit \"$({ link d e; directory e $inner; link l d/f; } | tree)\"", why: "the link l leads through another link, d"),
  ])?
  # The owner's own link leads to the top directory, until a link takes the place of a directory on its way.
  let owned = "{ directory d \"$(directory e $inner | tree)\"; link l d/e/../../README; directory o $inner; file README; } | tree"
  let _ = shell(rig, f"{MAKE}git update-ref refs/heads/kept main; commit \"$({owned})\"; git update-ref refs/heads/main swarm/x; git -C \"$1/here\" fetch -q \"$1/source\" main")?
  let turned = Rig(state: rig.state, base: shell(rig, "git -C \"$1/source\" rev-parse main")?.trim(), clean: rig.clean, hostile: rig.hostile)
  let said = brought(turned, "commit \"$({ directory d \"$(link e ../o | tree)\"; link l d/e/../../README; directory o $inner; file README; } | tree)\"")?
  let plain = brought(turned, "commit \"$({ link l d/e/../../README; file g; } | tree)\"")?
  let _ = shell(rig, "git -C \"$1/source\" update-ref refs/heads/main refs/heads/kept")?
  expect(f"a link that turns one of the owner is refused: {said}", "which the repository had before" in said)?
  expect(f"the owner's links are no reason to refuse other commits: {plain}", plain == "")?
  print "ok: a link has to lead to a file or directory of its own commit, through directories"
  Ok()
}

proc sizes(rig: Rig) -> Result[Unit, Error] {
  let began = time.monotonic()?
  refused(rig, [
    Case(what: "a tree that repeats itself", make: "at=$inner; for _ in 1 2 3 4 5 6 7 8 9 10; do at=$(for name in 0 1 2 3 4 5 6 7 8 9; do directory $name $at; done | tree); done; commit $at", why: "more than 100000 files and directories"),
    Case(what: "a deep tree", make: "at=$inner; for _ in $(seq 64); do at=$(directory d $at | tree); done; commit $at", why: "more than 64 levels deep"),
    Case(what: "many commits", make: "for number in $(seq 1001); do printf 'commit refs/heads/swarm/x\\ncommitter t <t@t.invalid> 1700000000 +0000\\ndata 0\\n'; [ $number -gt 1 ] || echo 'from refs/heads/main'; done | git fast-import --quiet", why: "more than 1000 commits"),
    Case(what: "many links", make: "id=$(blob README); commit \"$({ file README; seq 10001 | awk -v id=$id '{ printf \"120000 blob %s\\tl%s%c\", id, $1, 0 }'; } | tree)\"", why: "more than 10000 links"),
    Case(what: "a large file", make: "id=$(head -c 67108865 /dev/zero | git hash-object -w --stdin); commit \"$(printf \"100644 blob $id\\tlarge\\0\" | tree)\"", why: "an object of 67108865 bytes, more than 67108864"),
    Case(what: "many files that are large together", make: "commit \"$(for number in 1 2 3 4 5 6 7 8 9; do printf \"100644 blob $({ echo $number; head -c 62914560 /dev/zero; } | git hash-object -w --stdin)\\t$number\\0\"; done | tree)\"", why: "more than 536870912 bytes"),
    Case(what: "a small object that claims 3 GiB", make: "git update-ref refs/heads/swarm/x main; printf %s 'IyB2MiBnaXQgYnVuZGxlCi0zZDc0ZjgyZTQ2ZDA3Yzg5NGI2MjkxNDgwZTU1NWY3Y2RhODE4NDNiIHN0YXJ0CmMwNzc0MTI1MTY3ZDBkZjU0YTFmOTA2ODg2M2YwNWY5ZjIwY2I2ODEgcmVmcy9oZWFkcy9zd2FybS94CgpQQUNLAAAAAgAAAASwgIAEeNrtwTEBAAAAwqD1T20IX6AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD4DAPAAAfuAA54PlqKiU7Fzy0W0GGggml0EPhQ3eNrtwkENACAMBLCENw+kTAKiEHBBGdLmgzRtsm+S+RYAAAAAAPCbcaoBpW3EfKQEeNozNDAwMzFRSEosTmWYxz9t0aLgjcWnXbdIZCjMimWxEzE3hMpnphuAAMPntz49uuvNAk+InplwWnqX+ZtIIS8ABWwYDpQLeNqNyk0KAjEMQOF9T9G9IP1JmxREvErTZrDgzEjJiMcXwQP4Ft/q6RSxDKkiOfBVKKQmRUqEGAOChBKYJWb2ktA865RNbewICwWB3B02KsA5FA/kJKW0YOuVPEFkUw+979OqvehNz2N71cfoV+vR/bKnr6bt6zpU5Y/VvM0H7Toxn+VUVMhRGLBQ6tXpaf5D9mY8vRg+' | base64 -d >\"$1/bundle\"", why: "over limit 134217728"),
  ])?
  let seconds = (time.monotonic()? - began) / 1000000000
  expect(f"each is refused before it costs much: {seconds} seconds", seconds < 120)?
  print "ok: what a bundle would cost is limited, and the limit is named"
  Ok()
}

# Git is started by a program that writes down what it gets.
proc surroundings(rig: Rig) -> Result[Unit, Error] {
  let _ = shell(rig, r"""mkdir "$1/bin"; printf '#!/bin/sh\n{ env; ulimit -t; } >>"%s/seen"\nexec "%s" "$@"\n' "$1" "$(command -v git)" >"$1/bin/git"; chmod 755 "$1/bin/git" """)?
  let watched = Rig(state: rig.state, base: rig.base, clean: rig.clean, hostile: rig.hostile.set("PATH", f"{rig.state}/bin:{rig.clean["PATH"]}"))
  expect("a commit arrives through it", brought(watched, "commit $empty")? == "")?
  let seen = fp"{rig.state}/seen".read_text()?.lines()
  let allowed = ["PATH", "TMPDIR", "LC_ALL", "GIT_CONFIG_NOSYSTEM", "GIT_CONFIG_GLOBAL", "GIT_TERMINAL_PROMPT", "GIT_ALLOC_LIMIT", "PWD", "SHLVL", "OLDPWD", "_"]
  for line in seen { expect(f"Git gets only what it needs: {line}", line == "120" or line.split("=", 1)[0] in allowed or line.split("=", 1)[0].starts_with("__CF")) ? }
  expect("with a limit on the processor's time, and on each allocation", "120" in seen and "GIT_ALLOC_LIMIT=128m" in seen and "GIT_CONFIG_GLOBAL=/dev/null" in seen)?
  print "ok: Git on this machine gets no setting of its caller, and has limits"
  Ok()
}

# The stand-in sends more than it may, or does not end. "ended" tells whether it could send all of it.
proc outer_limits(rig: Rig) -> Result[Unit, Error] {
  let bounds = environment.Bounds(seconds: 60, bytes: 1000)
  for where in ["", ">&2"] {
    let _ = shell(rig, "rm -f \"$1/ended\"")?
    let target = stand_in(rig, f"head -c 67108864 /dev/zero {where}; echo \"$?\" >\"$state/ended\"")?
    let reply = environment.inside(target, ["true"], bytes.from_text(""), bounds)?
    expect("what is beyond the limit is not kept", reply.output.len() <= 1000 and reply.errors.byte_len() <= 131072 and reply.cut == (where == ""))?
    expect("and boxes is cut off", (fp"{rig.state}/ended".read_text() ?? "") != "0\n")?
  }
  let endless = stand_in(rig, "printf '# v2 git bundle\\n'; exec cat /dev/zero")?
  let said = env (rig.hostile) { results.fetch(endless, "swarm/x", rig.base, fp"{rig.state}/here") }?
  match said {
    Ok(_) => expect("an endless bundle is refused", false)?
    Err(failure) => expect(f"an endless bundle is refused: {failure.message}", "more than 67108864 bytes" in failure.message)?
  }
  let stuck = stand_in(rig, "echo \"$$\" >\"$state/stuck\"; trap '' TERM; sleep 300; sleep 300")?
  let began = time.monotonic()?
  let reply = environment.inside(stuck, ["true"], bytes.from_text(""), environment.Bounds(seconds: 1, bytes: 1000))?
  let seconds = (time.monotonic()? - began) / 1000000000
  expect(f"boxes that does not end is ended here, {seconds} seconds after it was given 1", reply.timed_out and seconds < 40)?
  expect("with what it started", shell(rig, "kill -0 \"$(cat \"$1/stuck\")\" 2>/dev/null && echo alive || echo gone")?.trim() == "gone")?
  print "ok: output, errors, a bundle and time are limited here too"
  Ok()
}

# Lists that no honest environment sends.
proc malformed(rig: Rig) -> Result[Unit, Error] {
  for sent in ["\\303\\251\\0", "x\\0", "x\\0y\\0", "%s\\0001\\0\\0\\303\\251\\0", "%s\\0001\\0\\0?\\0", "%s\\0001\\0\\0   \\0", "%s\\000-1\\0\\0", "%s\\0\\0\\0", "%s\\00099999999999999999999\\0\\0", "%s\\0001", "\\377\\0\\377\\0\\377\\0", "main\\0001\\0\\0", ""] {
    let target = stand_in(rig, f"printf '{sent}' {if "%s" in sent { rig.base } else { "" }}")?
    let surveyed = results.survey(target, "swarm/x", rig.base)
    expect(f"results of an unknown form are an error: {sent}", surveyed is Err(_))?
    if "/" not in sent and sent != "" { expect(f"and so is such a list: {sent}", "%s" in sent or environment.list(target, ".") is Err(_))? }
  }
  let target = stand_in(rig, f"printf '%s\\0002\\0a\\377\\0\\0 M \\303\\251\\0?? x\\ny\\0' {rig.base}")?
  let work = results.survey(target, "swarm/x", rig.base)?
  expect("names of any form are read", work.commits == 2 and work.changed == ["a\u{FFFD}"] and work.uncommitted == ["é", "x\ny"])?
  print "ok: what an environment sends is parsed without trusting its form"
  Ok()
}

proc decoding() -> Result[Unit, Error] {
  expect("text stays as it is", text.decoded(bytes.from_text("aé€😀")) == "aé€😀")?
  expect("each byte that is no text is replaced", text.decoded(bytes.from_ints([255, 97, 195, 195, 169, 240, 159, 152, 237, 160, 128])?) == "\u{FFFD}a\u{FFFD}é\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}")?
  let bad = bytes.from_ints([255 for _ in range(65536)])?
  var spent: List[Int] = []
  for times in [1, 16] {
    let data = bytes.concat([bad for _ in range(times)])
    let began = time.monotonic()?
    expect("all of it is decoded", text.decoded(data).byte_len() == data.len() * 3)?
    spent += [time.monotonic()? - began]
  }
  expect(f"sixteen times as much takes about sixteen times as long: {spent[0]} and {spent[1]}", spent[1] < spent[0] * 40)?
  print "ok: decoding is exact, and takes time in proportion"
  Ok()
}

tempdir made {
  let state = made.resolve()?
  let programs = env.get("PATH")?
  let clean: Map[Str] = {PATH: programs, HOME: state.display(), GIT_CONFIG_GLOBAL: "/dev/null", GIT_CONFIG_NOSYSTEM: "1", GIT_AUTHOR_NAME: "test", GIT_AUTHOR_EMAIL: "test@test.invalid", GIT_AUTHOR_DATE: "1700000000 +0000",
    GIT_COMMITTER_NAME: "test", GIT_COMMITTER_EMAIL: "test@test.invalid", GIT_COMMITTER_DATE: "1700000000 +0000"}
  # Settings that would let everything through, run a program, or send Git to another repository.
  let hostile: Map[Str] = {PATH: programs, HOME: f"{state}/home", GIT_DIR: f"{state}/other/.git", GIT_WORK_TREE: f"{state}/other", GIT_OBJECT_DIRECTORY: f"{state}/other/.git/objects",
    GIT_CONFIG_GLOBAL: f"{state}/home/.gitconfig", GIT_CONFIG_COUNT: "1", GIT_CONFIG_KEY_0: "fetch.fsckObjects", GIT_CONFIG_VALUE_0: "false", GIT_ALLOC_LIMIT: "0"}
  let start = Rig(state:, base: "", clean:, hostile:)
  let base = shell(start, r"""cd "$1"; mkdir home home/hooks ran
printf '#!/bin/sh\ntouch "%s/ran/hook"\n' "$1" >home/hooks/reference-transaction; chmod 755 home/hooks/reference-transaction
printf '[core]\n\thooksPath = %s/home/hooks\n[transfer]\n\tfsckObjects = false\n[fetch]\n\tfsckObjects = false\n' "$1" >home/.gitconfig
git init -q -b main source; cd source; echo start >README; git add README; git commit -qm start; cd ..
git clone -q source here; git init -q other; git -C source rev-parse main""")?.trim()
  let rig = Rig(state:, base:, clean:, hostile:)
  decoding()?
  malformed(rig)?
  honest(rig)?
  wrong_bundles(rig)?
  repositories(rig)?
  links(rig)?
  sizes(rig)?
  surroundings(rig)?
  outer_limits(rig)?
}
print "swarm against an untrusted environment: ok"
