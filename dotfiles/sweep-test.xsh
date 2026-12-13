use xsh_test

type Scratch = {home: Path, tools: Path, path: Str}

let source = p".".resolve()?
let sweep = fp"{source}/dotfiles/base/.local/bin/sweep"
let python = process.which("python3")?
let digest = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
let caches = [".zig-cache", "zig-cache", "target"]
let parallel_runner = r"""
import runpy, shutil, sys, threading, time
real_time = time.time
time.time = lambda: real_time() + 8 * 86400
original_remove = shutil.rmtree
both_deleting = threading.Barrier(2, timeout=5)
def remove_together(path):
    both_deleting.wait()
    original_remove(path)
shutil.rmtree = remove_together
remove_together.avoids_symlink_attacks = original_remove.avoids_symlink_attacks
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
"""
let staging_runner = r"""
import os, runpy, shutil, sys, time
from pathlib import Path
real_time = time.time
time.time = lambda: real_time() + 31 * 86400
original_remove = shutil.rmtree
def verify_staging(path):
    path = Path(path)
    assert path.name.startswith(".node_modules-sweep-")
    assert not (path.parent / "node_modules").exists()
    print("staged", path.name)
    if os.environ.get("FAIL_SWEEP") == "1":
        (path / "file").unlink()
        raise PermissionError("fixture interrupted deletion")
    original_remove(path)
shutil.rmtree = verify_staging
verify_staging.avoids_symlink_attacks = original_remove.avoids_symlink_attacks
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
"""
let week_runner = r"""
import runpy, sys, time
real_time = time.time
time.time = lambda: real_time() + 8 * 86400
sys.argv = sys.argv[1:]
runpy.run_path(sys.argv[0], run_name="__main__")
"""
let scan_adapter = r"""
import importlib.machinery, importlib.util, json, sys
from pathlib import Path
from unittest import mock
loader = importlib.machinery.SourceFileLoader("sweep", sys.argv[1])
spec = importlib.util.spec_from_loader("sweep", loader)
module = importlib.util.module_from_spec(spec)
sys.modules["sweep"] = module
loader.exec_module(module)
home = Path(sys.argv[2])
device = home.stat().st_dev
scans = {}
for platform in ("darwin", "linux"):
    with mock.patch.object(sys, "platform", platform):
        found, _markers = module.scan_home(home, device, jobs=2)
    scans[platform] = sorted(str(candidate.path) for candidate in found)
print(json.dumps(scans))
"""
let gc_wrapper = r"""#!/usr/bin/env python3
import os, sys
args = sys.argv[1:]
if "gc" in args:
    root = args[args.index("-C") + 1]
    with open(os.environ["GC_LOG"], "a") as log:
        log.write(root + "\n")
    if root == os.environ.get("FAIL_GC"):
        print("simulated gc failure", file=sys.stderr)
        sys.exit(42)
os.execv(os.environ["REAL_GIT"], [os.environ["REAL_GIT"], *args])
"""
let blocking_gc_wrapper = r"""#!/usr/bin/env python3
import os, signal, sys, time
args = sys.argv[1:]
if "gc" in args:
    def stopped(signum, frame):
        open(os.environ["GC_STOPPED"], "w").close()
        sys.exit(0)
    signal.signal(signal.SIGTERM, stopped)
    signal.signal(signal.SIGINT, stopped)
    open(os.environ["GC_READY"], "w").close()
    while True:
        time.sleep(1)
os.execv(os.environ["REAL_GIT"], [os.environ["REAL_GIT"], *args])
"""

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
  var all: Map[Str] = {HOME: s.home.display(), PATH: s.path}
  for {key, value} in extra {
    all[key] = value
  }
  all
}

proc run_sweep(s: Scratch, args: List[Str] = [], extra: Map[Str] = {}, runner: Str = "", dir: Path = source) -> Result[xsh_test.Run, Error] {
  let argv = if runner.is_empty() { [python.display(), sweep.display()] + args } else { [python.display(), "-c", runner, sweep.display()] + args }
  xsh_test.exec(argv, dir, overlay: environment(s, extra), limit: 120s)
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
  let result = run_sweep(s, ["--jobs", "2"], {GOCACHE: "off"}, runner: parallel_runner)?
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
  let result = xsh_test.exec([python.display(), "-I", "-B", "-c", scan_adapter, sweep.display(), s.home.display()], source)?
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
  let log = fp"{s.home}/gc-log"
  let vars: Map[Str] = {GOCACHE: "off", REAL_GIT: real_git.display(), GC_LOG: log.display()}
  let preview = run_sweep(s, ["--dry-run"], vars)?
  xsh_test.same_int(preview.err, preview.code, 0)?
  let planned = planned_gc(preview.out)
  for kept in [bare, broken, outer, nested, inner] {
    xsh_test.expect(kept.display() in planned, f"{kept} is not planned")?
  }
  xsh_test.same_int("main or lane planned", count_of(planned, [main.display(), lane.display()]), 1)?
  for skipped in [fixture, separate, deep_fixture, parent, interrupted, external] {
    xsh_test.expect(skipped.display() not in planned, f"{skipped} is planned")?
  }
  xsh_test.expect(!log.exists()?, "the preview ran git gc")?
  let result = run_sweep(s, [], vars)?
  xsh_test.same_int(result.err, result.code, 0)?
  let collected = log.read_text()?.lines()
  xsh_test.same_int("collections", collected.len(), 6)?
  for kept in [bare, broken, outer, nested, inner] {
    xsh_test.expect(kept.display() in collected, f"{kept} was not collected")?
  }
  xsh_test.same_int("main or lane collected", count_of(collected, [main.display(), lane.display()]), 1)?
  for skipped in [fixture, separate, deep_fixture, parent, interrupted, hidden, library, external] {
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
  let argv = [python.display(), sweep.display()]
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
  let preview = run_sweep(s, ["--dry-run"], vars, runner: staging_runner, dir: s.tools)?
  xsh_test.same_int(preview.err, preview.code, 0)?
  xsh_test.has("stdout", preview.out, f"Would remove {stale}")?
  xsh_test.expect(fp"{stale}/file".is_file()?, "the preview removed the dependency")?
  let partial = run_sweep(s, [], with_vars(vars, xsh_test.single("FAIL_SWEEP", "1")), runner: staging_runner, dir: s.tools)?
  xsh_test.same_int(partial.err, partial.code, 1)?
  xsh_test.has("stderr", partial.err, "deletion incomplete")?
  xsh_test.expect(!stale.exists()?, "the interrupted deletion left the original in place")?
  let pending = [entry for entry in shell(f"ls -A '{s.home}/stale'")?.out.lines() if entry.starts_with(".node_modules-sweep-") and entry.ends_with(".pending")]
  xsh_test.same_int("pending staging directories", pending.len(), 1)?
  let applied = run_sweep(s, [], vars, runner: staging_runner, dir: s.tools)?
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
  for command in ["fd", "git"] {
    let found = process.which(command)?
    let _ = shell(f"ln -s '{found}' '{s.tools}/{command}'")?
  }
  let project = fp"{s.home}/project"
  project.mkdir()?
  git(["init", "-q", project.display()])?
  fp"{project}/.gitignore".write("node_modules/\n")?
  fp"{project}/package.json".write("{}")?
  fp"{project}/package-lock.json".write("{}")?
  let modules = fp"{project}/node_modules"
  modules.mkdir()?
  fp"{modules}/file".write("dependency")?
  let result = xsh_test.exec([python.display(), "-c", week_runner, sweep.display()], source,
                             overlay: {HOME: s.home.display(), PATH: f"{s.tools}:/usr/bin:/bin", GOCACHE: "off"}, limit: 120s)?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.expect(!modules.exists()?, "the unused dependency directory remains")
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
    "go-build-cache-only" => go_build_cache_only(s)
    "interrupt-stops-package-cache-child" => interrupt_stops_package_cache_child(s)
    "interrupt-stops-git-gc-child" => interrupt_stops_git_gc_child(s)
    "project-cleanup" => project_cleanup(s)
    "project-cleanup-finds-system-lsof-off-path" => project_cleanup_finds_system_lsof_off_path(s)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "build-caches-are-found-and-removed-in-parallel", "recent-worktree-caches-are-removed",
  "macos-privacy-directories-are-skipped-only-on-macos", "git-garbage-collection", "go-build-cache-only",
  "interrupt-stops-package-cache-child", "interrupt-stops-git-gc-child", "project-cleanup",
  "project-cleanup-finds-system-lsof-off-path",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
