use xsh_test

let source = p".".resolve()?
const REPO_FILES = "dotfiles/base/.agents/skills/instabox-move-repo/scripts/repo-files.xsh"
const HISTORY = "dotfiles/base/.agents/skills/instabox-move-repo/scripts/history.xsh"
let repo_script = source / REPO_FILES
let history_script = source / HISTORY
let xsh = applet.current_exe()?
const PLAN_SECRET = "FAKE-PLAN-SECRET"
const HISTORY_SECRET = "FAKE-SECRET-TOKEN-9012"

type RepoRig = {
  root: Path,
  repo: Path,
  wt_inside: Path,
  wt_out: Path,
  wt_detached: Path,
  wt_gone: Path,
}

proc git_env() -> Map[Str] {
  {
    GIT_AUTHOR_NAME: "Test",
    GIT_AUTHOR_EMAIL: "test@example.com",
    GIT_COMMITTER_NAME: "Test",
    GIT_COMMITTER_EMAIL: "test@example.com",
    GIT_AUTHOR_DATE: "2026-01-01T00:00:00Z",
    GIT_COMMITTER_DATE: "2026-01-01T00:00:00Z",
  }
}

proc git_ok(cwd: Path, argv: List[Str]) -> Result[Unit, Error] {
  let result = xsh_test.exec(["git"] + argv, cwd, overlay: git_env(), limit: 60s)?
  return Err(xsh_test.TestError.Failed(f"git {argv.join(separator: " ")} failed: {result.err}")) when result.code != 0
  Ok(())
}

proc put_text(target: Path, text: Str, mode: Int = 0o644) -> Result[Unit, Error] {
  target.parent().mkdir(parents: true)?
  target.write(text, mode: mode)?
  Ok(())
}

proc put_bytes(target: Path, data: Bytes, mode: Int = 0o644) -> Result[Unit, Error] {
  target.parent().mkdir(parents: true)?
  target.write(data, mode: mode)?
  Ok(())
}

proc set_ms(target: Path, ms: Int) -> Result[Unit, Error] {
  let ns = ms * 1000000
  fs.set_times(target, atime_ns: ns, mtime_ns: ns)?
  Ok(())
}

proc run_repo(cwd: Path, argv: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([xsh.display(), repo_script.display()] + argv, cwd, limit: 180s)
}

proc run_history(cwd: Path, home: Path, argv: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([xsh.display(), history_script.display()] + argv, cwd,
    overlay: {HOME: home.display()}, drop: ["CLAUDE_CONFIG_DIR", "CODEX_HOME"], limit: 180s)
}

proc exists(path: Path) -> Bool {
  match path.exists() {
    Ok(present) => present
    Err(_) => false
  }
}

proc make_repo(root: Path) -> Result[RepoRig, Error] {
  let repo = root / "repo"
  repo.mkdir(parents: true)?
  git_ok(repo, ["init", "-q", "-b", "main"])?
  git_ok(repo, ["config", "user.name", "Test"])?
  git_ok(repo, ["config", "user.email", "test@example.com"])?
  put_text(repo / "tracked.txt", "hello\n")?
  put_text(repo / "src/a.js", "code\n")?
  put_text(repo / "build/tracked.txt", "tracked build\n")?
  put_text(repo / ".env", f"ROOT_SECRET={PLAN_SECRET}\n")?
  put_text(repo / ".env.example", "template\n")?
  put_text(repo / ".gitignore", "*.log\n")?
  put_text(repo / "with space.txt", "space name\n")?
  put_text(repo / "line\nbreak.txt", "newline\n")?
  (repo / "link").symlink(to: p"tracked.txt")?
  git_ok(repo, ["add", "tracked.txt", "src/a.js", "build/tracked.txt", ".env", ".env.example",
    ".gitignore", "with space.txt", "line\nbreak.txt", "link"])?
  git_ok(repo, ["commit", "-qm", "init"])?

  put_text(repo / "build/out.bin", "untracked tracked-dir\n")?
  put_text(repo / "node_modules/pkg/index.js", "dep\n")?
  put_text(repo / "dist/app.js", "dist\n")?
  put_text(repo / ".env.local", f"LOCAL_SECRET={PLAN_SECRET}\n")?
  put_text(repo / "untracked.txt", "data\n")?
  put_text(repo / "foo.o", "object\n")?
  put_text(repo / ".hidden/.DS_Store", "cache\n")?
  (repo / "linkfile").symlink(to: p"tracked.txt")?
  put_text(repo / "staged.txt", "staged\n")?
  git_ok(repo, ["add", "staged.txt"])?
  put_text(repo / "tracked.txt", "change\n")?

  let wt_inside = repo / ".claude/worktrees/inside"
  wt_inside.parent().mkdir(parents: true)?
  git_ok(repo, ["worktree", "add", "-q", "-b", "wt-inside", wt_inside.display()])?
  put_text(wt_inside / "inside-extra.txt", "inside untracked\n")?
  put_text(wt_inside / "build/out", "inside build\n")?

  let wt_out = root / "repo-out"
  git_ok(repo, ["worktree", "add", "-q", "-b", "wt-out", wt_out.display()])?
  git_ok(repo, ["worktree", "lock", "--reason", "held", wt_out.display()])?
  put_text(wt_out / "out-extra.txt", "outside untracked\n")?
  put_text(wt_out / "node_modules/x.js", "outside dep\n")?

  let wt_detached = root / "repo-detached"
  git_ok(repo, ["worktree", "add", "-q", "--detach", wt_detached.display()])?

  let wt_gone = root / "repo-gone"
  git_ok(repo, ["worktree", "add", "-q", "-b", "wt-gone", wt_gone.display()])?
  wt_gone.remove()?

  Ok(RepoRig(root: root, repo: repo, wt_inside: wt_inside, wt_out: wt_out,
    wt_detached: wt_detached, wt_gone: wt_gone))
}

proc repo_plan_case() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = make_repo(scratch.host_path()?)?
  let report = run_repo(rig.repo, [])?
  xsh_test.same_int(f"report exit ({report.out} {report.err})", report.code, 0)?
  xsh_test.same("report stderr", report.err, "")?
  let out = report.out
  xsh_test.has("main heading", out, f"main checkout {rig.repo}")?
  xsh_test.has("main box", out, "  -> /data/workspace/repo  (branch main, 2 uncommitted changes)")?
  xsh_test.has("left out line", out, "  left out 44 B of build output and dependencies git does not ignore:")?
  xsh_test.has("build group", out, "      build/  22 B (1 file)")?
  xsh_test.has("object group", out, "      *.o  7 B (1 file)")?
  xsh_test.has("dsstore group", out, "      .DS_Store  6 B (1 file)")?
  xsh_test.has("dist group", out, "      dist/  5 B (1 file)")?
  xsh_test.has("node_modules group", out, "      node_modules/  4 B (1 file)")?
  xsh_test.has("env left out", out, "  .env files left out (never copied): .env.local")?
  xsh_test.has("env tracked", out, "  committed .env files (they go with .git): .env")?
  xsh_test.has("inside box", out, f"  -> /data/workspace/repo/.claude/worktrees/inside  (branch wt-inside, no uncommitted changes)")?
  xsh_test.has("detached worktree", out, "detached at ") ?
  xsh_test.has("out locked", out, f"worktree {rig.wt_out}")?
  xsh_test.has("out locked state", out, "branch wt-out, no uncommitted changes, locked: held")?
  xsh_test.has("prunable", out, f"worktree {rig.wt_gone}  NOT moved: prunable:")?
  xsh_test.has("total", out, "(main checkout + 3 worktrees)")?
  xsh_test.lacks("no env content", out, PLAN_SECRET)?
  Ok(())
}

proc repo_json_case() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = make_repo(scratch.host_path()?)?
  let res = run_repo(rig.repo, ["--json"])?
  xsh_test.same_int(f"json exit ({res.out} {res.err})", res.code, 0)?
  xsh_test.same("json stderr", res.err, "")?
  let out = res.out
  xsh_test.has("from", out, f"  \"from\": \"{rig.repo}\",")?
  xsh_test.has("main src", out, f"    \"src\": \"{rig.repo}\",")?
  xsh_test.has("main box", out, "    \"box\": \"/data/workspace/repo\",")?
  xsh_test.has("main branch", out, "    \"branch\": \"main\",")?
  xsh_test.has("main detached", out, "    \"detached\": false,")?
  xsh_test.has("main changed", out, "    \"changed\": 2,")?
  xsh_test.has("tracked count", out, "\n      \"files\": 10,\n      \"bytes\":")?
  xsh_test.has("untracked count", out, "\n      \"files\": 2,\n      \"bytes\":")?
  xsh_test.has("env left out json", out, "    \"envLeftOut\": [\n      \".env.local\"\n    ],")?
  xsh_test.has("env tracked json", out, "    \"envTracked\": [\n      \".env\"\n    ],")?
  xsh_test.has("space name", out, "\"src\":")?
  xsh_test.lacks("no env content", out, PLAN_SECRET)?
  xsh_test.has("inside box", out, "      \"box\": \"/data/workspace/repo/.claude/worktrees/inside\",")?
  xsh_test.has("detached flag", out, "      \"detached\": true,")?
  xsh_test.has("locked reason", out, "      \"locked\": \"held\",")?
  xsh_test.has("prunable worktree", out, "\"move\": false,\n      \"why\": \"prunable:")?
  xsh_test.has("keep empty", out, "  \"keep\": []")?

  let custom = run_repo(rig.repo, ["--dest", "/data/workspace/custom", "--json"])?
  xsh_test.same_int("custom exit", custom.code, 0)?
  xsh_test.has("custom main box", custom.out, "    \"box\": \"/data/workspace/custom\",")?
  xsh_test.has("custom inside box", custom.out, "      \"box\": \"/data/workspace/custom/.claude/worktrees/inside\",")?

  let kept = run_repo(rig.repo, ["--keep", "build", "--keep", "node_modules", "--keep", ".env.local", "--json"])?
  xsh_test.same_int("keep exit", kept.code, 0)?
  xsh_test.has("keep list", kept.out, "  \"keep\": [\n    \"build\",\n    \"node_modules\",\n    \".env.local\"\n  ]")?
  xsh_test.lacks("kept build omitted from left out", kept.out, "\"path\": \"build/\",")?
  xsh_test.lacks("kept node_modules omitted from left out", kept.out, "\"path\": \"node_modules/\",")?
  xsh_test.has("unkept object still left out", kept.out, "\"path\": \"*.o\",")?
  xsh_test.has("env local still left out", kept.out, "    \"envLeftOut\": [\n      \".env.local\"\n    ],")?

  let skipped = run_repo(rig.repo, ["--skip-worktree", rig.wt_out.display(), "--json"])?
  xsh_test.same_int("skip exit", skipped.code, 0)?
  xsh_test.has("skip reason", skipped.out, "\"move\": false,\n      \"why\": \"unchecked (--skip-worktree)\"")?
  xsh_test.has("skip moved others", skipped.out, "\"box\": \"/data/workspace/repo/.claude/worktrees/inside\",")?
  Ok(())
}

proc repo_list_case() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = make_repo(scratch.host_path()?)?
  let out_list = run_repo(rig.repo, ["--list0", rig.wt_out.display()])?
  xsh_test.same_int(f"list out exit ({out_list.out} {out_list.err})", out_list.code, 0)?
  let expected_out = ".git\0.env\0.env.example\0.gitignore\0build/tracked.txt\0line\nbreak.txt\0link\0src/a.js\0tracked.txt\0with space.txt\0out-extra.txt\0"
  xsh_test.same("worktree list0 exact", out_list.out, expected_out)?

  let main_list = run_repo(rig.repo, ["--list0", rig.repo.display()])?
  xsh_test.same_int(f"list main exit ({main_list.out} {main_list.err})", main_list.code, 0)?
  let main_out = main_list.out
  xsh_test.has("git dir entry", main_out, ".git\0")?
  xsh_test.has("git head", main_out, ".git/HEAD\0")?
  xsh_test.has("git config", main_out, ".git/config\0")?
  xsh_test.has("tracked env", main_out, ".env\0")?
  xsh_test.has("space name", main_out, "with space.txt\0")?
  xsh_test.has("newline name", main_out, "line\nbreak.txt\0")?
  xsh_test.has("symlink", main_out, "link\0")?
  xsh_test.has("untracked", main_out, "untracked.txt\0")?
  xsh_test.has("untracked symlink", main_out, "linkfile\0")?
  xsh_test.has("inside admin", main_out, ".git/worktrees/inside/gitdir\0")?
  xsh_test.lacks("prunable admin skipped", main_out, ".git/worktrees/repo-gone/gitdir\0")?
  xsh_test.lacks("build output excluded", main_out, "build/out.bin\0")?
  xsh_test.lacks("node_modules excluded", main_out, "node_modules/pkg/index.js\0")?
  xsh_test.lacks("dist excluded", main_out, "dist/app.js\0")?
  xsh_test.lacks("object excluded", main_out, "foo.o\0")?
  xsh_test.lacks("env local excluded", main_out, ".env.local\0")?
  xsh_test.lacks("no env content", main_out, PLAN_SECRET)?

  let kept_list = run_repo(rig.repo, ["--list0", rig.repo.display(), "--keep", "build", "--keep", "node_modules", "--keep", ".env.local"])?
  xsh_test.same_int("list keep exit", kept_list.code, 0)?
  xsh_test.has("kept build output", kept_list.out, "build/out.bin\0")?
  xsh_test.has("kept node_modules", kept_list.out, "node_modules/pkg/index.js\0")?
  xsh_test.lacks("kept env still out", kept_list.out, ".env.local\0")?
  xsh_test.lacks("dist still out", kept_list.out, "dist/app.js\0")?

  let skipped_list = run_repo(rig.repo, ["--list0", rig.repo.display(), "--skip-worktree", rig.wt_out.display()])?
  xsh_test.same_int("skipped list exit", skipped_list.code, 0)?
  xsh_test.lacks("skipped admin omitted", skipped_list.out, ".git/worktrees/repo-out/gitdir\0")?
  xsh_test.has("inside admin still there", skipped_list.out, ".git/worktrees/inside/gitdir\0")?

  let refused = run_repo(rig.repo, ["--list0", rig.wt_out.display(), "--skip-worktree", rig.wt_out.display()])?
  xsh_test.same_int("skipped worktree list exit", refused.code, 1)?
  xsh_test.has("skipped worktree error", refused.err, "is not moved in this plan")?
  xsh_test.same("skipped worktree stdout empty", refused.out, "")?

  let raw_created = match Path.parse_bytes(bytes.from_ints([98, 97, 100, 255])?) {
    Ok(raw_name) => match (rig.repo / raw_name).write("raw\n") { Ok(_) => true, Err(_) => false }
    Err(_) => false
  }
  if raw_created {
    let with_raw = run_repo(rig.repo, ["--json"])?
    xsh_test.same_int("raw name json exit", with_raw.code, 0)?
    xsh_test.has("raw name untracked count", with_raw.out, "\n      \"files\": 2,\n      \"bytes\":")?
    xsh_test.lacks("raw name not in plan", with_raw.out, "bad")?
    let raw_list = run_repo(rig.repo, ["--list0", rig.repo.display()])?
    xsh_test.same_int("raw name list exit", raw_list.code, 0)?
    xsh_test.lacks("raw name not listed", raw_list.out, "bad")?
    xsh_test.has("raw name keeps siblings", raw_list.out, "untracked.txt\0")?
  }
  Ok(())
}

proc repo_error_case() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = make_repo(scratch.host_path()?)?
  let help = run_repo(rig.repo, ["--help"])?
  xsh_test.same_int("help exit", help.code, 0)?
  xsh_test.same("help text", help.out, "usage: xsh repo-files.xsh [--dest DIR] [--json | --list0 PATH] [--skip-worktree PATH]... [--keep NAME]...\n")?
  let bad = run_repo(rig.repo, ["--bogus"])?
  xsh_test.same_int("bad flag exit", bad.code, 2)?
  xsh_test.same("bad flag stderr", bad.err, "repo-files: unknown argument --bogus\n")?
  let missing = run_repo(rig.repo, ["--dest"])?
  xsh_test.same_int("missing value exit", missing.code, 2)?
  xsh_test.same("missing value stderr", missing.err, "repo-files: --dest needs a value\n")?
  let bad_dest = run_repo(rig.repo, ["--dest", "relative"])?
  xsh_test.same_int("relative dest exit", bad_dest.code, 1)?
  xsh_test.has("relative dest error", bad_dest.err, "repo-files: --dest relative: use an absolute path of letters, digits and ._-/")?
  let gone = run_repo(rig.repo, ["--list0", rig.wt_gone.display()])?
  xsh_test.same_int("missing worktree exit", gone.code, 1)?
  xsh_test.same("missing worktree stderr", gone.err, "repo-files: git rev-parse --git-common-dir: failed\n")?
  Ok(())
}

const REPO_A = "/a/repo"
const REPO_A2 = "/a/repo2"
const REPO_CHILD = "/a/repo/child"
const REPO_FALLBACK = "/a/fallback"
const REPO_EXTRA = "/a/repo-extra"
const QPATH = "/a/q\"uote"
const SPATH = "/a/back\\slash"
const BOX_REPO = "/box/repo"
const BOX_REPO2 = "/box/repo2"
const BOX_CHILD = "/box/child"
const BOX_FALLBACK = "/box/fallback"
const BOX_QPATH = "/box/q\"uote"
const BOX_SPATH = "/box/back\\slash"
const UUID1 = "11111111-1111-4111-8111-111111111111"
const UUID2 = "22222222-2222-4222-8222-222222222222"
const UUID3 = "33333333-3333-4333-8333-333333333333"
const UUID4 = "44444444-4444-4444-8444-444444444444"
const UUID5 = "55555555-5555-4555-8555-555555555555"
const UUID6 = "66666666-6666-4666-8666-666666666666"
const UUID_LARGE = "77777777-7777-4777-8777-777777777777"

proc json_row(row: Map[Str]) -> Result[Str, Error] {
  json.encode(row)
}

proc claude_row(project: Str, display: Str) -> Result[Str, Error] {
  json_row({project: project, display: display})
}

proc codex_row(session_id: Str, text: Str) -> Result[Str, Error] {
  json_row({session_id: session_id, text: text})
}

proc msg_row(cwd: Str, message: Str) -> Result[Str, Error] {
  json_row({cwd: cwd, message: message})
}

proc put_timed(target: Path, text: Str, ms: Int, mode: Int = 0o644) -> Result[Unit, Error] {
  put_text(target, text, mode)?
  set_ms(target, ms)
}

proc put_bytes_timed(target: Path, data: Bytes, ms: Int, mode: Int = 0o644) -> Result[Unit, Error] {
  put_bytes(target, data, mode)?
  set_ms(target, ms)
}

proc claude_dir_name(path: Str) -> Str {
  var out = ""
  for ch in path {
    let cp = ch.ord() ?? 0
    let ok = (cp >= 48 and cp <= 57) or (cp >= 65 and cp <= 90) or (cp >= 97 and cp <= 122)
    out += if ok { ch } else { "-" }
  }
  out
}

proc full_map_args() -> List[Str] {
  [
    "--map", f"{REPO_A}={BOX_REPO}",
    "--map", f"{REPO_A2}={BOX_REPO2}",
    "--map", f"{REPO_CHILD}={BOX_CHILD}",
    "--map", f"{REPO_FALLBACK}={BOX_FALLBACK}",
    "--map", f"{QPATH}={BOX_QPATH}",
    "--map", f"{SPATH}={BOX_SPATH}",
  ]
}

type HistRig = {root: Path, home: Path}

proc make_history_home(root: Path) -> Result[HistRig, Error] {
  let home = root / "home"
  home.mkdir(parents: true)?
  let claude = home / ".claude"
  let projects = claude / "projects"
  let codex = home / ".codex"

  let p_repo = projects / "-a-repo"
  let s1 = (msg_row(REPO_A, f"see {REPO_A}/src and {REPO_A2}/src and {REPO_EXTRA}/x and {REPO_A}_more and {HISTORY_SECRET}")? + "\n")
    + (msg_row(REPO_A, f"escaped {QPATH}/file and raw {SPATH}\\file and {REPO_A}/z")? + "\n")
  put_timed(p_repo / "session-1.jsonl", s1, 1700000001000)?
  put_timed(p_repo / "session-2.jsonl", msg_row(REPO_A, "n2")? + "\n", 1700000002000)?
  put_timed(p_repo / "note.txt", f"text {REPO_A}/a and {REPO_A2}/b and raw {QPATH}/q {HISTORY_SECRET}\n", 1700000000500)?
  let data_bytes = bytes.concat([bytes.from_text(msg_row(REPO_A, "bin")? + "\n"), bytes.from_ints([0, 1, 2, 255])?, bytes.from_text(f"{REPO_A}/bin")])?
  put_bytes_timed(p_repo / "data.jsonl", data_bytes, 1700000003000)?
  put_timed(p_repo / "subagent/child.jsonl", msg_row(REPO_A, f"nested {REPO_A}/nested")? + "\n", 1700000004000)?
  put_bytes_timed(p_repo / "image.png", bytes.from_ints([137, 80, 78, 71, 0, 255, 1, 2])?, 1700000005000)?
  (p_repo / "link.txt").symlink(to: p"note.txt")?

  let p_repo2 = projects / "-a-repo2"
  put_timed(p_repo2 / "session-a2.jsonl", msg_row(REPO_A2, f"{REPO_A2}/file and {REPO_A}/file")? + "\n", 1700000006000)?
  let p_extra = projects / "-a-repo-extra"
  put_timed(p_extra / "session-extra.jsonl", msg_row(REPO_EXTRA, f"{REPO_EXTRA}/file")? + "\n", 1700000007000)?
  let p_unmapped = projects / "-a-repo-unmapped"
  put_timed(p_unmapped / "u.jsonl", msg_row("/not/mapped", f"{REPO_A}/x")? + "\n", 1700000013000)?
  let p_fallback = projects / "-a-fallback"
  put_timed(p_fallback / "plain.txt", f"fallback {REPO_FALLBACK}/x and {REPO_A}/x\n", 1700000008000)?
  let p_quote = projects / "-a-q-uote"
  put_timed(p_quote / "quote.jsonl", msg_row(QPATH, f"quote {QPATH}/y and {REPO_A}/z {HISTORY_SECRET}")? + "\n", 1700000009000)?
  let p_slash = projects / "-a-back-slash"
  put_timed(p_slash / "slash.jsonl", msg_row(SPATH, f"slash {SPATH}/y {HISTORY_SECRET}")? + "\n", 1700000010000)?
  let p_child = projects / "-a-repo-child"
  put_timed(p_child / "child.jsonl", msg_row(REPO_CHILD, f"child {REPO_CHILD}/x and {REPO_A}/y")? + "\n", 1700000011000)?
  let p_ambig = projects / "-a-repo-2"
  put_timed(p_ambig / "ambig.jsonl", msg_row("/a/repo-2", "/a/repo-2/x")? + "\n", 1700000012000)?
  (projects / "-a-repo-link").symlink(to: p"-a-repo")?

  let hist_lines = [
    claude_row(REPO_A, f"run {REPO_A}/x {HISTORY_SECRET}")?,
    claude_row(REPO_A2, f"{REPO_A2}/x")?,
    claude_row(REPO_A, HISTORY_SECRET)?,
    "{broken json",
    "",
    claude_row(REPO_EXTRA, "extra")?,
    "{\"project\":123}",
    "  " + claude_row(REPO_A, "spaces")? + "  ",
    claude_row(QPATH, "quote path")?,
    claude_row(SPATH, "slash path")?,
  ]
  put_timed(claude / "history.jsonl", hist_lines.join(separator: "\n") + "\n", 1700000020000)?

  put_timed(codex / "sessions/2026/01/02" / f"rollout-2026-01-02T00-00-00-{UUID1}.jsonl",
    (msg_row(REPO_A, f"text {REPO_A}/src {REPO_A2}/src {HISTORY_SECRET}")? + "\n")
      + (msg_row(REPO_A, f"path {QPATH}/x")? + "\n"), 1700000200000)?
  put_timed(codex / "sessions/2026/01/02" / f"rollout-2026-01-02T01-00-00-{UUID2}.jsonl",
    msg_row(REPO_A2, f"{REPO_A2}/src {REPO_A}/src")? + "\n", 1700000205000)?
  put_timed(codex / "sessions/2026/01/03" / f"rollout-2026-01-03T00-00-00-{UUID3}.jsonl",
    msg_row(REPO_EXTRA, f"{REPO_EXTRA}/src")? + "\n", 1700000210000)?
  put_timed(codex / "archived_sessions/2025/12/31" / f"rollout-2025-12-31T00-00-00-{UUID4}.jsonl",
    msg_row(REPO_A, f"{REPO_A}/arch")? + "\n", 1700000215000)?
  put_timed(codex / "sessions/2026/01/04/rollout-custom.jsonl",
    msg_row(REPO_A, f"{REPO_A}/custom")? + "\n", 1700000220000)?
  put_timed(codex / "sessions/2026/01/04/other.jsonl",
    msg_row(REPO_A, f"{REPO_A}/other")? + "\n", 1700000225000)?
  let codex_binary = bytes.concat([bytes.from_text(msg_row(REPO_A, "bin")? + "\n"), bytes.from_ints([0, 1, 2, 255])?, bytes.from_text(f"{REPO_A}/bin")])?
  put_bytes_timed(codex / "sessions/2026/01/04" / f"rollout-binary-{UUID_LARGE}.jsonl", codex_binary, 1700000230000)?
  let large_text = msg_row(REPO_A, f"{REPO_A}/x " + ("a".repeat(4 * 1024 * 1024 + 1000) ?? ""))? + "\n"
  put_timed(codex / "sessions/2026/01/05" / f"rollout-large-{UUID5}.jsonl", large_text, 1700000235000)?
  let late_text = ("x".repeat(4 * 1024 * 1024 + 100) ?? "") + "\n" + msg_row(REPO_A, f"{REPO_A}/late")? + "\n"
  put_timed(codex / "sessions/2026/01/05" / f"rollout-late-{UUID6}.jsonl", late_text, 1700000240000)?
  (codex / "sessions/2026/01/02" / f"rollout-link-{UUID1}.jsonl").symlink(to: fp"rollout-2026-01-02T00-00-00-{UUID1}.jsonl")?
  let codex_hist = [
    codex_row(UUID1, f"prompt {REPO_A}/x {HISTORY_SECRET}")?,
    codex_row(UUID2, f"{REPO_A2}/x")?,
    codex_row(UUID4, f"{REPO_A}/arch")?,
    codex_row(UUID3, f"{REPO_EXTRA}/x")?,
    "{broken",
    "",
    codex_row(UUID1, "listed twice")?,
    "{\"session_id\":123}",
    "null",
  ]
  put_timed(codex / "history.jsonl", codex_hist.join(separator: "\n") + "\n", 1700000410000)?
  Ok(HistRig(root: root, home: home))
}

proc mode_of(path: Path) -> Result[Int, Error] {
  let st = fs.stat(path, follow_symlinks: true)?
  Ok(st.mode % 4096)
}

proc mtime_ns_of(path: Path) -> Result[Int, Error] {
  let st = fs.stat(path, follow_symlinks: true)?
  Ok(st.mtime_ns)
}

proc check_history_map_case() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = make_history_home(scratch.host_path()?)?
  let stage = rig.home / "stage"
  let res = run_history(rig.home, rig.home, full_map_args() + ["--out", "stage"])?
  xsh_test.same_int(f"history exit ({res.out} {res.err})", res.code, 0)?
  xsh_test.same("history stderr", res.err, "")?
  xsh_test.lacks("no secret in stdout", res.out, HISTORY_SECRET)?
  xsh_test.lacks("no secret in stderr", res.err, HISTORY_SECRET)?
  let out = res.out
  xsh_test.has("claude sessions", out, "\"sessions\": 7,")?
  xsh_test.has("claude history lines", out, "\"historyLines\": 6")?
  xsh_test.has("codex sessions", out, "\"sessions\": 6,")?
  xsh_test.has("codex history lines", out, "\"historyLines\": 4")?
  xsh_test.has("claude bytes", out, "\"sessions\": 7,\n    \"bytes\": 824,")?
  xsh_test.has("codex bytes", out, "\"sessions\": 6,\n    \"bytes\": 4195697,")?
  xsh_test.has("entries", out, "  \"entries\": [\n    \".cache\",\n    \".claude\",\n    \".codex\"\n  ],")?
  xsh_test.has("out rel", out, "  \"out\": \"stage\"")?
  let q_from = json.encode(QPATH)?
  let q_to = json.encode(BOX_QPATH)?
  let slash_box_json = json.encode(BOX_SPATH)?
  xsh_test.has("map quote", out, f"      \"from\": {q_from},\n      \"to\": {q_to}")?
  xsh_test.has("recent child", out, "    \"recent\": [\n      {\n        \"id\": \"child\",\n        \"dir\": \"/box/child\"\n      },")?
  xsh_test.has("recent slash", out, f"        \"id\": \"slash\",\n        \"dir\": {slash_box_json}")?
  xsh_test.has("recent quote", out, f"        \"id\": \"quote\",\n        \"dir\": {q_to}")?
  xsh_test.has("recent repo2", out, "        \"id\": \"session-a2\",\n        \"dir\": \"/box/repo2\"")?
  xsh_test.has("recent data", out, "        \"id\": \"data\",\n        \"dir\": \"/box/repo\"")?

  let s1_expected = (msg_row(BOX_REPO, f"see {BOX_REPO}/src and {BOX_REPO2}/src and {REPO_EXTRA}/x and {REPO_A}_more and {HISTORY_SECRET}")? + "\n")
    + (msg_row(BOX_REPO, f"escaped {BOX_QPATH}/file and raw {BOX_SPATH}\\file and {BOX_REPO}/z")? + "\n")
  xsh_test.same("session-1 rewritten", (stage / ".claude/projects/-box-repo/session-1.jsonl").read_text()?, s1_expected)?
  xsh_test.same("note rewritten", (stage / ".claude/projects/-box-repo/note.txt").read_text()?,
    f"text {BOX_REPO}/a and {BOX_REPO2}/b and raw {BOX_QPATH}/q {HISTORY_SECRET}\n")?
  xsh_test.same("child rewritten", (stage / ".claude/projects/-box-child/child.jsonl").read_text()?,
    msg_row(BOX_CHILD, f"child {BOX_CHILD}/x and {BOX_REPO}/y")? + "\n")?
  xsh_test.same("fallback rewritten", (stage / ".claude/projects/-box-fallback/plain.txt").read_text()?,
    f"fallback {BOX_FALLBACK}/x and {BOX_REPO}/x\n")?
  xsh_test.same("quote rewritten", (stage / ".claude/projects/-box-q-uote/quote.jsonl").read_text()?,
    msg_row(BOX_QPATH, f"quote {BOX_QPATH}/y and {BOX_REPO}/z {HISTORY_SECRET}")? + "\n")?
  xsh_test.same("slash rewritten", (stage / ".claude/projects/-box-back-slash/slash.jsonl").read_text()?,
    msg_row(BOX_SPATH, f"slash {BOX_SPATH}/y {HISTORY_SECRET}")? + "\n")?
  xsh_test.same("repo2 rewritten", (stage / ".claude/projects/-box-repo2/session-a2.jsonl").read_text()?,
    msg_row(BOX_REPO2, f"{BOX_REPO2}/file and {BOX_REPO}/file")? + "\n")?
  xsh_test.same("subagent rewritten", (stage / ".claude/projects/-box-repo/subagent/child.jsonl").read_text()?,
    msg_row(BOX_REPO, f"nested {BOX_REPO}/nested")? + "\n")?
  let orig_data = bytes.concat([bytes.from_text(msg_row(REPO_A, "bin")? + "\n"), bytes.from_ints([0, 1, 2, 255])?, bytes.from_text(f"{REPO_A}/bin")])?
  xsh_test.expect((stage / ".claude/projects/-box-repo/data.jsonl").read_bytes()? == orig_data, "binary jsonl rewrites")?
  xsh_test.expect((stage / ".claude/projects/-box-repo/image.png").read_bytes()? == bytes.from_ints([137, 80, 78, 71, 0, 255, 1, 2])?, "binary copy changed")?
  xsh_test.expect(!exists(stage / ".claude/projects/-box-repo/link.txt"), "symlink copied")?
  xsh_test.expect(!exists(stage / ".claude/projects/-box-repo-extra"), "unmapped extra copied")?
  xsh_test.expect(!exists(stage / ".claude/projects/-box-repo-unmapped"), "unmapped copied")?
  let hist_expected = [
    claude_row(BOX_REPO, f"run {BOX_REPO}/x {HISTORY_SECRET}")?,
    claude_row(BOX_REPO2, f"{BOX_REPO2}/x")?,
    claude_row(BOX_REPO, HISTORY_SECRET)?,
    "  " + claude_row(BOX_REPO, "spaces")? + "  ",
    claude_row(BOX_QPATH, "quote path")?,
    claude_row(BOX_SPATH, "slash path")?,
  ]
  xsh_test.same("claude history", (stage / ".cache/instabox-move-repo/claude-history.jsonl").read_text()?,
    hist_expected.join(separator: "\n") + "\n")?

  xsh_test.same("codex uuid1", (stage / ".codex/sessions/2026/01/02" / f"rollout-2026-01-02T00-00-00-{UUID1}.jsonl").read_text()?,
    (msg_row(BOX_REPO, f"text {BOX_REPO}/src {BOX_REPO2}/src {HISTORY_SECRET}")? + "\n")
      + (msg_row(BOX_REPO, f"path {BOX_QPATH}/x")? + "\n"))?
  xsh_test.same("codex uuid2", (stage / ".codex/sessions/2026/01/02" / f"rollout-2026-01-02T01-00-00-{UUID2}.jsonl").read_text()?,
    msg_row(BOX_REPO2, f"{BOX_REPO2}/src {BOX_REPO}/src")? + "\n")?
  xsh_test.same("codex archived", (stage / ".codex/archived_sessions/2025/12/31" / f"rollout-2025-12-31T00-00-00-{UUID4}.jsonl").read_text()?,
    msg_row(BOX_REPO, f"{BOX_REPO}/arch")? + "\n")?
  xsh_test.same("codex custom", (stage / ".codex/sessions/2026/01/04/rollout-custom.jsonl").read_text()?,
    msg_row(BOX_REPO, f"{BOX_REPO}/custom")? + "\n")?
  let orig_codex_binary = bytes.concat([bytes.from_text(msg_row(REPO_A, "bin")? + "\n"), bytes.from_ints([0, 1, 2, 255])?, bytes.from_text(f"{REPO_A}/bin")])?
  xsh_test.expect((stage / ".codex/sessions/2026/01/04" / f"rollout-binary-{UUID_LARGE}.jsonl").read_bytes()? == orig_codex_binary, "codex binary rewrites")?
  let large_stage = stage / ".codex/sessions/2026/01/05" / f"rollout-large-{UUID5}.jsonl"
  xsh_test.expect(exists(large_stage) and (large_stage.metadata()?.size ?? 0) > 4 * 1024 * 1024, "large rollout missing/truncated")?
  xsh_test.has("large rollout rewritten", large_stage.read_prefix(80)?.decode_lossy(), "{\"cwd\":\"/box/repo\",\"message\":\"/box/repo/x ")?
  xsh_test.expect(!exists(stage / ".codex/sessions/2026/01/05" / f"rollout-late-{UUID6}.jsonl"), "late cwd rollout copied")?
  xsh_test.expect(!exists(stage / ".codex/sessions/2026/01/03" / f"rollout-2026-01-03T00-00-00-{UUID3}.jsonl"), "extra cwd rollout copied")?
  xsh_test.expect(!exists(stage / ".codex/sessions/2026/01/04/other.jsonl"), "non-rollout copied")?
  xsh_test.expect(!exists(stage / ".codex/sessions/2026/01/02" / f"rollout-link-{UUID1}.jsonl"), "symlink rollout copied")?
  let codex_hist_expected = [
    codex_row(UUID1, f"prompt {BOX_REPO}/x {HISTORY_SECRET}")?,
    codex_row(UUID2, f"{BOX_REPO2}/x")?,
    codex_row(UUID4, f"{BOX_REPO}/arch")?,
    codex_row(UUID1, "listed twice")?,
  ]
  xsh_test.same("codex history", (stage / ".cache/instabox-move-repo/codex-history.jsonl").read_text()?,
    codex_hist_expected.join(separator: "\n") + "\n")?
  xsh_test.has("codex recent custom", out, f"      {{\n        \"id\": \"rollout-custom.jsonl\",\n        \"dir\": \"{BOX_REPO}\"\n      }},")?

  xsh_test.same_int("stage dir mode", mode_of(stage)?, 0o700)?
  xsh_test.same_int("project dir mode", mode_of(stage / ".claude/projects/-box-repo")?, 0o700)?
  xsh_test.same_int("copied file mode", mode_of(stage / ".claude/projects/-box-repo/session-1.jsonl")?, 0o600)?
  xsh_test.same_int("history file mode", mode_of(stage / ".cache/instabox-move-repo/claude-history.jsonl")?, 0o600)?
  xsh_test.same_int("apply file mode", mode_of(stage / ".cache/instabox-move-repo/apply-history.sh")?, 0o700)?
  let apply_text = (stage / ".cache/instabox-move-repo/apply-history.sh").read_text()?
  xsh_test.has("apply content", apply_text, "# Written by instabox-move-repo (history.xsh). Safe to run again.")?
  xsh_test.has("apply script", apply_text, "#!/usr/bin/env bash\n")?
  xsh_test.same_int("mtime kept", mtime_ns_of(stage / ".claude/projects/-box-repo/session-1.jsonl")?, 1700000001000 * 1000000)?
  xsh_test.same("source untouched", (rig.home / ".claude/projects/-a-repo/session-1.jsonl").read_text()?,
    (msg_row(REPO_A, f"see {REPO_A}/src and {REPO_A2}/src and {REPO_EXTRA}/x and {REPO_A}_more and {HISTORY_SECRET}")? + "\n")
      + (msg_row(REPO_A, f"escaped {QPATH}/file and raw {SPATH}\\file and {REPO_A}/z")? + "\n"))?

  let no_claude = run_history(rig.home, rig.home, full_map_args() + ["--out", "stage-nocl", "--no-claude"])?
  xsh_test.same_int("no-claude exit", no_claude.code, 0)?
  xsh_test.has("no-claude null", no_claude.out, "  \"claude\": null,")?
  xsh_test.has("no-claude entries", no_claude.out, "  \"entries\": [\n    \".cache\",\n    \".codex\"\n  ],")?
  xsh_test.expect(!exists(rig.home / "stage-nocl/.claude"), "claude staged when disabled")?
  let no_codex = run_history(rig.home, rig.home, full_map_args() + ["--out", "stage-nocod", "--no-codex"])?
  xsh_test.same_int("no-codex exit", no_codex.code, 0)?
  xsh_test.has("no-codex null", no_codex.out, "  \"codex\": null")?
  xsh_test.has("no-codex entries", no_codex.out, "  \"entries\": [\n    \".cache\",\n    \".claude\"\n  ],")?
  xsh_test.expect(!exists(rig.home / "stage-nocod/.codex"), "codex staged when disabled")?

  let prefix_only = run_history(rig.home, rig.home, ["--map", f"{REPO_A}={BOX_REPO}", "--out", "stage-prefix"])?
  xsh_test.same_int("prefix-only exit", prefix_only.code, 0)?
  xsh_test.expect(!exists(rig.home / "stage-prefix/.claude/projects/-box-repo2"), "repo2 copied by repo map")?
  xsh_test.has("prefix-only boundary", (rig.home / "stage-prefix/.claude/projects/-box-repo/session-1.jsonl").read_text()?,
    f"{REPO_A2}/src")?
  xsh_test.has("prefix-only mapped child", (rig.home / "stage-prefix/.claude/projects/-box-repo/session-1.jsonl").read_text()?,
    f"{BOX_REPO}/src")?
  xsh_test.expect(exists(rig.home / "stage-prefix/.claude/projects/-box-repo-child/child.jsonl"), "child under mapped prefix missing")?
  xsh_test.has("prefix-only codex sessions", prefix_only.out, "\"sessions\": 5,")?
  xsh_test.has("prefix-only codex history", prefix_only.out, "\"historyLines\": 3")?
  xsh_test.has("prefix-only claude history", prefix_only.out, "\"historyLines\": 3")?
  Ok(())
}

proc history_error_case() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = scratch.host_path()?
  let home = root / "home"
  home.mkdir(parents: true)?
  let help = run_history(home, home, ["--help"])?
  xsh_test.same_int("help exit", help.code, 0)?
  xsh_test.same("help text", help.out, "usage: xsh history.xsh (--plan plan.json | --map LOCAL=BOX ...) --out DIR [--no-claude] [--no-codex]\n")?
  let short_help = run_history(home, home, ["-h"])?
  xsh_test.same_int("short help exit", short_help.code, 0)?
  xsh_test.same("short help text", short_help.out, help.out)?
  let unknown = run_history(home, home, ["--bogus"])?
  xsh_test.same_int("unknown exit", unknown.code, 2)?
  xsh_test.same("unknown stderr", unknown.err, "history: unknown argument --bogus\n")?
  let missing = run_history(home, home, ["--map", f"{REPO_A}={BOX_REPO}"])?
  xsh_test.same_int("missing out exit", missing.code, 2)?
  xsh_test.same("missing out stderr", missing.err, "history: --out and --plan (or --map) are required\n")?
  let no_value = run_history(home, home, ["--out", "x", "--map"])?
  xsh_test.same_int("missing value exit", no_value.code, 2)?
  xsh_test.same("missing value stderr", no_value.err, "history: --map needs a value\n")?
  let bad_map = run_history(home, home, ["--out", "x", "--map", "=box"])?
  xsh_test.same_int("bad map exit", bad_map.code, 2)?
  xsh_test.same("bad map stderr", bad_map.err, "history: --map wants LOCAL=BOX, got =box\n")?
  let bad_map2 = run_history(home, home, ["--out", "x", "--map", "nobox"])?
  xsh_test.same_int("bad map2 exit", bad_map2.code, 2)?
  xsh_test.same("bad map2 stderr", bad_map2.err, "history: --map wants LOCAL=BOX, got nobox\n")?
  let absent = root / "no-such.json"
  let missing_plan = run_history(home, home, ["--plan", absent.display(), "--out", "x"])?
  xsh_test.same_int("missing plan exit", missing_plan.code, 2)?
  xsh_test.same("missing plan stderr", missing_plan.err,
    f"history: ENOENT: no such file or directory, open '{absent.display()}'\n")?
  xsh_test.same("missing plan stdout", missing_plan.out, "")?
  let bad_json = root / "bad.json"
  bad_json.write("{\"main\":")?
  let bad_plan = run_history(home, home, ["--plan", bad_json.display(), "--out", "x"])?
  xsh_test.same_int("bad plan json exit", bad_plan.code, 2)?
  xsh_test.same("bad plan json stderr", bad_plan.err, "history: Unexpected end of JSON input\n")?
  xsh_test.same("bad plan json stdout", bad_plan.out, "")?
  let bad_shape = root / "shape.json"
  bad_shape.write("{}")?
  let shape = run_history(home, home, ["--plan", bad_shape.display(), "--out", "x"])?
  xsh_test.same_int("bad shape exit", shape.code, 2)?
  xsh_test.same("bad shape stdout", shape.out, "")?
  let empty = run_history(home, home, ["--map", f"{REPO_A}={BOX_REPO}", "--out", "stage-empty"])?
  xsh_test.same_int(f"empty exit ({empty.out} {empty.err})", empty.code, 0)?
  xsh_test.has("empty claude", empty.out, "\"projects\": [],\n    \"sessions\": 0,\n    \"bytes\": 0,\n    \"recent\": [],\n    \"historyLines\": 0")?
  xsh_test.has("empty codex", empty.out, "\"sessions\": 0,\n    \"bytes\": 0,\n    \"recent\": [],\n    \"historyLines\": 0")?
  xsh_test.has("empty entries", empty.out, "  \"entries\": [\n    \".cache\"\n  ],")?
  xsh_test.has("empty out", empty.out, "  \"out\": \"stage-empty\"")?
  let null_home = root / "nullhome"
  put_text(null_home / ".claude/history.jsonl", "null\n")?
  let null_line = run_history(null_home, null_home, ["--map", f"{REPO_A}={BOX_REPO}", "--out", "stage-null"])?
  xsh_test.same_int("claude null line exit", null_line.code, 1)?
  xsh_test.same("claude null line stdout", null_line.out, "")?
  xsh_test.has("claude null line error", null_line.err, "Cannot read properties of null")?
  xsh_test.lacks("claude null line no secret", null_line.err, HISTORY_SECRET)?
  Ok(())
}

proc history_plan_case() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = scratch.host_path()?
  let rig = make_repo(root)?
  let plan_res = run_repo(rig.repo, ["--json"])?
  xsh_test.same_int(f"plan generation exit ({plan_res.out} {plan_res.err})", plan_res.code, 0)?
  let plan_file = root / "plan.json"
  plan_file.write(plan_res.out)?
  let home = root / "home"
  home.mkdir(parents: true)?
  let main_path = rig.repo.display()
  let out_path = rig.wt_out.display()
  let inside_path = rig.wt_inside.display()
  let gone_path = rig.wt_gone.display()
  let main2 = main_path + "2"

  let main_proj = home / ".claude/projects" / claude_dir_name(main_path)
  put_timed(main_proj / "main.jsonl",
    msg_row(main_path, f"main {main_path}/src and {out_path}/src and {main2}/src")? + "\n", 1700000300000)?
  let out_proj = home / ".claude/projects" / claude_dir_name(out_path)
  put_timed(out_proj / "out.jsonl", msg_row(out_path, f"out {out_path}/x")? + "\n", 1700000301000)?
  let collide_proj = home / ".claude/projects" / claude_dir_name(main2)
  put_timed(collide_proj / "collide.jsonl", msg_row(main2, f"collide {main2}/x")? + "\n", 1700000302000)?

  const U1 = "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa"
  const U2 = "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb"
  const U3 = "cccccccc-cccc-4ccc-8ccc-cccccccccccc"
  const U4 = "dddddddd-dddd-4ddd-8ddd-dddddddddddd"
  let codex = home / ".codex"
  put_timed(codex / "sessions/2026/03/01" / f"rollout-2026-03-01T00-00-00-{U1}.jsonl",
    msg_row(main_path, f"main {main_path}/x")? + "\n", 1700000310000)?
  put_timed(codex / "sessions/2026/03/01" / f"rollout-2026-03-01T01-00-00-{U2}.jsonl",
    msg_row(out_path, f"out {out_path}/x")? + "\n", 1700000311000)?
  put_timed(codex / "sessions/2026/03/01" / f"rollout-2026-03-01T02-00-00-{U3}.jsonl",
    msg_row(gone_path, f"gone {gone_path}/x")? + "\n", 1700000312000)?
  put_timed(codex / "sessions/2026/03/01" / f"rollout-2026-03-01T03-00-00-{U4}.jsonl",
    msg_row(main2, f"collide {main2}/x")? + "\n", 1700000313000)?

  let res = run_history(root, home, ["--plan", plan_file.display(), "--out", "stage"])?
  xsh_test.same_int(f"plan history exit ({res.out} {res.err})", res.code, 0)?
  xsh_test.same("plan history stderr", res.err, "")?
  xsh_test.lacks("plan no secret", res.out, HISTORY_SECRET)?
  let out = res.out
  let main_json = json.encode(main_path)?
  let gone_json = json.encode(gone_path)?
  xsh_test.has("plan main map", out, f"      \"from\": {main_json},\n      \"to\": \"/data/workspace/repo\"")?
  xsh_test.has("plan inside map", out, f"      \"to\": \"/data/workspace/repo/.claude/worktrees/inside\"")?
  xsh_test.has("plan out map", out, "      \"to\": \"/data/workspace/repo.worktrees/repo-out\"")?
  xsh_test.has("plan detached map", out, "      \"to\": \"/data/workspace/repo.worktrees/repo-detached\"")?
  xsh_test.lacks("plan prunable not mapped", out, gone_json)?
  xsh_test.has("plan claude sessions", out, "\"sessions\": 2,")?
  xsh_test.has("plan claude history", out, "\"historyLines\": 0")?
  xsh_test.has("plan codex sessions", out, "\"sessions\": 2,")?

  let box_main = "/data/workspace/repo"
  let box_out = "/data/workspace/repo.worktrees/repo-out"
  let stage = root / "stage"
  let box_main_proj = stage_project(stage, box_main)
  xsh_test.same("plan claude main rewrites", (box_main_proj / "main.jsonl").read_text()?,
    msg_row(box_main, f"main {box_main}/src and {box_out}/src and {main2}/src")? + "\n")?
  let box_out_proj = stage_project(stage, box_out)
  xsh_test.same("plan claude out rewrites", (box_out_proj / "out.jsonl").read_text()?,
    msg_row(box_out, f"out {box_out}/x")? + "\n")?
  xsh_test.expect(!exists(stage / ".claude/projects" / claude_dir_name(main2)), "prefixed main2 project copied")?
  xsh_test.same("plan codex main rewrites",
    (stage / ".codex/sessions/2026/03/01" / f"rollout-2026-03-01T00-00-00-{U1}.jsonl").read_text()?,
    msg_row(box_main, f"main {box_main}/x")? + "\n")?
  xsh_test.same("plan codex out rewrites",
    (stage / ".codex/sessions/2026/03/01" / f"rollout-2026-03-01T01-00-00-{U2}.jsonl").read_text()?,
    msg_row(box_out, f"out {box_out}/x")? + "\n")?
  xsh_test.expect(!exists(stage / ".codex/sessions/2026/03/01" / f"rollout-2026-03-01T02-00-00-{U3}.jsonl"), "prunable rollout copied")?
  xsh_test.expect(!exists(stage / ".codex/sessions/2026/03/01" / f"rollout-2026-03-01T03-00-00-{U4}.jsonl"), "prefix collision rollout copied")?
  Ok(())
}

proc stage_project(stage: Path, box_path: Str) -> Path {
  stage / ".claude/projects" / claude_dir_name(box_path)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  match name {
    "repo-plan" => repo_plan_case()
    "repo-json-keep-skip" => repo_json_case()
    "repo-list0" => repo_list_case()
    "repo-errors" => repo_error_case()
    "history-map-staging" => check_history_map_case()
    "history-errors" => history_error_case()
    "history-plan-staging" => history_plan_case()
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "repo-plan",
  "repo-json-keep-skip",
  "repo-list0",
  "repo-errors",
  "history-map-staging",
  "history-errors",
  "history-plan-staging",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
