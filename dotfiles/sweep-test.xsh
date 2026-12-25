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
    let settings = sweep_core.Settings(home: home, device: device, uid: user.current()?.uid, now_ms: 0, cutoff_ms: 0, dry_run: true, jobs: 2, darwin: darwin)
    let scan = sweep_core.scan_home(settings)?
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

proc run_case(name: Str) -> Result[Unit, Error] {
  let temp = fs.tempdir()?
  defer { temp.close()? }
  let s = scratch(temp.host_path()?.resolve()?)?
  match name {
    "build-caches-are-found-and-removed-in-parallel" => build_caches_are_found_and_removed_in_parallel(s)
    "recent-worktree-caches-are-removed" => recent_worktree_caches_are_removed(s)
    "macos-privacy-directories-are-skipped-only-on-macos" => macos_privacy_directories_are_skipped_only_on_macos(s)
    "git-garbage-collection" => git_garbage_collection(s)
    "gc-auto-zero-keeps-a-repository" => gc_auto_zero_keeps_a_repository(s)
    "git-checks-share-enclosing-lookups" => git_checks_share_enclosing_lookups(s)
    "unreadable-enclosing-index-protects-nested-repositories" => unreadable_enclosing_index_protects_nested_repositories(s)
    "go-build-cache-only" => go_build_cache_only(s)
    "interrupt-stops-package-cache-child" => interrupt_stops_package_cache_child(s)
    "interrupt-stops-git-gc-child" => interrupt_stops_git_gc_child(s)
    "project-cleanup" => project_cleanup(s)
    "project-cleanup-finds-system-lsof-off-path" => project_cleanup_finds_system_lsof_off_path(s)
    "second-sweep-is-refused-while-one-holds-the-home" => second_sweep_is_refused_while_one_holds_the_home(s)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "build-caches-are-found-and-removed-in-parallel", "recent-worktree-caches-are-removed",
  "macos-privacy-directories-are-skipped-only-on-macos", "git-garbage-collection", "gc-auto-zero-keeps-a-repository",
  "git-checks-share-enclosing-lookups",
  "unreadable-enclosing-index-protects-nested-repositories", "go-build-cache-only",
  "interrupt-stops-package-cache-child", "interrupt-stops-git-gc-child", "project-cleanup",
  "project-cleanup-finds-system-lsof-off-path", "second-sweep-is-refused-while-one-holds-the-home",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
