use xsh_test

type Scratch = {home: Path, tools: Path, path: Str}

let source = p".".resolve()?
let sweep = fp"{source}/dotfiles/base/.local/bin/sweep"
let digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
let caches = [".zig-cache", "zig-cache", "target"]
let adapter = """use sweep_cli
use sweep_core

proc together(target: Path) -> Result[Unit, Error] {
  let barrier = Path(env.get("SWEEP_BARRIER") ?? "")
  fp"{barrier}/{target.name()}".write("here")?
  let marks = [row for row in fs.children(barrier)?].len()
  let wanted = (marks + 1) / 2 * 2
  for _ in range(250) {
    if [row for row in fs.children(barrier)?].len() >= wanted { return target.remove() }
    time.sleep(20ms)?
  }
  error.fail("barrier timed out")
}

proc staging(target: Path) -> Result[Unit, Error] {
  if !target.name().starts_with(".node_modules-sweep-") { return error.fail(f"unexpected staging name {target.name()}") }
  if fp"{target.parent()}/node_modules".exists()? { return error.fail("the original directory still exists") }
  print f"staged {target.name()}"
  if (env.get("FAIL_SWEEP") ?? "") == "1" {
    fp"{target}/file".remove()?
    return error.fail("fixture interrupted deletion")
  }
  target.remove()
}

proc scans(home: Path) -> Result[Str, Error] {
  let device = fs.stat(home, follow_symlinks: true)?.dev
  var found: Map[List[Str]] = {}
  for darwin in [true, false] {
    let settings = sweep_core.Settings(home: home, root: home, device: device, uid: user.current()?.uid, now_ms: 0, cutoff_ms: 0, dry_run: true, jobs: 2, darwin: darwin)
    let scan = sweep_core.scan_root(settings)?
    found[if darwin { "darwin" } else { "linux" }] = [candidate.path.display() for candidate in scan.caches |> sort-by .path]
  }
  json.encode(found)
}

let week = 8 * 86400000
let month = 31 * 86400000
let mode = args[0]
let rest = args[1..]
if mode == "week" { exit sweep_cli.execute(rest, week, sweep_core.plain_remove) }
if mode == "parallel" { exit sweep_cli.execute(rest, week, together) }
if mode == "staging" { exit sweep_cli.execute(rest, month, staging) }
match scans(Path(rest[0])) {
  Ok(text) => { print $text }
  Err(failure) => {
    eprint $failure.message
    exit 1
  }
}
"""
let gc_wrapper = """#!/bin/sh
wanted=
root=
prev=
for arg in "$@"; do
  if [ "$arg" = gc ]; then wanted=1; fi
  if [ "$prev" = -C ] && [ -z "$root" ]; then root=$arg; fi
  prev=$arg
done
if [ -n "$wanted" ]; then
  printf '%s\\n' "$root" >> "$GC_LOG"
  if [ -n "$FAIL_GC" ] && [ "$root" = "$FAIL_GC" ]; then
    echo "simulated gc failure" >&2
    exit 42
  fi
fi
exec "$REAL_GIT" "$@"
"""
let blocking_gc_wrapper = """#!/bin/sh
for arg in "$@"; do
  if [ "$arg" = gc ]; then
    trap ': > "$GC_STOPPED"; exit 0' TERM INT
    : > "$GC_READY"
    while :; do sleep 1; done
  fi
done
exec "$REAL_GIT" "$@"
"""
let branch_log_wrapper = """#!/bin/sh
printf '%s\\n' "$*" >> "$SWEEP_GIT_LOG"
for arg in "$@"; do
  if [ "$arg" = fetch ] || [ "$arg" = ls-remote ]; then
    echo "unexpected network git command: $*" >&2
    exit 43
  fi
done
exec "$REAL_GIT" "$@"
"""
let moving_branch_wrapper = """#!/bin/sh
printf '%s\\n' "$*" >> "$SWEEP_GIT_LOG"
for arg in "$@"; do
  if [ "$arg" = fetch ] || [ "$arg" = ls-remote ]; then
    echo "unexpected network git command: $*" >&2
    exit 43
  fi
done
case "$*" in
*"for-each-ref"*"refs/heads/moving"*)
  dir=
  prev=
  for arg in "$@"; do
    if [ "$prev" = -C ]; then dir=$arg; fi
    prev=$arg
  done
  "$REAL_GIT" -C "$dir" branch -f moving "$SWEEP_MOVING_OID"
  ;;
esac
exec "$REAL_GIT" "$@"
"""

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

proc host_triple() -> Result[Str, Error] {
  let host = xsh_test.exec(["uname", "-sm"], source)?.out.trim()
  match host {
    "Darwin arm64" => { Ok("aarch64-apple-darwin") }
    "Linux x86_64" => { Ok("x86_64-unknown-linux-musl") }
    else => { Ok("aarch64-unknown-linux-musl") }
  }
}

proc shell(command: Str, dir: Path = source) -> Result[xsh_test.Run, Error] {
  let result = xsh_test.exec(["sh", "-c", command], dir)?
  xsh_test.same_int(f"{command} {result.err}", result.code, 0)?
  Ok(result)
}

proc git(args: List[Str], dir: Path = source) -> Result[Unit, Error] {
  let result = xsh_test.exec(["git"] + args, dir)?
  xsh_test.same_int(f"git {json.encode(args)?} {result.err}", result.code, 0)
}

proc scratch(root: Path) -> Result[Scratch, Error] {
  let tools = fp"{root}/.bin"
  tools.mkdir()?
  let parent = shell("printf %s \"$PATH\"")?.out
  Ok(Scratch(home: root, tools: tools, path: f"{tools}:{parent}"))
}

proc environment(s: Scratch, extra: Map[Str] = {}) -> Map[Str] {
  var all: Map[Str] = {HOME: s.home.display(), PATH: s.path, SYNC_XSH_CACHE: xsh_cache()}
  for {key, value} in extra {
    all[key] = value
  }
  all
}

proc adapted(s: Scratch, mode: Str, args: List[Str]) -> Result[List[Str], Error] {
  let script = fp"{s.tools}/adapter.xsh"
  script.write(adapter)?
  Ok(["sh", fp"{source}/bootstrap/xsh-run".display(), host_triple()?, fp"{source}/bootstrap/xsh-runtime.lock".display(), script.display(), "--", mode] + args)
}

proc run_sweep(s: Scratch, args: List[Str] = [], extra: Map[Str] = {}, runner: Str = "", dir: Path = source) -> Result[xsh_test.Run, Error] {
  let argv = if runner.is_empty() { [sweep.display()] + args } else { adapted(s, runner, args)? }
  var vars = environment(s, extra)
  vars["XSH_MODULE_PATH"] = fp"{source}/tools/sweep/src".display()
  xsh_test.exec(argv, dir, overlay: vars, limit: 120s)
}

proc stub(location: Path, body: Str) -> Result[Unit, Error] {
  xsh_test.write_exec(location, body)
}

proc exists_all(label: Str, base: Path, names: List[Str], wanted: Bool) -> Result[Unit, Error] {
  for name in names {
    xsh_test.expect(fp"{base}/{name}".exists()? == wanted, f"{label}: {name} {if wanted { "was removed" } else { "remains" }}")?
  }
  Ok()
}

proc build_caches_are_found_and_removed_in_parallel(s: Scratch) -> Result[Unit, Error] {
  stub(fp"{s.tools}/lsof", "#!/bin/sh\nexit 0\n")?
  let lane = fp"{s.home}/repo/.work/wt/lane"
  let hidden = fp"{s.home}/.hidden/project"
  let library = fp"{s.home}/Library/project"
  let plain = fp"{s.home}/no-manifest"
  let ordinary = fp"{s.home}/project"
  for project in [ordinary, lane, hidden, library, plain] {
    project.mkdir(parents: true)?
    git(["init", "-q", project.display()])?
    fp"{project}/.gitignore".write(".zig-cache/\nzig-cache/\ntarget/\n")?
    if project != plain {
      fp"{project}/build.zig".write("")?
      fp"{project}/Cargo.toml".write("")?
    }
    for cache in if project != plain { caches } else { ["zig-cache", "target"] } {
      fp"{project}/{cache}".mkdir()?
    }
  }
  let barrier = fs.tempdir()?
  defer { barrier.close()? }
  let result = run_sweep(s, ["--jobs", "2"], {GOCACHE: "off", SWEEP_BARRIER: barrier.host_path()?.display()}, runner: "parallel")?
  xsh_test.same_int(result.err, result.code, 0)?
  exists_all("project", ordinary, caches, false)?
  exists_all("lane", lane, caches, false)?
  exists_all("hidden", hidden, caches, true)?
  exists_all("library", library, caches, true)?
  exists_all("no manifest", plain, ["zig-cache", "target"], true)
}

proc recent_worktree_caches_are_removed(s: Scratch) -> Result[Unit, Error] {
  stub(fp"{s.tools}/lsof", "#!/bin/sh\nexit 0\n")?
  let lane = fp"{s.home}/repo/.work/wt/lane"
  let active = fp"{s.home}/repo/active"
  for project in [lane, active] {
    project.mkdir(parents: true)?
    git(["init", "-q", project.display()])?
    fp"{project}/.gitignore".write(".zig-cache/\nzig-cache/\ntarget/\n")?
    fp"{project}/build.zig".write("")?
    fp"{project}/Cargo.toml".write("")?
    for cache in caches {
      fp"{project}/{cache}".mkdir()?
    }
  }
  let result = run_sweep(s, [], {GOCACHE: "off"})?
  xsh_test.same_int(result.err, result.code, 0)?
  exists_all("lane", lane, caches, false)?
  exists_all("active", active, caches, true)
}

proc accented_repository_is_cleaned(s: Scratch) -> Result[Unit, Error] {
  stub(fp"{s.tools}/lsof", "#!/bin/sh\nexit 0\n")?
  let project = fp"{s.home}/dépôt/.work/wt/lane"
  project.mkdir(parents: true)?
  git(["init", "-q", project.display()])?
  fp"{project}/.gitignore".write("target/\n")?
  fp"{project}/Cargo.toml".write("")?
  fp"{project}/target".mkdir()?
  let plan = run_sweep(s, ["--dry-run"], {GOCACHE: "off"})?
  xsh_test.same("planned gc", planned_gc(plan.out).join("\n"), project.display())?
  xsh_test.same_int("sweep", run_sweep(s, [], {GOCACHE: "off"})?.code, 0)?
  exists_all("accented", project, ["target"], false)
}

proc macos_privacy_directories_are_skipped_only_on_macos(s: Scratch) -> Result[Unit, Error] {
  let protected = ["Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures"]
  for name in protected + ["Projects"] {
    fp"{s.home}/{name}/project/node_modules".mkdir(parents: true)?
  }
  let nested = fp"{s.home}/Nested/Desktop/project/node_modules"
  nested.mkdir(parents: true)?
  let result = run_sweep(s, [s.home.display()], runner: "scan")?
  xsh_test.same_int(result.err, result.code, 0)?
  let scans = json.decode(result.out)?
  let on_darwin = json.get(scans, ["darwin"], []).require(List[Str])?
  let on_linux = json.get(scans, ["linux"], []).require(List[Str])?
  let ordinary = fp"{s.home}/Projects/project/node_modules".display()
  xsh_test.expect(ordinary in on_darwin, "an ordinary project is skipped on darwin")?
  xsh_test.expect(ordinary in on_linux, "an ordinary project is skipped on linux")?
  xsh_test.expect(nested.display() in on_darwin, "a nested Desktop is skipped on darwin")?
  xsh_test.expect(nested.display() in on_linux, "a nested Desktop is skipped on linux")?
  for name in protected {
    let cache = fp"{s.home}/{name}/project/node_modules".display()
    xsh_test.expect(cache not in on_darwin, f"{name} is scanned on darwin")?
    xsh_test.expect(cache in on_linux, f"{name} is skipped on linux")?
  }
  Ok()
}

proc planned_gc(output: Str) -> List[Str] {
  [line["Would run git gc in ".byte_len()..line.byte_len()] for line in output.lines() if line.starts_with("Would run git gc in ")]
}

proc count_of(paths: List[Str], members: List[Str]) -> Int {
  [entry for entry in paths if entry in members].len()
}

proc git_garbage_collection(s: Scratch) -> Result[Unit, Error] {
  let external_scratch = fs.tempdir()?
  defer { external_scratch.close()? }
  let external_root = external_scratch.host_path()?.resolve()?
  let real_git = process.which("git")?
  stub(fp"{s.tools}/git", gc_wrapper)?
  let main = fp"{s.home}/main"
  let lane = fp"{s.home}/lane"
  let bare = fp"{s.home}/bare.git"
  let broken = fp"{s.home}/broken"
  let hidden = fp"{s.home}/.hidden/repo"
  let library = fp"{s.home}/Library/repo"
  for repository in [main, broken, hidden, library] {
    repository.mkdir(parents: true)?
    git(["init", "-q", repository.display()])?
  }
  git(["init", "-q", "--bare", bare.display()])?
  git(["-C", main.display(), "-c", "user.name=fixture", "-c", "user.email=fixture@example.com", "commit", "-q", "--allow-empty", "-m", "initial"])?
  git(["-C", main.display(), "worktree", "add", "-q", lane.display()])?
  let external = fp"{s.home}/external-object-store"
  git(["init", "-q", "--separate-git-dir", f"{external_root}/gitdir", external.display()])?
  let not_a_repository = fp"{s.home}/not-a-repository"
  not_a_repository.mkdir()?
  fp"{not_a_repository}/HEAD".write("")?
  let outer = fp"{s.home}/outer"
  let fixture = fp"{outer}/:(top)fixture.git"
  let nested = fp"{outer}/nested"
  let separate = fp"{s.home}/separate"
  let tracked_gitdir = fp"{outer}/tracked-gitdir"
  let inner = fp"{outer}/inner"
  let deep_fixture = fp"{inner}/deep-fixture.git"
  let parent = fp"{outer}/parent.git"
  let interrupted = fp"{parent}/interrupted.git"
  outer.mkdir()?
  inner.mkdir()?
  git(["init", "-q", outer.display()])?
  git(["-C", outer.display(), "config", "advice.addEmbeddedRepo", "false"])?
  for bare_repository in [fixture, deep_fixture, parent, interrupted] {
    git(["init", "-q", "--bare", bare_repository.display()])?
  }
  git(["init", "-q", nested.display()])?
  git(["init", "-q", "--separate-git-dir", tracked_gitdir.display(), separate.display()])?
  git(["-C", nested.display(), "-c", "user.name=fixture", "-c", "user.email=fixture@example.com", "commit", "-q", "--allow-empty", "-m", "initial"])?
  git(["-c", "advice.addEmbeddedRepo=false", "-C", outer.display(), "add", ":(literal):(top)fixture.git", "tracked-gitdir", "inner/deep-fixture.git", "parent.git"])?
  git(["-c", "advice.addEmbeddedRepo=false", "-C", outer.display(), "add", "nested"])?
  git(["init", "-q", inner.display()])?
  let distant = fp"{s.home}/distant"
  let middle = fp"{distant}/middle"
  let distant_fixture = fp"{middle}/distant-fixture.git"
  middle.mkdir(parents: true)?
  git(["init", "-q", "--separate-git-dir", f"{external_root}/distant-gitdir", distant.display()])?
  git(["init", "-q", "--bare", distant_fixture.display()])?
  git(["-c", "advice.addEmbeddedRepo=false", "-C", distant.display(), "add", "middle/distant-fixture.git"])?
  git(["init", "-q", middle.display()])?
  let log = fp"{s.home}/gc-log"
  let vars: Map[Str] = {GOCACHE: "off", REAL_GIT: real_git.display(), GC_LOG: log.display()}
  let preview = run_sweep(s, ["--dry-run"], vars)?
  xsh_test.same_int(preview.err, preview.code, 0)?
  let planned = planned_gc(preview.out)
  for kept in [bare, broken, outer, nested, inner, middle] {
    xsh_test.expect(kept.display() in planned, f"{kept} is not planned")?
  }
  xsh_test.same_int("main or lane planned", count_of(planned, [main.display(), lane.display()]), 1)?
  for skipped in [fixture, separate, deep_fixture, parent, interrupted, external, distant, distant_fixture] {
    xsh_test.expect(skipped.display() not in planned, f"{skipped} is planned")?
  }
  xsh_test.expect(!log.exists()?, "the preview ran git gc")?
  let result = run_sweep(s, [], vars)?
  xsh_test.same_int(result.err, result.code, 0)?
  let collected = log.read_text()?.lines()
  xsh_test.same_int("collections", collected.len(), 7)?
  for kept in [bare, broken, outer, nested, inner, middle] {
    xsh_test.expect(kept.display() in collected, f"{kept} was not collected")?
  }
  xsh_test.same_int("main or lane collected", count_of(collected, [main.display(), lane.display()]), 1)?
  for skipped in [fixture, separate, deep_fixture, parent, interrupted, hidden, library, external, distant, distant_fixture] {
    xsh_test.expect(skipped.display() not in collected, f"{skipped} was collected")?
  }
  let failing = run_sweep(s, [], with_failure(vars, broken.display()))?
  xsh_test.same_int("failed collection", failing.code, 1)?
  xsh_test.has("stderr", failing.err, f"Skip {broken}: git gc failed")?
  xsh_test.has("stderr", failing.err, "simulated gc failure")
}

pure with_failure(vars: Map[Str], failing: Str) -> Map[Str] {
  var all = vars
  all["FAIL_GC"] = failing
  all
}

proc go_build_cache_only(s: Scratch) -> Result[Unit, Error] {
  match process.which("go") {
    Ok(_) => {}
    Err(_) => {
      print "SKIP Go unavailable"
      return Ok()
    }
  }
  let cache = fp"{s.home}/.go-cache"
  let build = fp"{cache}/aa"
  let fuzz = fp"{cache}/fuzz"
  let modules = fp"{s.home}/go/pkg/mod"
  for directory in [build, fuzz, modules] {
    directory.mkdir(parents: true)?
    fp"{directory}/keep".write("")?
  }
  let stale = fp"{build}/{digest}-d"
  let recent = fp"{build}/{digest}-a"
  stale.write("")?
  recent.write("")?
  let now = shell("date +%s")?.out.trim().parse_int() ?? 0
  fs.set_times(stale, mtime_sec: now - 31 * 86400)?
  fp"{cache}/README".write("This directory holds cached build artifacts from the Go build system.\n")?
  stub(fp"{s.home}/ps", "#!/bin/sh\nif [ -n \"$ACTIVE_GO\" ]; then printf \"%s /toolchain/bin/go\\n\" \"$(id -u)\"; fi\n")?
  let vars: Map[Str] = {PATH: f"{s.home}:{s.path}", GOCACHE: cache.display(), GOMODCACHE: modules.display(), ACTIVE_GO: "1"}
  let active = run_sweep(s, [], vars)?
  xsh_test.same_int(active.err, active.code, 0)?
  xsh_test.has("stdout", active.out, "Skip active Go build cache")?
  xsh_test.expect(stale.is_file()?, "the stale entry was removed while Go was active")?
  let idle = with_vars(vars, xsh_test.single("ACTIVE_GO", ""))
  let preview = run_sweep(s, ["--dry-run"], idle)?
  xsh_test.same_int(preview.err, preview.code, 0)?
  xsh_test.has("stdout", preview.out, f"Would prune 1 stale Go build cache entries at {cache}")?
  xsh_test.expect(stale.is_file()?, "the preview removed the stale entry")?
  let applied = run_sweep(s, [], idle)?
  xsh_test.same_int(applied.err, applied.code, 0)?
  xsh_test.expect(!stale.exists()?, "the stale entry remains")?
  xsh_test.expect(recent.is_file()?, "the recent entry was removed")?
  for kept in [build, fuzz, modules] {
    xsh_test.expect(fp"{kept}/keep".is_file()?, f"{kept}/keep was removed")?
  }
  Ok()
}

pure with_vars(vars: Map[Str], extra: Map[Str]) -> Map[Str] {
  var all = vars
  for {key, value} in extra {
    all[key] = value
  }
  all
}

proc interrupt_stops(s: Scratch, vars: Map[Str], ready: Path, stopped: Path) -> Result[Unit, Error] {
  let errors = fp"{s.home}/sweep-stderr"
  let overlay = environment(s, vars)
  let argv = [sweep.display()]
  let child = spawn process.command_argv(argv[0], argv, env: {key: bytes.from_text(value) for {key, value} in overlay}, stdin: p"/dev/null",
                                         stdout: p"/dev/null", stderr: errors)?
  defer { child.cancel("KILL")? }
  var seen = false
  for _ in range(250) {
    if ready.exists()? {
      seen = true
      break
    }
    time.sleep(20ms)?
  }
  xsh_test.expect(seen, "the child never became ready")?
  xsh_test.send_signal(child.pid, "TERM")?
  xsh_test.killed_by("TERM", xsh_test.reaped([child], 5s)?, 15)?
  xsh_test.has("stderr", errors.read_text()?, "Sweep interrupted")?
  xsh_test.expect(stopped.exists()?, "the child process was not stopped")
}

proc interrupt_stops_package_cache_child(s: Scratch) -> Result[Unit, Error] {
  fp"{s.home}/.npm/_cacache".mkdir(parents: true)?
  stub(fp"{s.home}/npm", "#!/bin/sh\ntrap 'touch \"$HOME/stopped\"; exit 0' TERM\ntouch \"$HOME/ready\"\nwhile :; do sleep 1; done\n")?
  interrupt_stops(s, {PATH: f"{s.home}:{s.path}"}, fp"{s.home}/ready", fp"{s.home}/stopped")
}

proc interrupt_stops_git_gc_child(s: Scratch) -> Result[Unit, Error] {
  let real_git = process.which("git")?
  let repository = fp"{s.home}/repository"
  repository.mkdir()?
  git(["init", "-q", repository.display()])?
  stub(fp"{s.tools}/git", blocking_gc_wrapper)?
  interrupt_stops(s, {GOCACHE: "off", REAL_GIT: real_git.display(), GC_READY: f"{s.home}/ready", GC_STOPPED: f"{s.home}/stopped"},
                  fp"{s.home}/ready", fp"{s.home}/stopped")
}

proc git_checks_share_enclosing_lookups(s: Scratch) -> Result[Unit, Error] {
  let real_git = process.which("git")?
  let calls = fp"{s.home}/git-calls"
  stub(fp"{s.tools}/git", "#!/bin/sh\necho call >> \"$SWEEP_CALLS\"\nexec \"$REAL_GIT\" \"$@\"\n")?
  let siblings = [fp"{s.home}/group/r{index}" for index in range(8)]
  var counts: List[Int] = []
  for present in [siblings[0..1], siblings] {
    for repository in present {
      repository.mkdir(parents: true)?
      git(["init", "-q", repository.display()])?
    }
    calls.write("")?
    let result = run_sweep(s, ["--dry-run"], {GOCACHE: "off", REAL_GIT: real_git.display(), SWEEP_CALLS: calls.display()})?
    xsh_test.same_int(result.err, result.code, 0)?
    xsh_test.same_int("planned", count_of(planned_gc(result.out), [repository.display() for repository in present]), present.len())?
    counts += [calls.read_text()?.lines().len()]
  }
  xsh_test.expect(counts[1] - counts[0] <= 7, f"{counts[0]} git calls for one repository and {counts[1]} for 8 siblings")
}

proc unreadable_enclosing_index_protects_nested_repositories(s: Scratch) -> Result[Unit, Error] {
  let outer = fp"{s.home}/outer"
  let nested = [fp"{outer}/bare.git", fp"{outer}/ordinary"]
  outer.mkdir()?
  git(["init", "-q", outer.display()])?
  git(["init", "-q", "--bare", nested[0].display()])?
  git(["init", "-q", nested[1].display()])?
  let before = planned_gc(run_sweep(s, ["--dry-run"], {GOCACHE: "off"})?.out)
  fp"{outer}/.git/index".write("not an index")?
  let after = planned_gc(run_sweep(s, ["--dry-run"], {GOCACHE: "off"})?.out)
  for repository in nested {
    xsh_test.expect(repository.display() in before, f"{repository} is not planned")?
    xsh_test.expect(repository.display() not in after, f"{repository} is planned although its enclosing index is unreadable")?
  }
  xsh_test.expect(outer.display() in after, "a repository with an unreadable index is skipped instead of reported")
}

proc project_cleanup(s: Scratch) -> Result[Unit, Error] {
  stub(fp"{s.tools}/lsof", "#!/bin/sh\nprintf \"n%s\\000\" \"$ACTIVE_PATH\"\n")?
  for name in ["stale", "active", "tracked", "unlocked", "nested-repo", "linked"] {
    let project = fp"{s.home}/{name}"
    project.mkdir()?
    git(["init", "-q", project.display()])?
    fp"{project}/.gitignore".write("node_modules/\n")?
    fp"{project}/package.json".write("{}")?
    if name != "unlocked" { fp"{project}/package-lock.json".write("{}")? }
    let modules = fp"{project}/node_modules"
    if name == "linked" {
      let _ = shell(f"ln -s '{s.home}/active/node_modules' '{modules}'")?
      continue
    }
    modules.mkdir()?
    fp"{modules}/file".write("dependency")?
    if name == "tracked" { git(["-C", project.display(), "add", "-f", "node_modules/file"])? }
    if name == "nested-repo" { git(["init", "-q", modules.display()])? }
  }
  let stale = fp"{s.home}/stale/node_modules"
  let outside = fp"{s.home}/keep.txt"
  outside.write("")?
  let _ = shell(f"ln -s '{outside}' '{stale}/link'")?
  let vars: Map[Str] = {ACTIVE_PATH: f"{s.home}/active/node_modules/file"}
  let preview = run_sweep(s, ["--dry-run"], vars, runner: "staging", dir: s.tools)?
  xsh_test.same_int(preview.err, preview.code, 0)?
  xsh_test.has("stdout", preview.out, f"Would remove {stale}")?
  xsh_test.expect(fp"{stale}/file".is_file()?, "the preview removed the dependency")?
  let partial = run_sweep(s, [], with_vars(vars, xsh_test.single("FAIL_SWEEP", "1")), runner: "staging", dir: s.tools)?
  xsh_test.same_int(partial.err, partial.code, 1)?
  xsh_test.has("stderr", partial.err, "deletion incomplete")?
  xsh_test.expect(!stale.exists()?, "the interrupted deletion left the original in place")?
  let pending = [entry for entry in shell(f"ls -A '{s.home}/stale'")?.out.lines() if entry.starts_with(".node_modules-sweep-") and entry.ends_with(".pending")]
  xsh_test.same_int("pending staging directories", pending.len(), 1)?
  let applied = run_sweep(s, [], vars, runner: "staging", dir: s.tools)?
  xsh_test.same_int(applied.err, applied.code, 0)?
  xsh_test.expect(rx"staged \.node_modules-sweep-[0-9a-f]{16}\n".matches(applied.out), f"unexpected staging output {json.encode(applied.out)?}")?
  xsh_test.expect(!stale.exists()?, "the stale dependency remains")?
  let leftovers = [entry for entry in shell(f"ls -A '{s.home}/stale'")?.out.lines() if entry.starts_with(".node_modules-sweep-")]
  xsh_test.same_int("leftover staging directories", leftovers.len(), 0)?
  xsh_test.expect(outside.is_file()?, "a symlink target outside the project was removed")?
  for name in ["active", "tracked", "unlocked", "nested-repo", "linked"] {
    xsh_test.expect(fp"{s.home}/{name}/node_modules/file".is_file()?, f"{name} dependencies were removed")?
  }
  Ok()
}

# Makes a project whose node_modules sweep may remove once it is old enough; returns that directory.
proc installed(project: Path) -> Result[Path, Error] {
  project.mkdir()?
  git(["init", "-q", project.display()])?
  fp"{project}/.gitignore".write("node_modules/\n")?
  fp"{project}/package.json".write("{}")?
  fp"{project}/package-lock.json".write("{}")?
  let modules = fp"{project}/node_modules"
  modules.mkdir()?
  fp"{modules}/file".write("dependency")?
  Ok(modules)
}

# lsof names a file after "f" and its descriptor or, on Linux, on a line of its own, and escapes what the C locale lacks.
proc open_projects_are_kept(s: Scratch) -> Result[Unit, Error] {
  let accented = installed(fp"{s.home}/caf\u{e9}")?
  let slashed = installed(fp"{s.home}/back\\slash")?
  let same_line = installed(fp"{s.home}/same line")?
  let idle = installed(fp"{s.home}/idle")?
  fp"{s.home}/names".write(f"p1\0\nn/\0\nn{s.home}/caf\\xc3\\xa9\0\nn{s.home}/back\\\\slash\0\np2\0\nfcwd\0n{s.home}/same line\0\n")?
  stub(fp"{s.tools}/lsof", f"#!/bin/sh\ncat '{s.home}/names'\n")?
  let kept = run_sweep(s, [], {GOCACHE: "off"}, runner: "week")?
  xsh_test.same_int(kept.err, kept.code, 0)?
  for modules in [accented, slashed, same_line] {
    xsh_test.has("stdout", kept.out, f"Skip active project: {modules}")?
    xsh_test.expect(modules.exists()?, f"{modules} was removed under a running program")?
  }
  xsh_test.expect(!idle.exists()?, "the unused dependency directory remains")
}

# The same with the machine's own lsof, whose output no stub can stand in for.
proc open_projects_are_kept_by_the_real_lsof(s: Scratch) -> Result[Unit, Error] {
  match process.which("lsof") {
    Ok(_) => {}
    Err(_) => {
      print "SKIP lsof unavailable"
      return Ok()
    }
  }
  let accented = installed(fp"{s.home}/caf\u{e9}")?
  let idle = installed(fp"{s.home}/idle")?
  let program = spawn process.command_argv("sleep", ["sleep", "60"], cwd: accented.parent())?
  defer { program.cancel()? }
  let result = run_sweep(s, [], {GOCACHE: "off", LC_ALL: "C"}, runner: "week")?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.expect(accented.exists()?, "dependencies were removed under a running program")?
  xsh_test.expect(!idle.exists()?, "the unused dependency directory remains")
}

proc project_cleanup_finds_system_lsof_off_path(s: Scratch) -> Result[Unit, Error] {
  if shell("uname -s")?.out.trim() != "Darwin" or !p"/usr/sbin/lsof".exists()? {
    print "SKIP macOS system lsof unavailable"
    return Ok()
  }
  let _ = shell(f"ln -s '{process.which("git")?}' '{s.tools}/git'")?
  let project = fp"{s.home}/project"
  project.mkdir()?
  git(["init", "-q", project.display()])?
  fp"{project}/.gitignore".write("node_modules/\n")?
  fp"{project}/package.json".write("{}")?
  fp"{project}/package-lock.json".write("{}")?
  let modules = fp"{project}/node_modules"
  modules.mkdir()?
  fp"{modules}/file".write("dependency")?
  let result = run_sweep(s, [], {PATH: f"{s.tools}:/usr/bin:/bin", GOCACHE: "off"}, runner: "week")?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.expect(!modules.exists()?, "the unused dependency directory remains")
}

proc second_sweep_is_refused_while_one_holds_the_home(s: Scratch) -> Result[Unit, Error] {
  let ready = fp"{s.home}/ready"
  let holder = fp"{s.tools}/holder.xsh"
  holder.write("let held = fs.lock(Path(args[0]))?\nPath(args[1]).write(\"locked\")?\ntime.sleep(60s)?\n")?
  let argv = ["sh", fp"{source}/bootstrap/xsh-run".display(), host_triple()?, fp"{source}/bootstrap/xsh-runtime.lock".display(), holder.display(), "--",
              s.home.display(), ready.display()]
  let overlay = environment(s, {})
  let child = spawn process.command_argv(argv[0], argv, env: {key: bytes.from_text(value) for {key, value} in overlay}, stdin: p"/dev/null",
                                         stdout: p"/dev/null", stderr: p"/dev/null")?
  defer { child.cancel("KILL")? }
  var seen = false
  for _ in range(250) {
    if ready.exists()? {
      seen = true
      break
    }
    time.sleep(20ms)?
  }
  xsh_test.expect(seen, "the holder never took the lock")?
  let result = run_sweep(s, ["--dry-run"], {GOCACHE: "off"})?
  xsh_test.same_int(result.err, result.code, 1)?
  xsh_test.has("stderr", result.err, f"sweep: another sweep is already using {s.home}")?
  xsh_test.expect("Scanning" not in result.err, "the refused sweep scanned the home")
}

proc directory_scope_limits_the_sweep(s: Scratch) -> Result[Unit, Error] {
  stub(fp"{s.tools}/lsof", "#!/bin/sh\nexit 0\n")?
  let in_root = fp"{s.home}/in-scope"
  let out_root = fp"{s.home}/out-scope"
  let inside = fp"{in_root}/project"
  let outside = fp"{out_root}/project"
  for project in [inside, outside] {
    project.mkdir(parents: true)?
    git(["init", "-q", project.display()])?
    fp"{project}/.gitignore".write("node_modules/\n")?
    fp"{project}/package.json".write("{}")?
    fp"{project}/package-lock.json".write("{}")?
    fp"{project}/node_modules".mkdir()?
    fp"{project}/node_modules/file".write("dependency")?
  }
  fp"{s.home}/.npm/_cacache".mkdir(parents: true)?
  fp"{s.home}/.cache/uv".mkdir(parents: true)?
  let log = fp"{s.home}/package-log"
  stub(fp"{s.tools}/npm", "#!/bin/sh\nprintf ran >> \"$SWEEP_PACKAGE_LOG\"\n")?
  stub(fp"{s.tools}/uv", "#!/bin/sh\nprintf ran >> \"$SWEEP_PACKAGE_LOG\"\n")?
  let vars: Map[Str] = {GOCACHE: "off", SWEEP_PACKAGE_LOG: log.display(), UV_CACHE_DIR: "", XDG_CACHE_HOME: ""}
  let inside_modules = fp"{inside}/node_modules"
  let outside_modules = fp"{outside}/node_modules"
  let preview = run_sweep(s, ["--dry-run", in_root.display()], vars, runner: "week")?
  xsh_test.same_int(preview.err, preview.code, 0)?
  xsh_test.has("stdout", preview.out, f"Would remove {inside_modules}")?
  xsh_test.expect(f"{outside_modules}" not in preview.out, "the preview planned the outside cache")?
  xsh_test.expect(inside.display() in planned_gc(preview.out), "the preview did not plan the inside repository")?
  xsh_test.expect(outside.display() not in planned_gc(preview.out), "the preview planned the outside repository")?
  xsh_test.expect("Would run npm cache clean" not in preview.out, "the preview planned the npm cache")?
  xsh_test.expect("Would run uv cache prune" not in preview.out, "the preview planned the uv cache")?
  xsh_test.expect(!log.exists()?, "the preview ran a package cache command")?
  let cache_root = run_sweep(s, ["--dry-run", inside_modules.display()], vars, runner: "week")?
  xsh_test.same_int(cache_root.err, cache_root.code, 0)?
  xsh_test.has("stdout", cache_root.out, f"Would remove {inside_modules}")?
  let relative = run_sweep(s, ["--dry-run", "--", "in-scope"], vars, runner: "week", dir: s.home)?
  xsh_test.same_int(relative.err, relative.code, 0)?
  xsh_test.has("stdout", relative.out, f"Would remove {inside_modules}")?
  let home_preview = run_sweep(s, ["--dry-run", s.home.display()], vars, runner: "week")?
  xsh_test.same_int(home_preview.err, home_preview.code, 0)?
  xsh_test.has("stdout", home_preview.out, "Would run npm cache clean")?
  xsh_test.has("stdout", home_preview.out, "Would run uv cache prune")?
  xsh_test.has("stdout", home_preview.out, f"Would remove {outside_modules}")?
  xsh_test.expect(outside.display() in planned_gc(home_preview.out), "the home preview did not plan the outside repository")?
  let applied = run_sweep(s, [in_root.display()], vars, runner: "week")?
  xsh_test.same_int(applied.err, applied.code, 0)?
  xsh_test.expect(!inside_modules.exists()?, "the inside dependencies remain")?
  xsh_test.expect(fp"{outside_modules}/file".is_file()?, "the outside dependencies were removed")?
  xsh_test.has("stdout", applied.out, f"Ran git gc in {inside}")?
  xsh_test.expect(f"{outside}" not in applied.out, "the scoped run touched the outside repository")?
  xsh_test.expect(!log.exists()?, "the scoped run ran a package cache command")?
  let missing = run_sweep(s, [fp"{s.home}/nope".display()], {GOCACHE: "off"})?
  xsh_test.same_int("missing directory", missing.code, 2)?
  xsh_test.has("stderr", missing.err, "sweep: error: directory does not exist:")?
  fp"{s.home}/afile".write("")?
  let file = run_sweep(s, [fp"{s.home}/afile".display()], {GOCACHE: "off"})?
  xsh_test.same_int("file as directory", file.code, 2)?
  xsh_test.has("stderr", file.err, "sweep: error: not a directory:")?
  let external = fs.tempdir()?
  defer { external.close()? }
  let external_root = external.host_path()?.resolve()?
  let outside_home = run_sweep(s, [external_root.display()], {GOCACHE: "off"})?
  xsh_test.same_int("directory outside HOME", outside_home.code, 2)?
  xsh_test.has("stderr", outside_home.err, "sweep: error: directory is outside HOME:")?
  let _ = shell(f"ln -s '{external_root.display()}' '{s.home.display()}/escape-link'")?
  let escape = run_sweep(s, [fp"{s.home}/escape-link".display()], {GOCACHE: "off"})?
  xsh_test.same_int("symlink escaping HOME", escape.code, 2)?
  xsh_test.has("stderr", escape.err, "sweep: error: directory is outside HOME:")?
  let two = run_sweep(s, [in_root.display(), out_root.display()], {GOCACHE: "off"})?
  xsh_test.same_int("two directories", two.code, 2)?
  xsh_test.has("stderr", two.err, "sweep: error: unrecognized arguments:")
}

proc gc_auto_zero_keeps_a_repository(s: Scratch) -> Result[Unit, Error] {
  let origin = fp"{s.home}/origin"
  git(["init", "-q", origin.display()])?
  git(["-C", origin.display(), "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "--allow-empty", "-m", "one"])?
  let ordinary = fp"{s.home}/ordinary.git"
  let served = fp"{s.home}/served.git"
  let included = fp"{s.home}/included.git"
  let checkout = fp"{s.home}/checkout"
  for copy in [ordinary, served, included] {
    git(["clone", "-q", "--bare", "--no-local", origin.display(), copy.display()])?
  }
  git(["clone", "-q", "--no-local", origin.display(), checkout.display()])?
  git(["-C", checkout.display(), "worktree", "add", "-q", "--detach", f"{s.home}/lane"])?
  git(["-C", ordinary.display(), "config", "gc.auto", "1"])?
  git(["-C", served.display(), "config", "gc.auto", "0"])?
  fp"{included}/owner.config".write("[gc]\n\tauto = 0\n")?
  git(["-C", included.display(), "config", "include.path", "owner.config"])?
  let config = fp"{checkout}/.git/config"
  config.write(config.read_text()? + "[GC]\n\tAuto = 0\n")?
  fp"{s.home}/.gitconfig".write("[gc]\n\tauto = 0\n")?
  let marked = [served, included, checkout]
  let listing = "find . | sort && find . -type f -exec cksum {} + | sort"
  let before = [shell(listing, dir: repository)?.out for repository in marked]
  let preview = run_sweep(s, ["--dry-run"], {GOCACHE: "off"})?
  xsh_test.same_int(preview.err, preview.code, 0)?
  let result = run_sweep(s, [], {GOCACHE: "off"})?
  xsh_test.same_int(result.err, result.code, 0)?
  for index in range(marked.len()) {
    let repository = marked[index]
    xsh_test.expect(shell(listing, dir: repository)?.out == before[index], f"{repository} changed")?
    xsh_test.has("stdout", result.out, f"Skip {repository}: gc.auto=0")?
    xsh_test.expect(repository.display() not in planned_gc(preview.out), f"{repository} is planned")?
  }
  for repository in [ordinary, origin] {
    xsh_test.expect(repository.display() in planned_gc(preview.out), f"{repository} is not planned")?
    xsh_test.has("stdout", result.out, f"Ran git gc in {repository}")?
  }
  Ok()
}

proc git_out(args: List[Str], dir: Path = source) -> Str {
  xsh_test.exec(["git"] + args, dir)?.out.trim()
}

proc has_branch(repo: Path, name: Str) -> Bool {
  xsh_test.exec(["git", "-C", repo.display(), "show-ref", "--verify", "--quiet", f"refs/heads/{name}"], source)?.code == 0
}

proc seed_origin(s: Scratch, name: Str) -> Path {
  let origin = fp"{s.home}/{name}.git"
  let seed = fp"{s.home}/.{name}-seed"
  git(["init", "-q", "--bare", "-b", "main", origin.display()])?
  git(["init", "-q", "-b", "main", seed.display()])?
  git(["-C", seed.display(), "-c", "user.name=t", "-c", "user.email=t@e", "commit", "-q", "--allow-empty", "-m", "initial"])?
  git(["-C", seed.display(), "remote", "add", "origin", origin.display()])?
  git(["-C", seed.display(), "push", "-q", "origin", "main"])?
  git(["--git-dir", origin.display(), "symbolic-ref", "HEAD", "refs/heads/main"])?
  origin
}

proc clone_of(s: Scratch, origin: Path, name: Str) -> Path {
  let repo = fp"{s.home}/{name}"
  git(["clone", "-q", "--no-local", origin.display(), repo.display()])?
  git(["-C", repo.display(), "config", "user.name", "t"])?
  git(["-C", repo.display(), "config", "user.email", "t@e"])?
  repo
}

proc branch_vars(s: Scratch, log: Path, wrapper: Str = branch_log_wrapper) -> Map[Str] {
  stub(fp"{s.tools}/git", wrapper)?
  {GOCACHE: "off", REAL_GIT: process.which("git")?.display(), SWEEP_GIT_LOG: log.display()}
}

proc calls_of(log: Path) -> List[Str] {
  if !log.exists()? { return [] }
  log.read_text()?.lines()
}

proc planned_branches(output: Str) -> List[Str] {
  let prefix = "Would delete merged local branch "
  [line.split(" in ", 1)[0].byte_slice(prefix.byte_len()) for line in output.lines() if line.starts_with(prefix)]
}

proc deleted_branches(output: Str) -> List[Str] {
  let prefix = "Deleted merged local branch "
  [line.split(" in ", 1)[0].byte_slice(prefix.byte_len()) for line in output.lines() if line.starts_with(prefix)]
}

proc merged_branches_are_consolidated_before_gc(s: Scratch) -> Result[Unit, Error] {
  let origin = seed_origin(s, "upstream")
  let repo = clone_of(s, origin, "work")
  git(["-C", repo.display(), "commit", "-q", "--allow-empty", "-m", "second"])?
  let tip = git_out(["-C", repo.display(), "rev-parse", "HEAD"])
  let parent = git_out(["-C", repo.display(), "rev-parse", "HEAD~1"])
  git(["--git-dir", fp"{repo}/.git".display(), "update-ref", "refs/remotes/origin/main", tip])?
  git(["-C", repo.display(), "branch", "merged-old", parent])?
  git(["-C", repo.display(), "branch", "merged-tip", tip])?
  git(["-C", repo.display(), "branch", "checked-out", tip])?
  let lane = fp"{repo}/.work/wt/lane"
  git(["-C", repo.display(), "worktree", "add", "-q", lane.display(), "checked-out"])?
  git(["-C", repo.display(), "worktree", "lock", lane.display()])?
  git(["-C", repo.display(), "checkout", "-q", "-b", "unmerged"])?
  git(["-C", repo.display(), "commit", "-q", "--allow-empty", "-m", "unmerged work"])?
  git(["-C", repo.display(), "checkout", "-q", "main"])?
  let log = fp"{s.home}/git-log"
  let vars = branch_vars(s, log)
  let preview = run_sweep(s, ["--dry-run"], vars)?
  xsh_test.same_int(preview.err, preview.code, 0)?
  let expected = ["refs/heads/merged-old", "refs/heads/merged-tip"]
  xsh_test.expect(planned_branches(preview.out) == expected,
                  f"preview branches differ: {json.encode(planned_branches(preview.out)?)?} vs {json.encode(expected)?}")?
  xsh_test.has("stdout", preview.out, f"Would run git gc in {repo}")?
  for name in ["merged-old", "merged-tip", "checked-out", "unmerged", "main"] {
    xsh_test.expect(has_branch(repo, name), f"dry run removed {name}")?
  }
  xsh_test.same_int("dry run deleted branches", [call for call in calls_of(log) if " branch -d " in call].len(), 0)?
  log.write("")?
  let applied = run_sweep(s, [], vars)?
  xsh_test.same_int(applied.err, applied.code, 0)?
  xsh_test.expect(deleted_branches(applied.out) == expected, "deleted branches differ")?
  for name in ["merged-old", "merged-tip"] {
    xsh_test.expect(!has_branch(repo, name), f"{name} was kept")?
  }
  for name in ["checked-out", "unmerged", "main"] {
    xsh_test.expect(has_branch(repo, name), f"{name} was removed")?
  }
  let deletions = [call for call in calls_of(log) if " branch -d " in call]
  xsh_test.same_int("batched deletions", deletions.len(), 1)?
  xsh_test.same_int("gc runs", [call for call in calls_of(log) if " gc " in call and f"-C {repo.display()}" in call].len(), 1)?
  xsh_test.expect([call for call in calls_of(log) if " fetch " in call].len() == 0, "a fetch was issued")?
  Ok()
}

proc branch_consolidation_requires_matching_default_and_clean_state(s: Scratch) -> Result[Unit, Error] {
  let origin = seed_origin(s, "upstream")
  let repo = clone_of(s, origin, "work")
  git(["-C", repo.display(), "commit", "-q", "--allow-empty", "-m", "second"])?
  let tip = git_out(["-C", repo.display(), "rev-parse", "HEAD"])
  let parent = git_out(["-C", repo.display(), "rev-parse", "HEAD~1"])
  git(["--git-dir", fp"{repo}/.git".display(), "update-ref", "refs/remotes/origin/main", tip])?
  git(["-C", repo.display(), "branch", "candidate", parent])?
  let log = fp"{s.home}/git-log"
  let vars = branch_vars(s, log)
  let head = fp"{repo}/.git/refs/remotes/origin/HEAD"
  let saved = head.read_text()?
  head.remove()?
  let missing = run_sweep(s, [], vars)?
  xsh_test.same_int(missing.err, missing.code, 0)?
  xsh_test.expect(has_branch(repo, "candidate"), "deleted without origin/HEAD")?
  head.write(saved)?
  git(["-C", repo.display(), "reset", "-q", "--hard", parent])?
  let lagging = run_sweep(s, [], vars)?
  xsh_test.same_int(lagging.err, lagging.code, 0)?
  xsh_test.expect(has_branch(repo, "candidate"), "deleted with a lagging local main")?
  git(["-C", repo.display(), "reset", "-q", "--hard", tip])?
  let tracking = fp"{repo}/.git/refs/remotes/origin/main"
  tracking.write(parent + "\n")?
  let stale = run_sweep(s, [], vars)?
  xsh_test.same_int(stale.err, stale.code, 0)?
  xsh_test.expect(has_branch(repo, "candidate"), "deleted with a rewritten remote-tracking ref")?
  tracking.write(tip + "\n")?
  fp"{repo}/.git/shallow".write(tip + "\n")?
  let shallow = run_sweep(s, [], vars)?
  xsh_test.same_int(shallow.err, shallow.code, 0)?
  xsh_test.expect(has_branch(repo, "candidate"), "deleted in a shallow repository")?
  fp"{repo}/.git/shallow".remove()?
  fp"{repo}/.git/MERGE_HEAD".write(tip + "\n")?
  let merging = run_sweep(s, [], vars)?
  xsh_test.same_int(merging.err, merging.code, 0)?
  xsh_test.expect(has_branch(repo, "candidate"), "deleted during an active merge")?
  fp"{repo}/.git/MERGE_HEAD".remove()?
  git(["-C", repo.display(), "config", "gc.auto", "0"])?
  let opted_out = run_sweep(s, [], vars)?
  xsh_test.same_int(opted_out.err, opted_out.code, 0)?
  xsh_test.expect(has_branch(repo, "candidate"), "deleted in an opted-out repository")?
  xsh_test.has("stdout", opted_out.out, f"Skip {repo}: gc.auto=0")?
  git(["-C", repo.display(), "config", "--unset", "gc.auto"])?
  let clean = run_sweep(s, [], vars)?
  xsh_test.same_int(clean.err, clean.code, 0)?
  xsh_test.expect(!has_branch(repo, "candidate"), "the eligible branch was not deleted")?
  Ok()
}

proc branch_consolidation_honors_upstream_and_concurrent_changes(s: Scratch) -> Result[Unit, Error] {
  let origin = seed_origin(s, "upstream")
  let repo = clone_of(s, origin, "work")
  git(["-C", repo.display(), "commit", "-q", "--allow-empty", "-m", "second"])?
  let tip = git_out(["-C", repo.display(), "rev-parse", "HEAD"])
  let initial = git_out(["-C", repo.display(), "rev-parse", "main~1"])
  git(["--git-dir", fp"{repo}/.git".display(), "update-ref", "refs/remotes/origin/main", tip])?
  git(["--git-dir", fp"{repo}/.git".display(), "update-ref", "refs/remotes/origin/other", initial])?
  git(["-C", repo.display(), "branch", "upstream-protected", tip])?
  git(["-C", repo.display(), "config", "branch.upstream-protected.remote", "origin"])?
  git(["-C", repo.display(), "config", "branch.upstream-protected.merge", "refs/heads/other"])?
  git(["-C", repo.display(), "branch", "moving", tip])?
  git(["-C", repo.display(), "branch", "steady", tip])?
  git(["-C", repo.display(), "branch", "gone-upstream", tip])?
  git(["-C", repo.display(), "config", "branch.gone-upstream.remote", "origin"])?
  git(["-C", repo.display(), "config", "branch.gone-upstream.merge", "refs/heads/deleted"])?
  let log = fp"{s.home}/git-log"
  let vars = with_vars(branch_vars(s, log), {SWEEP_MOVING_OID: initial})
  git(["-C", repo.display(), "checkout", "-q", "--detach", initial])?
  let behind = run_sweep(s, ["--dry-run"], vars)?
  xsh_test.same_int(behind.err, behind.code, 0)?
  xsh_test.expect(planned_branches(behind.out) == [], f"planned a branch that HEAD does not contain: {behind.out}")?
  git(["-C", repo.display(), "checkout", "-q", "main"])?
  let preview = run_sweep(s, ["--dry-run"], vars)?
  xsh_test.same_int(preview.err, preview.code, 0)?
  xsh_test.expect(planned_branches(preview.out) == ["refs/heads/gone-upstream", "refs/heads/moving", "refs/heads/steady"],
                  f"preview branches differ: {preview.out}")?
  stub(fp"{s.tools}/git", moving_branch_wrapper)?
  let result = run_sweep(s, [], vars)?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.expect(deleted_branches(result.out) == ["refs/heads/gone-upstream", "refs/heads/steady"], f"unexpected run: {result.out}")?
  xsh_test.expect(has_branch(repo, "upstream-protected"), "deleted a branch ahead of its upstream")?
  xsh_test.expect(has_branch(repo, "moving"), "deleted a branch whose tip moved during planning")?
  xsh_test.expect(!has_branch(repo, "steady"), "the safe branch was not deleted")?
  Ok()
}

proc branch_consolidation_survives_a_refused_batch(s: Scratch) -> Result[Unit, Error] {
  let origin = seed_origin(s, "upstream")
  let repo = clone_of(s, origin, "work")
  git(["-C", repo.display(), "branch", "locked"])?
  git(["-C", repo.display(), "branch", "steady"])?
  let vars = branch_vars(s, fp"{s.home}/git-log")
  fp"{repo}/.git/refs/heads/locked.lock".write("")?
  let result = run_sweep(s, [], vars)?
  xsh_test.same_int(result.err, result.code, 1)?
  xsh_test.has("stderr", result.err, f"Skip {repo}: git branch -d refused")?
  xsh_test.expect(has_branch(repo, "locked"), "deleted a branch git refused to delete")?
  for name in ["locked", "steady"] {
    xsh_test.expect(has_branch(repo, name) == (f"refs/heads/{name}" not in deleted_branches(result.out)), f"{name} is misreported: {result.out}")?
  }
  xsh_test.has("stdout", result.out, f"Ran git gc in {repo}")
}

proc branch_consolidation_covers_bare_detached_and_linked_worktrees(s: Scratch) -> Result[Unit, Error] {
  let origin = seed_origin(s, "upstream")
  let work = clone_of(s, origin, "work")
  git(["-C", work.display(), "commit", "-q", "--allow-empty", "-m", "second"])?
  let tip = git_out(["-C", work.display(), "rev-parse", "HEAD"])
  let parent = git_out(["-C", work.display(), "rev-parse", "HEAD~1"])
  git(["--git-dir", fp"{work}/.git".display(), "update-ref", "refs/remotes/origin/main", tip])?
  git(["-C", work.display(), "branch", "old", parent])?
  git(["-C", work.display(), "checkout", "-q", "--detach"])?
  let lane = fp"{work}/.work/wt/lane"
  git(["-C", work.display(), "worktree", "add", "-q", "--detach", lane.display()])?
  let bare = fp"{s.home}/bare.git"
  git(["clone", "-q", "--bare", "--no-local", origin.display(), bare.display()])?
  git(["--git-dir", bare.display(), "symbolic-ref", "refs/remotes/origin/HEAD", "refs/remotes/origin/main"])?
  git(["--git-dir", bare.display(), "update-ref", "refs/remotes/origin/main", "refs/heads/main"])?
  git(["--git-dir", bare.display(), "branch", "old", "main"])?
  let log = fp"{s.home}/git-log"
  let vars = branch_vars(s, log)
  let preview = run_sweep(s, ["--dry-run"], vars)?
  xsh_test.same_int(preview.err, preview.code, 0)?
  xsh_test.expect((planned_branches(preview.out) |> sort-by .) ==
                  ["refs/heads/old", "refs/heads/old"],
                  f"preview branches differ: {json.encode(planned_branches(preview.out)?)?}")?
  let applied = run_sweep(s, [], vars)?
  xsh_test.same_int(applied.err, applied.code, 0)?
  xsh_test.expect((deleted_branches(applied.out) |> sort-by .) == ["refs/heads/old", "refs/heads/old"], "deleted branches differ")?
  let calls = calls_of(log)
  xsh_test.same_int("one deletion batch per common directory", [call for call in calls if " branch -d " in call].len(), 2)?
  xsh_test.same_int("one gc for linked worktrees",
                    [call for call in calls if " gc " in call and (f"-C {work.display()}" in call or f"-C {lane.display()}" in call)].len(), 1)?
  Ok()
}

pure planning_calls(calls: List[Str]) -> Int {
  [call for call in calls if " branch -d " not in call and " gc " not in call and " config " not in call and
   "refs/heads/merged-" not in call].len()
}

proc branch_consolidation_planning_is_constant_in_branch_count(s: Scratch) -> Result[Unit, Error] {
  let origin = seed_origin(s, "upstream")
  let repo = clone_of(s, origin, "work")
  let log = fp"{s.home}/git-log"
  let vars = branch_vars(s, log)
  let plain = run_sweep(s, [], vars)?
  xsh_test.same_int(plain.err, plain.code, 0)?
  xsh_test.same_int("planning calls with only a default branch", [call for call in calls_of(log) if "for-each-ref" in call or "worktree" in call].len(), 0)?
  log.write("")?
  git(["-C", repo.display(), "branch", "merged-one"])?
  git(["-C", repo.display(), "pack-refs", "--all"])?
  let single = run_sweep(s, [], vars)?
  xsh_test.same_int(single.err, single.code, 0)?
  xsh_test.expect(deleted_branches(single.out) == ["refs/heads/merged-one"], "a packed branch was not deleted")?
  let baseline = planning_calls(calls_of(log))
  git(["-C", repo.display(), "commit", "-q", "--allow-empty", "-m", "second"])?
  let tip = git_out(["-C", repo.display(), "rev-parse", "HEAD"])
  git(["--git-dir", fp"{repo}/.git".display(), "update-ref", "refs/remotes/origin/main", tip])?
  let _ = shell(f"cd '{repo}' && for i in $(seq -w 0 99); do git branch \"merged-$i\" '{tip}'; done")
  log.write("")?
  let heavy = run_sweep(s, [], vars)?
  xsh_test.same_int(heavy.err, heavy.code, 0)?
  xsh_test.same_int("100 branches removed", deleted_branches(heavy.out).len(), 100)?
  let calls = calls_of(log)
  let planning = planning_calls(calls)
  let deletions = [call for call in calls if " branch -d " in call].len()
  xsh_test.same_int("planning calls do not grow with branch count", planning, baseline)?
  xsh_test.same_int("bounded deletion calls", deletions, 1)?
  Ok()
}

proc help_names_the_maintainer(s: Scratch) -> Result[Unit, Error] {
  let result = xsh_test.exec([sweep.display(), "--help"], s.home, overlay: {HOME: s.home.display()})?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.has("help", result.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr\n")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let temp = fs.tempdir()?
  defer { temp.close()? }
  let s = scratch(temp.host_path()?.resolve()?)?
  match name {
    "build-caches-are-found-and-removed-in-parallel" => build_caches_are_found_and_removed_in_parallel(s)
    "recent-worktree-caches-are-removed" => recent_worktree_caches_are_removed(s)
    "accented-repository-is-cleaned" => accented_repository_is_cleaned(s)
    "macos-privacy-directories-are-skipped-only-on-macos" => macos_privacy_directories_are_skipped_only_on_macos(s)
    "git-garbage-collection" => git_garbage_collection(s)
    "gc-auto-zero-keeps-a-repository" => gc_auto_zero_keeps_a_repository(s)
    "git-checks-share-enclosing-lookups" => git_checks_share_enclosing_lookups(s)
    "unreadable-enclosing-index-protects-nested-repositories" => unreadable_enclosing_index_protects_nested_repositories(s)
    "go-build-cache-only" => go_build_cache_only(s)
    "interrupt-stops-package-cache-child" => interrupt_stops_package_cache_child(s)
    "interrupt-stops-git-gc-child" => interrupt_stops_git_gc_child(s)
    "project-cleanup" => project_cleanup(s)
    "help-names-the-maintainer" => help_names_the_maintainer(s)
    "open-projects-are-kept" => open_projects_are_kept(s)
    "open-projects-are-kept-by-the-real-lsof" => open_projects_are_kept_by_the_real_lsof(s)
    "project-cleanup-finds-system-lsof-off-path" => project_cleanup_finds_system_lsof_off_path(s)
    "second-sweep-is-refused-while-one-holds-the-home" => second_sweep_is_refused_while_one_holds_the_home(s)
    "directory-scope-limits-the-sweep" => directory_scope_limits_the_sweep(s)
    "merged-branches-are-consolidated-before-gc" => merged_branches_are_consolidated_before_gc(s)
    "branch-consolidation-requires-matching-default-and-clean-state" => branch_consolidation_requires_matching_default_and_clean_state(s)
    "branch-consolidation-honors-upstream-and-concurrent-changes" => branch_consolidation_honors_upstream_and_concurrent_changes(s)
    "branch-consolidation-survives-a-refused-batch" => branch_consolidation_survives_a_refused_batch(s)
    "branch-consolidation-covers-bare-detached-and-linked-worktrees" => branch_consolidation_covers_bare_detached_and_linked_worktrees(s)
    "branch-consolidation-planning-is-constant-in-branch-count" => branch_consolidation_planning_is_constant_in_branch_count(s)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "help-names-the-maintainer",
  "build-caches-are-found-and-removed-in-parallel", "recent-worktree-caches-are-removed", "accented-repository-is-cleaned",
  "macos-privacy-directories-are-skipped-only-on-macos", "git-garbage-collection", "gc-auto-zero-keeps-a-repository",
  "git-checks-share-enclosing-lookups",
  "unreadable-enclosing-index-protects-nested-repositories", "go-build-cache-only",
  "interrupt-stops-package-cache-child", "interrupt-stops-git-gc-child", "project-cleanup",
  "open-projects-are-kept", "open-projects-are-kept-by-the-real-lsof",
  "project-cleanup-finds-system-lsof-off-path", "second-sweep-is-refused-while-one-holds-the-home",
  "directory-scope-limits-the-sweep",
  "merged-branches-are-consolidated-before-gc", "branch-consolidation-requires-matching-default-and-clean-state",
  "branch-consolidation-honors-upstream-and-concurrent-changes", "branch-consolidation-covers-bare-detached-and-linked-worktrees",
  "branch-consolidation-planning-is-constant-in-branch-count", "branch-consolidation-survives-a-refused-batch",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
