use xsh_test

const OPENAI_VALUE = "sk-SENTINEL_OPENAI_API_KEY_000000000000"
const GH_VALUE = "ghp_SENTINEL_GH_TOKEN_0000000000000000"
const HOME_FILES = [".zshenv", ".zshrc", ".gitconfig", ".config/git/config", ".config/git/ignore", ".gitignore_global", ".vimrc",
                    ".tmux.conf", ".config/nvim/init.lua", ".config/nvim/lua/plugins.lua", ".config/nvim/lazy-lock.json",
                    ".config/nvim/plugged/ignored.lua", ".codex/config.toml"]
const FILE_PATHS = [".gitconfig", ".config/git/config", ".gitignore_global", ".vimrc", ".tmux.conf", ".config/nvim/init.lua",
                    ".config/nvim/lazy-lock.json", ".config/nvim/lua/plugins.lua"]
const DROP_ENV = ["GH_TOKEN", "GITHUB_TOKEN", "ANTHROPIC_API_KEY", "OPENAI_API_KEY", "GEMINI_API_KEY", "GOOGLE_API_KEY",
                  "GOOGLE_GENERATIVE_AI_API_KEY", "OPENROUTER_API_KEY", "GROQ_API_KEY", "MISTRAL_API_KEY", "DEEPSEEK_API_KEY",
                  "XAI_API_KEY", "TOGETHER_API_KEY", "FIREWORKS_API_KEY", "PERPLEXITY_API_KEY", "COHERE_API_KEY", "VOYAGE_API_KEY",
                  "REPLICATE_API_TOKEN", "ELEVENLABS_API_KEY", "TAVILY_API_KEY", "EXA_API_KEY", "FIRECRAWL_API_KEY", "BRAVE_API_KEY",
                  "HF_TOKEN", "HUGGING_FACE_HUB_TOKEN", "NPM_TOKEN", "VERCEL_TOKEN", "NETLIFY_AUTH_TOKEN", "CLOUDFLARE_API_TOKEN",
                  "SUPABASE_ACCESS_TOKEN", "RENDER_API_KEY", "NEON_API_KEY", "SENTRY_AUTH_TOKEN", "LINEAR_API_KEY", "GITLAB_TOKEN",
                  "DIGITALOCEAN_ACCESS_TOKEN", "INSTABOX_API_KEY"]

type Rig = {root: Path, home: Path, stubs: Path, fix: Path, xshprep: Path, fakelog: Path, iblog: Path}
type EnvItem = {id: Str, section: Str, kind: Str, name: Str, source: Map[Str], from: Str, expected: Str?}
type EnvSelection = {version: Int, home: Str, orgId: Str, sandboxes: List[Str], items: List[EnvItem], manual: List[Int],
                     skipped: List[Str], leftover: List[Str], secrets: Map[Int], fileBytes: Int}

let source = p".".resolve()?
let skill = fp"{source}/dotfiles/base/.agents/skills/instabox-basic-setup/scripts"
let fixtures = fp"{source}/dotfiles/fixtures/instabox-setup"
let secrets_fixture = fp"{fixtures}/secrets.json"
let usage_fixture = fp"{fixtures}/usage.json"
let expected_scan = fp"{fixtures}/scan.expected.json".read_text()?
let expected_selection = fp"{fixtures}/selection.expected.json".read_text()?
let expected_manifest = fp"{fixtures}/manifest.expected.json".read_text()?

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

proc expect_clean(label: Str, text: Str) -> Result[Unit, Error] {
  xsh_test.lacks(f"{label} leaks a sentinel", text, "SENTINEL")
}

proc current_platform() -> Str {
  match system.uname() {
    Ok(info) => {
      if info.sysname == "Darwin" { return "darwin" }
      if info.sysname == "Linux" { return "linux" }
      info.sysname.lower()
    }
    Err(_) => "linux"
  }
}

proc normalized(text: Str, rig: Rig) -> Str {
  var out = text.replace(from: rig.home.display(), with: "@HOME@")
  let platform_text = "\"platform\": \"" + current_platform() + "\""
  out = out.replace(from: platform_text, with: "\"platform\": \"@PLATFORM@\"")
  out = out.replace(from: "the sign-in on this machine is in the macOS keychain, and is never read", with: "@CLAUDE_WHY@")
  out = out.replace(from: "the sign-in on this machine is never read", with: "@CLAUDE_WHY@")
  out
}

proc normalized_scan(text: Str, rig: Rig) -> Str {
  let out = normalized(text, rig)
  let pattern = regex.compile("\"bytes\": [0-9]+")?
  pattern.replace(out, with: "\"bytes\": @BYTES@")
}

proc drops(overlay: Map[Str]) -> List[Str] {
  [name for name in DROP_ENV if !(name in overlay)]
}

proc rig_environment(rig: Rig, extra: Map[Str] = {}) -> Map[Str] {
  var values: Map[Str] = {
    HOME: rig.home.display(),
    PATH: f"{rig.stubs}:/usr/bin:/bin",
    SYNC_XSH_CACHE: xsh_cache(),
    XSH_PREPARED_CACHE: rig.xshprep.display(),
    FAKE_LOG: rig.fakelog.display(),
    FAKE_GH_TOKEN: GH_VALUE,
    IB_LOG: rig.iblog.display(),
    IB_FIX: rig.fix.display(),
    EXPECT_OPENAI_API_KEY: OPENAI_VALUE,
    GEMINI_API_KEY: "gemini-SENTINEL-ENV-KEY-0000000000000000",
    TMPDIR: rig.root.display(),
  }
  for {key, value} in extra { values[key] = value }
  values
}

proc run_tool(rig: Rig, tool: Str, arguments: List[Str], extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  let overlay = rig_environment(rig, extra)
  xsh_test.exec(["/bin/sh", fp"{skill}/{tool}".display()] + arguments, rig.root, overlay: overlay, drop: drops(overlay), limit: 120s)
}

proc make_rig(root: Path) -> Result[Rig, Error] {
  let rig = Rig(root: root, home: fp"{root}/home", stubs: fp"{root}/stubs", fix: fp"{root}/fix", xshprep: fp"{root}/xshprep",
                fakelog: fp"{root}/fakelog", iblog: fp"{root}/iblog")
  rig.home.mkdir(parents: true)?
  rig.stubs.mkdir(parents: true)?
  rig.fix.mkdir(parents: true)?
  rig.xshprep.mkdir(parents: true)?
  rig.fakelog.write("")?
  rig.iblog.write("")?
  for relative in HOME_FILES {
    let text = fp"{fixtures}/home/{relative}".read_text()?
    let destination = fp"{rig.home}/{relative}"
    destination.parent().mkdir(parents: true)?
    destination.write(text.replace(from: "@HOME@", with: rig.home.display()))?
  }
  xsh_test.write_exec(fp"{rig.stubs}/instabox", fp"{fixtures}/fake-instabox.sh".read_text()?)?
  xsh_test.write_exec(fp"{rig.stubs}/gh", fp"{fixtures}/fake-gh.sh".read_text()?)?
  xsh_test.write_exec(fp"{rig.stubs}/git", fp"{fixtures}/fake-git.sh".read_text()?)?
  fp"{rig.fix}/secrets-ls.json".write(secrets_fixture.read_text()?)?
  fp"{rig.fix}/usage.json".write(usage_fixture.read_text()?)?
  let rows = [f"{{ \"path\": \"{path}\", \"status\": \"written\" }}" for path in FILE_PATHS]
  fp"{rig.fix}/exec-response.json".write("{\"files\": [" + rows.join(separator: ", ") + "]}")?
  Ok(rig)
}

proc scan_inventory(rig: Rig) -> Result[Str, Error] {
  let scanned = run_tool(rig, "scan.sh", [])?
  xsh_test.same_int(f"scan exit ({scanned.err})", scanned.code, 0)?
  xsh_test.same("scan stderr", scanned.err, "")?
  expect_clean("scan stdout", scanned.out)?
  xsh_test.same("scan inventory", normalized_scan(scanned.out, rig), expected_scan)?
  let gitconfig = fp"{fixtures}/home/.gitconfig".read_text()?
  let expected_bytes = gitconfig.replace(from: "@HOME@", with: rig.home.display()).byte_len()
  xsh_test.has("gitconfig byte count", scanned.out, f"\"bytes\": {expected_bytes}")?;
  Ok(scanned.out)
}

proc prepared_selection(rig: Rig) -> Result[Str, Error] {
  let scan_text = scan_inventory(rig)?
  let scan_path = fp"{rig.root}/scan.json"
  scan_path.write(scan_text)?
  let written = run_tool(rig, "plan.sh", ["write", "--scan", scan_path.display(), "--secrets", secrets_fixture.display(), "--org",
                                          "org_test", "--sandbox", "m_test"])?
  xsh_test.same_int(f"plan write exit ({written.err})", written.code, 0)?
  xsh_test.same("plan write stderr", written.err, "")?
  expect_clean("plan write stdout", written.out)?
  let plan_path = fp"{rig.root}/plan.md"
  plan_path.write(written.out)?
  let parsed = run_tool(rig, "plan.sh", ["parse", "--scan", scan_path.display(), "--secrets", secrets_fixture.display(), "--org",
                                         "org_test", "--limits", usage_fixture.display(), plan_path.display()])?
  xsh_test.same_int(f"plan parse exit ({parsed.err})", parsed.code, 0)?
  xsh_test.same("plan parse stderr", parsed.err, "")?
  expect_clean("plan parse stdout", parsed.out)?
  xsh_test.same("plan selection", normalized(parsed.out, rig), expected_selection)?;
  let selection_path = fp"{rig.root}/selection.json"
  selection_path.write(parsed.out)?
  Ok(selection_path.display())
}

proc env_selection_text(rig: Rig) -> Result[Str, Error] {
  var origin: Map[Str] = {}
  origin["type"] = "env"
  origin["name"] = "OPENAI_API_KEY"
  let item = EnvItem(id: "env:OPENAI_API_KEY", section: "tokens", kind: "env", name: "OPENAI_API_KEY", source: origin,
                     from: "this shell’s environment", expected: null)
  let selection = EnvSelection(version: 5, home: rig.home.display(), orgId: "org_test", sandboxes: [], items: [item], manual: [],
                               skipped: [], leftover: [], secrets: {}, fileBytes: 0)
  Ok(json.encode(selection)? + "\n")
}

proc plan_parse_error(rig: Rig, scan_text: Str, from_path: Path, to_path: Path, expected: Str, label: Str) -> Result[Unit, Error] {
  let modified = scan_text.replace(from: from_path.display(), with: to_path.display())
  xsh_test.expect(modified != scan_text, f"{label}: replacement did not change the scan")?
  let scan_path = fp"{rig.root}/{label}.scan.json"
  scan_path.write(modified)?
  let written = run_tool(rig, "plan.sh", ["write", "--scan", scan_path.display(), "--secrets", secrets_fixture.display(), "--org",
                                          "org_test", "--sandbox", "m_test"])?
  xsh_test.same_int(f"{label}: plan write exit ({written.err})", written.code, 0)?
  xsh_test.same(f"{label}: plan write stderr", written.err, "")?
  expect_clean(f"{label}: plan write", written.out)?
  let plan_path = fp"{rig.root}/{label}.plan"
  plan_path.write(written.out)?
  let parsed = run_tool(rig, "plan.sh", ["parse", "--scan", scan_path.display(), "--secrets", secrets_fixture.display(), "--org",
                                         "org_test", plan_path.display()])?
  xsh_test.same_int(f"{label}: plan parse exit ({parsed.out}{parsed.err})", parsed.code, 1)?
  xsh_test.same(f"{label}: plan parse stdout", parsed.out, "")?
  xsh_test.has(f"{label}: error", parsed.err, expected)?
  expect_clean(f"{label}: plan parse stderr", parsed.err)?;
  expect_clean(f"{label}: plan file", plan_path.read_text()?)
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let root = scratch.host_path()?
  match name {
    "scan-inventory-and-manual-steps" => {
      let rig = make_rig(root)?
      let scanned = scan_inventory(rig)?
      xsh_test.has("platform field", scanned, f"\"platform\": \"{current_platform()}\"")?
      xsh_test.has("token from gh", scanned, "\"from\": \"`gh auth token`\"")?
      xsh_test.has("keychain unchecked", scanned, "\"checked\": false")?
      xsh_test.has("manual custom key", scanned, "CUSTOM_API_KEY (~/.zshenv:4)")?
      xsh_test.has("manual reserved key", scanned, "INSTABOX_API_KEY (~/.zshenv:5)")?
      xsh_test.has("manual claude", scanned, "Claude Code sign-in")?
      xsh_test.lacks("plugged skipped", scanned, "ignored.lua")?
      let skipped_argument = run_tool(rig, "scan.sh", ["extra"])?
      xsh_test.same_int("scan usage exit", skipped_argument.code, 2)?
      xsh_test.same("scan usage stdout", skipped_argument.out, "")?
      xsh_test.same("scan usage stderr", skipped_argument.err, "usage: scan.xsh > scan.json\n")?
      expect_clean("scan usage stderr", skipped_argument.err)?
      var names: List[Str] = []
      for entry in fs.children(skill, ordered: true)? { names += [entry.name] }
      for entry in names { xsh_test.lacks("no mjs in skill", entry, ".mjs")? }
    }
    "plan-write-and-parse" => {
      let rig = make_rig(root)?
      let scan_text = scan_inventory(rig)?
      let scan_path = fp"{rig.root}/scan.json"
      scan_path.write(scan_text)?
      let written = run_tool(rig, "plan.sh", ["write", "--scan", scan_path.display(), "--secrets", secrets_fixture.display(),
                                              "--org", "org_test", "--sandbox", "m_test"])?
      xsh_test.same_int(f"plan write exit ({written.err})", written.code, 0)?
      xsh_test.same("plan write stderr", written.err, "")?
      expect_clean("plan write stdout", written.out)?
      xsh_test.has("plan title", written.out, "# instabox basic setup: plan\n")?
      xsh_test.has("plan org", written.out, "Org: `org_test`")?
      xsh_test.has("plan sandboxes", written.out, "Sandboxes: `m_test`")?
      xsh_test.has("plan fingerprint", written.out, "<!-- plan ")?
      xsh_test.has("checked token", written.out, "- [x] `env:OPENAI_API_KEY` OPENAI_API_KEY from ~/.zshenv:3, for api.openai.com")?
      xsh_test.has("existing token unchecked", written.out,
                   "- [ ] `env:GH_TOKEN` GH_TOKEN from `gh auth token`, for api.github.com, github.com")?
      xsh_test.has("other token note", written.out, "; already in this org, set or changed elsewhere: checking replaces it")?
      xsh_test.has("keychain note", written.out, "; off by default: your shell reads it from the macOS keychain")?
      xsh_test.has("file row", written.out, "- [x] `file:.gitconfig` ~/.gitconfig: 1 file(s),")?
      xsh_test.has("nvim note", written.out, "; plugins are not copied: your plugin manager installs them on the box")?
      let plan_path = fp"{rig.root}/plan.md"
      plan_path.write(written.out)?
      let parsed = run_tool(rig, "plan.sh", ["parse", "--scan", scan_path.display(), "--secrets", secrets_fixture.display(),
                                             "--org", "org_test", "--limits", usage_fixture.display(), plan_path.display()])?
      xsh_test.same_int(f"plan parse exit ({parsed.err})", parsed.code, 0)?
      xsh_test.same("plan parse stderr", parsed.err, "")?
      expect_clean("plan parse stdout", parsed.out)?
      xsh_test.same("plan selection", normalized(parsed.out, rig), expected_selection)?;
      let tampered_path = fp"{rig.root}/tampered.md"
      tampered_path.write(written.out.replace(from: "Org: `org_test`", with: "Org: `org_other`"))?
      let tampered = run_tool(rig, "plan.sh", ["parse", "--scan", scan_path.display(), "--secrets", secrets_fixture.display(),
                                               "--org", "org_test", tampered_path.display()])?
      xsh_test.same_int("org mismatch exit", tampered.code, 1)?
      xsh_test.same("org mismatch stdout", tampered.out, "")?
      xsh_test.has("org mismatch error", tampered.err,
                   "Org must match the metadata used to write this plan; regenerate for another org")?
      expect_clean("org mismatch stderr", tampered.err)?
      let small_limits = fp"{rig.root}/limits-small.json"
      small_limits.write("{\"maxItems\": 1}\n")?
      let quota = run_tool(rig, "plan.sh", ["parse", "--scan", scan_path.display(), "--secrets", secrets_fixture.display(),
                                            "--org", "org_test", "--limits", small_limits.display(), plan_path.display()])?
      xsh_test.same_int("quota exit", quota.code, 3)?
      xsh_test.same("quota stdout", quota.out, "")?
      xsh_test.has("quota error", quota.err, "over the org Secret limits: 3 items of 1; 150 B of 256 KB already staying")?
      xsh_test.has("quota hint", quota.err, "config files do not consume Secret quota.")?
      expect_clean("quota stderr", quota.err)
    }
    "file-errors-never-leak-sentinel" => {
      let rig = make_rig(root)?
      let scan_text = scan_inventory(rig)?
      let raw_path = fp"{fixtures}/raw-secret.json"
      plan_parse_error(rig, scan_text, rig.home / ".config/nvim/lazy-lock.json", raw_path, "possible credential in structured config", "raw")?
      let spaced = fp"{rig.root}/spaced.json"
      spaced.write("{\"token\"\u{a0}:\u{2028}\"short\"}\n")?
      plan_parse_error(rig, scan_text, rig.home / ".config/nvim/lazy-lock.json", spaced, "possible credential in structured config", "spaced")?
      let missing = fp"{rig.root}/missing-file"
      plan_parse_error(rig, scan_text, rig.home / ".gitconfig", missing, "ENOENT", "missing")?
      let binary = fp"{rig.root}/binary.bin"
      binary.write(bytes.from_text(FILE_PATHS[0] + "\u{0}" + OPENAI_VALUE))?
      plan_parse_error(rig, scan_text, rig.home / ".vimrc", binary, "a binary file (config copying supports UTF-8 text only)", "binary")?
      let invalid = fp"{rig.root}/invalid.utf8"
      invalid.write(bytes.concat([b"\xff\xfe", bytes.from_text(FILE_PATHS[1] + OPENAI_VALUE)]))?
      plan_parse_error(rig, scan_text, rig.home / ".tmux.conf", invalid, "invalid UTF-8 text", "invalid")?
      let oversized = fp"{rig.root}/oversized.txt"
      let filler = "a".repeat(70000) ?? ""
      oversized.write(f"password = {OPENAI_VALUE}\n" + filler)?
      plan_parse_error(rig, scan_text, rig.home / ".gitconfig", oversized, "file exceeds the config-copy limit of 64 KiB", "oversize")
    }
    "push-dry-run-and-apply" => {
      let rig = make_rig(root)?
      let selection_path = prepared_selection(rig)?
      let manifest = fp"{rig.home}/.config/instabox-basic-setup/pushed.json"
      let manifest_dir = manifest.parent()
      rig.fakelog.write("")?
      rig.iblog.write("")?
      let dry = run_tool(rig, "push.sh", ["--selection", selection_path, "--dry-run"])?
      xsh_test.same_int(f"dry-run exit ({dry.err})", dry.code, 0)?
      xsh_test.same("dry-run stderr", dry.err, "")?
      let dry_want = "would save OPENAI_API_KEY (for api.openai.com, 39 bytes) in org_test\n" +
        "would update explicit Secret selections and copy 8 config files to m_test; existing selections are preserved\n" +
        "Org Secrets after this: 3 of 20, 189 B of 195 KB. Config files use no Secret quota.\n"
      xsh_test.same("dry-run stdout", dry.out, dry_want)?
      expect_clean("dry-run stdout", dry.out)?
      xsh_test.expect(!manifest.exists()?, "dry-run wrote a manifest")?
      xsh_test.expect(!fp"{rig.fix}/selection-m_test".exists()?, "dry-run changed the selection")?
      xsh_test.expect(!fp"{rig.fix}/exec-input.json".exists()?, "dry-run copied config")?
      let dry_log = rig.iblog.read_text()?
      expect_clean("dry-run CLI log", dry_log)?
      xsh_test.has("dry-run preflight org", dry_log, "org get org_test --json")?
      xsh_test.has("dry-run preflight secrets", dry_log, "secrets ls --org org_test --json")?
      xsh_test.lacks("dry-run does not save", dry_log, "secrets set")?
      xsh_test.lacks("dry-run does not select", dry_log, "secrets select")?
      xsh_test.lacks("dry-run does not copy", dry_log, "exec ") ?
      rig.fakelog.write("")?
      rig.iblog.write("")?
      let applied = run_tool(rig, "push.sh", ["--selection", selection_path])?
      xsh_test.same_int(f"push exit ({applied.err})", applied.code, 0)?
      xsh_test.same("push stderr", applied.err, "")?
      let applied_want = "saved OPENAI_API_KEY (for api.openai.com, 39 bytes) in org_test\n" +
        "written m_test: ~/.gitconfig\nwritten m_test: ~/.config/git/config\nwritten m_test: ~/.gitignore_global\n" +
        "written m_test: ~/.vimrc\nwritten m_test: ~/.tmux.conf\nwritten m_test: ~/.config/nvim/init.lua\n" +
        "written m_test: ~/.config/nvim/lazy-lock.json\nwritten m_test: ~/.config/nvim/lua/plugins.lua\n" +
        "configured m_test; existing application processes may need a restart\n" +
        "Org Secrets after this: 3 of 20, 189 B of 195 KB. Config files use no Secret quota.\n"
      xsh_test.same("push stdout", applied.out, applied_want)?
      expect_clean("push stdout", applied.out)?
      xsh_test.expect(manifest.exists()?, "manifest missing")?
      xsh_test.same("manifest content", manifest.read_text()?, expected_manifest)?
      expect_clean("manifest", manifest.read_text()?)?
      xsh_test.same_int("manifest mode", fs.stat(manifest)?.mode.bit_and(0o777), 0o600)?
      xsh_test.same_int("manifest directory mode", fs.stat(manifest_dir)?.mode.bit_and(0o777), 0o700)?
      var manifest_entries: List[Str] = []
      for entry in fs.children(manifest_dir, ordered: true)? { manifest_entries += [entry.name] }
      xsh_test.same("no temporary manifest files", manifest_entries.join(separator: ","), "pushed.json")?
      let cli_log = rig.iblog.read_text()?
      let tool_log = rig.fakelog.read_text()?
      expect_clean("CLI log", cli_log)?
      expect_clean("tool log", tool_log)?
      xsh_test.has("stdin verification", cli_log, "stdin=ok")?
      xsh_test.lacks("stdin matched", cli_log, "stdin=bad")?
      xsh_test.has("secret set command", cli_log, "secrets set OPENAI_API_KEY --org org_test --host api.openai.com --json")?
      xsh_test.lacks("no extra host", cli_log, "--host github.com")?
      xsh_test.has("selection merged", cli_log, "secrets select m_test --secrets [\"GEMINI_API_KEY\",\"OPENAI_API_KEY\"] --json")?
      xsh_test.has("secrets pushed", cli_log, "secrets push m_test --json")?
      xsh_test.has("config copy command", cli_log, "exec m_test --stdin -- python3 -c '")?
      let exec_input = fp"{rig.fix}/exec-input.json".read_text()?
      expect_clean("config copy input", exec_input)?
      xsh_test.has("HOME rewritten", exec_input, "/data/home/git-hooks")?
      xsh_test.has("credential line removed", exec_input, "[instabox-basic-setup] removed a line that looked like a credential")?
      xsh_test.has("macOS line commented", exec_input, "[instabox-basic-setup] macOS only:")?
      xsh_test.has("signing disabled", exec_input, "signing off (no signing key on the box)")?
      xsh_test.has("SSH rewrite disabled", exec_input, "no SSH key on the box")?
      xsh_test.lacks("clean raw config kept", exec_input, "SENTINEL")?;
      expect_clean("selection state", fp"{rig.fix}/selection-m_test".read_text()?)
    }
    "push-error-paths-keep-values-private" => {
      let rig = make_rig(root)?
      let selection_path = fp"{rig.root}/selection.json"
      selection_path.write(env_selection_text(rig)?)?
      rig.iblog.write("")?
      var bad = rig_environment(rig)
      bad["OPENAI_API_KEY"] = "bad\u{1}" + OPENAI_VALUE
      let overlay = bad
      let invalid = xsh_test.exec(["/bin/sh", fp"{skill}/push.sh".display(), "--selection", selection_path.display(), "--dry-run"],
                                  rig.root, overlay: overlay, drop: drops(overlay), limit: 120s)?
      xsh_test.same_int(f"invalid value exit ({invalid.err})", invalid.code, 1)?
      xsh_test.same("invalid value stdout", invalid.out,
                    "OPENAI_API_KEY: could not prepare a valid header value; nothing written\n")?
      xsh_test.same("invalid value stderr", invalid.err, "")?
      expect_clean("invalid value stdout", invalid.out)?
      expect_clean("invalid value log", rig.iblog.read_text()?)?
      xsh_test.expect(!fp"{rig.home}/.config/instabox-basic-setup/pushed.json".exists()?, "invalid value wrote a manifest")?
      rig.iblog.write("")?
      var failure_env = rig_environment(rig)
      failure_env["OPENAI_API_KEY"] = OPENAI_VALUE
      failure_env["IB_SET_FAIL"] = "1"
      let failed = xsh_test.exec(["/bin/sh", fp"{skill}/push.sh".display(), "--selection", selection_path.display()], rig.root,
                                 overlay: failure_env, drop: drops(failure_env), limit: 120s)?
      xsh_test.same_int(f"failed save exit ({failed.err})", failed.code, 1)?
      xsh_test.same("failed save stderr", failed.err, "")?
      let failed_want = "failed OPENAI_API_KEY (for api.openai.com, 39 bytes) in org_test\n" +
        "some Secrets could not be saved; sandbox selections and config files were not changed; saved Secrets remain in the org\n" +
        "Org Secrets after this: 3 of 20, 189 B of 195 KB. Config files use no Secret quota.\n"
      xsh_test.same("failed save stdout", failed.out, failed_want)?
      expect_clean("failed save stdout", failed.out)?
      let failed_log = rig.iblog.read_text()?
      expect_clean("failed save log", failed_log)?
      xsh_test.has("failed save verified stdin", failed_log, "stdin=ok")?
      xsh_test.lacks("failed save did not select", failed_log, "secrets select")?
      let manifest = fp"{rig.home}/.config/instabox-basic-setup/pushed.json"
      xsh_test.expect(manifest.exists()?, "failed save left no manifest")?
      expect_clean("failed save manifest", manifest.read_text()?)
    }
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "scan-inventory-and-manual-steps", "plan-write-and-parse", "file-errors-never-leak-sentinel", "push-dry-run-and-apply",
  "push-error-paths-keep-values-private",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
