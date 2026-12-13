use xsh_test

type GrantFact = {path: Str, writable: Bool}
type Facts = {error: Str, command: List[Str], offline: Bool, explain: Bool, grants: List[GrantFact], has_sources: Bool, skills: Str,
              agent_instructions: Str, instructions: Str, claude_agents: Str, argv: List[Str], profile: Str, env: Map[Str], code: Int,
              stdout: Str, called: Bool, bindings: List[List[Str]], read_files: List[Str]}
type Fixture = {root: Path, home: Path, project: Path, ro: Path, rw: Path}

let source = p".".resolve()?
let script = fp"{source}/dotfiles/base/.local/bin/sbx"
let python = process.which("python3")?
let adapter = r"""
import contextlib
import importlib.machinery
import importlib.util
import io
import json
import os
import sys
from pathlib import Path
from unittest import mock

request = json.loads(sys.argv[1])
loader = importlib.machinery.SourceFileLoader("sbx", request["script"])
spec = importlib.util.spec_from_loader("sbx", loader)
sbx = importlib.util.module_from_spec(spec)
sys.modules["sbx"] = sbx
spec.loader.exec_module(sbx)
home = Path(request["home"])
cwd = Path(request["cwd"])

def make_plan():
    return sbx.parse(request["args"], backend=request["backend"], home=home, cwd=cwd)

facts = {"error": "", "command": [], "offline": False, "explain": False, "grants": [], "has_sources": False, "skills": "",
         "agent_instructions": "", "instructions": "", "claude_agents": "", "argv": [], "profile": "", "env": {}, "code": 0,
         "stdout": "", "called": False, "bindings": [], "read_files": []}
try:
    op = request["op"]
    if op == "plan":
        plan = make_plan()
        facts.update(command=list(plan.command), offline=plan.offline, explain=plan.explain,
                     grants=[{"path": str(grant.path), "writable": grant.writable} for grant in plan.grants])
        if plan.sources is not None:
            sources = plan.sources
            facts.update(has_sources=True, skills=str(sources.skills), agent_instructions=str(sources.agent_instructions),
                         instructions=str(sources.instructions),
                         claude_agents="" if sources.claude_agents is None else str(sources.claude_agents))
    elif op == "linux":
        with mock.patch.object(sbx.shutil, "which", return_value=request["which"] or None):
            facts["argv"] = sbx.linux_command(make_plan())
    elif op == "bindings":
        facts["bindings"] = [[str(a), str(b)] for a, b in sbx.skill_bindings(make_plan().sources, home)]
    elif op == "mac":
        facts["profile"] = sbx.macos_profile(make_plan(), Path(request["scratch"]))
        facts["read_files"] = list(sbx.MAC_READ_FILES)
    elif op == "env":
        with mock.patch.dict(os.environ, json.loads(request["variables"])):
            facts["env"] = sbx.environment(home, request["backend"])
    elif op == "prepare":
        sbx.prepare_private_home(make_plan(), Path(request["scratch"]))
    elif op == "main":
        plan = make_plan()
        buffer = io.StringIO()
        with mock.patch.object(sbx, "parse", return_value=plan), \
             mock.patch.object(sbx.shutil, "which", return_value=request["which"] or None), \
             mock.patch.object(sbx.subprocess, "call") as call, contextlib.redirect_stdout(buffer):
            facts["code"] = sbx.main(request["main_argv"])
        facts.update(stdout=buffer.getvalue(), called=call.called)
except sbx.SandboxError as exc:
    facts["error"] = str(exc)
print(json.dumps(facts))
"""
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
  fp"{base}/.claude/agents".mkdir(parents: true)?
  fp"{base}/.claude/agents/worker.md".write("worker")?
  Ok(base)
}

proc ask(f: Fixture, op: Str, args: List[Str], backend: Str = "Linux", cwd: Str = "", which: Str = "/usr/bin/bwrap", scratch: Str = "", variables: Str = "{}", main_argv: List[Str] = []) -> Result[Facts, Error] {
  var request: Map[Any] = {script: script.display(), home: f.home.display(), cwd: if cwd.is_empty() { f.project.display() } else { cwd }, backend: backend, args: args, op: op,
                           which: which, scratch: scratch, variables: variables, main_argv: main_argv}
  let result = xsh_test.exec([python.display(), "-I", "-B", "-c", adapter, json.encode(request)?], source, limit: 60s)?
  xsh_test.same_int(f"{op} {result.err}", result.code, 0)?
  json.decode(result.out)?.require(Facts)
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
}

proc sanitized_environment(f: Fixture) -> Result[Unit, Error] {
  let injected = "{\"ANTHROPIC_API_KEY\": \"secret\", \"SSH_AUTH_SOCK\": \"/bad\", \"PYTHONPATH\": \"/evil\", \"TERM\": \"xterm\"}"
  let facts = ask(f, "env", [], variables: injected)?
  xsh_test.same("HOME", facts.env.get("HOME")?, f.home.display())?
  xsh_test.same("TERM", facts.env.get("TERM")?, "xterm")?
  for name in ["ANTHROPIC_API_KEY", "SSH_AUTH_SOCK", "PYTHONPATH", "GITHUB_TOKEN", "DYLD_INSERT_LIBRARIES"] {
    xsh_test.expect(name not in facts.env, f"{name} reached the sandbox")?
  }
  Ok()
}

proc missing_bwrap_fails_closed(f: Fixture) -> Result[Unit, Error] {
  let missing = ask(f, "linux", [], which: "")?
  xsh_test.has("linux_command", missing.error, "required")?
  let main = ask(f, "main", [], which: "", main_argv: ["--offline"])?
  xsh_test.same_int("main status", main.code, 1)?
  xsh_test.expect(!main.called, "the sandbox command was started without bubblewrap")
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
  xsh_test.same("worker", fp"{home}/.claude/agents/worker.md".read_text()?, "worker")?
  xsh_test.same("procedure", fp"{home}/.agents/instructions/owned-tools.md".read_text()?, "procedure")
}

proc installed_contracts_reach_every_referenced_instruction(f: Fixture) -> Result[Unit, Error] {
  link(source, fp"{f.home}/usr")?
  let home = prepared(f)?
  var references: List[Str] = []
  for contract in [fp"{home}/.codex/AGENTS.md", fp"{home}/.agents/instructions/AGENTS.md", fp"{home}/.agents/instructions/lean.md"] {
    for found in rx"~/\.agents/instructions/[\w.-]+\.md".find(contract.read_text()?) {
      references = references + [found.text[2..found.text.byte_len()]]
    }
  }
  xsh_test.expect(".agents/instructions/owned-tools.md" in references, "owned-tools.md is not referenced")?
  for reference in references {
    xsh_test.expect(fp"{home}/{reference}".exists()?, f"{reference} is not reachable from the private home")?
  }
  Ok()
}

proc explain_does_not_execute(f: Fixture) -> Result[Unit, Error] {
  let facts = ask(f, "main", ["--explain", "--", "echo", "hello"], main_argv: ["--explain"])?
  xsh_test.same_int("status", facts.code, 0)?
  xsh_test.has("explain", facts.stdout, "project (rw):")?
  xsh_test.has("explain", facts.stdout, "network: unrestricted")?
  xsh_test.expect(!facts.called, "--explain started the sandbox command")
}

proc help_examples(f: Fixture) -> Result[Unit, Error] {
  let first = xsh_test.exec([python.display(), "-I", script.display(), "-h"], source)?
  let second = xsh_test.exec([python.display(), "-I", script.display(), "--help"], source)?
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

proc interpreter() -> Result[Str, Error] {
  for candidate in ["/opt/homebrew/bin/python3", "/usr/local/bin/python3", "/usr/bin/python3"] {
    return Ok(candidate) when Path(candidate).exists()?
  }
  Ok("")
}

proc sandbox(f: Fixture, args: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([python.display(), script.display()] + args, f.project, limit: 60s)
}

proc live_read_write_and_symlink(f: Fixture) -> Result[Unit, Error] {
  let host_python = interpreter()?
  if host_python.is_empty() {
    print "SKIP no python3 interpreter in a system runtime path"
    return Ok()
  }
  fp"{f.project}/ok".write("open")?
  fp"{f.ro}/readable".write("read")?
  let secret = fp"{f.root}/private"
  secret.write("secret")?
  link(secret, fp"{f.project}/escape")?
  let ro = json.encode(f.ro.display())?
  let code = "from pathlib import Path; p=Path.cwd(); assert (p/'ok').read_text()=='open'; (p/'write').write_text('allowed'); " +
             f"assert Path({ro}, 'readable').read_text()=='read'; assert not Path({json.encode(secret.display())?}).exists(); " +
             f"assert not (p/'escape').exists(); assert not Path({ro}, 'no').write_text('x')"
  let result = sandbox(f, ["--ro", f.ro.display(), "--offline", "--", host_python, "-c", code])?
  xsh_test.expect(result.code != 0, f"the read-only write did not fail: {result.out}{result.err}")?
  xsh_test.same("write", fp"{f.project}/write".read_text()?, "allowed")?
  xsh_test.expect(!fp"{f.ro}/no".exists()?, "the read-only mount was written")?
  xsh_test.same("secret", secret.read_text()?, "secret")
}

proc live_private_path_and_offline_network(f: Fixture) -> Result[Unit, Error] {
  let host_python = interpreter()?
  if host_python.is_empty() {
    print "SKIP no python3 interpreter in a system runtime path"
    return Ok()
  }
  let secret = fp"{f.root}/host-secret"
  secret.write("private")?
  let announced = fp"{f.root}/port"
  let listener = spawn process.command_argv(python.display(), [python.display(), "-c",
    "import socket, time; s = socket.socket(); s.bind(('127.0.0.1', 0)); s.listen(); print(s.getsockname()[1], flush=True); time.sleep(120)"],
    stdin: p"/dev/null", stdout: announced, stderr: p"/dev/null")?
  defer { listener.cancel("KILL")? }
  for _ in range(500) {
    break when announced.exists()? and announced.read_text()?.ends_with("\n")
    time.sleep(10ms)?
  }
  let port = announced.read_text()?.trim()
  xsh_test.expect(!port.is_empty(), "the listener never announced a port")?
  let code = f"import pathlib,socket\nassert not pathlib.Path({json.encode(secret.display())?}).exists()\ns=socket.socket(); s.settimeout(0.5)\ntry: s.connect(('127.0.0.1', {port}))\nexcept OSError: print('blocked')\nelse: raise SystemExit('connected')"
  let online = sandbox(f, ["--", host_python, "-c", code])?
  let offline = sandbox(f, ["--offline", "--", host_python, "-c", code])?
  xsh_test.expect(online.code != 0, f"the online sandbox could not connect: {online.out}{online.err}")?
  xsh_test.same_int(offline.out + offline.err, offline.code, 0)?
  xsh_test.same("offline output", offline.out.trim(), "blocked")
}

proc live_online_resolves_localhost(f: Fixture) -> Result[Unit, Error] {
  let host_python = interpreter()?
  if host_python.is_empty() {
    print "SKIP no python3 interpreter in a system runtime path"
    return Ok()
  }
  let code = "import socket\nassert socket.gethostbyname('localhost') == '127.0.0.1', socket.gethostbyname('localhost')\nprint('resolved')"
  let result = sandbox(f, ["--", host_python, "-c", code])?
  xsh_test.same_int(result.out + result.err, result.code, 0)?
  xsh_test.same("output", result.out.trim(), "resolved")
}

proc is_darwin() -> Result[Bool, Error] {
  Ok(shell("uname -s")?.out.trim() == "Darwin")
}

proc live_mac_pty_ioctl(f: Fixture) -> Result[Unit, Error] {
  if !is_darwin()? {
    print "SKIP pty ioctl profile is macOS-only"
    return Ok()
  }
  let host_python = interpreter()?
  if host_python.is_empty() {
    print "SKIP no python3 interpreter in a system runtime path"
    return Ok()
  }
  let pty = unix.open_pty()?
  defer { unix.close_fd(pty.master)? }
  let argv = [python.display(), script.display(), "--offline", "--", host_python, "-c", "import termios; termios.tcgetattr(0)"]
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
  let host_python = interpreter()?
  if host_python.is_empty() {
    print "SKIP no python3 interpreter in a system runtime path"
    return Ok()
  }
  let git = fp"{f.project}/.git"
  git.mkdir()?
  fp"{git}/config".write("original")?
  let code = "from pathlib import Path\nfor target in ('.git/config', '.git/new'):\n    try: Path(target).write_text('changed')\n    except OSError: pass\n    else: raise SystemExit('wrote ' + target)"
  let result = sandbox(f, ["--", host_python, "-c", code])?
  xsh_test.same_int(result.out + result.err, result.code, 0)?
  xsh_test.same("config", fp"{git}/config".read_text()?, "original")?
  xsh_test.expect(!fp"{git}/new".exists()?, ".git/new was created")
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
    "help-examples" => help_examples(f)
    "primary-help-footer" => primary_help_footer(f)
    "live-read-write-and-symlink" => live_read_write_and_symlink(f)
    "live-private-path-and-offline-network" => live_private_path_and_offline_network(f)
    "live-online-resolves-localhost" => live_online_resolves_localhost(f)
    "live-mac-pty-ioctl" => live_mac_pty_ioctl(f)
    "live-mac-developer-dir-readable" => live_mac_developer_dir_readable(f)
    "live-git-metadata-write-denied" => live_git_metadata_write_denied(f)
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
  "help-examples", "primary-help-footer",
]
let live_cases = [
  "live-read-write-and-symlink", "live-private-path-and-offline-network", "live-online-resolves-localhost", "live-mac-pty-ioctl",
  "live-mac-developer-dir-readable", "live-git-metadata-write-denied",
]
let cases = if args.len() == 0 { local_cases } else if args == ["--live"] { local_cases + live_cases } else { args }
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
