use xsh_test

type Rig = {root: Path, repo: Path, vars: Map[Str]}

let source = p".".resolve()?
let prepare_tool = fp"{source}/dotfiles/base/.local/bin/worktree-prepare"
let create_tool = fp"{source}/dotfiles/base/.local/bin/worktree-create"
let xsh = applet.current_exe()?
let module_path = fp"{source}/tools/worktree-prepare/src"
let stability_adapter = r"""
use worktree_prepare

let target = Path(args[0])
target.write("data\n")?
let before = worktree_prepare.observe(target)?
match worktree_prepare.stable(before, target) {
  Ok(_) => print "untouched: stable"
  Err(_) => print "untouched: changed"
}
target.write("data\nmore\n")?
match worktree_prepare.stable(before, target) {
  Ok(_) => print "appended: stable"
  Err(worktree_prepare.PrepareError.Changed {..}) => print "appended: changed"
  Err(_) => print "appended: other"
}
"""

pure merged(vars: Map[Str], extra: Map[Str]) -> Map[Str] {
  var all = vars
  for {key, value} in extra {
    all[key] = value
  }
  all
}

proc setup(root: Path) -> Result[Rig, Error] {
  let repo = fp"{root}/repo"
  let vars: Map[Str] = {GIT_AUTHOR_NAME: "t", GIT_AUTHOR_EMAIL: "t@t", GIT_COMMITTER_NAME: "t", GIT_COMMITTER_EMAIL: "t@t",
                        HOME: root.display(), XDG_CONFIG_HOME: root.display(), GIT_CONFIG_NOSYSTEM: "1"}
  let rig = Rig(root: root, repo: repo, vars: vars)
  let _ = git(rig, "", ["init", "-q", "-b", "main", repo.display()])?
  let _ = write(rig, ".gitignore", ".work/\ncache/\n")?
  let _ = write(rig, "tracked", "base\n")?
  let _ = git(rig, repo.display(), ["add", ".gitignore", "tracked"])?
  let _ = git(rig, repo.display(), ["commit", "-qm", "base"])?
  Ok(rig)
}

proc git(rig: Rig, cwd: Str, args: List[Str]) -> Result[Str, Error] {
  let argv = if cwd.is_empty() { ["git"] + args } else { ["git", "-C", cwd] + args }
  let result = xsh_test.exec(argv, source, overlay: rig.vars)?
  xsh_test.same_int(f"{json.encode(argv)?} {result.err}", result.code, 0)?
  Ok(result.out.trim())
}

proc write(rig: Rig, name: Str, text: Str) -> Result[Path, Error] {
  let location = fp"{rig.repo}/{name}"
  location.parent().mkdir(parents: true)?
  location.write(text)?
  Ok(location)
}

proc policy(rig: Rig, text: Str) -> Result[Unit, Error] {
  let _ = write(rig, ".worktreeinclude", text)?
  let _ = git(rig, rig.repo.display(), ["add", ".gitignore", ".worktreeinclude"])?
  let _ = git(rig, rig.repo.display(), ["commit", "-qm", "policy"])?
  Ok()
}

proc worktree(rig: Rig, name: Str) -> Result[Path, Error] {
  let location = fp"{rig.repo}/.work/wt/{name}"
  let _ = git(rig, rig.repo.display(), ["worktree", "add", "-q", "-b", f"worktree-{name}", location.display(), "HEAD"])?
  Ok(location)
}

proc prepare(rig: Rig, destination: Path, args: List[Str] = [], cwd: Str = "") -> Result[xsh_test.Run, Error] {
  xsh_test.exec([prepare_tool.display(), destination.display()] + args, if cwd.is_empty() { rig.repo } else { Path(cwd) }, overlay: rig.vars, limit: 60s)
}

proc create(rig: Rig, name: Str) -> Result[xsh_test.Run, Error] {
  let request: Map[Str] = {name: name, cwd: rig.repo.display()}
  xsh_test.exec([create_tool.display()], rig.repo, overlay: rig.vars, input: json.encode(request)?, limit: 60s)
}

proc succeeded(result: xsh_test.Run) -> Result[Unit, Error] {
  xsh_test.same_int(result.err, result.code, 0)
}

proc content(location: Path, want: Str) -> Result[Unit, Error] {
  xsh_test.same(location.display(), location.read_text()?, want)
}

proc absent(location: Path) -> Result[Unit, Error] {
  xsh_test.expect(!location.exists()?, f"{location} exists")
}

proc leftover_name(relative: Str) -> Str {
  ".worktree-prepare-" + bytes.from_text(relative).sha256().hex()[0..16]
}

proc seeds_only_paths_that_are_both_ignored_and_listed(rig: Rig) -> Result[Unit, Error] {
  let _ = write(rig, ".gitignore", ".work/\nboth/\nignored-only/\nignored-file\n")?
  policy(rig, "both/\nlisted-only/\nignored-file\n")?
  let _ = write(rig, "both/f", "both\n")?
  let _ = write(rig, "ignored-only/f", "ignored-only\n")?
  let _ = write(rig, "listed-only/f", "listed-only\n")?
  let _ = write(rig, "ignored-file", "ignored\n")?
  let destination = worktree(rig, "selected")?
  succeeded(prepare(rig, destination, ["--copy-fallback", "always"])?)?
  content(fp"{destination}/both/f", "both\n")?
  content(fp"{destination}/ignored-file", "ignored\n")?
  absent(fp"{destination}/ignored-only")?
  absent(fp"{destination}/listed-only")
}

proc listed_directories_may_have_accented_names(rig: Rig) -> Result[Unit, Error] {
  let _ = write(rig, ".gitignore", ".work/\ncafé/\n")?
  policy(rig, "café/données/\n")?
  let _ = write(rig, "café/données/f", "data\n")?
  let destination = worktree(rig, "accented")?
  succeeded(prepare(rig, destination, ["--copy-fallback", "always"])?)?
  content(fp"{destination}/café/données/f", "data\n")
}

proc tracked_files_and_existing_destinations_are_never_replaced(rig: Rig) -> Result[Unit, Error] {
  let _ = write(rig, ".gitignore", ".work/\ncache/*\n!cache/keep.txt\n")?
  policy(rig, "cache/\n")?
  let _ = write(rig, "cache/keep.txt", "base\n")?
  let _ = git(rig, rig.repo.display(), ["add", "-f", "cache/keep.txt"])?
  let _ = git(rig, rig.repo.display(), ["commit", "-qm", "tracked cache file"])?
  let _ = write(rig, "cache/keep.txt", "source\n")?
  let _ = write(rig, "cache/new.bin", "new\n")?
  let _ = write(rig, "cache/existing.bin", "source\n")?
  let destination = worktree(rig, "tracked")?
  fp"{destination}/cache/existing.bin".write("keep\n")?
  let result = prepare(rig, destination, ["--copy-fallback", "always"])?
  succeeded(result)?
  content(fp"{destination}/cache/keep.txt", "base\n")?
  content(fp"{destination}/cache/new.bin", "new\n")?
  content(fp"{destination}/cache/existing.bin", "keep\n")?
  xsh_test.has("stderr", result.err, "destination exists")?
  xsh_test.has("stderr", result.err, "skipped")
}

proc other_registered_worktrees_are_not_seeded(rig: Rig) -> Result[Unit, Error] {
  let _ = write(rig, ".gitignore", ".work/\ncache/\n")?
  policy(rig, ".work/\ncache/\n")?
  let _ = write(rig, "cache/source.bin", "source\n")?
  let sibling = worktree(rig, "sibling")?
  fp"{sibling}/cache".mkdir()?
  fp"{sibling}/cache/secret.bin".write("secret\n")?
  let destination = worktree(rig, "isolated")?
  let result = prepare(rig, destination, ["--copy-fallback", "always"])?
  succeeded(result)?
  content(fp"{destination}/cache/source.bin", "source\n")?
  absent(fp"{destination}/.work")?
  xsh_test.has("stderr", result.err, "registered worktree")
}

proc interrupted_leftover_is_removed_even_when_the_destination_exists(rig: Rig) -> Result[Unit, Error] {
  policy(rig, "cache/file\n")?
  let _ = write(rig, "cache/file", "source\n")?
  let destination = worktree(rig, "retry")?
  fp"{destination}/cache".mkdir()?
  fp"{destination}/cache/file".write("keep\n")?
  let leftover = fp"{destination}/cache/{leftover_name("cache/file")}"
  leftover.write("partial\n")?
  let result = prepare(rig, destination, ["--copy-fallback", "always"])?
  succeeded(result)?
  content(fp"{destination}/cache/file", "keep\n")?
  absent(leftover)?
  xsh_test.has("stderr", result.err, "destination exists")
}

proc retry_fills_the_rest_of_a_directory(rig: Rig) -> Result[Unit, Error] {
  policy(rig, "cache/build/\n")?
  let _ = write(rig, "cache/build/a", "a\n")?
  let _ = write(rig, "cache/build/b", "b\n")?
  let destination = worktree(rig, "directory-retry")?
  fp"{destination}/cache/build".mkdir(parents: true)?
  fp"{destination}/cache/build/a".write("keep\n")?
  let leftover = fp"{destination}/cache/build/{leftover_name("cache/build/b")}"
  leftover.write("partial\n")?
  succeeded(prepare(rig, destination, ["--copy-fallback", "always"])?)?
  absent(leftover)?
  content(fp"{destination}/cache/build/a", "keep\n")?
  content(fp"{destination}/cache/build/b", "b\n")
}

proc post_checkout_runs_before_preparation(rig: Rig) -> Result[Unit, Error] {
  let _ = write(rig, ".gitignore", ".work/\ncache/\n")?
  policy(rig, "# worktree-copy-fallback: always\ncache/\n")?
  let _ = write(rig, "cache/post-checkout", "source\n")?
  xsh_test.write_exec(fp"{rig.repo}/.git/hooks/post-checkout",
                      "#!/bin/sh\ntop=$(git rev-parse --show-toplevel) || exit 0\nmkdir -p \"$top/cache\"\nprintf 'hook\\n' > \"$top/cache/post-checkout\"\n")?
  let result = create(rig, "ordered")?
  succeeded(result)?
  let lines = result.out.lines()
  let destination = Path(lines[lines.len() - 1])
  xsh_test.expect(lines == [destination.display()], f"unexpected output {json.encode(result.out)?}")?
  content(fp"{destination}/cache/post-checkout", "hook\n")?
  xsh_test.has("stderr", result.err, "destination exists")
}

proc create_resumes_an_interrupted_clean_worktree(rig: Rig) -> Result[Unit, Error] {
  policy(rig, "# worktree-copy-fallback: always\ncache/\n")?
  let _ = write(rig, "cache/file", "source\n")?
  let destination = worktree(rig, "resume")?
  let result = create(rig, "resume")?
  succeeded(result)?
  xsh_test.same("destination", result.out.trim(), destination.display())?
  xsh_test.has("stderr", result.err, "resuming interrupted worktree")?
  content(fp"{destination}/cache/file", "source\n")
}

# Git removes the worktree of an interrupted "worktree add" and keeps the branch that it made for it.
proc create_uses_the_branch_an_interrupted_run_left(rig: Rig) -> Result[Unit, Error] {
  let repo = rig.repo.display()
  let _ = git(rig, repo, ["branch", "worktree-again"])?
  succeeded(create(rig, "again")?)?
  xsh_test.same("branch", git(rig, f"{repo}/.work/wt/again", ["symbolic-ref", "--short", "HEAD"])?, "worktree-again")?
  let _ = git(rig, repo, ["branch", "worktree-ahead"])?
  let _ = git(rig, repo, ["commit", "--quiet", "--allow-empty", "-m", "later"])?
  let refused = create(rig, "ahead")?
  xsh_test.expect(refused.code != 0, "a branch at another commit was used")?
  xsh_test.has("stderr", refused.err, "already exists")
}

# A killed "git worktree add" leaves files out and the worktree locked, as another one that is still running does.
proc create_names_a_checkout_that_never_finished(rig: Rig) -> Result[Unit, Error] {
  let destination = worktree(rig, "killed")?
  let _ = git(rig, rig.repo.display(), ["worktree", "lock", "--reason", "initializing", destination.display()])?
  fp"{destination}/tracked".remove()?
  let refused = create(rig, "killed")?
  xsh_test.same_int(refused.err, refused.code, 1)?
  xsh_test.has("stderr", refused.err, f"git -C '{rig.repo}' worktree remove -f -f '{destination}'")?
  let _ = git(rig, rig.repo.display(), ["worktree", "remove", "-f", "-f", destination.display()])?
  succeeded(create(rig, "killed")?)?
  content(fp"{destination}/tracked", "base\n")
}

proc create_refuses_an_existing_worktree_with_changes(rig: Rig) -> Result[Unit, Error] {
  let destination = worktree(rig, "dirty")?
  fp"{destination}/untracked".write("x\n")?
  let result = create(rig, "dirty")?
  xsh_test.same_int("status", result.code, 1)?
  xsh_test.has("stderr", result.err, "refusing existing")?
  xsh_test.expect(destination.exists()?, "the worktree was removed")
}

proc create_refuses_an_existing_worktree_at_a_different_base(rig: Rig) -> Result[Unit, Error] {
  let destination = worktree(rig, "old")?
  let _ = write(rig, "new", "x\n")?
  let _ = git(rig, rig.repo.display(), ["add", "new"])?
  let _ = git(rig, rig.repo.display(), ["commit", "-qm", "new base"])?
  let result = create(rig, "old")?
  xsh_test.same_int("status", result.code, 1)?
  xsh_test.has("stderr", result.err, "refusing existing")?
  absent(fp"{destination}/new")
}

proc source_is_the_invoking_worktree_or_an_explicit_one(rig: Rig) -> Result[Unit, Error] {
  policy(rig, "cache/\n")?
  let _ = write(rig, "cache/primary", "primary\n")?
  let lane = worktree(rig, "source-lane")?
  fp"{lane}/cache".mkdir()?
  fp"{lane}/cache/lane".write("lane\n")?
  let first = worktree(rig, "default-source")?
  succeeded(prepare(rig, first, ["--copy-fallback", "always"])?)?
  content(fp"{first}/cache/primary", "primary\n")?
  absent(fp"{first}/cache/lane")?
  let second = worktree(rig, "explicit-source")?
  succeeded(prepare(rig, second, ["--source", lane.display(), "--copy-fallback", "always"])?)?
  content(fp"{second}/cache/lane", "lane\n")?
  absent(fp"{second}/cache/primary")?
  let third = worktree(rig, "lane-default")?
  succeeded(prepare(rig, third, ["--copy-fallback", "always"], cwd: lane.display())?)?
  content(fp"{third}/cache/lane", "lane\n")?
  absent(fp"{third}/cache/primary")?
  let same = prepare(rig, first, [], cwd: first.display())?
  xsh_test.same_int("same worktree", same.code, 1)?
  xsh_test.has("same worktree", same.err, "same worktree")?
  let nested = prepare(rig, first, ["--source", fp"{rig.repo}/cache".display()])?
  xsh_test.same_int("nested source", nested.code, 1)?
  xsh_test.has("nested source", nested.err, "not a worktree root")?
  let other = fp"{rig.root}/other"
  let _ = git(rig, "", ["init", "-q", "-b", "main", other.display()])?
  fp"{other}/.worktreeinclude".write("cache/\n")?
  fp"{other}/tracked".write("base\n")?
  let _ = git(rig, other.display(), ["add", ".worktreeinclude", "tracked"])?
  let _ = git(rig, other.display(), ["commit", "-qm", "base"])?
  let foreign = prepare(rig, first, ["--source", other.display()])?
  xsh_test.same_int("foreign source", foreign.code, 1)?
  xsh_test.has("foreign source", foreign.err, "different repositories")
}

# The report of a run that placed one file: cloned where the file system can, copied otherwise.
proc placed_one(rig: Rig, destination: Path, args: List[Str]) -> Result[Bool, Error] {
  let result = prepare(rig, destination, args)?
  succeeded(result)?
  content(fp"{destination}/cache/file", "source\n")?
  if "cloned 1 files" in result.err { return Ok(true) }
  xsh_test.has("stderr", result.err, "copied 1 files")?
  Ok(false)
}

proc copy_fallback_is_a_policy_choice(rig: Rig) -> Result[Unit, Error] {
  policy(rig, "# worktree-copy-fallback: always\ncache/file\n")?
  let _ = write(rig, "cache/file", "source\n")?
  let _ = placed_one(rig, worktree(rig, "copy-policy")?, [])?
  let never = worktree(rig, "copy-never")?
  let result = prepare(rig, never, ["--copy-fallback", "never"])?
  succeeded(result)?
  if "cloned 1 files" in result.err {
    content(fp"{never}/cache/file", "source\n")
  } else {
    absent(fp"{never}/cache/file")?
    xsh_test.has("never", result.err, "copy-on-write is unavailable")?
    xsh_test.has("never", result.err, "skipped 1")
  }
}

# tmpfs cannot clone, so a Linux run there is the fallback path whatever file system the checkout is on.
proc copy_fallback_on_a_file_system_that_cannot_clone(_rig: Rig) -> Result[Unit, Error] {
  if system.uname()?.sysname != "Linux" or !p"/dev/shm".is_dir()? { return Ok() }
  let root = fp"/dev/shm/worktree-prepare-test-{process.current_pid()?}"
  root.mkdir()?
  defer { root.remove()? }
  let rig = setup(root)?
  policy(rig, "cache/file\n")?
  let _ = write(rig, "cache/file", "source\n")?
  let skipped = prepare(rig, worktree(rig, "tmpfs-never")?, [])?
  succeeded(skipped)?
  xsh_test.has("stderr", skipped.err, "copy-on-write is unavailable")?
  xsh_test.has("stderr", skipped.err, "cloned 0 files")?
  xsh_test.expect(!placed_one(rig, worktree(rig, "tmpfs-always")?, ["--copy-fallback", "always"])?, "tmpfs cloned a file")
}

proc default_policy_does_not_duplicate_without_copy_on_write(rig: Rig) -> Result[Unit, Error] {
  policy(rig, "cache/\n")?
  let _ = write(rig, "cache/file", "data\n")?
  let destination = worktree(rig, "cow")?
  let result = prepare(rig, destination)?
  succeeded(result)?
  if "cloned 1 files" in result.err {
    content(fp"{destination}/cache/file", "data\n")?
  } else {
    xsh_test.has("stderr", result.err, "copy-on-write is unavailable")?
    absent(fp"{destination}/cache/file")?
  }
  Ok()
}

proc symlinked_destination_directory_is_not_followed(rig: Rig) -> Result[Unit, Error] {
  policy(rig, "cache/file\n")?
  let _ = write(rig, "cache/file", "data\n")?
  let destination = worktree(rig, "symlink-destination")?
  let outside = fp"{rig.root}/outside"
  outside.mkdir()?
  let linked = xsh_test.exec(["ln", "-s", outside.display(), fp"{destination}/cache".display()], source)?
  xsh_test.same_int(linked.err, linked.code, 0)?
  let result = prepare(rig, destination, ["--copy-fallback", "always"])?
  succeeded(result)?
  xsh_test.same("outside listing", xsh_test.exec(["ls", "-A", outside.display()], source)?.out, "")?
  xsh_test.has("stderr", result.err, "not a directory")
}

proc changed_source_is_detected(rig: Rig) -> Result[Unit, Error] {
  let adapter_file = fp"{rig.root}/stability.xsh"
  adapter_file.write(stability_adapter)?
  let target = fp"{rig.root}/observed"
  let result = xsh_test.exec([xsh.display(), adapter_file.display(), target.display()], source,
                             overlay: {XSH_MODULE_PATH: module_path.display()}, limit: 60s)?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("observations", result.out, "untouched: stable\nappended: changed\n")
}

proc symlinks_are_recreated_and_special_files_are_skipped(rig: Rig) -> Result[Unit, Error] {
  policy(rig, "cache/\n")?
  let _ = write(rig, "cache/regular", "data\n")?
  let linked = xsh_test.exec(["ln", "-s", "regular", fp"{rig.repo}/cache/link".display()], source)?
  xsh_test.same_int(linked.err, linked.code, 0)?
  fs.mkfifo(fp"{rig.repo}/cache/fifo", 0o644)?
  let destination = worktree(rig, "special")?
  let result = prepare(rig, destination, ["--copy-fallback", "always"])?
  succeeded(result)?
  content(fp"{destination}/cache/regular", "data\n")?
  xsh_test.expect(fp"{destination}/cache/link".is_symlink()?, "the symlink was not recreated")?
  xsh_test.same("link target", xsh_test.exec(["readlink", fp"{destination}/cache/link".display()], source)?.out.trim(), "regular")?
  absent(fp"{destination}/cache/fifo")?
  xsh_test.has("stderr", result.err, "failed 0")
}

# APFS refuses to create such a name.
proc names_that_are_not_utf8_are_reported(rig: Rig) -> Result[Unit, Error] {
  if system.uname()?.sysname == "Darwin" { return Ok() }
  policy(rig, "cache/\n")?
  let _ = write(rig, "cache/plain", "data\n")?
  let made = xsh_test.exec(["/bin/sh", "-c", "printf data > \"$(printf 'cache/bad\\377')\""], rig.repo)?
  xsh_test.same_int(made.err, made.code, 0)?
  let destination = worktree(rig, "undecodable")?
  let result = prepare(rig, destination, ["--copy-fallback", "always"])?
  succeeded(result)?
  content(fp"{destination}/cache/plain", "data\n")?
  xsh_test.has("stderr", result.err, "name is not UTF-8")?
  xsh_test.has("stderr", result.err, "skipped 1")
}

proc repeated_skip_reasons_are_aggregated(rig: Rig) -> Result[Unit, Error] {
  policy(rig, "cache/\n")?
  for index in range(5) {
    let _ = write(rig, f"cache/file-{index}", "source\n")?
  }
  let destination = worktree(rig, "aggregate")?
  fp"{destination}/cache".mkdir()?
  for index in range(5) {
    fp"{destination}/cache/file-{index}".write("destination\n")?
  }
  let result = prepare(rig, destination)?
  succeeded(result)?
  xsh_test.same_int("individual skips", result.err.split("skipped cache/file-").len() - 1, 3)?
  xsh_test.has("stderr", result.err, "skipped 5 entries: destination exists")?
  xsh_test.has("stderr", result.err, "skipped 5, failed 0")
}

proc nested_repository_directory_is_copied_without_git_metadata(rig: Rig) -> Result[Unit, Error] {
  let _ = write(rig, ".gitignore", ".work/\ncache/\nvendor/\n")?
  policy(rig, "vendor/\n")?
  let nested = fp"{rig.repo}/vendor/nested"
  nested.mkdir(parents: true)?
  let _ = git(rig, "", ["init", "-q", "-b", "main", nested.display()])?
  fp"{nested}/file".write("data\n")?
  let destination = worktree(rig, "nested")?
  let result = prepare(rig, destination, ["--copy-fallback", "always"])?
  succeeded(result)?
  content(fp"{destination}/vendor/nested/file", "data\n")?
  absent(fp"{destination}/vendor/nested/.git")?
  xsh_test.has("stderr", result.err, "repository metadata")?
  xsh_test.has("stderr", result.err, "failed 0")
}

proc old_ignored_state_is_copied_exactly(rig: Rig) -> Result[Unit, Error] {
  policy(rig, "cache/\n")?
  let original = write(rig, "cache/old", "old\n")?
  fs.set_times(original, mtime_sec: 946684800)?
  let destination = worktree(rig, "old-mtime")?
  succeeded(prepare(rig, destination, ["--copy-fallback", "always"])?)?
  let copied = fp"{destination}/cache/old"
  content(copied, "old\n")?
  xsh_test.same_int("mtime", fs.stat(copied)?.mtime_ns / 1000000000, 946684800)
}

proc policy_must_be_a_regular_file(rig: Rig) -> Result[Unit, Error] {
  fp"{rig.repo}/.worktreeinclude".mkdir()?
  let destination = worktree(rig, "policy-directory")?
  let result = prepare(rig, destination)?
  xsh_test.same_int("status", result.code, 1)?
  xsh_test.has("stderr", result.err, "is not a regular file")
}

proc conflicting_copy_directives_are_refused(rig: Rig) -> Result[Unit, Error] {
  policy(rig, "# worktree-copy-fallback: always\n# worktree-copy-fallback: never\ncache/\n")?
  let destination = worktree(rig, "conflicting")?
  let result = prepare(rig, destination)?
  xsh_test.same_int("status", result.code, 1)?
  xsh_test.has("stderr", result.err, "conflicting")
}

# A git that holds one call until the test says go, so a signal can arrive at a known point.
proc blocking_git(rig: Rig, ready: Path, go: Path) -> Result[Path, Error] {
  let real = process.which("git")?
  let bin = fp"{rig.root}/shim"
  bin.mkdir(parents: true)?
  xsh_test.write_exec(fp"{bin}/git", f"#!/bin/sh\ncase \" $* \" in\n  *\" ls-files -z --cached \"*) : > '{ready}'; while [ ! -e '{go}' ]; do sleep 0.02; done ;;\nesac\nexec '{real}' \"$@\"\n")?
  Ok(bin)
}

proc interrupt_dies_by_the_signal_and_a_rerun_resumes(rig: Rig, name: Str, number: Int) -> Result[Unit, Error] {
  policy(rig, "# worktree-copy-fallback: always\ncache/\n")?
  let _ = write(rig, "cache/a", "a\n")?
  let _ = write(rig, "cache/b", "b\n")?
  let destination = worktree(rig, f"interrupted-{name}")?
  let ready = fp"{rig.root}/ready-{name}"
  let go = fp"{rig.root}/go-{name}"
  let bin = blocking_git(rig, ready, go)?
  let overlay = merged(rig.vars, {PATH: f"{bin}:{env.get("PATH") ?? "/usr/bin:/bin"}"})
  let argv = [prepare_tool.display(), destination.display()]
  let out = fp"{rig.root}/out-{name}"
  let err = fp"{rig.root}/err-{name}"
  let child = spawn process.command_argv(argv[0], argv, cwd: rig.repo, env: {key: bytes.from_text(value) for {key, value} in overlay},
                                          stdin: p"/dev/null", stdout: out, stderr: err)?
  for _ in range(1000) {
    if ready.exists()? { break }
    time.sleep(10ms)?
  }
  xsh_test.expect(ready.exists()?, "the blocked git never ran")?
  xsh_test.send_signal(child.pid, name)?
  go.write("")?
  let status = xsh_test.reaped([child], 30s)?
  xsh_test.killed_by(name, status, number)?
  xsh_test.has("stderr", err.read_text()?, "interrupted; rerun to continue")?
  absent(fp"{destination}/cache")?
  let resumed = prepare(rig, destination)?
  succeeded(resumed)?
  content(fp"{destination}/cache/a", "a\n")?
  content(fp"{destination}/cache/b", "b\n")
}

proc primary_checkout_is_not_a_preparation_destination(rig: Rig) -> Result[Unit, Error] {
  let result = prepare(rig, rig.repo, ["--source", rig.repo.display()])?
  xsh_test.same_int("status", result.code, 1)?
  xsh_test.has("stderr", result.err, "primary checkout")
}

proc no_policy_is_silent(rig: Rig) -> Result[Unit, Error] {
  let destination = worktree(rig, "plain")?
  let result = prepare(rig, destination)?
  succeeded(result)?
  xsh_test.lacks("stderr", result.err, "worktree-prepare:")
}

proc help_names_the_policy_and_examples(rig: Rig) -> Result[Unit, Error] {
  let result = xsh_test.exec([prepare_tool.display(), "--help"], source, overlay: rig.vars)?
  succeeded(result)?
  for needle in ["Examples:", "worktree-prepare .work/wt/lane", "Ctrl-C", "Maintained by Joshua Li: https://github.com/joshuarli/usr"] {
    xsh_test.has("help", result.out, needle)?
  }
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let temp = fs.tempdir()?
  defer { temp.close()? }
  let rig = setup(temp.host_path()?.resolve()?)?
  match name {
    "seeds-only-paths-that-are-both-ignored-and-listed" => seeds_only_paths_that_are_both_ignored_and_listed(rig)
    "listed-directories-may-have-accented-names" => listed_directories_may_have_accented_names(rig)
    "tracked-files-and-existing-destinations-are-never-replaced" => tracked_files_and_existing_destinations_are_never_replaced(rig)
    "other-registered-worktrees-are-not-seeded" => other_registered_worktrees_are_not_seeded(rig)
    "interrupted-leftover-is-removed-even-when-the-destination-exists" => interrupted_leftover_is_removed_even_when_the_destination_exists(rig)
    "retry-fills-the-rest-of-a-directory" => retry_fills_the_rest_of_a_directory(rig)
    "post-checkout-runs-before-preparation" => post_checkout_runs_before_preparation(rig)
    "create-resumes-an-interrupted-clean-worktree" => create_resumes_an_interrupted_clean_worktree(rig)
    "create-uses-the-branch-an-interrupted-run-left" => create_uses_the_branch_an_interrupted_run_left(rig)
    "create-names-a-checkout-that-never-finished" => create_names_a_checkout_that_never_finished(rig)
    "create-refuses-an-existing-worktree-with-changes" => create_refuses_an_existing_worktree_with_changes(rig)
    "create-refuses-an-existing-worktree-at-a-different-base" => create_refuses_an_existing_worktree_at_a_different_base(rig)
    "source-is-the-invoking-worktree-or-an-explicit-one" => source_is_the_invoking_worktree_or_an_explicit_one(rig)
    "copy-fallback-is-a-policy-choice" => copy_fallback_is_a_policy_choice(rig)
    "copy-fallback-on-a-file-system-that-cannot-clone" => copy_fallback_on_a_file_system_that_cannot_clone(rig)
    "default-policy-does-not-duplicate-without-copy-on-write" => default_policy_does_not_duplicate_without_copy_on_write(rig)
    "symlinked-destination-directory-is-not-followed" => symlinked_destination_directory_is_not_followed(rig)
    "changed-source-is-detected" => changed_source_is_detected(rig)
    "symlinks-are-recreated-and-special-files-are-skipped" => symlinks_are_recreated_and_special_files_are_skipped(rig)
    "names-that-are-not-utf8-are-reported" => names_that_are_not_utf8_are_reported(rig)
    "repeated-skip-reasons-are-aggregated" => repeated_skip_reasons_are_aggregated(rig)
    "nested-repository-directory-is-copied-without-git-metadata" => nested_repository_directory_is_copied_without_git_metadata(rig)
    "old-ignored-state-is-copied-exactly" => old_ignored_state_is_copied_exactly(rig)
    "policy-must-be-a-regular-file" => policy_must_be_a_regular_file(rig)
    "conflicting-copy-directives-are-refused" => conflicting_copy_directives_are_refused(rig)
    "primary-checkout-is-not-a-preparation-destination" => primary_checkout_is_not_a_preparation_destination(rig)
    "interrupt-dies-by-sigint-and-a-rerun-resumes" => interrupt_dies_by_the_signal_and_a_rerun_resumes(rig, "INT", 2)
    "interrupt-dies-by-sigterm-and-a-rerun-resumes" => interrupt_dies_by_the_signal_and_a_rerun_resumes(rig, "TERM", 15)
    "no-policy-is-silent" => no_policy_is_silent(rig)
    "help-names-the-policy-and-examples" => help_names_the_policy_and_examples(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "seeds-only-paths-that-are-both-ignored-and-listed", "listed-directories-may-have-accented-names", "tracked-files-and-existing-destinations-are-never-replaced",
  "other-registered-worktrees-are-not-seeded", "interrupted-leftover-is-removed-even-when-the-destination-exists",
  "retry-fills-the-rest-of-a-directory", "post-checkout-runs-before-preparation", "create-resumes-an-interrupted-clean-worktree",
  "create-uses-the-branch-an-interrupted-run-left", "create-names-a-checkout-that-never-finished",
  "create-refuses-an-existing-worktree-with-changes", "create-refuses-an-existing-worktree-at-a-different-base",
  "source-is-the-invoking-worktree-or-an-explicit-one", "copy-fallback-is-a-policy-choice", "copy-fallback-on-a-file-system-that-cannot-clone",
  "default-policy-does-not-duplicate-without-copy-on-write", "symlinked-destination-directory-is-not-followed",
  "changed-source-is-detected", "symlinks-are-recreated-and-special-files-are-skipped",
  "names-that-are-not-utf8-are-reported", "repeated-skip-reasons-are-aggregated", "nested-repository-directory-is-copied-without-git-metadata",
  "old-ignored-state-is-copied-exactly", "policy-must-be-a-regular-file", "conflicting-copy-directives-are-refused",
  "primary-checkout-is-not-a-preparation-destination", "interrupt-dies-by-sigint-and-a-rerun-resumes",
  "interrupt-dies-by-sigterm-and-a-rerun-resumes", "no-policy-is-silent", "help-names-the-policy-and-examples",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
