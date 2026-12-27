use xsh_test

type Rig = {home: Path, repo: Path, bin: Path, path: Str}

const OWNED = "git@github.com:laputa-systems/example"
const SETTINGS = "exclude = [\"kept.json\", \"kept/\"]\n"
const HOOK_FILES = ["config", "owned-hook", "owned-hooks.gitconfig"]

let source = p".".resolve()?
let key_header = "-----BEGIN RSA PRIVATE" + " KEY-----\n"

proc runtime_cache() -> Result[Str, Error] {
  let home = env.get("HOME")?
  let caches = env.get("XDG_CACHE_HOME") ?? f"{home}/.cache"
  Ok(env.get("SYNC_XSH_CACHE") ?? f"{caches}/usr-xsh")
}

proc git(rig: Rig, argv: List[Str], extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  var overlay: Map[Str] = {HOME: rig.home.display(), PATH: rig.path, GIT_CONFIG_NOSYSTEM: "1", SYNC_XSH_CACHE: runtime_cache()?}
  for {key, value} in extra { overlay = overlay.set(key, value) }
  var drop = ["XDG_CONFIG_HOME", "GIT_CONFIG_GLOBAL", "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "SYNC_XSH_ASSET"]
  if "GH_HOST" not in extra { drop = drop.push("GH_HOST") }
  xsh_test.exec(["git"] + argv, rig.repo, overlay: overlay, drop: drop)
}

proc git_ok(rig: Rig, argv: List[Str], extra: Map[Str] = {}) -> Result[Unit, Error] {
  let done = git(rig, argv, extra)?
  xsh_test.same_int(f"git {argv.join(separator: " ")}: {done.err}", done.code, 0)
}

proc rig_at(root: Path, remote: Str, settings: Str = "") -> Result[Rig, Error] {
  let rig = Rig(home: fp"{root}/home", repo: fp"{root}/repo", bin: fp"{root}/bin", path: f"{root}/bin:/usr/bin:/bin:/usr/sbin:/sbin")
  fp"{rig.home}/.config/git".mkdir(parents: true)?
  rig.repo.mkdir()?
  rig.bin.mkdir()?
  for name in HOOK_FILES { fp"{rig.home}/.config/git/{name}".symlink(to: fp"{source}/dotfiles/base/.config/git/{name}")? }
  fp"{rig.bin}/git".symlink(to: process.which("git")?)?
  git_ok(rig, ["init", "-q", "-b", "main"])?
  git_ok(rig, ["init", "-q", "--bare", "-b", "main", f"{root}/remote.git"])?
  git_ok(rig, ["remote", "add", "origin", remote])?
  git_ok(rig, ["remote", "set-url", "--push", "origin", f"{root}/remote.git"])?
  fp"{rig.repo}/tracked".write("committed\n")?
  if settings != "" { fp"{rig.repo}/owned-hooks.toml".write(settings)? }
  git_ok(rig, ["add", "-A"])?
  git_ok(rig, ["commit", "-q", "--no-verify", "-m", "test: seed the repository"])?
  Ok(rig)
}

proc commit(rig: Rig, subject: Str, extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  git(rig, ["commit", "-q", "--allow-empty", "-m", subject], extra)
}

proc stage(rig: Rig, name: Str, content: Bytes) -> Result[Unit, Error] {
  let location = fp"{rig.repo}/{name}"
  location.parent().mkdir(parents: true)?
  location.write(content)?
  git_ok(rig, ["add", "-f", "--", name])
}

proc accepted(rig: Rig, label: Str, extra: Map[Str] = {}) -> Result[Unit, Error] {
  let done = commit(rig, "feat: add files", extra)?
  xsh_test.same_int(f"{label}: {done.err}", done.code, 0)
}

proc refused(rig: Rig, lines: List[Str], extra: Map[Str] = {}) -> Result[Unit, Error] {
  let done = commit(rig, "feat: add files", extra)?
  let shown = done.out + done.err
  xsh_test.same_int(shown, done.code, 1)?
  for line in lines { xsh_test.has("refusal", shown, f"pre-commit: {line}")? }
  xsh_test.same_int(shown, [line for line in shown.lines() if line.starts_with("pre-commit: ")].len(), lines.len() + 1)
}

proc fake_usr(root: Path, launcher: Str) -> Result[Path, Error] {
  let usr = fp"{root}/usr"
  fp"{usr}/dotfiles/base/.config/git".mkdir(parents: true)?
  fp"{usr}/bootstrap".mkdir()?
  let entry = fp"{usr}/dotfiles/base/.config/git/owned-hook"
  xsh_test.write_exec(entry, fp"{source}/dotfiles/base/.config/git/owned-hook".read_text()?)?
  fp"{usr}/bootstrap/xsh-run".write(launcher)?
  Ok(entry)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = scratch.host_path()?
  match name {
    "subjects-are-checked" => {
      let rig = rig_at(root, OWNED)?
      let longest = "fix: " + ["x" for _ in range(67)].join(separator: "")
      for subject in ["up", "Add a thing", "feat: Add a thing", "feat: add a thing.", "feature: add a thing", "feat add a thing", longest + "x"] {
        let refusal = commit(rig, subject)?
        xsh_test.same_int(subject, refusal.code, 1)?
        xsh_test.has(subject, refusal.err, f"commit-msg: refused subject ({subject.count_chars()} characters): {subject}")?
      }
      fp"{root}/message".write(b"feat: \xff x\n")?
      let undecodable = git(rig, ["commit", "-q", "--allow-empty", "-F", f"{root}/message"])?
      xsh_test.same_int("undecodable subject", undecodable.code, 1)?
      xsh_test.has("undecodable subject", undecodable.err, "commit-msg: refused subject (9 characters): feat: \u{fffd} x")?
      for subject in ["feat: add a thing", "fix(sync)!: XSH reads the lock", "docs: `sync` needs a target", longest, "Merge branch 'x'", "Revert \"Upstream Change.\"", "fixup! Upstream Change."] {
        let done = commit(rig, subject)?
        xsh_test.same_int(f"{subject}: {done.err}", done.code, 0)?
      }
      Ok()
    }
    "each-check-refuses-its-files" => {
      let rig = rig_at(root, OWNED)?
      stage(rig, "a.json", b"{\"a\": 1,}")?
      stage(rig, "b.json", b"{\"n\": 18446744073709551615, \"a\": {\"k\": 1, \"k\": 2}}")?
      stage(rig, "c.JSON", b"\"\xff\"")?
      stage(rig, "Cargo.lock", b"a = 1\na = 2\n")?
      stage(rig, "d.toml", b"a = nan\nb = = 1\n")?
      stage(rig, "e.yaml", b"a: 1\n---\nb: [1\n")?
      stage(rig, "f.yml", b"a: !Ref x\nb: {k: 1, \"k\": 2}\n")?
      stage(rig, "g.yaml", b"1: a\n0x1: b\n")?
      stage(rig, "h.yaml", b"a: !custom x\n<<: 3\n")?
      stage(rig, "i.yaml", b"a: \x01\n")?
      stage(rig, ".clang-format", b"a: *missing\n")?
      stage(rig, "key.txt", bytes.concat([b"\0\xff", bytes.from_text(key_header)]))?
      stage(rig, "large.bin", bytes.zero(2048 * 1024 + 1)?)?
      refused(rig, ["a.json: line 1:", "b.json: line 1: duplicate key", "c.JSON: not UTF-8", "Cargo.lock: line 2:", "d.toml: line 2:", "e.yaml: line 4:", "f.yml: line 2: duplicate key k",
                    "g.yaml: line 2: duplicate key 1", "h.yaml: line 2: a merge key", "i.yaml: a control character", ".clang-format: line 1:", "key.txt: private key", "large.bin: 2049 KB exceeds 2048 KB"])
    }
    "valid-and-excluded-files-pass" => {
      let rig = rig_at(root, OWNED)?
      stage(rig, "a.json", b"\xef\xbb\xbf{\"n\": [18446744073709551615, -1e999], \"a:1\": 0, \"a:2\": 0}")?
      stage(rig, "a.toml", b"a = [nan, -inf]\n")?
      stage(rig, "a.yaml", b"%YAML 1.1\n---\nbase: &b {k: 1}\nuse:\n  <<: *b\n  k: 2\n1: !Ref x\n2: .nan\n---\n? [a]\n: b\n")?
      stage(rig, "empty.yaml", b"")?
      stage(rig, "tsconfig.json", b"{} // comment\n")?
      stage(rig, ".vscode/settings.json", b"// comment\n{}\n")?
      stage(rig, "parser-tests/bad.json", b"{")?
      stage(rig, "third_party/x/key.pem", bytes.from_text(key_header))?
      stage(rig, "docs/tls.md", bytes.from_text(key_header))?
      stage(rig, "conflict.txt", b"<<<<<<< ours\n")?
      stage(rig, "full.bin", bytes.zero(2048 * 1024)?)?
      stage(rig, "stored.bin", bytes.zero(2048 * 1024 + 1)?)?
      stage(rig, ".gitattributes", b"stored.bin filter=lfs\n")?
      fp"{rig.repo}/dangling.json".symlink(to: p"missing")?
      git_ok(rig, ["add", "dangling.json"])?
      accepted(rig, "valid files")
    }
    "any-file-name-is-checked" => {
      let rig = rig_at(root, OWNED)?
      stage(rig, "a b.json", b"{")?
      stage(rig, "-c\nd.json", b"{")?
      refused(rig, ["a b.json: line 1:", "-c\nd.json: line 1:"])?
      git_ok(rig, ["rm", "-q", "-f", "--", "a b.json", "-c\nd.json"])?
      let raw = Path.parse_bytes(bytes.concat([rig.repo.bytes(), b"/n\xff.json"]))?
      if raw.write(b"{") is Err(_) {
        print "SKIP this filesystem has no names outside UTF-8"
        return Ok()
      }
      git_ok(rig, ["add", "-A"])?
      refused(rig, ["n\u{fffd}.json: line 1:"])
    }
    "deleted-renamed-and-missing-files-pass" => {
      let rig = rig_at(root, OWNED)?
      stage(rig, "bad.json", b"{")?
      stage(rig, "large.bin", bytes.zero(3 * 1024 * 1024)?)?
      git_ok(rig, ["commit", "-q", "--no-verify", "-m", "test: add files"])?
      git_ok(rig, ["rm", "-q", "bad.json"])?
      git_ok(rig, ["mv", "large.bin", "moved.bin"])?
      stage(rig, "gone.json", b"{")?
      fp"{rig.repo}/gone.json".remove()?
      accepted(rig, "deleted, renamed and missing")?
      stage(rig, "whole.json", b"{}")?
      git_ok(rig, ["commit", "-q", "--no-verify", "-m", "test: add a file"])?
      fp"{rig.repo}/whole.json".write("{")?
      git_ok(rig, ["mv", "whole.json", "renamed.json"])?
      refused(rig, ["renamed.json: line 1:"])
    }
    "the-working-tree-is-read-and-left-alone" => {
      let rig = rig_at(root, OWNED)?
      stage(rig, "partly.json", b"{}")?
      fp"{rig.repo}/partly.json".write("{")?
      fp"{rig.repo}/tracked".write("unstaged\n")?
      refused(rig, ["partly.json: line 1:"])?
      xsh_test.same("staged file", fp"{rig.repo}/partly.json".read_text()?, "{")?
      xsh_test.same("unstaged file", fp"{rig.repo}/tracked".read_text()?, "unstaged\n")
    }
    "names-that-differ-in-case-conflict" => {
      let rig = rig_at(root, OWNED)?
      let blob = git(rig, ["rev-parse", "HEAD:tracked"])?.out.trim()
      for path in ["docs/a", "Straße"] { git_ok(rig, ["update-index", "--add", "--cacheinfo", f"100644,{blob},{path}"])? }
      git_ok(rig, ["commit", "-q", "--no-verify", "-m", "test: add names"])?
      for path in ["Docs/b", "STRAßE", "TRACKED"] { git_ok(rig, ["update-index", "--add", "--cacheinfo", f"100644,{blob},{path}"])? }
      let conflicts = [f"{path}: conflicts with another path" for path in ["Docs", "STRAßE", "Straße", "TRACKED", "docs", "tracked"]]
      refused(rig, conflicts)?
      let many = [argument for index in range(400) for argument in ["--cacheinfo", f"100644,{blob},many/{index}"]]
      git_ok(rig, ["update-index", "--add"] + many)?
      refused(rig, conflicts)?
      git_ok(rig, ["commit", "-q", "--no-verify", "-m", "test: add conflicts"])?
      stage(rig, "other", b"x\n")?
      accepted(rig, "an unrelated commit beside existing conflicts")?
      git_ok(rig, ["update-index", "--add"] + [argument.replace("many/", with: "more/") for argument in many])?
      accepted(rig, "an unrelated large commit beside existing conflicts")
    }
    "markers-are-refused-only-while-merging" => {
      let main = rig_at(root, OWNED)?
      git_ok(main, ["worktree", "add", "-q", f"{root}/linked", "-b", "side"])?
      let linked = Rig(home: main.home, repo: fp"{root}/linked", bin: main.bin, path: main.path)
      for rig in [main, linked] {
        stage(rig, "tracked", bytes.from_text(f"{rig.repo}\n"))?
        accepted(rig, "a change on each side")?
      }
      for {rig, other} in [{rig: main, other: "side"}, {rig: linked, other: "main~1"}] {
        xsh_test.expect(git(rig, ["-c", "rerere.enabled=false", "merge", "-q", other])?.code != 0, "the merge did not conflict")?
        git_ok(rig, ["add", "tracked"])?
        let marked = git(rig, ["commit", "-q", "--no-edit"])?
        xsh_test.same_int("markers", marked.code, 1)?
        xsh_test.has("markers", marked.err, "pre-commit: tracked: merge conflict marker")?
        stage(rig, "tracked", b"resolved\n")?
        git_ok(rig, ["commit", "-q", "--no-edit"])?
      }
      Ok()
    }
    "linked-detached-and-partial-clones-are-checked" => {
      let main = rig_at(root, OWNED)?
      git_ok(main, ["push", "-q", "origin", "main"])?
      git_ok(main, ["config", "-f", f"{root}/remote.git/config", "uploadpack.allowFilter", "true"])?
      git_ok(main, ["worktree", "add", "-q", "--detach", f"{root}/linked"])?
      git_ok(main, ["clone", "-q", "--filter=blob:none", "--no-checkout", f"file://{root}/remote.git", f"{root}/partial"])?
      for name in ["linked", "partial"] {
        let rig = Rig(home: main.home, repo: fp"{root}/{name}", bin: main.bin, path: main.path)
        if name == "partial" {
          git_ok(rig, ["remote", "set-url", "origin", OWNED])?
          git_ok(rig, ["read-tree", "HEAD"])?
          git_ok(rig, ["update-index", "--skip-worktree", "tracked"])?
        }
        stage(rig, "bad.json", b"{")?
        refused(rig, ["bad.json: line 1:"], {GIT_NO_LAZY_FETCH: "1"})?
        stage(rig, "bad.json", b"{}")?
        accepted(rig, name, {GIT_NO_LAZY_FETCH: "1"})?
      }
      Ok()
    }
    "a-repository-lists-its-own-exclusions" => {
      let rig = rig_at(root, "https://github.com/joshuarli/example", SETTINGS)?
      stage(rig, "kept.json", b"{")?
      stage(rig, "kept/bad.toml", b"=")?
      accepted(rig, "listed paths")?
      stage(rig, "kept.json.toml", b"=")?
      refused(rig, ["kept.json.toml: line 1:"])?
      fp"{rig.repo}/owned-hooks.toml".write("exclude = \"kept\"\n")?
      let malformed = commit(rig, "feat: add files")?
      xsh_test.same_int("malformed settings", malformed.code, 1)?
      xsh_test.has("malformed settings", malformed.err, "exclude")
    }
    "other-repositories-are-left-alone" => {
      let foreign = rig_at(fp"{root}/foreign", "https://github.com/upstream/example", SETTINGS)?
      let unconfigured = rig_at(fp"{root}/unconfigured", "https://github.com/joshuarli/example")?
      for rig in [foreign, unconfigured] {
        stage(rig, "bad.json", b"{")?
        xsh_test.same_int("another repository", commit(rig, "Upstream Style.")?.code, 0)?
        git_ok(rig, ["push", "-q", "origin", "main"])?
      }
      Ok()
    }
    "github-is-read-over-https-and-pushed-over-ssh" => {
      let rig = rig_at(root, "https://github.com/joshuarli/x")?
      git_ok(rig, ["config", "--unset", "remote.origin.pushurl"])?
      xsh_test.same("fetch", git(rig, ["remote", "get-url", "origin"])?.out, "https://github.com/joshuarli/x\n")?
      xsh_test.same("push", git(rig, ["remote", "get-url", "--push", "origin"])?.out, "git@github.com:joshuarli/x\n")
    }
    "every-owned-remote-form-is-checked" => {
      let remotes = ["git@github.com:joshuarli/x", "git@github.com:laputa-systems/x.git", "https://github.com/joshuarli/x", "https://user@GitHub.com:443/laputa-systems/x.git", "ssh://git@github.com/joshuarli/x"]
      for index in range(remotes.len()) {
        let remote = remotes[index]
        let rig = rig_at(fp"{root}/r{index}", remote, SETTINGS)?
        xsh_test.same_int(remote, commit(rig, "up")?.code, 1)?
      }
      Ok()
    }
    "configured-forge-host-activates-owned-hooks" => {
      let forge_env: Map[Str] = {GH_HOST: " Forge.Example"}
      let https_rig = rig_at(fp"{root}/forge-https", "https://forge.example/laputa-systems/example")?
      xsh_test.same_int("forge default subject", commit(https_rig, "up", forge_env)?.code, 1)?
      stage(https_rig, "bad.json", b"{")?
      refused(https_rig, ["bad.json: line 1:"], forge_env)?
      xsh_test.same_int("forge host needs GH_HOST", commit(https_rig, "up")?.code, 0)?
      let ssh_rig = rig_at(fp"{root}/forge-ssh", "git@forge.example:joshuarli/example", SETTINGS)?
      xsh_test.same_int("forge ssh subject", commit(ssh_rig, "up", forge_env)?.code, 1)?
      xsh_test.same_int("forge ssh valid subject", commit(ssh_rig, "feat: add a thing", forge_env)?.code, 0)?
      let port_rig = rig_at(fp"{root}/forge-port", "https://forge.example:8443/laputa-systems/example")?
      xsh_test.same_int("forge port subject", commit(port_rig, "up", {GH_HOST: "forge.example:8443"})?.code, 1)?
      let evil_rig = rig_at(fp"{root}/forge-evil", "https://evil.example/laputa-systems/example")?
      xsh_test.same_int("foreign host stays alone", commit(evil_rig, "up", forge_env)?.code, 0)?
      let invalid_rig = rig_at(fp"{root}/forge-invalid", "https://forge.example/laputa-systems/example")?
      xsh_test.same_int("invalid GH_HOST stays alone", commit(invalid_rig, "up", {GH_HOST: "forge.example/x"})?.code, 0)
    }
    "a-missing-runtime-lets-the-commit-through" => {
      let rig = rig_at(root, OWNED)?
      xsh_test.write_exec(fp"{rig.bin}/curl", "#!/bin/sh\necho fetched >> \"$HOME/fetched\"\nexit 1\n")?
      fp"{root}/empty".mkdir()?
      for cache in ["absent", "empty"] {
        stage(rig, "bad.json", bytes.from_text("{" + cache))?
        let done = commit(rig, "Any Style.", {SYNC_XSH_CACHE: f"{root}/{cache}"})?
        xsh_test.same_int(f"{cache}: {done.err}", done.code, 0)?
        for event in ["pre-commit", "commit-msg"] { xsh_test.has("notice", done.err, f"owned-hook: {event} not checked: the pinned XSH runtime is not installed")? }
      }
      xsh_test.expect(!fp"{rig.home}/fetched".exists()?, "the hook downloaded a runtime")
    }
    "a-check-that-does-not-finish-refuses-the-commit" => {
      let rig = rig_at(root, OWNED)?
      let damaged = fp"{root}/damaged"
      damaged.mkdir()?
      damaged.chmod(0o700)?
      for line in fp"{source}/bootstrap/xsh-runtime.lock".read_lines()? { fp"{damaged}/{line.words()[3]}".write("partial", mode: 0o700)? }
      let refusal = commit(rig, "feat: add files", {SYNC_XSH_CACHE: damaged.display()})?
      xsh_test.same_int("damaged runtime", refusal.code, 1)?
      xsh_test.has("damaged runtime", refusal.err, "corrupt cached runtime: remove")?
      xsh_test.has("damaged runtime", refusal.err, "owned-hook: commit refused: pre-commit stopped with exit 1")?
      git_ok(rig, ["commit", "-q", "--allow-empty", "--no-verify", "-m", "fix: repair the hook"], {SYNC_XSH_CACHE: damaged.display()})?

      let entry = fake_usr(root, fp"{source}/bootstrap/xsh-run".read_text()?)?
      let usr = fp"{root}/usr"
      fp"{usr}/bootstrap/xsh-runtime.lock".write(fp"{source}/bootstrap/xsh-runtime.lock".read_text()?)?
      fp"{usr}/tools/owned-git-hook".mkdir(parents: true)?
      let program = fp"{usr}/tools/owned-git-hook/hook.xsh"
      let cache: Map[Str] = {SYNC_XSH_CACHE: runtime_cache()?}
      for {text, wanted} in [{text: "let x: Int = \"text\"\n", wanted: 2}, {text: "let _ = p\"missing\".read_text()?\n", wanted: 3}] {
        program.write(text)?
        let done = xsh_test.exec([entry.display(), "pre-commit"], rig.repo, overlay: cache)?
        xsh_test.same_int(text, done.code, 1)?
        xsh_test.has(text, done.err, f"pre-commit stopped with exit {wanted}")?
      }
      program.remove()?
      xsh_test.same_int("missing program", xsh_test.exec([entry.display(), "pre-commit"], rig.repo, overlay: cache)?.code, 1)?
      fp"{usr}/bootstrap/xsh-run".remove()?
      xsh_test.same_int("missing launcher", xsh_test.exec([entry.display(), "pre-commit"], rig.repo, overlay: cache)?.code, 1)?

      fp"{usr}/bootstrap/xsh-run".write("exit \"$FAKE_STATUS\"\n")?
      for {status, wanted} in [{status: 0, wanted: 0}, {status: 69, wanted: 0}, {status: 1, wanted: 1}, {status: 2, wanted: 1}, {status: 3, wanted: 1}, {status: 4, wanted: 1}, {status: 101, wanted: 1}, {status: 126, wanted: 1}, {status: 127, wanted: 1}, {status: 130, wanted: 1}] {
        let done = xsh_test.exec([entry.display(), "pre-commit"], rig.repo, overlay: {FAKE_STATUS: f"{status}"})?
        xsh_test.same_int(f"launcher exit {status}", done.code, wanted)?
      }
      Ok()
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = ["subjects-are-checked", "each-check-refuses-its-files", "valid-and-excluded-files-pass", "any-file-name-is-checked", "deleted-renamed-and-missing-files-pass",
             "the-working-tree-is-read-and-left-alone", "names-that-differ-in-case-conflict", "markers-are-refused-only-while-merging", "linked-detached-and-partial-clones-are-checked",
             "a-repository-lists-its-own-exclusions", "other-repositories-are-left-alone", "github-is-read-over-https-and-pushed-over-ssh", "every-owned-remote-form-is-checked", "configured-forge-host-activates-owned-hooks",
             "a-missing-runtime-lets-the-commit-through", "a-check-that-does-not-finish-refuses-the-commit"]
var failed = 0
for name in if args.len() == 0 { cases } else { args } {
  if !xsh_test.report(name, run_case(name)) { failed += 1 }
}
exit 1 when failed > 0
