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
start=$(blob 'start\n') inner=$(file f | tree) empty=$(tree </dev/null)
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

# The same with another commit as the base, until restored.
proc grown(rig: Rig, tree: Str) -> Result[Rig, Error] {
  let _ = shell(rig, f"{MAKE}git update-ref refs/heads/kept main; commit \"$({tree} | tree)\"; git update-ref refs/heads/main swarm/x; git -C \"$1/here\" fetch -q \"$1/source\" main")?
  Ok(Rig(state: rig.state, base: shell(rig, "git -C \"$1/source\" rev-parse main")?.trim(), clean: rig.clean, hostile: rig.hostile))
}

proc restore(rig: Rig) -> Result[Unit, Error] {
  let _ = shell(rig, "git -C \"$1/source\" update-ref refs/heads/main refs/heads/kept")?
  Ok()
}

proc honest(rig: Rig) -> Result[Unit, Error] {
  for make in [
    "commit \"$({ file README; directory d \"$inner\"; } | tree)\"",
    "commit \"$({ file README; directory head \"$({ file f; directory g \"$inner\"; } | tree)\"; } | tree)\"; commit \"$(file README | tree)\"",
  ] { expect(f"arrives: {make}", brought(rig, make)? == "")? }
  let owned = grown(rig, "{ file README; file .gitattributes; link l README; directory d $inner; }")?
  let said = brought(owned, "commit \"$({ file README; file .gitattributes; link l README; directory d $inner; directory e $inner; } | tree)\"; commit \"$({ file README; directory e $inner; } | tree)\"")?
  restore(rig)?
  expect(f"the owner's links and attributes can stay or go: {said}", said == "")?
  print "ok: honest commits arrive"
  Ok()
}

proc wrong_bundles(rig: Rig) -> Result[Unit, Error] {
  let false_pack = "PACK\\0\\0\\0\\002\\177\\377\\377\\377"
  refused(rig, [
    Case(what: "another history", make: "git update-ref refs/heads/swarm/x $(git commit-tree $empty -m x); git bundle create -q \"$1/bundle\" refs/heads/swarm/x", why: "no longer contains"),
    Case(what: "a second branch", make: "commit $empty; git update-ref refs/heads/extra swarm/x; git bundle create -q \"$1/bundle\" refs/heads/swarm/x refs/heads/extra ^main; git update-ref -d refs/heads/extra", why: "does not hold swarm/x alone"),
    Case(what: "a branch without a commit", make: "git update-ref refs/heads/swarm/x main; { printf '# v2 git bundle\\n%s refs/heads/swarm/x\\n\\n' $(git rev-parse main); echo $start | git pack-objects -q --stdout; } >\"$1/bundle\"", why: "has no commit of its own"),
    Case(what: "what is no bundle", make: "git update-ref refs/heads/swarm/x main; echo garbage >\"$1/bundle\"", why: "objects, not between"),
    Case(what: "a false number of objects", make: f"git update-ref refs/heads/swarm/x main; printf '# v2 git bundle\\n-%s x\\n%s refs/heads/swarm/x\\n\\n{false_pack}' $(git rev-parse main main) >\"$1/bundle\"", why: "the bundle has 2147483647 objects, not between 1 and 100000"),
    # Who counts these lines without their carriage returns finds the number 1 in the last of them.
    Case(what: "a number of objects in the header", make: f"git update-ref refs/heads/swarm/x main; at=$(git rev-parse main); {{ printf '# v2 git bundle\\n'; for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14; do printf '%s x\\r\\n' -$at; done; printf '%s refs/heads/swarm/x\\n%s PACK\\0\\0\\0\\002\\0\\0\\0\\001\\n\\n{false_pack}' $at -$at; }} >\"$1/bundle\"", why: "the bundle has 2147483647 objects, not between 1 and 100000"),
    Case(what: "a submodule", make: "commit \"$({ file README; printf \"160000 commit $(git rev-parse main)\\tmodule\\0\"; } | tree)\"", why: "module is neither a file nor a directory"),
  ])?
  print "ok: only a bundle of the branch with files and directories is accepted"
  Ok()
}

# Names that some file system takes for .git, of each kind that Git knows. Each is three directories deep, and in a commit before the last.
proc repositories(rig: Rig) -> Result[Unit, Error] {
  for name in [".git", ".GIT", "git~1", ".git. .", ".g\\342\\200\\214it", ".git::$INDEX_ALLOCATION", ".."] {
    let said = brought(rig, f"commit \"$(directory a \"$(directory b \"$(directory '{name}' $inner | tree)\" | tree)\" | tree)\"; commit $empty")?
    expect(f"{name} is refused: {said}", "fsck error" in said)?
  }
  let head = "a Git repository, whose settings can name programs to run"
  refused(rig, [
    Case(what: "a bare repository", make: "commit \"$(directory a \"$(directory b \"$({ file HEAD; file config; directory objects $inner; directory refs $inner; } | tree)\" | tree)\" | tree)\"; commit $empty", why: f"the file a/b/HEAD, which can make it {head}"),
    Case(what: "its HEAD in other letters", make: "commit \"$(directory a \"$(file 'He\\342\\200\\214ad' | tree)\" | tree)\"", why: head),
  ])?
  let owned = grown(rig, "{ directory a \"$({ file HEAD; file config; } | tree)\"; }")?
  let said = brought(owned, "commit \"$(directory a \"$({ file HEAD; file config; directory refs $inner; } | tree)\" | tree)\"")?
  restore(rig)?
  expect(f"nor is what the owner has made into one: {said}", head in said)?
  # What the owner's Git ignores is in no commit.
  for where in ["here", "second"] {
    let _ = shell(rig, f"cd \"$1/here\"; echo r.cache >>.git/info/exclude; git worktree add -q --detach ../second; git init -q --bare \"$1/{where}/r.cache\"")?
    let said = brought(rig, "commit \"$(directory r.cache \"$(directory hooks $inner | tree)\" | tree)\"; commit $empty")?
    let _ = shell(rig, "cd \"$1/here\"; rm -rf r.cache; git worktree remove --force ../second")?
    expect(f"nor does one in {where} change: {said}", f"/{where}/r.cache/HEAD lies, which can make it {head}" in said)?
  }
  print "ok: nothing that Git would take for a repository is accepted, at any depth or in any commit"
  Ok()
}

proc names(rig: Rig) -> Result[Unit, Error] {
  refused(rig, [
    Case(what: "two directories that macOS merges", make: "commit \"$(directory a \"$({ directory lib $inner; directory LIB $inner; } | tree)\" | tree)\"; commit $empty", why: "are one name on a file system that ignores case"),
    Case(what: "a name that looks the same", make: "commit \"$({ file f; file 'f\\342\\200\\214'; } | tree)\"", why: "are one name on a file system that ignores case"),
    Case(what: "a letter in pieces", make: "commit \"$(directory a \"$(file 'e\\314\\201' | tree)\" | tree)\"", why: "has a letter in pieces"),
    Case(what: "attributes", make: "commit \"$(file .gitattributes | tree)\"; commit $empty", why: "adds or changes .gitattributes, which chooses programs"),
    Case(what: "attributes deep down, in other letters", make: "commit \"$(directory a \"$(directory b \"$(file .GitAttributes | tree)\" | tree)\" | tree)\"", why: "adds or changes a/b/.GitAttributes, which chooses programs"),
    Case(what: "settings of Git LFS", make: "commit \"$(directory a \"$(file .lfsconfig | tree)\" | tree)\"", why: "adds or changes a/.lfsconfig, which chooses programs"),
  ])?
  let pieces = grown(rig, "{ file 'e\\314\\201'; }")?
  let joined = brought(pieces, "commit \"$({ file 'e\\314\\201'; file '\\303\\251'; } | tree)\"")?
  restore(rig)?
  expect(f"nor does the whole letter arrive beside the owner's pieces: {joined}", "has a letter in pieces" in joined)?
  let owned = grown(rig, "{ directory lib $inner; file .gitattributes; }")?
  let merged = brought(owned, "commit \"$({ directory lib $inner; directory Lib $inner; file .gitattributes; } | tree)\"")?
  let changed = brought(owned, "start=$(blob '* filter=own'); commit \"$({ directory lib $inner; file .gitattributes; } | tree)\"")?
  restore(rig)?
  expect(f"nothing merges with what the owner has: {merged}", "are one name" in merged)?
  expect(f"the owner's attributes do not change: {changed}", "adds or changes .gitattributes" in changed)?
  print "ok: no name merges with another, and no file chooses programs"
  Ok()
}

proc links(rig: Rig) -> Result[Unit, Error] {
  let why = "adds or changes the symbolic link"
  refused(rig, [
    Case(what: "a link", make: "commit \"$({ file README; link l README; } | tree)\"", why:),
    Case(what: "a link in a commit before the last", make: "commit \"$(directory d \"$(link l ../README | tree)\" | tree)\"; commit $empty", why:),
    Case(what: "a link with a NUL character", make: "commit \"$(link l '.git\\0x' | tree)\"", why:),
  ])?
  let owned = grown(rig, "{ file README; link l README; }")?
  let said = brought(owned, "commit \"$({ file README; link l /etc/passwd; } | tree)\"")?
  restore(rig)?
  expect(f"nor can a link of the owner change: {said}", why in said)?
  print "ok: no symbolic link is added or changed"
  Ok()
}

proc hooks(rig: Rig) -> Result[Unit, Error] {
  let _ = shell(rig, "mkdir -p \"$1/here/tools/hooks\"; ln -s tools/hooks \"$1/here/linked\"")?
  for case in [[".githooks", ".GitHooks", "refused"], ["./x/../.GitHooks", ".githooks", "refused"], ["$1/here/.githooks", ".githooks", "refused"], ["~/../here/.githooks", ".githooks", "refused"], ["linked", "tools", "refused"], [".", "any", "refused"], [".githooks", ".githooks-not", ""]] {
    let _ = shell(rig, f"git -C \"$1/here\" config core.hooksPath \"{case[0]}\"")?
    let said = brought(rig, f"commit \"$(directory {case[1]} \"$(directory hooks \"$(file post-checkout | tree)\" | tree)\" | tree)\"; commit $empty")?
    expect(f"hooks in {case[0]}, a change in {case[1]}: {said}", if case[2] == "" { said == "" } else { "where the repository finds its hooks" in said })?
  }
  let _ = shell(rig, "git -C \"$1/here\" config --unset core.hooksPath; rm -r \"$1/here/tools\" \"$1/here/linked\"; echo '[core] hooksPath = .githooks' >>\"$1/home/.gitconfig\"")?
  let said = brought(rig, "commit \"$(directory .githooks \"$(file post-checkout | tree)\" | tree)\"")?
  expect(f"the owner's own settings count as well: {said}", "where the repository finds its hooks" in said)?
  # Without core.hooksPath Git runs what .git/hooks has.
  let usual = Rig(state: rig.state, base: rig.base, clean: rig.clean, hostile: rig.hostile.set("GIT_CONFIG_GLOBAL", "/dev/null"))
  let _ = shell(rig, "cd \"$1/here\"; mkdir scripts lib; ln -s ../lib/run.sh scripts/hook.sh; echo : >lib/run.sh; ln -s ../../scripts/hook.sh .git/hooks/post-checkout")?
  for change in ["directory scripts \"$(file hook.sh | tree)\"", "directory lib \"$(file run.sh | tree)\""] {
    let said = brought(usual, f"commit \"$({change} | tree)\"; commit $empty")?
    expect(f"a hook that is a link leads here: {change}: {said}", "where the repository finds its hooks" in said)?
  }
  expect("what is beside them can change", brought(usual, "commit \"$(directory scripts \"$(file other.sh | tree)\" | tree)\"")? == "")?
  let _ = shell(rig, "cd \"$1/here\"; rm -r scripts lib .git/hooks/post-checkout; git worktree add -q --detach ../second; git config extensions.worktreeConfig true; git -C ../second config --worktree core.hooksPath .second")?
  let other = brought(usual, "commit \"$(directory .second \"$(file post-checkout | tree)\" | tree)\"")?
  let _ = shell(rig, "cd \"$1/here\"; git worktree remove --force ../second; git config --unset extensions.worktreeConfig")?
  expect(f"another working tree has hooks of its own: {other}", "where the repository finds its hooks" in other)?
  print "ok: no hook that the repository would run is added or changed"
  Ok()
}

proc sizes(rig: Rig) -> Result[Unit, Error] {
  let began = time.monotonic()?
  refused(rig, [
    Case(what: "a tree that repeats itself", make: "at=$inner; for _ in 1 2 3 4 5 6 7 8 9 10; do at=$(for name in 0 1 2 3 4 5 6 7 8 9; do directory $name $at; done | tree); done; commit $at", why: "more than 100000 files and directories"),
    Case(what: "a long path", make: "name=$(printf '%0240d' 0) at=$inner; for _ in 1 2 3 4 5; do at=$(directory $name $at | tree); done; commit $at", why: "a path of more than 1024 bytes"),
    Case(what: "many commits", make: "for number in $(seq 1001); do printf 'commit refs/heads/swarm/x\\ncommitter t <t@t.invalid> 1700000000 +0000\\ndata 0\\n'; [ $number -gt 1 ] || echo 'from refs/heads/main'; done | git fast-import --quiet", why: "more than 1000 commits"),
    Case(what: "long lists", make: "commit \"$(seq 90000 | awk -v id=$start '{ printf \"100644 blob %s\\t%0200d%c\", id, $1, 0 }' | tree)\"", why: "its directory lists and commits have more than 16777216 bytes"),
    Case(what: "a large file", make: "id=$(head -c 67108865 /dev/zero | git hash-object -w --stdin); commit \"$(printf \"100644 blob $id\\tlarge\\0\" | tree)\"", why: "an object of 67108865 bytes, more than 67108864"),
    Case(what: "one large file in many places", make: "id=$(head -c 62914560 /dev/zero | git hash-object -w --stdin); commit \"$(for number in 1 2 3 4 5 6 7 8 9; do printf \"100644 blob $id\\t$number\\0\"; done | tree)\"", why: "its files have more than 536870912 bytes"),
    Case(what: "a small object that claims 3 GiB", make: "git update-ref refs/heads/swarm/x main; printf %s 'IyB2MiBnaXQgYnVuZGxlCi0zZDc0ZjgyZTQ2ZDA3Yzg5NGI2MjkxNDgwZTU1NWY3Y2RhODE4NDNiIHN0YXJ0CmMwNzc0MTI1MTY3ZDBkZjU0YTFmOTA2ODg2M2YwNWY5ZjIwY2I2ODEgcmVmcy9oZWFkcy9zd2FybS94CgpQQUNLAAAAAgAAAASwgIAEeNrtwTEBAAAAwqD1T20IX6AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAD4DAPAAAfuAA54PlqKiU7Fzy0W0GGggml0EPhQ3eNrtwkENACAMBLCENw+kTAKiEHBBGdLmgzRtsm+S+RYAAAAAAPCbcaoBpW3EfKQEeNozNDAwMzFRSEosTmWYxz9t0aLgjcWnXbdIZCjMimWxEzE3hMpnphuAAMPntz49uuvNAk+InplwWnqX+ZtIIS8ABWwYDpQLeNqNyk0KAjEMQOF9T9G9IP1JmxREvErTZrDgzEjJiMcXwQP4Ft/q6RSxDKkiOfBVKKQmRUqEGAOChBKYJWb2ktA865RNbewICwWB3B02KsA5FA/kJKW0YOuVPEFkUw+979OqvehNz2N71cfoV+vR/bKnr6bt6zpU5Y/VvM0H7Toxn+VUVMhRGLBQ6tXpaf5D9mY8vRg+' | base64 -d >\"$1/bundle\"", why: "over limit 134217728"),
  ])?
  let seconds = (time.monotonic()? - began) / 1000000000
  expect(f"each is refused before it costs much: {seconds} seconds", seconds < 120)?
  print "ok: what a bundle would cost is limited, and the limit is named"
  Ok()
}

# Git is started by a program that writes down what it gets.
proc surroundings(rig: Rig) -> Result[Unit, Error] {
  let _ = shell(rig, r"""mkdir "$1/bin" "$1/slow"; printf '#!/bin/sh\nenv >>"%s/seen"\nexec "%s" "$@"\n' "$1" "$(command -v git)" >"$1/bin/git"
printf '#!/bin/sh\nsleep 2\nexec "%s" "$@"\n' "$(command -v git)" >"$1/slow/git"; chmod 755 "$1/bin/git" "$1/slow/git" """)?
  let watched = Rig(state: rig.state, base: rig.base, clean: rig.clean, hostile: rig.hostile.set("PATH", f"{rig.state}/bin:{rig.clean["PATH"]}"))
  expect("commits with many directories arrive", brought(watched, "commit \"$(for number in $(seq 200); do directory $number \"$(file $number | tree)\"; done | tree)\"")? == "")?
  let seen = fp"{rig.state}/seen".read_text()?.lines()
  let started = [line for line in seen if line.starts_with("GIT_ALLOC_LIMIT=")]
  expect(f"Git is not started for each of them, but {started.len()} times", started.len() < 25)?
  expect("each time with a limit on an allocation", [line for line in started if line != "GIT_ALLOC_LIMIT=128m"].is_empty())?
  for name in ["GIT_DIR", "GIT_WORK_TREE", "GIT_OBJECT_DIRECTORY", "GIT_CONFIG_COUNT"] { expect(f"and without {name} of the caller", [line for line in seen if line.starts_with(f"{name}=")].is_empty())? }
  expect("only three read the owner's settings, to find the working trees and the hooks", [line for line in seen if line == "GIT_CONFIG_GLOBAL=/dev/null"].len() == started.len() - 3)?
  let _ = shell(rig, "cd \"$1\"; git clone -q --separate-git-dir=apart source parted; git clone -q --bare source bare.git; git -C bare.git worktree add -q --detach ../gone; rm -r gone")?
  for {place, trees} in [{place: "parted", trees: [f"{rig.state}/parted"]}, {place: "bare.git", trees: []}] {
    let repository = host_git.Repository(place: fp"{rig.state}/{place}", scratch: rig.state, deadline: time.monotonic()? + 60000000000)
    let known = env (rig.hostile) { host_git.working_trees(repository) }?
    expect(f"the working trees of {place} are known", known? == trees)?
  }
  let large = shell(rig, "head -c 67108865 /dev/zero | git -C \"$1/other\" hash-object -w --stdin")?.trim()
  match host_git.said(host_git.Repository(place: fp"{rig.state}/other", scratch: rig.state, deadline: time.monotonic()? + 60000000000), ["cat-file", "blob", large]) {
    Ok(_) => expect("what Git prints is limited", false)?
    Err(failure) => expect(f"what Git prints is limited: {failure.message}", "printed more than 67108864 bytes" in failure.message)?
  }
  let late = env ({PATH: f"{rig.state}/slow:{rig.clean["PATH"]}"}) {
    let repository = host_git.Repository(place: fp"{rig.state}/here", scratch: rig.state, deadline: time.monotonic()? + 3000000000)
    let _ = host_git.said(repository, ["rev-parse", "HEAD"])?
    host_git.said(repository, ["rev-parse", "HEAD"])
  }?
  match late {
    Ok(_) => expect("two commands share one deadline", false)?
    Err(failure) => expect(f"two commands share one deadline: {failure.message}", "time for all of its checks is over" in failure.message)?
  }
  print "ok: Git on this machine gets no setting of its caller, is started a few times, and has limits"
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
  expect("with what it started", shell(rig, "n=0; while kill -0 \"$(cat \"$1/stuck\")\" 2>/dev/null; do n=$((n + 1)); [ $n -lt 50 ] || { echo alive; exit; }; sleep 0.1; done; echo gone")?.trim() == "gone")?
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
  # The suites of this repository run side by side, so how fast this machine is changes while this test runs. Sixteen
  # calls on a piece and one call on sixteen pieces are timed next to each other, and the quickest of up to three rounds
  # counts. Time that grows with the square of the length makes the one call sixteen times slower.
  let bad = bytes.from_ints([255 for _ in range(65536)])?
  let whole = bytes.concat([bad for _ in range(16)])
  expect("all of it is decoded", text.decoded(whole).byte_len() == whole.len() * 3)?
  var apart = 0
  var together = 0
  for round in range(3) {
    var began = time.monotonic()?
    for _ in range(16) { let _ = text.decoded(bad) }
    let pieces = time.monotonic()? - began
    began = time.monotonic()?
    let _ = text.decoded(whole)
    let one = time.monotonic()? - began
    if round == 0 or pieces < apart { apart = pieces }
    if round == 0 or one < together { together = one }
    if together < apart * 6 { break }
  }
  expect(f"sixteen times as much takes about sixteen times as long: {apart} for sixteen pieces and {together} for one", together < apart * 6)?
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
  names(rig)?
  links(rig)?
  hooks(rig)?
  sizes(rig)?
  surroundings(rig)?
  outer_limits(rig)?
}
print "swarm against an untrusted environment: ok"
