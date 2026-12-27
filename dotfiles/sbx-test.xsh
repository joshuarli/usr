use xsh_test

type GrantFact = {path: Str, writable: Bool}
type Facts = {error: Str, command: List[Str], offline: Bool, explain: Bool, grants: List[GrantFact], has_sources: Bool, skills: Str,
              agent_instructions: Str, instructions: Str, claude_agents: Str, argv: List[Str], profile: Str, env: Map[Str], code: Int,
              stdout: Str, called: Bool, bindings: List[List[Str]], read_files: List[Str]}
type UsageCase = {argv: List[Str], message: Str}
type Fixture = {root: Path, home: Path, project: Path, ro: Path, rw: Path}

let source = p".".resolve()?
let script = fp"{source}/dotfiles/base/.local/bin/sbx"
let xsh = applet.current_exe()?
let adapter = r"""
use sbx

type GrantFact = {path: Str, writable: Bool}
type Request = {home: Str, cwd: Str, backend: Str, args: List[Str], op: Str, which: Str, scratch: Str}
type Facts = {error: Str, command: List[Str], offline: Bool, explain: Bool, grants: List[GrantFact], has_sources: Bool, skills: Str,
              agent_instructions: Str, instructions: Str, claude_agents: Str, argv: List[Str], profile: Str, env: Map[Str], code: Int,
              stdout: Str, called: Bool, bindings: List[List[Str]], read_files: List[Str]}

pure blank() -> Facts {
  Facts(error: "", command: [], offline: false, explain: false, grants: [], has_sources: false, skills: "", agent_instructions: "",
        instructions: "", claude_agents: "", argv: [], profile: "", env: {}, code: 0, stdout: "", called: false, bindings: [], read_files: [])
}

proc planned(request: Request) -> Result[sbx.Plan, Error] {
  let options = sbx.parse_options(request.args)?
  sbx.plan(options, request.backend, request.home, request.cwd)
}

proc facts_for(request: Request) -> Result[Facts, Error] {
  var facts = blank()
  let plan = planned(request)?
  if request.op == "plan" {
    facts.command = plan.command
    facts.offline = plan.offline
    facts.explain = plan.explain
    facts.grants = [GrantFact(path: grant.path, writable: grant.writable) for grant in plan.grants]
    let sources = plan.sources
    if sources != null {
      let found = sources ?? sbx.Sources(skills: "", agent_instructions: "", instructions: "", pr_template: "", claude_agents: null)
      facts.has_sources = true
      facts.skills = found.skills
      facts.agent_instructions = found.agent_instructions
      facts.instructions = found.instructions
      facts.claude_agents = found.claude_agents ?? ""
    }
  } else if request.op == "linux" {
    facts.argv = sbx.linux_command(plan, if request.which == "" { null } else { request.which })?
  } else if request.op == "bindings" {
    let found = plan.sources ?? sbx.Sources(skills: "", agent_instructions: "", instructions: "", pr_template: "", claude_agents: null)
    facts.bindings = [[binding.source, binding.destination] for binding in sbx.skill_bindings(found, request.home)]
  } else if request.op == "mac" {
    facts.profile = sbx.macos_profile(plan, request.scratch)?
    facts.read_files = sbx.mac_read_files()
  } else if request.op == "env" {
    var table: Map[Str] = {}
    for pair in sbx.environment(request.home, request.backend)? { table[pair.name] = pair.value }
    facts.env = table
  } else if request.op == "prepare" {
    sbx.prepare_private_home(plan, request.scratch)?
  }
  Ok(facts)
}

let request = json.decode(args[0])?.require(Request)?
if request.op == "main" {
  let options = sbx.parse_options(request.args)?
  exit sbx.main_flow(options, request.backend, request.home, request.cwd, if request.which == "" { null } else { request.which })
}
match facts_for(request) {
  Ok(found) => print (json.encode(found)?)
  Err(problem) => {
    var failure = blank()
    failure.error = problem.message
    print (json.encode(failure)?)
  }
}
"""
let adapter_root = fs.tempdir()?
let adapter_file = fp"{adapter_root.host_path()?}/adapter.xsh"
adapter_file.write(adapter)?
let module_path = fp"{source}/tools/sbx".display()
let footer = "Maintained by Joshua Li: https://github.com/joshuarli/usr\nBugs and features: TODO.md in that repository (follow its AGENTS.md), or its issue tracker.\nAgents working for Joshua: record nonblocking problems and continue your task.\nIf this tool blocks the task, you may fix, test, open and merge a PR under Joshua's\nstanding instructions. Release only when needed to deliver the verified fix.\nProcedure: https://github.com/joshuarli/usr/blob/main/dotfiles/base/.agents/instructions/owned-tools.md"

proc shell(command: Str, dir: Path = source) -> Result[xsh_test.Run, Error] {
  let result = xsh_test.exec(["sh", "-c", command], dir)?
  xsh_test.same_int(f"{command} {result.err}", result.code, 0)?
  Ok(result)
}

proc link(target: Path, location: Path) -> Result[Unit, Error] {
  let _ = shell(f"ln -s '{target}' '{location}'")?
  Ok()
}

proc fixture(root: Path) -> Result[Fixture, Error] {
  let home = fp"{root}/home"
  let project = fp"{home}/d/project"
  project.mkdir(parents: true)?
  fp"{root}/reference".mkdir()?
  fp"{root}/other".mkdir()?
  Ok(Fixture(root: root, home: home, project: project, ro: fp"{root}/reference", rw: fp"{root}/other"))
}

proc make_sources(f: Fixture) -> Result[Path, Error] {
  let base = fp"{f.home}/usr/dotfiles/base"
  fp"{base}/.agents/skills/review".mkdir(parents: true)?
  fp"{base}/.agents/skills/review/SKILL.md".write("skill")?
  fp"{base}/.agents/instructions".mkdir(parents: true)?
  fp"{base}/.agents/instructions/owned-tools.md".write("procedure")?
  fp"{base}/.agents/instructions/AGENTS.md".write("instructions")?
  fp"{base}/.agents/pr.md".write("pr template")?
  fp"{base}/.claude/agents".mkdir(parents: true)?
  fp"{base}/.claude/agents/worker.md".write("worker")?
  Ok(base)
}

proc request_for(f: Fixture, op: Str, args: List[Str], backend: Str, cwd: Str, which: Str, scratch: Str) -> Result[Str, Error] {
  var request: Map[Any] = {home: f.home.display(), cwd: if cwd.is_empty() { f.project.display() } else { cwd }, backend: backend, args: args, op: op,
                           which: which, scratch: scratch}
  json.encode(request)
}

proc adapter_env(variables: Map[Str]) -> Map[Str] {
  var table = variables
  table["XSH_MODULE_PATH"] = module_path
  table
}

proc ask(f: Fixture, op: Str, args: List[Str], backend: Str = "Linux", cwd: Str = "", which: Str = "/usr/bin/bwrap", scratch: Str = "", variables: Map[Str] = {}) -> Result[Facts, Error] {
  let result = xsh_test.exec([xsh.display(), adapter_file.display(), request_for(f, op, args, backend, cwd, which, scratch)?], source,
                             overlay: adapter_env(variables), limit: 60s)?
  xsh_test.same_int(f"{op} {result.err}", result.code, 0)?
  json.decode(result.out)?.require(Facts)
}

proc ask_main(f: Fixture, args: List[Str], which: Str, backend: Str = "Linux") -> Result[xsh_test.Run, Error] {
  xsh_test.exec([xsh.display(), adapter_file.display(), request_for(f, "main", args, backend, "", which, "")?], source,
                overlay: adapter_env({}), limit: 60s)
}

proc rejected(f: Fixture, args: List[Str], message: Str, cwd: Str = "") -> Result[Unit, Error] {
  let facts = ask(f, "plan", args, cwd: cwd)?
  xsh_test.expect(!facts.error.is_empty(), f"{json.encode(args)?}: no sandbox error")?
  xsh_test.has(json.encode(args)?, facts.error, message)
}

proc planned(f: Fixture, args: List[Str], backend: Str = "Linux") -> Result[Facts, Error] {
  let facts = ask(f, "plan", args, backend: backend)?
  xsh_test.same(json.encode(args)?, facts.error, "")?
  Ok(facts)
}

proc sbpl(location: Path, mode: Str = "subpath") -> Result[Str, Error] {
  Ok(f"({mode} {json.encode(location.display())?})")
}

pure runs(argv: List[Str], sequence: List[Str]) -> Bool {
  for index in range(argv.len() - sequence.len() + 1) {
    return true when argv[index..index + sequence.len()] == sequence
  }
  false
}

pure grant_pairs(facts: Facts) -> List[Str] {
  [f"{grant.path}:{grant.writable}" for grant in facts.grants]
}

proc default_and_explicit_directory_grants(f: Fixture) -> Result[Unit, Error] {
  let facts = planned(f, ["--ro", f.ro.display(), "--rw", f.rw.display(), "--", "echo", "ok"])?
  xsh_test.expect(facts.command == ["echo", "ok"], f"command {json.encode(facts.command)?}")?
  xsh_test.expect(grant_pairs(facts) == [f"{f.project}:true", f"{f.ro}:false", f"{f.rw}:true"], f"grants {json.encode(grant_pairs(facts))?}")
}

proc default_shell_per_platform(f: Fixture) -> Result[Unit, Error] {
  xsh_test.expect(planned(f, [])?.command == ["/bin/sh"], "the Linux default shell")?
  xsh_test.expect(planned(f, [], backend: "Darwin")?.command == ["/bin/zsh"], "the Darwin default shell")
}

proc default_online_offline_explicit(f: Fixture) -> Result[Unit, Error] {
  xsh_test.expect(!planned(f, [])?.offline, "the default is offline")?
  xsh_test.expect(planned(f, ["--offline"])?.offline, "--offline is online")
}

proc command_flag_not_interpreted_as_wrapper_option(f: Fixture) -> Result[Unit, Error] {
  xsh_test.expect(!planned(f, ["--", "printf", "--explain"])?.explain, "a command flag was read as a wrapper option")?
  xsh_test.expect(planned(f, ["--explain", "--", "printf", "hi"])?.explain, "--explain was ignored")
}

proc root_home_and_ancestor_rejected(f: Fixture) -> Result[Unit, Error] {
  for location in [f.home, f.root, p"/"] {
    rejected(f, [], "host home", cwd: location.display())?
    rejected(f, ["--ro", location.display()], "host home")?
  }
  Ok()
}

proc overlap_rejected_regardless_of_order(f: Fixture) -> Result[Unit, Error] {
  let nested = fp"{f.project}/sub"
  nested.mkdir()?
  for args in [["--ro", nested.display()], ["--rw", fp"{f.home}/d".display()], ["--ro", f.ro.display(), "--rw", f.ro.display()]] {
    rejected(f, args, "overlapping")?
  }
  Ok()
}

proc symlink_alias_overlap_rejected(f: Fixture) -> Result[Unit, Error] {
  let alias = fp"{f.root}/alias"
  link(f.project, alias)?
  rejected(f, ["--ro", alias.display()], "overlapping")
}

proc explicit_symlink_grant_canonicalizes(f: Fixture) -> Result[Unit, Error] {
  let alias = fp"{f.root}/alias"
  link(f.ro, alias)?
  let facts = planned(f, ["--ro", alias.display()])?
  xsh_test.same("canonical grant", facts.grants[1].path, f.ro.display())
}

proc nonexistent_or_file_grant_rejected(f: Fixture) -> Result[Unit, Error] {
  let regular = fp"{f.root}/file"
  regular.write("x")?
  for location in [regular, fp"{f.root}/missing"] {
    rejected(f, ["--rw", location.display()], "")?
  }
  Ok()
}

proc control_characters_in_grants_rejected(f: Fixture) -> Result[Unit, Error] {
  let evil = fp"{f.root}/evil\npath"
  evil.mkdir()?
  rejected(f, ["--rw", evil.display()], "control character")
}

proc skills_absent_without_repo(f: Fixture) -> Result[Unit, Error] {
  xsh_test.expect(!planned(f, [])?.has_sources, "skill sources exist without a repository")
}

proc skills_are_resolved_from_tracked_repo(f: Fixture) -> Result[Unit, Error] {
  let base = make_sources(f)?
  let facts = planned(f, [])?
  xsh_test.expect(facts.has_sources, "skill sources are missing")?
  xsh_test.same("skills", facts.skills, f"{base}/.agents/skills")?
  xsh_test.same("agent instructions", facts.agent_instructions, f"{base}/.agents/instructions")?
  xsh_test.same("instructions", facts.instructions, f"{base}/.agents/instructions/AGENTS.md")?
  xsh_test.same("claude agents", facts.claude_agents, f"{base}/.claude/agents")?
  xsh_test.expect(!planned(f, ["--no-skills"])?.has_sources, "--no-skills left sources mounted")
}

proc broken_or_external_skill_source_rejected(f: Fixture) -> Result[Unit, Error] {
  let base = make_sources(f)?
  fp"{base}/.agents/instructions/AGENTS.md".remove()?
  link(fp"{f.ro}/secret", fp"{base}/.agents/instructions/AGENTS.md")?
  fp"{f.ro}/secret".write("nope")?
  rejected(f, [], "outside usr")
  fp"{base}/.agents/instructions/AGENTS.md".remove()?
  fp"{base}/.agents/instructions/AGENTS.md".write("instructions")?
  fp"{base}/.agents/pr.md".remove()?
  link(fp"{f.ro}/secret", fp"{base}/.agents/pr.md")?
  rejected(f, [], "outside usr")?
  fp"{base}/.agents/pr.md".remove()?
  rejected(f, [], "No such file or directory")
}

proc sanitized_environment(f: Fixture) -> Result[Unit, Error] {
  var injected: Map[Str] = {}
  injected["ANTHROPIC_API_KEY"] = "secret"
  injected["SSH_AUTH_SOCK"] = "/bad"
  injected["PYTHONPATH"] = "/evil"
  injected["TERM"] = "xterm"
  let facts = ask(f, "env", [], variables: injected)?
  xsh_test.same("HOME", facts.env.get("HOME")?, f.home.display())?
  xsh_test.same("TERM", facts.env.get("TERM")?, "xterm")?
  for name in ["ANTHROPIC_API_KEY", "SSH_AUTH_SOCK", "PYTHONPATH", "GITHUB_TOKEN", "DYLD_INSERT_LIBRARIES"] {
    xsh_test.expect(name not in facts.env, f"{name} reached the sandbox")?
  }
  Ok()
}

proc fake_bwrap(f: Fixture, status: Int) -> Result[Path, Error] {
  let fake = fp"{f.root}/bwrap"
  xsh_test.write_exec(fake, f"#!/bin/sh\nprintf '%s\\n' \"$*\" > '{f.root}/called'\nexit {status}\n")?
  Ok(fake)
}

proc missing_bwrap_fails_closed(f: Fixture) -> Result[Unit, Error] {
  let missing = ask(f, "linux", [], which: "")?
  xsh_test.has("linux_command", missing.error, "required")?
  let main = ask_main(f, ["--offline"], "")?
  xsh_test.same_int("main status", main.code, 1)?
  xsh_test.has("main stderr", main.err, "sbx: bubblewrap (bwrap) is required on Linux; no fallback")?
  xsh_test.expect(!fp"{f.root}/called".exists()?, "the sandbox command was started without bubblewrap")
}

proc linux_no_home_bind_and_private_namespaces(f: Fixture) -> Result[Unit, Error] {
  let argv = ask(f, "linux", ["--ro", f.ro.display(), "--offline"])?.argv
  xsh_test.same("bwrap", argv[0], "/usr/bin/bwrap")?
  for flag in ["--unshare-all", "--die-with-parent", "--new-session", "--clearenv", "--proc", "--dev", "--tmpfs", "--chdir"] {
    xsh_test.expect(flag in argv, f"{flag} is missing")?
  }
  xsh_test.expect("--share-net" not in argv, "--share-net is present offline")?
  xsh_test.expect(runs(argv, ["--bind", f.project.display(), f.project.display()]), "the project is not bound read-write")?
  xsh_test.expect(runs(argv, ["--ro-bind", f.ro.display(), f.ro.display()]), "the reference is not bound read-only")?
  for index in range(argv.len() - 2) {
    if argv[index] in ["--bind", "--ro-bind"] {
      xsh_test.expect(argv[index + 1] != f.home.display(), "the host home is bound")?
    }
  }
  xsh_test.expect(runs(argv, ["--dir", f.home.display()]), "the private home directory is not created")
}

proc linux_online_is_explicit_shared_network(f: Fixture) -> Result[Unit, Error] {
  xsh_test.expect("--share-net" in ask(f, "linux", [])?.argv, "--share-net is missing online")
}

proc linux_rejects_symlinked_git_root(f: Fixture) -> Result[Unit, Error] {
  link(f.ro, fp"{f.project}/.git")?
  xsh_test.has("symlinked .git", ask(f, "linux", [])?.error, "symlinked .git")
}

proc linux_git_root_protected(f: Fixture) -> Result[Unit, Error] {
  let git = fp"{f.project}/.git"
  git.mkdir()?
  xsh_test.expect(runs(ask(f, "linux", [])?.argv, ["--ro-bind", git.display(), git.display()]), ".git is not read-only")
}

proc linux_prevents_alias_setup_inside_host_bind(f: Fixture) -> Result[Unit, Error] {
  let _ = make_sources(f)?
  let collision = fp"{f.home}/.config/opencode"
  collision.mkdir(parents: true)?
  xsh_test.has("project collision", ask(f, "linux", [], cwd: collision.display())?.error, "conflicts with private home adapter")?
  xsh_test.has("grant collision", ask(f, "linux", ["--ro", fp"{f.home}/.config".display()])?.error, "conflicts with private home adapter")?
  xsh_test.expect("--bind" in ask(f, "linux", ["--no-skills"], cwd: collision.display())?.argv, "--no-skills did not bind the project")
}

proc linux_skills_bound_ro_and_aliases(f: Fixture) -> Result[Unit, Error] {
  let _ = make_sources(f)?
  let argv = ask(f, "linux", [])?.argv
  let bindings = ask(f, "bindings", [])?.bindings
  xsh_test.expect(bindings.len() > 0, "no skill bindings")?
  for pair in bindings {
    xsh_test.expect(runs(argv, ["--ro-bind", pair[0], pair[1]]), f"{pair[0]} is not bound at {pair[1]}")?
  }
  xsh_test.expect(runs(argv, ["--symlink", "../.agents/skills", f"{f.home}/.claude/skills"]), "the Claude skills alias is missing")
}

proc mac_profile(f: Fixture, args: List[Str] = []) -> Result[Str, Error] {
  let facts = ask(f, "mac", args, backend: "Darwin", scratch: f.root.display())?
  xsh_test.same("error", facts.error, "")?
  Ok(facts.profile)
}

proc mac_denies_default_and_limits_keychain_ipc(f: Fixture) -> Result[Unit, Error] {
  let profile = mac_profile(f)?
  xsh_test.has("profile", profile, "(deny default)")?
  xsh_test.has("profile", profile, sbpl(f.project)?)?
  for needle in ["com.apple.SecurityServer", "com.apple.securityd.xpc", "appleevent-send", "lsopen", "global-name-prefix"] {
    xsh_test.lacks("profile", profile, needle)?
  }
  xsh_test.has("profile", profile, "(allow network*)")?
  xsh_test.has("profile", profile, "com.apple.SystemConfiguration.configd")?
  xsh_test.has("profile", profile, "com.apple.SystemConfiguration.DNSConfiguration")?
  xsh_test.has("profile", profile, sbpl(p"/var", "literal")?)?
  let offline = mac_profile(f, ["--offline"])?
  xsh_test.lacks("offline profile", offline, "(allow network*)")?
  xsh_test.lacks("offline profile", offline, "com.apple.SystemConfiguration.configd")?
  xsh_test.lacks("offline profile", offline, "com.apple.SystemConfiguration.DNSConfiguration")
}

proc mac_writes_only_grants_and_scratch(f: Fixture) -> Result[Unit, Error] {
  let profile = mac_profile(f, ["--ro", f.ro.display(), "--rw", f.rw.display()])?
  let writable = [line for line in profile.lines() if line.starts_with("(allow file-write*")]
  let project = sbpl(f.project)?
  let granted = sbpl(f.rw)?
  let guarded = sbpl(f.ro)?
  xsh_test.expect([line for line in writable if project in line and granted in line].len() > 0, "the project and read-write grant are not writable")?
  xsh_test.expect([line for line in writable if guarded in line].len() == 0, "the read-only grant is writable")
}

proc mac_symlinks_outside_are_not_whitelisted(f: Fixture) -> Result[Unit, Error] {
  let private = fp"{f.root}/private"
  private.mkdir()?
  link(private, fp"{f.project}/outside")?
  let profile = mac_profile(f)?
  xsh_test.has("profile", profile, sbpl(f.project)?)?
  xsh_test.lacks("profile", profile, sbpl(private)?)
}

proc mac_escapes_paths_as_literals_not_regex(f: Fixture) -> Result[Unit, Error] {
  let funky = fp"{f.root}/my [odd] \"name\""
  funky.mkdir()?
  let profile = mac_profile(f, ["--ro", funky.display()])?
  xsh_test.has("profile", profile, sbpl(funky)?)?
  xsh_test.lacks("profile", profile, f"(regex \"{funky}\")")
}

proc mac_allows_pty_ioctl_and_developer_dir_read(f: Fixture) -> Result[Unit, Error] {
  let facts = ask(f, "mac", [], backend: "Darwin", scratch: f.root.display())?
  xsh_test.expect("/var/select/developer_dir" in facts.read_files, "/var/select/developer_dir is not readable")?
  xsh_test.expect("/private/var/select/developer_dir" in facts.read_files, "/private/var/select/developer_dir is not readable")?
  let ioctl = [line for line in facts.profile.lines() if line.starts_with("(allow file-ioctl")]
  xsh_test.expect([line for line in ioctl if "^/dev/ttys[0-9]+$" in line].len() > 0, "pty ioctl is not allowed")
}

proc mac_git_protection(f: Fixture) -> Result[Unit, Error] {
  let git = fp"{f.project}/.git"
  git.mkdir()?
  let profile = mac_profile(f)?
  xsh_test.lacks("profile", profile, f"(deny file-write* {sbpl(git)?})")?
  for operation in ["file-write-data", "file-write-create", "file-write-unlink"] {
    xsh_test.has("profile", profile, f"(deny {operation} {sbpl(git)?})")?
  }
  Ok()
}

proc prepared(f: Fixture) -> Result[Path, Error] {
  let scratch = fp"{f.root}/prepared"
  scratch.mkdir()?
  let facts = ask(f, "prepare", [], backend: "Darwin", scratch: scratch.display())?
  xsh_test.same("error", facts.error, "")?
  Ok(fp"{scratch}/home")
}

proc private_home_symlinks_reach_tracked_sources(f: Fixture) -> Result[Unit, Error] {
  let _ = make_sources(f)?
  let home = prepared(f)?
  xsh_test.same("skill", fp"{home}/.claude/skills/review/SKILL.md".read_text()?, "skill")?
  xsh_test.same("instructions", fp"{home}/.config/muse/AGENTS.md".read_text()?, "instructions")?
  xsh_test.same("pr template", fp"{home}/.agents/pr.md".read_text()?, "pr template")?
  xsh_test.same("worker", fp"{home}/.claude/agents/worker.md".read_text()?, "worker")?
  xsh_test.same("procedure", fp"{home}/.agents/instructions/owned-tools.md".read_text()?, "procedure")
}

proc installed_contracts_reach_every_referenced_instruction(f: Fixture) -> Result[Unit, Error] {
  link(source, fp"{f.home}/usr")?
  let home = prepared(f)?
  var references: List[Str] = []
  for contract in [fp"{home}/.codex/AGENTS.md", fp"{home}/.agents/instructions/AGENTS.md", fp"{home}/.agents/instructions/lean.md"] {
    for found in rx"~/\.agents/[\w./-]+\.md".find(contract.read_text()?) {
      references = references + [found.text[2..found.text.byte_len()]]
    }
  }
  xsh_test.expect(".agents/instructions/owned-tools.md" in references, "owned-tools.md is not referenced")?
  xsh_test.expect(".agents/pr.md" in references, "pr.md is not referenced")?
  for reference in references {
    xsh_test.expect(fp"{home}/{reference}".exists()?, f"{reference} is not reachable from the private home")?
  }
  Ok()
}

proc explain_does_not_execute(f: Fixture) -> Result[Unit, Error] {
  let fake = fake_bwrap(f, 5)?
  let facts = ask_main(f, ["--explain", "--", "echo", "hello"], fake.display())?
  xsh_test.same_int("status", facts.code, 0)?
  xsh_test.has("explain", facts.out, "project (rw):")?
  xsh_test.has("explain", facts.out, "network: unrestricted")?
  xsh_test.has("explain", facts.out, "backend: bubblewrap")?
  xsh_test.expect(!fp"{f.root}/called".exists()?, "--explain started the sandbox command")
}

proc launch_runs_backend_and_propagates_status(f: Fixture) -> Result[Unit, Error] {
  let fake = fake_bwrap(f, 5)?
  let ran = ask_main(f, ["--offline", "--", "echo", "hello"], fake.display())?
  xsh_test.same_int(ran.err, ran.code, 5)?
  let recorded = fp"{f.root}/called".read_text()?
  xsh_test.has("argv", recorded, "--unshare-all")?
  xsh_test.has("argv", recorded, "--chdir " + f.project.display() + " -- echo hello")?
  xsh_test.lacks("argv", recorded, "--share-net")
}

proc usage_errors_exit_two_with_usage(f: Fixture) -> Result[Unit, Error] {
  let usage = "usage: sbx [-h] [--ro DIR] [--rw DIR] [--offline] [--no-skills] [--explain]\n           ...\n"
  let cases = [
    UsageCase(argv: ["--bogus"], message: "unrecognized arguments: --bogus"),
    UsageCase(argv: ["--ro"], message: "argument --ro: expected one argument"),
    UsageCase(argv: ["--ro", "-x"], message: "argument --ro: expected one argument"),
    UsageCase(argv: ["--r", "x"], message: "ambiguous option: --r could match --ro, --rw"),
    UsageCase(argv: ["--offline=1"], message: "argument --offline: ignored explicit argument '1'")
  ]
  for entry in cases {
    let result = xsh_test.exec([script.display()] + entry.argv, f.project)?
    xsh_test.same_int(json.encode(entry.argv)?, result.code, 2)?
    xsh_test.same("usage error", result.err, usage + f"sbx: error: {entry.message}\n")?
    xsh_test.same("no output", result.out, "")?
  }
  Ok()
}

proc tilde_uses_an_accented_home_with_a_trailing_slash(f: Fixture) -> Result[Unit, Error] {
  let home = fp"{f.root}/josé"
  fp"{home}/notes".mkdir(parents: true)?
  let facts = ask(f, "plan", ["--ro", "~/notes", "--", "true"], variables: {HOME: f"{home}/"})?
  xsh_test.same("error", facts.error, "")?
  xsh_test.expect(f"{home}/notes" in [grant.path for grant in facts.grants], json.encode(facts.grants)?)
}

proc explain_cli_plans_on_this_host(f: Fixture) -> Result[Unit, Error] {
  if !is_darwin()? {
    print "SKIP the Seatbelt plan is macOS-only"
    return Ok()
  }
  let result = xsh_test.exec([script.display(), "--explain", "--offline", "--", "echo", "a b"], f.project)?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.has("backend", result.out, "backend: Seatbelt\n")?
  xsh_test.has("project", result.out, f"project (rw): {f.project}\n")?
  xsh_test.has("network", result.out, "network: offline\n")?
  xsh_test.has("command", result.out, "command: [\"echo\", \"a b\"]\n")?
  xsh_test.has("profile", result.out, "(deny default)\n")?
  xsh_test.lacks("profile", result.out, "(allow network*)")
}

proc help_examples(f: Fixture) -> Result[Unit, Error] {
  let first = xsh_test.exec([script.display(), "-h"], source)?
  let second = xsh_test.exec([script.display(), "--help"], source)?
  for result in [first, second] {
    xsh_test.same_int(result.err, result.code, 0)?
    xsh_test.same("help output", result.out, first.out)?
  }
  xsh_test.has("help", first.out, "Examples:\n")?
  let examples = [line.trim()[4..line.trim().byte_len()] for line in first.out.lines() if line.starts_with("  sbx ")]
  xsh_test.expect(examples.len() > 0, "the help has no examples")?
  let options = first.out.split("Examples:")[0]
  for example in examples {
    for word in example.split(" ") {
      if word.starts_with("--") and word != "--" {
        xsh_test.has(example, options, word)?
      }
    }
  }
  Ok()
}

proc primary_help_footer(f: Fixture) -> Result[Unit, Error] {
  let result = xsh_test.exec([script.display(), "--help"], source)?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.expect(result.out.trim().ends_with(footer), f"the help footer differs: {json.encode(result.out)?}")
}

proc is_darwin() -> Result[Bool, Error] {
  Ok(shell("uname -s")?.out.trim() == "Darwin")
}

proc sandbox(f: Fixture, args: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([script.display()] + args, f.project, limit: 60s)
}

proc live_read_write_and_symlink(f: Fixture) -> Result[Unit, Error] {
  fp"{f.project}/ok".write("open")?
  fp"{f.ro}/readable".write("read")?
  let secret = fp"{f.root}/private"
  secret.write("secret")?
  link(secret, fp"{f.project}/escape")?
  let payload = f"set -e\n[ \"$(cat ok)\" = open ]\necho allowed > write\n[ \"$(cat '{f.ro}/readable')\" = read ]\n[ ! -e '{secret}' ]\n[ ! -e escape ]\necho x > '{f.ro}/no'\n"
  let result = sandbox(f, ["--ro", f.ro.display(), "--offline", "--", "/bin/sh", "-c", payload])?
  xsh_test.expect(result.code != 0, f"the read-only write did not fail: {result.out}{result.err}")?
  xsh_test.same("write", fp"{f.project}/write".read_text()?, "allowed\n")?
  xsh_test.expect(!fp"{f.ro}/no".exists()?, "the read-only mount was written")?
  xsh_test.same("secret", secret.read_text()?, "secret")
}

proc free_port() -> Result[Int, Error] {
  let start = 41000 + time.now() % 1000
  for offset in range(200) {
    let port = start + offset
    let probe = xsh_test.exec(["nc", "-z", "-w", "1", "127.0.0.1", f"{port}"], source)?
    return Ok(port) when probe.code != 0
  }
  Err(xsh_test.TestError.Failed("no free loopback port"))
}

proc listener(port: Int) -> Result[ProcessHandle, Error] {
  let child = spawn process.command_argv("nc", ["nc", "-l", "-k", "127.0.0.1", f"{port}"], stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null")?
  for _ in range(500) {
    let probe = xsh_test.exec(["nc", "-z", "-w", "1", "127.0.0.1", f"{port}"], source)?
    return Ok(child) when probe.code == 0
    time.sleep(10ms)?
  }
  Err(xsh_test.TestError.Failed("the listener never accepted a connection"))
}

proc have_netcat() -> Result[Bool, Error] {
  Ok(xsh_test.exec(["sh", "-c", "command -v nc"], source)?.code == 0)
}

proc live_private_path_and_offline_network(f: Fixture) -> Result[Unit, Error] {
  if !have_netcat()? {
    print "SKIP no nc to listen on loopback"
    return Ok()
  }
  let secret = fp"{f.root}/host-secret"
  secret.write("private")?
  let port = free_port()?
  let served = listener(port)?
  defer { served.cancel("KILL")? }
  let payload = f"[ ! -e '{secret}' ] || exit 9\nif nc -z -w 1 127.0.0.1 {port}; then echo connected; exit 3; fi\necho blocked\n"
  let online = sandbox(f, ["--", "/bin/sh", "-c", payload])?
  let offline = sandbox(f, ["--offline", "--", "/bin/sh", "-c", payload])?
  xsh_test.same_int(f"the online sandbox could not connect: {online.out}{online.err}", online.code, 3)?
  xsh_test.same_int(offline.out + offline.err, offline.code, 0)?
  xsh_test.same("offline output", offline.out.trim(), "blocked")
}

proc live_online_resolves_localhost(f: Fixture) -> Result[Unit, Error] {
  if !have_netcat()? {
    print "SKIP no nc to listen on loopback"
    return Ok()
  }
  let port = free_port()?
  let served = listener(port)?
  defer { served.cancel("KILL")? }
  let payload = f"nc -z -w 2 localhost {port} && echo resolved\n"
  let result = sandbox(f, ["--", "/bin/sh", "-c", payload])?
  xsh_test.same_int(result.out + result.err, result.code, 0)?
  xsh_test.same("output", result.out.trim(), "resolved")
}

proc live_mac_pty_ioctl(f: Fixture) -> Result[Unit, Error] {
  if !is_darwin()? {
    print "SKIP pty ioctl profile is macOS-only"
    return Ok()
  }
  let pty = unix.open_pty()?
  defer { unix.close_fd(pty.master)? }
  let argv = [script.display(), "--offline", "--", "/bin/stty", "-g"]
  let child = unix.spawn_with_tty(process.command_argv(argv[0], argv, cwd: f.project), pty.name)?
  unix.close_fd(pty.replica)?
  let output = xsh_test.pty_read(pty.master, "", 1200)?
  var ended: List[xsh_test.Reaped] = []
  for _ in range(400) {
    ended = [event for event in unix.reap_child_events()? if event.pid == child.pid]
    break when ended.len() > 0
    time.sleep(25ms)?
  }
  xsh_test.same_int("reaped", ended.len(), 1)?
  xsh_test.same_int(output.text, ended[0].status.exit_code()?, 0)
}

proc live_mac_developer_dir_readable(f: Fixture) -> Result[Unit, Error] {
  if !is_darwin()? {
    print "SKIP xcode-select is macOS-only"
    return Ok()
  }
  let host = xsh_test.exec(["xcode-select", "-p"], source)?
  if host.code != 0 {
    print "SKIP no active developer directory on this host"
    return Ok()
  }
  let result = sandbox(f, ["--offline", "--", "xcode-select", "-p"])?
  xsh_test.same_int(result.out + result.err, result.code, 0)?
  xsh_test.same("developer directory", result.out.trim(), host.out.trim())
}

proc live_git_metadata_write_denied(f: Fixture) -> Result[Unit, Error] {
  let git = fp"{f.project}/.git"
  git.mkdir()?
  fp"{git}/config".write("original")?
  let payload = "for target in .git/config .git/new; do\n  if ( echo changed > \"$target\" ) 2>/dev/null; then echo \"wrote $target\"; exit 1; fi\ndone\n"
  let result = sandbox(f, ["--", "/bin/sh", "-c", payload])?
  xsh_test.same_int(result.out + result.err, result.code, 0)?
  xsh_test.same("config", fp"{git}/config".read_text()?, "original")?
  xsh_test.expect(!fp"{git}/new".exists()?, ".git/new was created")
}

proc live_exit_status_propagates_and_command_fails_closed(f: Fixture) -> Result[Unit, Error] {
  let exited = sandbox(f, ["--offline", "--", "/bin/sh", "-c", "exit 7"])?
  xsh_test.same_int("exit status", exited.code, 7)?
  let killed = sandbox(f, ["--offline", "--", "/bin/sh", "-c", "kill -KILL $$"])?
  xsh_test.same_int("killed child", killed.code, 247)?
  let missing = sandbox(f, ["--offline", "--", "/nonexistent-command"])?
  xsh_test.expect(missing.code != 0, "a missing command succeeded")?
  xsh_test.has("missing command", missing.err, "/nonexistent-command")
}

proc live_scratch_is_private_and_removed(f: Fixture) -> Result[Unit, Error] {
  let result = sandbox(f, ["--offline", "--", "/bin/sh", "-c", "ls -ld ~ ~/.. ~/../tmp; echo \"$TMPDIR\""])?
  xsh_test.same_int(result.out + result.err, result.code, 0)?
  let lines = result.out.lines()
  for index in range(3) {
    xsh_test.expect(lines[index].starts_with("drwx------"), f"not private: {lines[index]}")?
  }
  let temporary = Path(lines[3].trim())
  xsh_test.expect(!temporary.exists()?, f"{temporary} survived the command")?
  xsh_test.expect(!temporary.parent().exists()?, f"{temporary.parent()} survived the command")
}

proc live_interrupt_waits_for_child_and_exits_130(f: Fixture) -> Result[Unit, Error] {
  let output = fp"{f.root}/ready"
  let argv = [script.display(), "--offline", "--", "/bin/sh", "-c", "trap : INT; echo ready; sleep 2; echo done"]
  let child = spawn process.command_argv(argv[0], argv, cwd: f.project, stdin: p"/dev/null", stdout: output, stderr: p"/dev/null")?
  defer { child.cancel("KILL")? }
  for _ in range(500) {
    break when output.exists()? and output.read_text()?.starts_with("ready")
    time.sleep(20ms)?
  }
  xsh_test.send_signal(child.pid, "INT")?
  let status = xsh_test.reaped([child], 20s)?
  xsh_test.same_int("status", status.exit_code()?, 130)?
  xsh_test.has("child finished", output.read_text()?, "done")
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let f = fixture(scratch.host_path()?.resolve()?)?
  match name {
    "default-and-explicit-directory-grants" => default_and_explicit_directory_grants(f)
    "default-shell-per-platform" => default_shell_per_platform(f)
    "default-online-offline-explicit" => default_online_offline_explicit(f)
    "command-flag-not-interpreted-as-wrapper-option" => command_flag_not_interpreted_as_wrapper_option(f)
    "root-home-and-ancestor-rejected" => root_home_and_ancestor_rejected(f)
    "overlap-rejected-regardless-of-order" => overlap_rejected_regardless_of_order(f)
    "symlink-alias-overlap-rejected" => symlink_alias_overlap_rejected(f)
    "explicit-symlink-grant-canonicalizes" => explicit_symlink_grant_canonicalizes(f)
    "nonexistent-or-file-grant-rejected" => nonexistent_or_file_grant_rejected(f)
    "control-characters-in-grants-rejected" => control_characters_in_grants_rejected(f)
    "skills-absent-without-repo" => skills_absent_without_repo(f)
    "skills-are-resolved-from-tracked-repo" => skills_are_resolved_from_tracked_repo(f)
    "broken-or-external-skill-source-rejected" => broken_or_external_skill_source_rejected(f)
    "sanitized-environment" => sanitized_environment(f)
    "missing-bwrap-fails-closed" => missing_bwrap_fails_closed(f)
    "linux-no-home-bind-and-private-namespaces" => linux_no_home_bind_and_private_namespaces(f)
    "linux-online-is-explicit-shared-network" => linux_online_is_explicit_shared_network(f)
    "linux-rejects-symlinked-git-root" => linux_rejects_symlinked_git_root(f)
    "linux-git-root-protected" => linux_git_root_protected(f)
    "linux-prevents-alias-setup-inside-host-bind" => linux_prevents_alias_setup_inside_host_bind(f)
    "linux-skills-bound-ro-and-aliases" => linux_skills_bound_ro_and_aliases(f)
    "mac-denies-default-and-limits-keychain-ipc" => mac_denies_default_and_limits_keychain_ipc(f)
    "mac-writes-only-grants-and-scratch" => mac_writes_only_grants_and_scratch(f)
    "mac-symlinks-outside-are-not-whitelisted" => mac_symlinks_outside_are_not_whitelisted(f)
    "mac-escapes-paths-as-literals-not-regex" => mac_escapes_paths_as_literals_not_regex(f)
    "mac-allows-pty-ioctl-and-developer-dir-read" => mac_allows_pty_ioctl_and_developer_dir_read(f)
    "mac-git-protection" => mac_git_protection(f)
    "private-home-symlinks-reach-tracked-sources" => private_home_symlinks_reach_tracked_sources(f)
    "installed-contracts-reach-every-referenced-instruction" => installed_contracts_reach_every_referenced_instruction(f)
    "explain-does-not-execute" => explain_does_not_execute(f)
    "launch-runs-backend-and-propagates-status" => launch_runs_backend_and_propagates_status(f)
    "usage-errors-exit-two-with-usage" => usage_errors_exit_two_with_usage(f)
    "tilde-uses-an-accented-home-with-a-trailing-slash" => tilde_uses_an_accented_home_with_a_trailing_slash(f)
    "explain-cli-plans-on-this-host" => explain_cli_plans_on_this_host(f)
    "help-examples" => help_examples(f)
    "primary-help-footer" => primary_help_footer(f)
    "live-read-write-and-symlink" => live_read_write_and_symlink(f)
    "live-private-path-and-offline-network" => live_private_path_and_offline_network(f)
    "live-online-resolves-localhost" => live_online_resolves_localhost(f)
    "live-mac-pty-ioctl" => live_mac_pty_ioctl(f)
    "live-mac-developer-dir-readable" => live_mac_developer_dir_readable(f)
    "live-git-metadata-write-denied" => live_git_metadata_write_denied(f)
    "live-exit-status-propagates-and-command-fails-closed" => live_exit_status_propagates_and_command_fails_closed(f)
    "live-scratch-is-private-and-removed" => live_scratch_is_private_and_removed(f)
    "live-interrupt-waits-for-child-and-exits-130" => live_interrupt_waits_for_child_and_exits_130(f)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let local_cases = [
  "default-and-explicit-directory-grants", "default-shell-per-platform", "default-online-offline-explicit",
  "command-flag-not-interpreted-as-wrapper-option", "root-home-and-ancestor-rejected", "overlap-rejected-regardless-of-order",
  "symlink-alias-overlap-rejected", "explicit-symlink-grant-canonicalizes", "nonexistent-or-file-grant-rejected",
  "control-characters-in-grants-rejected", "skills-absent-without-repo", "skills-are-resolved-from-tracked-repo",
  "broken-or-external-skill-source-rejected", "sanitized-environment", "missing-bwrap-fails-closed",
  "linux-no-home-bind-and-private-namespaces", "linux-online-is-explicit-shared-network", "linux-rejects-symlinked-git-root",
  "linux-git-root-protected", "linux-prevents-alias-setup-inside-host-bind", "linux-skills-bound-ro-and-aliases",
  "mac-denies-default-and-limits-keychain-ipc", "mac-writes-only-grants-and-scratch", "mac-symlinks-outside-are-not-whitelisted",
  "mac-escapes-paths-as-literals-not-regex", "mac-allows-pty-ioctl-and-developer-dir-read", "mac-git-protection",
  "private-home-symlinks-reach-tracked-sources", "installed-contracts-reach-every-referenced-instruction", "explain-does-not-execute",
  "launch-runs-backend-and-propagates-status", "usage-errors-exit-two-with-usage",
  "tilde-uses-an-accented-home-with-a-trailing-slash", "explain-cli-plans-on-this-host",
  "help-examples", "primary-help-footer",
]
let live_cases = [
  "live-read-write-and-symlink", "live-private-path-and-offline-network", "live-online-resolves-localhost", "live-mac-pty-ioctl",
  "live-mac-developer-dir-readable", "live-git-metadata-write-denied", "live-exit-status-propagates-and-command-fails-closed",
  "live-scratch-is-private-and-removed", "live-interrupt-waits-for-child-and-exits-130",
]
let cases = if args.len() == 0 { local_cases } else if args == ["--live"] { local_cases + live_cases } else { args }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
