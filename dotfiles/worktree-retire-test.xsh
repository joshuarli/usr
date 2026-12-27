use xsh_test

type Rig = {root: Path, repo: Path, vars: Map[Str], search: Str}
type Lanes = {lane: Path, integration: Path}
type Variant = {name: Str, managed: Bool, override: Bool}
type Probe = {into: Str, reason: Str}
type Dangling = {name: Str, gitfile: Str}

let source = p".".resolve()?
let tool = fp"{source}/dotfiles/base/.local/bin/worktree-retire"
let create_tool = fp"{source}/dotfiles/base/.local/bin/worktree-create"
let ambient = ["USR_NATIVE_PARENT", "USR_DEVIN_NATIVE", "DEVIN_SESSION_ID", "AI_AGENT", "USR_DELEGATION"]
let footer = "Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"
let foreign_adapter = """use worktree_retire

proc facts() -> Result[Str, Error] {
  let own = user.current()?.uid
  let checkout = args[0]
  let repo = Path(args[1])
  let outcome = worktree_retire.retire_lane(checkout, "main", true, false, repo, own + 1)
  let kept = match outcome {
    Ok(_) => { {kept: false, message: "", own: own} }
    Err(failure) => { {kept: true, message: failure.message, own: own} }
  }
  Ok(json.encode(kept)?)
}

match facts() {
  Ok(text) => { print $text }
  Err(failure) => {
    eprint $failure.message
    exit 1
  }
}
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

pure merged(vars: Map[Str], extra: Map[Str]) -> Map[Str] {
  var all = vars
  for {key, value} in extra {
    all[key] = value
  }
  all
}

proc cmd(argv: List[Str]) -> Result[Str, Error] {
  let result = xsh_test.exec(argv, source)?
  xsh_test.same_int(f"{json.encode(argv)?} {result.err}", result.code, 0)?
  Ok(result.out)
}

proc setup(root: Path) -> Result[Rig, Error] {
  let repo = fp"{root}/repo"
  let vars: Map[Str] = {GIT_AUTHOR_NAME: "t", GIT_AUTHOR_EMAIL: "t@t", GIT_COMMITTER_NAME: "t", GIT_COMMITTER_EMAIL: "t@t",
                        HOME: root.display(), XDG_CONFIG_HOME: root.display(), SYNC_XSH_CACHE: xsh_cache()}
  let parent = xsh_test.exec(["sh", "-c", "printf %s \"$PATH\""], source)?.out
  let rig = Rig(root: root, repo: repo, vars: vars, search: parent)
  let _ = git(rig, source, ["init", "-q", "-b", "main", repo.display()])?
  fp"{repo}/.gitignore".write("build/\n")?
  commit(rig, repo, "tracked", "base\n")?
  Ok(rig)
}

proc git(rig: Rig, cwd: Path, args: List[Str]) -> Result[Str, Error] {
  let argv = ["git", "-C", cwd.display()] + args
  let result = xsh_test.exec(argv, source, overlay: rig.vars)?
  xsh_test.same_int(f"{json.encode(argv)?} {result.err}", result.code, 0)?
  Ok(result.out.trim())
}

proc gitr(rig: Rig, args: List[Str]) -> Result[Str, Error] {
  git(rig, rig.repo, args)
}

proc commit(rig: Rig, cwd: Path, name: Str, text: Str) -> Result[Unit, Error] {
  fp"{cwd}/{name}".write(text)?
  let _ = git(rig, cwd, ["add", "-A"])?
  let _ = git(rig, cwd, ["commit", "-q", "-m", name])?
  Ok()
}

proc lane(rig: Rig, name: Str) -> Result[Path, Error] {
  let location = fp"{rig.repo}/.work/wt/{name}"
  let _ = gitr(rig, ["worktree", "add", "-q", "-b", name, location.display()])?
  Ok(location)
}

proc invoke(rig: Rig, tail: List[Str], cwd: Path, markers: Str = "", vars: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  let words = [word for word in markers.split("|") if !word.is_empty()]
  let argv = ["/usr/bin/env"] + words + [tool.display()] + tail
  xsh_test.exec(argv, cwd, overlay: merged(rig.vars, vars), drop: ambient, limit: 120s)
}

proc retire(rig: Rig, checkout: Path, extra: List[Str] = []) -> Result[xsh_test.Run, Error] {
  invoke(rig, [checkout.display(), "--into", "main"] + extra, source)
}

proc retire_from(rig: Rig, checkout: Path, into: Str, cwd: Path, extra: List[Str] = []) -> Result[xsh_test.Run, Error] {
  invoke(rig, [checkout.display(), "--into", into] + extra, cwd)
}

proc create(rig: Rig, name: Str, cwd: Path, vars: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  let request: Map[Str] = {name: name, cwd: cwd.display()}
  xsh_test.exec([create_tool.display()], source, overlay: merged(rig.vars, vars), input: json.encode(request)?, limit: 120s)
}

proc integration_lane(rig: Rig, name: Str) -> Result[Lanes, Error] {
  let checkout = lane(rig, name)?
  commit(rig, checkout, "feature", "x\n")?
  let _ = gitr(rig, ["branch", f"{name}-integration", "main"])?
  let integration = fp"{rig.repo}/.work/wt/{name}-integration"
  let _ = gitr(rig, ["worktree", "add", "-q", integration.display(), f"{name}-integration"])?
  let _ = git(rig, integration, ["merge", "-q", "--ff-only", name])?
  Ok(Lanes(lane: checkout, integration: integration))
}

proc branches(rig: Rig) -> Result[List[Str], Error] {
  Ok(gitr(rig, ["branch", "--format=%(refname:short)"])?.split("\n"))
}

proc registered(rig: Rig, checkout: Path) -> Result[Bool, Error] {
  Ok(checkout.display() in gitr(rig, ["worktree", "list", "--porcelain"])?)
}

proc ok(result: xsh_test.Run) -> Result[Unit, Error] {
  xsh_test.same_int(result.err, result.code, 0)
}

proc kept(result: xsh_test.Run, reason: Str) -> Result[Unit, Error] {
  xsh_test.same_int(result.out + result.err, result.code, 1)?
  xsh_test.has("stderr", result.err, reason)
}

proc present(checkout: Path, label: Str) -> Result[Unit, Error] {
  xsh_test.expect(checkout.exists()?, f"{label} {checkout} is missing")
}

proc absent(checkout: Path, label: Str) -> Result[Unit, Error] {
  xsh_test.expect(!checkout.exists()?, f"{label} {checkout} exists")
}

proc listed(rig: Rig, names: List[Str], name: Str, want: Bool) -> Result[Unit, Error] {
  xsh_test.expect(name in names == want, f"branch {name} presence is not {want}: {json.encode(names)?}")
}

proc is_root() -> Result[Bool, Error] {
  Ok(cmd(["id", "-u"])?.trim() == "0")
}

proc lease_for(rig: Rig, checkout: Path) -> Path {
  fp"{rig.repo}/.work/worker-bridge/.active-worktree-{bytes.from_text(checkout.display()).sha256().hex()}"
}

proc owner_text(checkout: Path, session: Str) -> Str {
  "{\"version\": 1, \"cwd\": \"" + checkout.display() + "\", \"session_id\": \"" + session + "\"}"
}

proc creation_uses_invoking_worktree_head(rig: Rig) -> Result[Unit, Error] {
  let campaign = lane(rig, "campaign")?
  commit(rig, campaign, "campaign-only", "campaign revision\n")?
  commit(rig, rig.repo, "main-only", "main revision\n")?
  let created = create(rig, "created", campaign)?
  ok(created)?
  let lines = created.out.trim().lines()
  let checkout = Path(lines[lines.len() - 1])
  xsh_test.same("HEAD", git(rig, checkout, ["rev-parse", "HEAD"])?, git(rig, campaign, ["rev-parse", "HEAD"])?)?
  present(fp"{checkout}/campaign-only", "campaign file")?
  absent(fp"{checkout}/main-only", "main file")
}

proc creation_prefers_managed_git_and_respects_cow_opt_out(rig: Rig) -> Result[Unit, Error] {
  let git_home = fp"{rig.root}/managed git"
  let managed = fp"{git_home}/current/bin/git"
  managed.parent().mkdir(parents: true)?
  xsh_test.write_exec(managed, "#!/bin/sh\nprintf \"%s\\n\" \"$@\" >> \"$GIT_ARG_LOG\"\nexec \"$SYSTEM_GIT\" \"$@\"\n")?
  let log = fp"{rig.root}/git-args"
  let system_git = process.which("git")?.display()
  let vars: Map[Str] = {GIT_HOME: git_home.display(), GIT_ARG_LOG: log.display(), SYSTEM_GIT: system_git}
  for variant in [Variant(name: "default", managed: true, override: true), Variant(name: "opt-out", managed: true, override: false),
                  Variant(name: "promisor", managed: false, override: false)] {
    if variant.name == "opt-out" {
      let _ = gitr(rig, ["config", "worktree.cow", "false"])?
    } else if variant.name == "promisor" {
      let _ = gitr(rig, ["config", "remote.origin.promisor", "true"])?
    }
    log.write("")?
    let dest = fp"{rig.repo}/.work/wt/{variant.name}"
    absent(dest, variant.name)?
    let result = create(rig, variant.name, rig.repo, vars)?
    ok(result)?
    xsh_test.same(variant.name, result.out.trim(), dest.display())?
    let args = log.read_text()?.lines()
    xsh_test.expect(dest.display() in args == variant.managed, f"{variant.name}: managed git use is not {variant.managed}: {json.encode(args)?}")?
    xsh_test.expect("worktree.cow=true" in args == variant.override, f"{variant.name}: cow override is not {variant.override}")?
    xsh_test.same(variant.name, fp"{dest}/tracked".read_text()?, "base\n")?
  }
  Ok()
}

proc creation_establishes_exclude_after_missing_newline_and_negation(rig: Rig) -> Result[Unit, Error] {
  let exclude = fp"{rig.repo}/.git/info/exclude"
  exclude.write("scratch-pattern")?
  ok(create(rig, "no-newline", rig.repo)?)?
  xsh_test.same("ignored", gitr(rig, ["check-ignore", ".work/"])?, ".work/")?
  exclude.write("/.work/\n!/.work/\n")?
  ok(create(rig, "negated", rig.repo)?)?
  xsh_test.same("ignored", gitr(rig, ["check-ignore", ".work/"])?, ".work/")
}

proc creation_refuses_symlinked_managed_directories(rig: Rig) -> Result[Unit, Error] {
  let outside = fp"{rig.root}/outside"
  outside.mkdir()?
  let work = fp"{rig.repo}/.work"
  let _ = cmd(["ln", "-s", outside.display(), work.display()])?
  let first = create(rig, "unsafe", rig.repo)?
  kept(first, "symlinked")?
  xsh_test.same("outside", cmd(["ls", "-A", outside.display()])?, "")?
  let _ = cmd(["rm", work.display()])?
  work.mkdir()?
  let _ = cmd(["ln", "-s", outside.display(), fp"{work}/wt".display()])?
  let second = create(rig, "unsafe", rig.repo)?
  kept(second, "symlinked")?
  xsh_test.same("outside", cmd(["ls", "-A", outside.display()])?, "")
}

proc integration_head_retires_lane_and_deletes_its_branch(rig: Rig) -> Result[Unit, Error] {
  let lanes = integration_lane(rig, "lane")?
  let result = retire_from(rig, lanes.lane, "HEAD", lanes.integration)?
  ok(result)?
  absent(lanes.lane, "lane")?
  listed(rig, branches(rig)?, "lane", false)?
  xsh_test.has("stdout", result.out, "deleted branch lane")
}

proc integration_head_dry_run_reports_would_remove(rig: Rig) -> Result[Unit, Error] {
  let lanes = integration_lane(rig, "dried")?
  let result = retire_from(rig, lanes.lane, "HEAD", lanes.integration, ["--dry-run"])?
  ok(result)?
  xsh_test.has("stdout", result.out, "would remove")?
  present(lanes.lane, "lane")
}

proc explicit_integration_sha_retires_and_deletes_branch_from_older_main(rig: Rig) -> Result[Unit, Error] {
  let lanes = integration_lane(rig, "explicit")?
  let sha = git(rig, lanes.integration, ["rev-parse", "HEAD"])?
  xsh_test.expect(sha != gitr(rig, ["rev-parse", "main"])?, "main already holds the integration revision")?
  let result = retire_from(rig, lanes.lane, sha, rig.repo)?
  ok(result)?
  absent(lanes.lane, "lane")?
  listed(rig, branches(rig)?, "explicit", false)?
  xsh_test.has("stdout", result.out, "deleted branch explicit")
}

proc merged_lane_is_removed_with_its_branch(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "merged")?
  commit(rig, checkout, "feature", "x\n")?
  let _ = gitr(rig, ["merge", "-q", "--ff-only", "merged"])?
  ok(retire(rig, checkout)?)?
  absent(checkout, "lane")?
  listed(rig, branches(rig)?, "merged", false)
}

proc lane_of_a_repository_with_an_accented_name_is_removed(rig: Rig) -> Result[Unit, Error] {
  let accented = Rig(root: rig.root, repo: fp"{rig.root}/dépôt", vars: rig.vars, search: rig.search)
  let _ = git(rig, source, ["clone", "-q", rig.repo.display(), accented.repo.display()])?
  let checkout = lane(accented, "merged")?
  ok(retire(accented, checkout)?)?
  absent(checkout, "lane")
}

proc cherry_picked_lane_is_removed_but_branch_kept(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "squashed")?
  commit(rig, checkout, "feature", "x\n")?
  commit(rig, rig.repo, "other", "y\n")?
  let _ = gitr(rig, ["cherry-pick", "squashed"])?
  let result = retire(rig, checkout)?
  ok(result)?
  absent(checkout, "lane")?
  listed(rig, branches(rig)?, "squashed", true)?
  xsh_test.has("stdout", result.out, "kept branch squashed")
}

proc multi_commit_squash_retires_only_checkout(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "squash")?
  commit(rig, checkout, "feature", "first draft\n")?
  commit(rig, checkout, "feature", "finished\n")?
  commit(rig, checkout, "second", "second file\n")?
  commit(rig, rig.repo, "unrelated", "destination-only\n")?
  let _ = gitr(rig, ["merge", "--squash", "squash"])?
  let _ = gitr(rig, ["commit", "-qm", "integrate lane in one commit"])?
  let result = retire(rig, checkout)?
  ok(result)?
  xsh_test.has("stdout", result.out, "patch-equivalent")?
  absent(checkout, "lane")?
  listed(rig, branches(rig)?, "squash", true)
}

proc reverted_or_overwritten_patch_does_not_integrate_lane(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "overwritten")?
  commit(rig, checkout, "tracked", "lane version\n")?
  commit(rig, rig.repo, "other", "keep main divergent\n")?
  let _ = gitr(rig, ["cherry-pick", "overwritten"])?
  for text in ["base\n", "different version\n"] {
    commit(rig, rig.repo, "tracked", text)?
    kept(retire(rig, checkout)?, "not integrated")?
    present(checkout, "lane")?
  }
  Ok()
}

proc net_empty_lane_requires_ancestry(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "empty")?
  commit(rig, checkout, "tracked", "temporary\n")?
  commit(rig, checkout, "tracked", "base\n")?
  kept(retire(rig, checkout)?, "not integrated")?
  present(checkout, "lane")
}

proc cannot_retire_the_current_checkout_into_head(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "current")?
  fp"{checkout}/nested".mkdir()?
  kept(retire_from(rig, checkout, "HEAD", fp"{checkout}/nested")?, "current directory")?
  present(checkout, "lane")?
  listed(rig, branches(rig)?, "current", true)
}

proc own_branch_or_unique_sha_cannot_be_the_integration_target(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "sole")?
  commit(rig, checkout, "tracked", "only lane\n")?
  let head = git(rig, checkout, ["rev-parse", "HEAD"])?
  let _ = gitr(rig, ["symbolic-ref", "refs/remotes/example/HEAD", "refs/heads/sole"])?
  for probe in [Probe(into: "sole", reason: "own branch"), Probe(into: head, reason: "no surviving ref"),
                Probe(into: "refs/remotes/example/HEAD", reason: "own branch")] {
    kept(retire_from(rig, checkout, probe.into, rig.repo)?, probe.reason)?
    present(checkout, "lane")?
    xsh_test.same("sole", gitr(rig, ["rev-parse", "sole"])?, head)?
  }
  Ok()
}

proc detached_integration_checkout_survives_with_lane_branch(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "lane")?
  commit(rig, checkout, "feature", "x\n")?
  let integration = fp"{rig.repo}/.work/wt/detached"
  let _ = gitr(rig, ["worktree", "add", "-q", "--detach", integration.display(), "lane"])?
  let result = retire_from(rig, checkout, "HEAD", integration)?
  ok(result)?
  absent(checkout, "lane")?
  present(integration, "integration checkout")?
  xsh_test.has("stdout", result.out, "kept branch lane (no surviving integration ref)")
}

proc another_detached_checkout_cannot_anchor_detached_lane_history(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "lane")?
  let _ = git(rig, checkout, ["checkout", "--detach"])?
  commit(rig, checkout, "feature", "x\n")?
  let head = git(rig, checkout, ["rev-parse", "HEAD"])?
  let integration = fp"{rig.repo}/.work/wt/detached"
  let _ = gitr(rig, ["worktree", "add", "-q", "--detach", integration.display(), head])?
  kept(retire_from(rig, checkout, "HEAD", integration)?, "detached HEAD")?
  present(checkout, "lane")
}

proc rebased_detached_lane(rig: Rig, name: Str) -> Result[Path, Error] {
  let branch = lane(rig, name)?
  commit(rig, branch, "feature", "x\n")?
  let old_head = git(rig, branch, ["rev-parse", "HEAD"])?
  let checkout = fp"{rig.repo}/.work/wt/review-{name}"
  let _ = gitr(rig, ["worktree", "add", "-q", "--detach", checkout.display(), old_head])?
  commit(rig, rig.repo, "other", "y\n")?
  let _ = git(rig, branch, ["rebase", "main"])?
  xsh_test.expect(git(rig, branch, ["rev-parse", "HEAD"])? != old_head, "the rebase did not rewrite the lane commit")?
  Ok(checkout)
}

proc detached_lane_orphaned_by_rebase_retires(rig: Rig) -> Result[Unit, Error] {
  let checkout = rebased_detached_lane(rig, "rebased")?
  let rewritten = gitr(rig, ["rev-parse", "rebased"])?
  let result = retire_from(rig, checkout, rewritten, rig.repo, ["--discard-ignored"])?
  ok(result)?
  absent(checkout, "detached lane")?
  xsh_test.has("stdout", result.out, "patch-equivalent")?
  listed(rig, branches(rig)?, "rebased", true)
}

proc unintegrated_rebased_detached_lane_is_kept(rig: Rig) -> Result[Unit, Error] {
  let checkout = rebased_detached_lane(rig, "detached-open")?
  let result = retire_from(rig, checkout, "main", rig.repo)?
  kept(result, "not integrated")?
  present(checkout, "detached lane")
}

proc primary_checkout_cannot_be_retired(rig: Rig) -> Result[Unit, Error] {
  kept(retire(rig, rig.repo)?, "primary checkout")?
  present(rig.repo, "primary checkout")
}

proc unintegrated_lane_is_kept(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "open")?
  commit(rig, checkout, "feature", "x\n")?
  kept(retire(rig, checkout)?, "not integrated")?
  present(checkout, "lane")
}

proc dirty_lane_is_kept(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "dirty")?
  fp"{checkout}/scratch.txt".write("x")?
  xsh_test.same_int("status", retire(rig, checkout)?.code, 1)?
  present(fp"{checkout}/scratch.txt", "scratch file")
}

proc ignored_files_need_explicit_discard(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "ignored")?
  fp"{checkout}/build".mkdir()?
  fp"{checkout}/build/out.bin".write("x")?
  kept(retire(rig, checkout)?, "build/")?
  present(checkout, "lane")?
  xsh_test.same_int("discard", retire(rig, checkout, ["--discard-ignored"])?.code, 0)?
  absent(checkout, "lane")
}

proc disposable_scratch_needs_no_discard(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "scratch")?
  fp"{rig.repo}/.git/info/exclude".write(".work/\n")?
  fp"{checkout}/.work/wt/inner".mkdir(parents: true)?
  fp"{checkout}/.work/notes".write("x")?
  kept(retire(rig, checkout)?, "--discard-ignored: .work/")?
  fp"{checkout}/.work/wt/inner".remove()?
  let retired = retire(rig, checkout)?
  xsh_test.same_int(retired.err, retired.code, 0)?
  absent(checkout, "lane")
}

proc tagged_cache_needs_no_discard(rig: Rig) -> Result[Unit, Error] {
  let signature = "Signature: 8a477f597d28d172789f06886806bc55"
  let checkout = lane(rig, "cached")?
  let tag = fp"{checkout}/build/CACHEDIR.TAG"
  fp"{checkout}/build".mkdir()?
  fp"{checkout}/build/out.bin".write("x")?
  tag.write("not a cache\n")?
  kept(retire(rig, checkout)?, "--discard-ignored: build/")?
  tag.write(f"# {signature}\n")?
  kept(retire(rig, checkout)?, "--discard-ignored: build/")?
  tag.write(f"{signature}\n# created by cargo\n")?
  fp"{rig.repo}/.git/info/exclude".write("*.key\n.work/\n")?
  fp"{checkout}/local.key".write("secret")?
  let mixed = retire(rig, checkout)?
  kept(mixed, "--discard-ignored: local.key")?
  xsh_test.lacks("tagged cache", mixed.err, "build/")?
  fp"{checkout}/local.key".remove()?
  fp"{checkout}/.work/wt/inner".mkdir(parents: true)?
  fp"{checkout}/.work/CACHEDIR.TAG".write(f"{signature}\n")?
  kept(retire(rig, checkout)?, "--discard-ignored: .work/")?
  fp"{checkout}/.work/wt/inner".remove()?
  let retired = retire(rig, checkout)?
  xsh_test.same_int(retired.err, retired.code, 0)?
  absent(checkout, "lane")
}

proc locked_lane_is_kept(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "locked")?
  let _ = gitr(rig, ["worktree", "lock", checkout.display()])?
  xsh_test.same_int("status", retire(rig, checkout)?.code, 1)?
  present(checkout, "lane")
}

proc active_or_unknown_bridge_lease_keeps_lane(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "leased")?
  let lease = lease_for(rig, checkout)
  lease.mkdir(parents: true)?
  kept(retire(rig, checkout)?, "bridge lease")?
  present(checkout, "lane")?
  fp"{lease}/owner.json".write(owner_text(checkout, "usrw_00000000-0000-0000-0000-000000000000"))?
  kept(retire(rig, checkout)?, "bridge lease")?
  present(checkout, "lane")?
  xsh_test.expect(lease.is_dir()?, "the lease was removed")?
  let sibling = lane(rig, "unleased")?
  xsh_test.same_int("sibling", retire(rig, sibling)?.code, 0)?
  absent(sibling, "sibling lane")
}

proc submodule_origin(rig: Rig) -> Result[Path, Error] {
  let origin = fp"{rig.root}/sub-origin"
  let _ = git(rig, source, ["init", "-q", "-b", "main", origin.display()])?
  fp"{origin}/file.txt".write("hello\n")?
  let _ = git(rig, origin, ["add", "-A"])?
  let _ = git(rig, origin, ["commit", "-q", "-m", "init"])?
  Ok(origin)
}

proc clone_submodule(rig: Rig, origin: Path, target: Path, extra: List[Str]) -> Result[Unit, Error] {
  let argv = ["git", "-c", "protocol.file.allow=always", "clone", "-q"] + extra + [origin.display(), target.display()]
  let result = xsh_test.exec(argv, source, overlay: rig.vars)?
  xsh_test.same_int(result.err, result.code, 0)
}

proc add_submodule(rig: Rig, origin: Path) -> Result[Unit, Error] {
  let sha = git(rig, origin, ["rev-parse", "HEAD"])?
  let modules = fp"{rig.repo}/.git/modules"
  modules.mkdir(parents: true)?
  clone_submodule(rig, origin, fp"{rig.repo}/asterinas", ["--separate-git-dir", fp"{modules}/asterinas".display()])?
  fp"{rig.repo}/.gitmodules".write("[submodule \"asterinas\"]\n\tpath = asterinas\n\turl = " + origin.display() + "\n")?
  let _ = gitr(rig, ["update-index", "--add", "--cacheinfo", f"160000,{sha},asterinas"])?
  let _ = gitr(rig, ["add", ".gitmodules"])?
  let _ = gitr(rig, ["commit", "-q", "-m", "addsub"])?
  Ok()
}

proc gitlink_sha(rig: Rig, cwd: Path) -> Result[Str, Error] {
  Ok(git(rig, cwd, ["ls-files", "-s", "asterinas"])?.split(" ")[1])
}

proc clear_submodule_directory(sub: Path) -> Result[Unit, Error] {
  let _ = xsh_test.exec(["rmdir", sub.display()], source)?
  Ok()
}

proc lane_with_linked_submodule(rig: Rig, name: Str) -> Result[Path, Error] {
  let checkout = lane(rig, name)?
  let sub = fp"{checkout}/asterinas"
  clear_submodule_directory(sub)?
  let sha = gitlink_sha(rig, checkout)?
  let _ = git(rig, fp"{rig.repo}/.git/modules/asterinas", ["worktree", "add", "-q", sub.display(), sha])?
  Ok(checkout)
}

proc linked_submodule_lane_retires_and_dry_run_reports_submodule(rig: Rig) -> Result[Unit, Error] {
  add_submodule(rig, submodule_origin(rig)?)?
  let checkout = lane_with_linked_submodule(rig, "sublane")?
  let dry = retire(rig, checkout, ["--dry-run"])?
  ok(dry)?
  xsh_test.has("stdout", dry.out, "would remove")?
  xsh_test.has("stdout", dry.out, "asterinas")?
  xsh_test.has("stdout", dry.out, fp"{checkout}/asterinas".display())?
  present(checkout, "lane")?
  present(fp"{checkout}/asterinas", "submodule")?
  let result = retire(rig, checkout)?
  ok(result)?
  xsh_test.has("stdout", result.out, "asterinas")?
  absent(checkout, "lane")?
  listed(rig, branches(rig)?, "sublane", false)
}

proc unpopulated_submodule_lane_retires(rig: Rig) -> Result[Unit, Error] {
  add_submodule(rig, submodule_origin(rig)?)?
  let checkout = lane(rig, "unpopulated")?
  let sub = fp"{checkout}/asterinas"
  sub.mkdir(parents: true)?
  xsh_test.same("submodule listing", cmd(["ls", "-A", sub.display()])?, "")?
  ok(retire(rig, checkout)?)?
  absent(checkout, "lane")
}

proc dirty_submodule_keeps_both(rig: Rig) -> Result[Unit, Error] {
  add_submodule(rig, submodule_origin(rig)?)?
  let checkout = lane_with_linked_submodule(rig, "dirty-sub")?
  fp"{checkout}/asterinas/dirty.txt".write("x")?
  let result = retire(rig, checkout)?
  kept(result, "submodule")?
  xsh_test.has("stderr", result.err, "asterinas")?
  present(checkout, "lane")?
  present(fp"{checkout}/asterinas/dirty.txt", "dirty file")?
  present(fp"{rig.repo}/.git/modules/asterinas", "submodule gitdir")?
  xsh_test.same("submodule HEAD", git(rig, fp"{checkout}/asterinas", ["rev-parse", "HEAD"])?, gitlink_sha(rig, checkout)?)
}

proc detached_submodule_without_surviving_ref_keeps_both(rig: Rig) -> Result[Unit, Error] {
  add_submodule(rig, submodule_origin(rig)?)?
  let checkout = lane_with_linked_submodule(rig, "detached-sub")?
  let sub = fp"{checkout}/asterinas"
  fp"{sub}/new.txt".write("new\n")?
  let _ = git(rig, sub, ["add", "-A"])?
  let _ = git(rig, sub, ["commit", "-q", "-m", "detached new"])?
  let new_head = git(rig, sub, ["rev-parse", "HEAD"])?
  xsh_test.same("submodule branch", git(rig, sub, ["rev-parse", "--abbrev-ref", "HEAD"])?, "HEAD")?
  let _ = git(rig, checkout, ["add", "asterinas"])?
  let _ = git(rig, checkout, ["commit", "-q", "-m", "update sub"])?
  let _ = gitr(rig, ["merge", "-q", "--ff-only", "detached-sub"])?
  let result = retire(rig, checkout)?
  kept(result, "asterinas")?
  xsh_test.has("stderr", result.err, new_head[0..12])?
  present(checkout, "lane")?
  present(sub, "submodule")
}

proc standalone_submodule_keeps_both(rig: Rig) -> Result[Unit, Error] {
  let origin = submodule_origin(rig)?
  add_submodule(rig, origin)?
  let checkout = lane(rig, "standalone-sub")?
  let sub = fp"{checkout}/asterinas"
  clear_submodule_directory(sub)?
  clone_submodule(rig, origin, sub, [])?
  kept(retire(rig, checkout)?, "standalone repository")?
  present(checkout, "lane")?
  present(sub, "submodule")
}

proc native_parent_keeps_lease_without_inspecting(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "native-lease")?
  let lease = lease_for(rig, checkout)
  lease.mkdir(parents: true)?
  let owner = fp"{lease}/owner.json"
  let session = "usrw_11111111-1111-1111-1111-111111111111"
  owner.write("{\"session_id\": \"" + session + "\"}")?
  let bindir = fp"{rig.root}/bin"
  bindir.mkdir()?
  let sentinel = fp"{rig.root}/bridge-called"
  xsh_test.write_exec(fp"{bindir}/subagent-bridge",
                      "#!/bin/sh\ntouch \"$BRIDGE_SENTINEL\"\nrm -rf \"$BRIDGE_LEASE\"\necho '{\"execution_state\":\"succeeded\"}'\n")?
  let vars: Map[Str] = {PATH: f"{bindir}:{rig.search}", BRIDGE_SENTINEL: sentinel.display(), BRIDGE_LEASE: lease.display()}
  for marker in ["USR_NATIVE_PARENT=unknown-harness", "USR_DEVIN_NATIVE=1", "DEVIN_SESSION_ID=session", "AI_AGENT=devin_0.0.428_agent"] {
    let result = invoke(rig, [checkout.display(), "--into", "main"], source, markers: marker, vars: vars)?
    kept(result, "bridge-capable session")?
    xsh_test.has("stderr", result.err, "retry")?
    absent(sentinel, "sentinel")?
    present(checkout, "lane")?
    xsh_test.expect(owner.is_file()?, "owner.json was removed")?
  }
  for marker in ["USR_DELEGATION=native", "USR_NATIVE_PARENT=|USR_DEVIN_NATIVE=0|DEVIN_SESSION_ID=|AI_AGENT=devin__agent"] {
    let result = invoke(rig, [checkout.display(), "--into", "main", "--dry-run"], source, markers: marker, vars: vars)?
    ok(result)?
    present(sentinel, "sentinel")?
    absent(lease, "lease")?
    let _ = cmd(["rm", sentinel.display()])?
    lease.mkdir()?
    owner.write("{\"session_id\": \"" + session + "\"}")?
  }
  let _ = cmd(["rm", owner.display()])?
  let _ = cmd(["rmdir", lease.display()])?
  let last = invoke(rig, [checkout.display(), "--into", "main"], source, markers: "USR_NATIVE_PARENT=unknown-harness", vars: vars)?
  ok(last)?
  absent(checkout, "lane")?
  absent(sentinel, "sentinel")
}

proc terminal_lease_settles_while_running_lease_blocks(rig: Rig) -> Result[Unit, Error] {
  let term_lane = lane(rig, "term-lane")?
  commit(rig, term_lane, "feature", "x\n")?
  let _ = gitr(rig, ["merge", "-q", "--ff-only", "term-lane"])?
  let term_lease = lease_for(rig, term_lane)
  term_lease.mkdir(parents: true)?
  let term_sid = "usrw_11111111-1111-1111-1111-111111111111"
  fp"{term_lease}/owner.json".write(owner_text(term_lane, term_sid))?
  let run_lane = lane(rig, "run-lane")?
  commit(rig, run_lane, "feature", "y\n")?
  let _ = gitr(rig, ["merge", "-q", "--ff-only", "run-lane"])?
  let run_lease = lease_for(rig, run_lane)
  run_lease.mkdir(parents: true)?
  let run_sid = "usrw_22222222-2222-2222-2222-222222222222"
  fp"{run_lease}/owner.json".write(owner_text(run_lane, run_sid))?
  let bindir = fp"{rig.root}/bin"
  bindir.mkdir()?
  let stub = "#!/bin/sh\nif [ \"$1\" = \"inspect\" ]; then\n  sid=\"$3\"\n  if [ \"$sid\" = \"" + term_sid + "\" ]; then\n" +
             "    for d in \"" + rig.repo.display() + "\"/.work/worker-bridge/.active-worktree-*; do\n" +
             "      if [ -f \"$d/owner.json\" ] && grep -q \"$sid\" \"$d/owner.json\" 2>/dev/null; then\n        rm -rf \"$d\"\n      fi\n    done\n" +
             "    echo '{\"id\":\"" + term_sid + "\",\"execution_state\":\"succeeded\"}'\n    exit 0\n  else\n" +
             "    echo '{\"id\":\"" + run_sid + "\",\"execution_state\":\"running\"}'\n    exit 0\n  fi\nfi\necho unknown >&2\nexit 1\n"
  xsh_test.write_exec(fp"{bindir}/subagent-bridge", stub)?
  let vars: Map[Str] = {PATH: f"{bindir}:{rig.search}"}
  let settled = invoke(rig, [term_lane.display(), "--into", "main"], source, vars: vars)?
  ok(settled)?
  absent(term_lane, "terminal lane")?
  absent(term_lease, "terminal lease")?
  let blocked = invoke(rig, [run_lane.display(), "--into", "main"], source, vars: vars)?
  kept(blocked, run_sid)?
  xsh_test.has("stderr", blocked.err, "running")?
  present(run_lane, "running lane")?
  xsh_test.expect(run_lease.is_dir()?, "the running lease was removed")
}

proc checkout_outside_work_wt_is_refused(rig: Rig) -> Result[Unit, Error] {
  let checkout = fp"{rig.root}/elsewhere"
  let _ = gitr(rig, ["worktree", "add", "-q", "-b", "elsewhere", checkout.display()])?
  kept(retire(rig, checkout)?, ".work/wt")?
  present(checkout, "checkout")
}

proc checkout_under_another_work_wt_is_refused(rig: Rig) -> Result[Unit, Error] {
  let checkout = fp"{rig.root}/elsewhere/.work/wt/lookalike"
  let _ = gitr(rig, ["worktree", "add", "-q", "-b", "lookalike", checkout.display()])?
  kept(retire(rig, checkout)?, fp"{rig.repo}/.work/wt".display())?
  present(checkout, "checkout")
}

proc symlink_alias_is_refused(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "canonical")?
  let alias = fp"{rig.repo}/.work/wt/alias"
  let _ = cmd(["ln", "-s", checkout.display(), alias.display()])?
  kept(retire(rig, alias)?, "canonical lane worktree path")?
  kept(retire(rig, fp"{rig.repo}/.work/wt/mistyped")?, f"no worktree at {rig.repo}/.work/wt/mistyped")?
  present(checkout, "lane")
}

pure shared_body(head: Bool, tail: Bool, middle: Bool) -> Str {
  var text = ""
  for number in range(20) {
    if number == 0 and head {
      text += "head\n"
    } else if number == 19 and tail {
      text += "tail\n"
    } else if number == 10 and middle {
      text += "middle\n"
    } else {
      text += f"line {number}\n"
    }
  }
  text
}

proc cherry_lane(rig: Rig, name: Str, picked: List[Str]) -> Result[Path, Error] {
  commit(rig, rig.repo, "shared", shared_body(false, false, false))?
  let checkout = lane(rig, name)?
  commit(rig, checkout, "shared", shared_body(true, false, false))?
  commit(rig, checkout, "shared", shared_body(true, true, false))?
  commit(rig, rig.repo, "shared", shared_body(false, false, true))?
  for rev in picked {
    let _ = gitr(rig, ["cherry-pick", f"{name}{rev}"])?
  }
  Ok(checkout)
}

proc equal_patch_lane_is_retired_with_branch_kept(rig: Rig) -> Result[Unit, Error] {
  let checkout = cherry_lane(rig, "picked", ["~1", ""])?
  xsh_test.expect(git(rig, checkout, ["rev-parse", "HEAD:shared"])? != gitr(rig, ["rev-parse", "HEAD:shared"])?, "the trees already match")?
  let result = retire(rig, checkout)?
  ok(result)?
  xsh_test.has("stdout", result.out, "equal-patch of main")?
  xsh_test.has("stdout", result.out, "kept branch picked (not an ancestor of main)")?
  absent(checkout, "lane")?
  listed(rig, branches(rig)?, "picked", true)
}

proc lane_with_one_unmatched_commit_is_still_refused(rig: Rig) -> Result[Unit, Error] {
  let checkout = cherry_lane(rig, "partial", ["~1"])?
  kept(retire(rig, checkout)?, "not integrated")?
  present(checkout, "lane")
}

proc dry_run_reports_integration_refusal_before_ignored_files(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "open-ignored")?
  commit(rig, checkout, "feature", "x\n")?
  fp"{checkout}/build".mkdir()?
  fp"{checkout}/build/out.bin".write("x")?
  let result = retire(rig, checkout, ["--dry-run"])?
  kept(result, "not integrated")?
  xsh_test.lacks("stderr", result.err, "--discard-ignored")
}

proc read_only_refusal(rig: Rig, checkout: Path, extra: List[Str]) -> Result[Unit, Error] {
  let result = retire(rig, checkout, extra)?
  kept(result, fp"{checkout}/build/mod".display())?
  xsh_test.has("stderr", result.err, "chmod -R u+rwX")?
  xsh_test.expect(registered(rig, checkout)?, "the lane was deregistered")?
  present(fp"{checkout}/build/mod/file.go", "locked file")
}

proc read_only_directory_is_refused_before_deregistration(rig: Rig) -> Result[Unit, Error] {
  return Ok() when is_root()?
  let checkout = lane(rig, "readonly")?
  let locked = fp"{checkout}/build/mod"
  locked.mkdir(parents: true)?
  fp"{locked}/file.go".write("x")?
  let _ = cmd(["chmod", "555", locked.display()])?
  defer { let _ = xsh_test.exec(["chmod", "755", locked.display()], source) }
  read_only_refusal(rig, checkout, ["--discard-ignored"])?
  read_only_refusal(rig, checkout, ["--discard-ignored", "--dry-run"])?
  let _ = cmd(["chmod", "755", locked.display()])?
  xsh_test.same_int("discard", retire(rig, checkout, ["--discard-ignored"])?.code, 0)?
  absent(checkout, "lane")
}

proc foreign_owned_path_is_refused_before_deregistration(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "foreign")?
  fp"{checkout}/build".mkdir()?
  fp"{checkout}/build/root.bin".write("x")?
  let script = fp"{rig.root}/foreign-adapter.xsh"
  script.write(foreign_adapter)?
  let argv = ["sh", fp"{source}/bootstrap/xsh-run".display(), host_triple()?, fp"{source}/bootstrap/xsh-runtime.lock".display(), script.display(),
              checkout.display(), rig.repo.display()]
  let result = xsh_test.exec(argv, source, overlay: merged(rig.vars, {XSH_MODULE_PATH: fp"{source}/tools/worktree-retire/src".display()}),
                             drop: ambient, limit: 120s)?
  ok(result)?
  let found = json.decode(result.out)?
  let own = json.get(found, ["own"], -1).require(Int)?
  let message = json.get(found, ["message"], "").require(Str)?
  xsh_test.expect(json.get(found, ["kept"], false).require(Bool)?, "the retirement was not refused")?
  xsh_test.has("message", message, fp"{checkout}/build/root.bin".display())?
  xsh_test.has("message", message, f"owned by uid {own}")?
  xsh_test.has("message", message, "chown -R")?
  xsh_test.expect(registered(rig, checkout)?, "the lane was deregistered")?
  present(fp"{checkout}/build/root.bin", "foreign file")
}

proc half_removed(rig: Rig, name: Str) -> Result[Path, Error] {
  let checkout = lane(rig, name)?
  fp"{checkout}/build/deep".mkdir(parents: true)?
  fp"{checkout}/build/deep/out.bin".write("x")?
  let _ = cmd(["rm", "-rf", fp"{rig.repo}/.git/worktrees/{name}".display()])?
  Ok(checkout)
}

proc half_removed_lane_is_finished_by_a_rerun(rig: Rig) -> Result[Unit, Error] {
  let checkout = half_removed(rig, "halfway")?
  xsh_test.expect(!registered(rig, checkout)?, "the lane is still registered")?
  let dry = retire(rig, checkout, ["--dry-run"])?
  ok(dry)?
  xsh_test.has("stdout", dry.out, "would finish removing")?
  present(checkout, "lane")?
  let result = retire(rig, checkout)?
  ok(result)?
  xsh_test.has("stdout", result.out, "finished removing")?
  absent(checkout, "lane")?
  listed(rig, branches(rig)?, "halfway", true)
}

proc half_removed_lane_with_read_only_directory_is_refused(rig: Rig) -> Result[Unit, Error] {
  return Ok() when is_root()?
  let checkout = half_removed(rig, "stuck")?
  let locked = fp"{checkout}/build/deep"
  let _ = cmd(["chmod", "555", locked.display()])?
  defer { let _ = xsh_test.exec(["chmod", "755", locked.display()], source) }
  kept(retire(rig, checkout)?, locked.display())?
  present(fp"{locked}/out.bin", "locked file")
}

proc unrelated_directory_with_a_dangling_gitfile_is_not_removed(rig: Rig) -> Result[Unit, Error] {
  for entry in [Dangling(name: "outside", gitfile: "gitdir: /nonexistent/worktrees/outside\n"), Dangling(name: "nofile", gitfile: ""),
                Dangling(name: "elsewhere", gitfile: f"gitdir: {rig.repo}/other/worktrees/elsewhere\n")] {
    let checkout = fp"{rig.repo}/.work/wt/{entry.name}"
    checkout.mkdir(parents: true)?
    fp"{checkout}/keep.txt".write("x")?
    if !entry.gitfile.is_empty() {
      fp"{checkout}/.git".write(entry.gitfile)?
    }
    xsh_test.same_int(entry.name, retire(rig, checkout)?.code, 1)?
    present(fp"{checkout}/keep.txt", entry.name)?
  }
  Ok()
}

proc dry_run_changes_nothing(rig: Rig) -> Result[Unit, Error] {
  let checkout = lane(rig, "dry")?
  ok(retire(rig, checkout, ["--dry-run"])?)?
  present(checkout, "lane")?
  listed(rig, branches(rig)?, "dry", true)
}

proc help_examples_and_bare_invocation(rig: Rig) -> Result[Unit, Error] {
  let first = xsh_test.exec([tool.display(), "-h"], source)?
  ok(first)?
  for tail in [["--help"], []] {
    let other = xsh_test.exec([tool.display()] + tail, source)?
    ok(other)?
    xsh_test.same("help", other.out, first.out)?
  }
  let text = first.out
  xsh_test.has("help", text, "Examples:\n")?
  let before = text.split("Examples:")[0]
  let examples = [line for line in text.lines() if line.starts_with("  worktree-retire ")]
  xsh_test.expect(examples.len() > 0, "the help has no examples")?
  for example in examples {
    for word in example.split(" ") {
      if word.starts_with("--") and word != "--" {
        xsh_test.has("option", before, word)?
      }
    }
  }
  Ok()
}

proc primary_help_footer(rig: Rig) -> Result[Unit, Error] {
  let result = xsh_test.exec([tool.display(), "--help"], source)?
  ok(result)?
  xsh_test.expect(result.out.trim().ends_with(footer), f"unexpected footer: {json.encode(result.out)?}")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let temp = fs.tempdir()?
  defer { temp.close()? }
  let rig = setup(temp.host_path()?.resolve()?)?
  match name {
    "creation-uses-invoking-worktree-head" => creation_uses_invoking_worktree_head(rig)
    "creation-prefers-managed-git-and-respects-cow-opt-out" => creation_prefers_managed_git_and_respects_cow_opt_out(rig)
    "creation-establishes-exclude-after-missing-newline-and-negation" => creation_establishes_exclude_after_missing_newline_and_negation(rig)
    "creation-refuses-symlinked-managed-directories" => creation_refuses_symlinked_managed_directories(rig)
    "integration-head-retires-lane-and-deletes-its-branch" => integration_head_retires_lane_and_deletes_its_branch(rig)
    "integration-head-dry-run-reports-would-remove" => integration_head_dry_run_reports_would_remove(rig)
    "explicit-integration-sha-retires-and-deletes-branch-from-older-main" => explicit_integration_sha_retires_and_deletes_branch_from_older_main(rig)
    "merged-lane-is-removed-with-its-branch" => merged_lane_is_removed_with_its_branch(rig)
    "lane-of-a-repository-with-an-accented-name-is-removed" => lane_of_a_repository_with_an_accented_name_is_removed(rig)
    "cherry-picked-lane-is-removed-but-branch-kept" => cherry_picked_lane_is_removed_but_branch_kept(rig)
    "multi-commit-squash-retires-only-checkout" => multi_commit_squash_retires_only_checkout(rig)
    "reverted-or-overwritten-patch-does-not-integrate-lane" => reverted_or_overwritten_patch_does_not_integrate_lane(rig)
    "net-empty-lane-requires-ancestry" => net_empty_lane_requires_ancestry(rig)
    "cannot-retire-the-current-checkout-into-head" => cannot_retire_the_current_checkout_into_head(rig)
    "own-branch-or-unique-sha-cannot-be-the-integration-target" => own_branch_or_unique_sha_cannot_be_the_integration_target(rig)
    "detached-integration-checkout-survives-with-lane-branch" => detached_integration_checkout_survives_with_lane_branch(rig)
    "another-detached-checkout-cannot-anchor-detached-lane-history" => another_detached_checkout_cannot_anchor_detached_lane_history(rig)
    "detached-lane-orphaned-by-rebase-retires" => detached_lane_orphaned_by_rebase_retires(rig)
    "unintegrated-rebased-detached-lane-is-kept" => unintegrated_rebased_detached_lane_is_kept(rig)
    "primary-checkout-cannot-be-retired" => primary_checkout_cannot_be_retired(rig)
    "unintegrated-lane-is-kept" => unintegrated_lane_is_kept(rig)
    "dirty-lane-is-kept" => dirty_lane_is_kept(rig)
    "ignored-files-need-explicit-discard" => ignored_files_need_explicit_discard(rig)
    "disposable-scratch-needs-no-discard" => disposable_scratch_needs_no_discard(rig)
    "tagged-cache-needs-no-discard" => tagged_cache_needs_no_discard(rig)
    "locked-lane-is-kept" => locked_lane_is_kept(rig)
    "active-or-unknown-bridge-lease-keeps-lane" => active_or_unknown_bridge_lease_keeps_lane(rig)
    "linked-submodule-lane-retires-and-dry-run-reports-submodule" => linked_submodule_lane_retires_and_dry_run_reports_submodule(rig)
    "unpopulated-submodule-lane-retires" => unpopulated_submodule_lane_retires(rig)
    "dirty-submodule-keeps-both" => dirty_submodule_keeps_both(rig)
    "detached-submodule-without-surviving-ref-keeps-both" => detached_submodule_without_surviving_ref_keeps_both(rig)
    "standalone-submodule-keeps-both" => standalone_submodule_keeps_both(rig)
    "native-parent-keeps-lease-without-inspecting" => native_parent_keeps_lease_without_inspecting(rig)
    "terminal-lease-settles-while-running-lease-blocks" => terminal_lease_settles_while_running_lease_blocks(rig)
    "checkout-outside-work-wt-is-refused" => checkout_outside_work_wt_is_refused(rig)
    "checkout-under-another-work-wt-is-refused" => checkout_under_another_work_wt_is_refused(rig)
    "symlink-alias-is-refused" => symlink_alias_is_refused(rig)
    "equal-patch-lane-is-retired-with-branch-kept" => equal_patch_lane_is_retired_with_branch_kept(rig)
    "lane-with-one-unmatched-commit-is-still-refused" => lane_with_one_unmatched_commit_is_still_refused(rig)
    "dry-run-reports-integration-refusal-before-ignored-files" => dry_run_reports_integration_refusal_before_ignored_files(rig)
    "read-only-directory-is-refused-before-deregistration" => read_only_directory_is_refused_before_deregistration(rig)
    "foreign-owned-path-is-refused-before-deregistration" => foreign_owned_path_is_refused_before_deregistration(rig)
    "half-removed-lane-is-finished-by-a-rerun" => half_removed_lane_is_finished_by_a_rerun(rig)
    "half-removed-lane-with-read-only-directory-is-refused" => half_removed_lane_with_read_only_directory_is_refused(rig)
    "unrelated-directory-with-a-dangling-gitfile-is-not-removed" => unrelated_directory_with_a_dangling_gitfile_is_not_removed(rig)
    "dry-run-changes-nothing" => dry_run_changes_nothing(rig)
    "help-examples-and-bare-invocation" => help_examples_and_bare_invocation(rig)
    "primary-help-footer" => primary_help_footer(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "creation-uses-invoking-worktree-head", "creation-prefers-managed-git-and-respects-cow-opt-out",
  "creation-establishes-exclude-after-missing-newline-and-negation", "creation-refuses-symlinked-managed-directories",
  "integration-head-retires-lane-and-deletes-its-branch", "integration-head-dry-run-reports-would-remove",
  "explicit-integration-sha-retires-and-deletes-branch-from-older-main", "merged-lane-is-removed-with-its-branch",
  "lane-of-a-repository-with-an-accented-name-is-removed",
  "cherry-picked-lane-is-removed-but-branch-kept", "multi-commit-squash-retires-only-checkout",
  "reverted-or-overwritten-patch-does-not-integrate-lane", "net-empty-lane-requires-ancestry",
  "cannot-retire-the-current-checkout-into-head", "own-branch-or-unique-sha-cannot-be-the-integration-target",
  "detached-integration-checkout-survives-with-lane-branch", "another-detached-checkout-cannot-anchor-detached-lane-history",
  "detached-lane-orphaned-by-rebase-retires", "unintegrated-rebased-detached-lane-is-kept",
  "primary-checkout-cannot-be-retired", "unintegrated-lane-is-kept", "dirty-lane-is-kept", "ignored-files-need-explicit-discard",
  "disposable-scratch-needs-no-discard", "tagged-cache-needs-no-discard",
  "locked-lane-is-kept", "active-or-unknown-bridge-lease-keeps-lane", "linked-submodule-lane-retires-and-dry-run-reports-submodule",
  "unpopulated-submodule-lane-retires", "dirty-submodule-keeps-both", "detached-submodule-without-surviving-ref-keeps-both",
  "standalone-submodule-keeps-both", "native-parent-keeps-lease-without-inspecting",
  "terminal-lease-settles-while-running-lease-blocks", "checkout-outside-work-wt-is-refused",
  "checkout-under-another-work-wt-is-refused", "symlink-alias-is-refused", "equal-patch-lane-is-retired-with-branch-kept",
  "lane-with-one-unmatched-commit-is-still-refused", "dry-run-reports-integration-refusal-before-ignored-files",
  "read-only-directory-is-refused-before-deregistration", "foreign-owned-path-is-refused-before-deregistration",
  "half-removed-lane-is-finished-by-a-rerun", "half-removed-lane-with-read-only-directory-is-refused",
  "unrelated-directory-with-a-dangling-gitfile-is-not-removed", "dry-run-changes-nothing",
  "help-examples-and-bare-invocation", "primary-help-footer",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
