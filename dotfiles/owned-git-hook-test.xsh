use xsh_test

type Rig = {home: Path, repo: Path, bin: Path, path: Str}

const OWNED = "git@github.com:laputa-systems/example"
const CONFIG = "[[repos]]\nrepo = \"local\"\nhooks = [{ id = \"look\", name = \"look\", language = \"system\", entry = \"sh -c 'cat tracked > seen'\", pass_filenames = false, always_run = true, stages = [\"pre-commit\"] }, { id = \"pushed\", name = \"pushed\", language = \"system\", entry = \"sh -c 'cat tracked > pushed; test ! -e refuse'\", pass_filenames = false, always_run = true, stages = [\"pre-push\"] }]\n"
let prek_stub = r"""#!/bin/sh
printf 'args: %s\n' "$*" >> "$HOME/prek-calls"
printf 'gitdir: %s\n' "${GIT_DIR-unset}" >> "$HOME/prek-calls"
case $* in
    *--files0-from*) tr '\0' '\n' < "${11}" >> "$HOME/prek-calls" ;;
esac
exit "$(cat "$HOME/prek-status")"
"""

let source = p".".resolve()?

proc git(rig: Rig, argv: List[Str], extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  var overlay: Map[Str] = {HOME: rig.home.display(), PATH: rig.path, GIT_CONFIG_NOSYSTEM: "1"}
  for {key, value} in extra { overlay = overlay.set(key, value) }
  var drop = ["XDG_CONFIG_HOME", "GIT_CONFIG_GLOBAL", "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "PREK_HOME"]
  if "GH_HOST" not in extra { drop = drop.push("GH_HOST") }
  xsh_test.exec(["git"] + argv, rig.repo, overlay: overlay, drop: drop)
}

proc git_ok(rig: Rig, argv: List[Str], extra: Map[Str] = {}) -> Result[Unit, Error] {
  let done = git(rig, argv, extra)?
  xsh_test.same_int(f"git {argv.join(separator: " ")}: {done.err}", done.code, 0)
}

proc rig_at(root: Path, remote: Str, config: Str, prek: Bool) -> Result[Rig, Error] {
  let rig = Rig(home: fp"{root}/home", repo: fp"{root}/repo", bin: fp"{root}/bin", path: f"{root}/bin:/usr/bin:/bin:/usr/sbin:/sbin")
  fp"{rig.home}/.config/git".mkdir(parents: true)?
  rig.repo.mkdir()?
  rig.bin.mkdir()?
  for name in ["config", "owned-hook", "owned-hooks.gitconfig", "prek.toml"] {
    fp"{rig.home}/.config/git/{name}".symlink(to: fp"{source}/dotfiles/base/.config/git/{name}")?
  }
  fp"{rig.bin}/git".symlink(to: process.which("git")?)?
  if prek {
    xsh_test.write_exec(fp"{rig.bin}/prek", prek_stub)?
    fp"{rig.home}/prek-status".write("0\n")?
  }
  git_ok(rig, ["init", "-q", "-b", "main"])?
  git_ok(rig, ["init", "-q", "--bare", f"{root}/remote.git"])?
  git_ok(rig, ["remote", "add", "origin", remote])?
  git_ok(rig, ["remote", "set-url", "--push", "origin", f"{root}/remote.git"])?
  fp"{rig.repo}/tracked".write("committed\n")?
  if config != "" { fp"{rig.repo}/prek.toml".write(config)? }
  git_ok(rig, ["add", "-A"])?
  git_ok(rig, ["commit", "-q", "--no-verify", "-m", "test: seed the repository"])?
  if prek { fp"{rig.home}/prek-calls".write("")? }
  Ok(rig)
}

proc commit(rig: Rig, subject: Str, extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  git(rig, ["commit", "-q", "--allow-empty", "-m", subject], extra)
}

proc calls(rig: Rig) -> Result[Str, Error] {
  fp"{rig.home}/prek-calls".read_text()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = scratch.host_path()?
  match name {
    "subjects-are-checked-without-prek" => {
      let rig = rig_at(root, OWNED, CONFIG, false)?
      let longest = "fix: " + ["x" for _ in range(67)].join(separator: "")
      for subject in ["up", "Add a thing", "feat: Add a thing", "feat: add a thing.", "feature: add a thing", "feat add a thing", longest + "x"] {
        let refused = commit(rig, subject)?
        xsh_test.same_int(subject, refused.code, 1)?
        xsh_test.has(subject, refused.err, f"commit-msg: refused subject ({subject.count_chars()} characters): {subject}")?
      }
      for subject in ["feat: add a thing", "fix(sync)!: XSH reads the lock", "docs: `sync` needs a target", longest, "Merge branch 'x'", "Revert \"Upstream Change.\"", "fixup! Upstream Change."] {
        let accepted = commit(rig, subject)?
        xsh_test.same_int(f"{subject}: {accepted.err}", accepted.code, 0)?
      }
      Ok()
    }
    "staged-files-reach-prek-and-its-failure-stops-the-commit" => {
      let rig = rig_at(root, OWNED, CONFIG, true)?
      fp"{rig.repo}/a name".write("x\n")?
      git_ok(rig, ["add", "a name"])?
      fp"{rig.repo}/tracked".write("unstaged\n")?
      fp"{rig.home}/prek-status".write("1\n")?
      xsh_test.same_int("failing prek", commit(rig, "feat: add a file")?.code, 1)?
      xsh_test.has("calls", calls(rig)?, "args: run --config prek.toml --stage pre-commit")?
      xsh_test.has("calls", calls(rig)?, "\na name\n")?
      xsh_test.lacks("calls", calls(rig)?, "tracked")?
      fp"{rig.home}/prek-status".write("0\n")?
      xsh_test.same_int("passing prek", commit(rig, "feat: add a file")?.code, 0)
    }
    "pre-push-runs-prek-without-git-variables" => {
      let rig = rig_at(root, OWNED, CONFIG, true)?
      git_ok(rig, ["worktree", "add", "-q", f"{root}/linked", "-b", "side"])?
      let linked = Rig(home: rig.home, repo: fp"{root}/linked", bin: rig.bin, path: rig.path)
      fp"{rig.home}/prek-calls".write("")?
      git_ok(linked, ["push", "-q", "origin", "side"])?
      xsh_test.has("calls", calls(rig)?, "args: hook-impl --config prek.toml --hook-type=pre-push")?
      xsh_test.has("calls", calls(rig)?, "gitdir: unset\n")?
      fp"{rig.home}/prek-status".write("1\n")?
      git_ok(linked, ["commit", "-q", "--no-verify", "--allow-empty", "-m", "test: another commit"])?
      xsh_test.expect(git(linked, ["push", "-q", "origin", "side"])?.code != 0, "a failing pre-push hook let the push through")
    }
    "other-repositories-are-left-alone" => {
      let foreign = rig_at(fp"{root}/foreign", "https://github.com/upstream/example", CONFIG, true)?
      xsh_test.same_int("foreign remote", commit(foreign, "Upstream Style.")?.code, 0)?
      git_ok(foreign, ["push", "-q", "origin", "main"])?
      xsh_test.same("foreign calls", calls(foreign)?, "")?
      let unconfigured = rig_at(fp"{root}/unconfigured", "https://github.com/joshuarli/example", "", true)?
      xsh_test.same_int("no prek.toml", commit(unconfigured, "Any Style.")?.code, 0)?
      xsh_test.same("unconfigured calls", calls(unconfigured)?, "")
    }
    "laputa-systems-clones-without-a-prek-toml-get-the-default" => {
      let rig = rig_at(root, OWNED, "", true)?
      xsh_test.same_int("subject", commit(rig, "up")?.code, 1)?
      fp"{rig.repo}/added".write("x\n")?
      git_ok(rig, ["add", "added"])?
      git_ok(rig, ["commit", "-q", "-m", "feat: add a file"])?
      xsh_test.has("calls", calls(rig)?, f"args: run --config {rig.home}/.config/git/prek.toml --stage pre-commit")?
      git_ok(rig, ["push", "-q", "origin", "main"])
    }
    "the-default-refuses-a-malformed-file-outside-fixtures" => {
      guard let real = process.which("prek") else {
        print "SKIP prek unavailable"
        return Ok()
      }
      let rig = rig_at(root, OWNED, "", false)?
      fp"{rig.bin}/prek".symlink(to: real)?
      fp"{rig.repo}/parser-tests".mkdir()?
      fp"{rig.repo}/parser-tests/bad.json".write("{")?
      fp"{rig.repo}/tsconfig.json".write("{} // comment\n")?
      git_ok(rig, ["add", "-A"])?
      git_ok(rig, ["commit", "-q", "-m", "test: add a malformed fixture"])?
      fp"{rig.repo}/bad.json".write("{")?
      git_ok(rig, ["add", "-A"])?
      let refused = commit(rig, "feat: add a malformed file")?
      xsh_test.same_int("malformed file", refused.code, 1)?
      xsh_test.has("reason", refused.out + refused.err, "bad.json: Failed to json decode")
    }
    "every-owned-remote-form-is-checked" => {
      let remotes = ["git@github.com:joshuarli/x", "git@github.com:laputa-systems/x.git", "https://github.com/joshuarli/x", "https://github.com/laputa-systems/x.git"]
      for index in range(remotes.len()) {
        let remote = remotes[index]
        let rig = rig_at(fp"{root}/r{index}", remote, CONFIG, false)?
        xsh_test.same_int(remote, commit(rig, "up")?.code, 1)?
      }
      Ok()
    }
    "configured-forge-host-activates-owned-hooks" => {
      let forge_env: Map[Str] = {GH_HOST: "Forge.Example"}
      let https_rig = rig_at(fp"{root}/forge-https", "https://forge.example/laputa-systems/example", "", true)?
      xsh_test.same_int("forge default subject", commit(https_rig, "up", forge_env)?.code, 1)?
      fp"{https_rig.repo}/added".write("x\n")?
      git_ok(https_rig, ["add", "added"], forge_env)?
      git_ok(https_rig, ["commit", "-q", "-m", "feat: add a file"], forge_env)?
      xsh_test.has("forge default config", calls(https_rig)?, f"args: run --config {https_rig.home}/.config/git/prek.toml --stage pre-commit")?
      xsh_test.same_int("forge host needs GH_HOST", commit(https_rig, "up")?.code, 0)?
      let ssh_rig = rig_at(fp"{root}/forge-ssh", "git@forge.example:joshuarli/example", CONFIG, false)?
      xsh_test.same_int("forge ssh subject", commit(ssh_rig, "up", forge_env)?.code, 1)?
      xsh_test.same_int("forge ssh valid subject", commit(ssh_rig, "feat: add a thing", forge_env)?.code, 0)?
      let port_rig = rig_at(fp"{root}/forge-port", "https://forge.example:8443/laputa-systems/example", CONFIG, false)?
      xsh_test.same_int("forge port subject", commit(port_rig, "up", {GH_HOST: "forge.example:8443"})?.code, 1)?
      let evil_rig = rig_at(fp"{root}/forge-evil", "https://evil.example/laputa-systems/example", CONFIG, false)?
      xsh_test.same_int("foreign host stays alone", commit(evil_rig, "up", forge_env)?.code, 0)?
      let invalid_rig = rig_at(fp"{root}/forge-invalid", "https://forge.example/laputa-systems/example", CONFIG, false)?
      xsh_test.same_int("invalid GH_HOST stays alone", commit(invalid_rig, "up", {GH_HOST: "forge.example/x"})?.code, 0)
    }
    "real-prek-runs-both-stages-and-leaves-unstaged-edits" => {
      guard let real = process.which("prek") else {
        print "SKIP prek unavailable"
        return Ok()
      }
      let rig = rig_at(root, OWNED, CONFIG, false)?
      fp"{rig.bin}/prek".symlink(to: real)?
      fp"{rig.repo}/added".write("x\n")?
      git_ok(rig, ["add", "added"])?
      fp"{rig.repo}/tracked".write("unstaged\n")?
      git_ok(rig, ["commit", "-q", "-m", "feat: add a file"])?
      xsh_test.same("seen at commit", fp"{rig.repo}/seen".read_text()?, "unstaged\n")?
      git_ok(rig, ["push", "-q", "origin", "main"])?
      xsh_test.same("seen at push", fp"{rig.repo}/pushed".read_text()?, "unstaged\n")?
      fp"{rig.repo}/refuse".write("")?
      git_ok(rig, ["commit", "-q", "--allow-empty", "-m", "test: another commit"])?
      xsh_test.expect(git(rig, ["push", "-q", "origin", "main"])?.code != 0, "a failing pre-push hook let the push through")
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = ["subjects-are-checked-without-prek", "staged-files-reach-prek-and-its-failure-stops-the-commit", "pre-push-runs-prek-without-git-variables",
             "other-repositories-are-left-alone", "laputa-systems-clones-without-a-prek-toml-get-the-default",
             "the-default-refuses-a-malformed-file-outside-fixtures", "every-owned-remote-form-is-checked", "configured-forge-host-activates-owned-hooks",
             "real-prek-runs-both-stages-and-leaves-unstaged-edits"]
var failed = 0
for name in if args.len() == 0 { cases } else { args } {
  if !xsh_test.report(name, run_case(name)) { failed += 1 }
}
exit 1 when failed > 0
