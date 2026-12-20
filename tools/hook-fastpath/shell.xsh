##! Shell shim conformance and overhead for the tool-call fast path (TFP-5).

const CONFIG_PATH = "dotfiles/base/.config/sh/config.sh"
const SHELL_TIMEOUT = 30
const UTILITIES = ["cat", "env", "sleep", "wc", "tr", "head", "yes", "tee", "tty", "printf", "dd", "echo", "true", "false", "sort"]
const CONFIG_NOISE = ["_", "SHLVL", "PWD", "OLDPWD"]
const GATE_TIMEOUT = 30
const ENV_PROBE = "exec /usr/bin/env -0"

## The shim chain names checked.
export const SHIM_NAMES = ["sh", "bash", "zsh"]

error ShellError = Invalid

type Outcome = {status: Int, out: Bytes, err: Bytes}

## One shim conformance failure.
export type Failure = {case_name: Str, reason: Str}

## The result of a shim conformance check.
export type Report = {cases: Int, failures: List[Failure], skipped: List[Str], chains: List[Str], elapsed_s: Float}

type Chain = {name: Str, shim: Str, real: Str, env: Map[Bytes], prefix: List[Str], agent_wrap: Bool, fallback: Bool}

type Fixture = {source_root: Path, root: Path, home: Path, bin: Path, work: Path, tools: Path, repo: Path, alpine_home: Path, base_env: Map[Bytes]}

type Case = {name: Str, script: Str, args: List[Str], stdin: Bytes?, env: Map[Bytes], unset: List[Str], cwd: Path?, mode: Str, signal: Int, ignore: List[Int], flavors: List[List[Str]], chains: List[Str], expect_status: Int?, mask_pids: Bool}

type Workload = {name: Str, script: Str, cwd: Path, expect_status: Int, needs: List[Str]}

type Arm = {workload: Workload, chain: Chain, flags: List[Str], via_shim: Bool}

type Summarised = {n: Int, p50: Float, p95: Float, p99: Float, min: Float, mean: Float}

type ArmSummary = {n: Int, p50: Float, p95: Float, p99: Float, min: Float, mean: Float, cpu_ms_per_call: Float}

type OverheadRow = {workload: Str, chain: Str, direct_p50_ms: Float, shim_p50_ms: Float, overhead_ms: Float, overhead_pct: Float, round_overhead_ms: List[Float], rounds_shim_slower: Int, rounds: Int}

type LaneRow = {chain: Str, lanes: Int, arm: Str, calls: Int, calls_per_s: Float, latency_p50_ms: Float, latency_p95_ms: Float, latency_p99_ms: Float}

type HostInfo = {cpus: Int, perf_gate_before: Int?, perf_gate_after: Int?, quiet: Bool}

type BenchConfig = {rounds: Int, per_round: Int, samples_per_arm: Int, seed: Int, lane_rounds: Int}

## Validated direct-vs-shim timings.
export type BenchReport = {host: HostInfo, config: BenchConfig, chains: List[Str], skipped: List[Str], spawn_floor_ms: Summarised, arms: Map[ArmSummary], overhead: List[OverheadRow], lanes: List[LaneRow]}

type Sampled = {outcome: Outcome, elapsed_ms: Float, cpu_ns: Int}

type Expected = {status: Int, out: Bytes}

type LaneState = {chain: Str, lanes: Int, via_shim: Bool, latency: List[Float], throughput: List[Float], calls: Int}

type LaneCell = {chain: Chain, lanes: Int, via_shim: Bool}

type Shuffled = {order: List[Int], state: Int}

type WorkloadList = {items: List[Workload], notes: List[Str]}

type ChainList = {chains: List[Chain], skipped: List[Str]}

type ChainAdded = {cases: Int, failures: List[Failure]}

proc invalid(message: Str) -> Error {
  ShellError.Invalid(message)
}

proc repo_root() -> Result[Path, Error] {
  let script = process.script_path()?
  Ok(script.resolve()?.parent().parent().parent())
}

## The repository's hook-fastpath work directory.
export proc work_directory() -> Result[Path, Error] {
  Ok(fp"{repo_root()?}/.work/hook-fastpath")
}

proc shim_relative(name: Str) -> Str {
  match name {
    "sh" => "dotfiles/base/.local/bin/sh"
    "bash" => "dotfiles/base/.local/bin/bash"
    "zsh" => "dotfiles/darwin/.local/bin/zsh"
    else => ""
  }
}

## The tracked shim source paths keyed by chain name.
export proc shim_source_paths() -> Result[Map[Path], Error] {
  let root = repo_root()?
  var found: Map[Path] = {}
  for name in SHIM_NAMES {
    found = found.set(name, fp"{root}/{shim_relative(name)}")
  }
  Ok(found)
}

proc path_exists(path: Path) -> Bool {
  match path.exists() {
    Ok(value) => value
    Err(_) => false
  }
}

proc path_is_dir(path: Path) -> Bool {
  match path.is_dir() {
    Ok(value) => value
    Err(_) => false
  }
}

proc path_is_file(path: Path) -> Bool {
  match path.is_file() {
    Ok(value) => value
    Err(_) => false
  }
}

proc path_is_symlink(path: Path) -> Bool {
  match path.is_symlink() {
    Ok(value) => value
    Err(_) => false
  }
}

proc path_lexists(path: Path) -> Bool {
  match fs.stat(path, follow_symlinks: false) {
    Ok(_) => true
    Err(_) => false
  }
}

proc path_is_executable_file(path: Path) -> Bool {
  match fs.access(path, execute: true) {
    Ok(allowed) => {
      if !allowed { return false }
      match fs.stat(path, follow_symlinks: true) {
        Ok(info) => info.kind != "dir"
        Err(_) => false
      }
    }
    Err(_) => false
  }
}

proc join_name(directory: Str, name: Str) -> Str {
  if directory == "" { name } else if directory.ends_with("/") { directory + name } else { directory + "/" + name }
}

proc which_search(name: Str, search: Str) -> Str? {
  if search == "" { return null }
  for directory in search.split(":") {
    let dir = if directory == "" { "." } else { directory }
    let candidate = join_name(dir, name)
    if path_is_executable_file(Path(candidate)) { return candidate }
  }
  null
}

proc utilities() -> Result[Map[Path], Error] {
  var found: Map[Path] = {}
  let search = "/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin"
  for name in UTILITIES {
    if let location = which_search(name, search) {
      found = found.set(name, Path(location).resolve()?)
    }
  }
  Ok(found)
}

proc env_set(environment: Map[Bytes], key: Str, value: Str) -> Map[Bytes] {
  environment.set(key, bytes.from_text(value))
}

proc current_path() -> Str {
  match env.get("PATH") {
    Ok(value) => value
    Err(_) => ""
  }
}

proc env_value(environment: Map[Bytes], key: Str, fallback: Str) -> Str {
  match environment.get(key) {
    Ok(value) => value.utf8() ?? fallback
    Err(_) => fallback
  }
}

proc new_fixture(source_root: Path, root: Path, shims: Map[Path]) -> Result[Fixture, Error] {
  let home = fp"{root}/home dir"
  let bin = fp"{home}/.local/bin"
  let work = fp"{root}/work dir"
  let tools = fp"{root}/tools"
  let repo = fp"{root}/repo"
  let alpine_home = fp"{root}/alpine"
  for path in [bin, work, tools, fp"{home}/.config/sh"] {
    path.mkdir(parents: true)?
  }
  for name in SHIM_NAMES {
    match shims.get(name) {
      Ok(source) => {
        if path_exists(source) {
          fs.symlink(source, fp"{bin}/{name}")?
        }
      }
      Err(_) => {}
    }
  }
  let config_source = fp"{source_root}/{CONFIG_PATH}"
  fs.symlink(config_source, fp"{home}/.config/sh/config.sh")?
  let resolved = utilities()?
  for {key, value} in resolved {
    fs.symlink(value, fp"{tools}/{key}")?
  }
  var base_env: Map[Bytes] = {}
  base_env = base_env.set("HOME", bytes.from_text(home.display()))
  base_env = base_env.set("PATH", bytes.from_text([bin.display(), "/usr/bin", "/bin", tools.display()].join(separator: ":")))
  let tmpdir = match env.get("TMPDIR") {
    Ok(value) => value
    Err(_) => "/tmp"
  }
  base_env = base_env.set("TMPDIR", bytes.from_text(tmpdir))
  base_env = env_set(base_env, "LC_ALL", "C")
  base_env = env_set(base_env, "GIT_CONFIG_GLOBAL", "/dev/null")
  base_env = env_set(base_env, "GIT_CONFIG_NOSYSTEM", "1")
  let fixture = Fixture(source_root: source_root, root: root, home: home, bin: bin, work: work, tools: tools, repo: repo,
                        alpine_home: alpine_home, base_env: base_env)
  alpine_emulation(fixture)?
  Ok(fixture)
}

proc alpine_emulation(fixture: Fixture) -> Result[Unit, Error] {
  let bin_dir = fp"{fixture.alpine_home}/.local/bin"
  let config_dir = fp"{fixture.alpine_home}/.config/sh"
  bin_dir.mkdir(parents: true)?
  config_dir.mkdir(parents: true)?
  let text = fp"{fixture.source_root}/{CONFIG_PATH}".read_text()?
  fp"{config_dir}/config.sh".write(text.replace("/opt/homebrew/bin", with: "/nonexistent/brew-bin"))?
  let source = fp"{fixture.bin}/bash"
  if path_is_symlink(source) {
    fs.symlink(source.readlink()?, fp"{bin_dir}/bash")?
  }
  Ok()
}

proc tool_repo(fixture: Fixture) -> Result[Unit, Error] {
  if path_is_dir(fixture.repo) {
    return Ok()
  }
  fp"{fixture.repo}/src/deep".mkdir(parents: true)?
  for index in range(120) {
    let directory = if index % 3 == 0 { "src/deep" } else { "src" }
    fp"{fixture.repo}/{directory}/file{index}.txt".write(f"line {index}\nneedle {index % 7}\nend\n")?
  }
  let git = which_search("git", "/usr/bin:/bin:/opt/homebrew/bin") ?? "git"
  var environment = fixture.base_env
  environment = env_set(environment, "GIT_AUTHOR_NAME", "t")
  environment = env_set(environment, "GIT_AUTHOR_EMAIL", "t@example.invalid")
  environment = env_set(environment, "GIT_COMMITTER_NAME", "t")
  environment = env_set(environment, "GIT_COMMITTER_EMAIL", "t@example.invalid")
  for argv in [[git, "init", "-q", "-b", "main"], [git, "add", "."], [git, "commit", "-q", "-m", "fixture"]] {
    let result = run_program(argv, environment, fixture.repo, b"", SHELL_TIMEOUT, [])?
    if result.status != 0 {
      return Err(invalid(f"fixture git failed: {result.status}"))
    }
  }
  let path = fp"{fixture.repo}/src/file1.txt"
  path.write(path.read_text()? + "changed\n")?
  Ok()
}

proc link_tool(fixture: Fixture, name: Str) -> Result[Str?, Error] {
  let path = which_search(name, current_path())
  if path == null {
    return Ok(null)
  }
  let target = Path(path ?? "").resolve()?
  let link = fp"{fixture.tools}/{name}"
  if !path_lexists(link) {
    fs.symlink(target, link)?
  }
  Ok(target.display())
}

proc status_code(status: Status) -> Int {
  match status.exit_code() {
    Ok(code) => code
    Err(_) => -(status.signal_number() ?? 0)
  }
}

proc signal_name(number: Int) -> Result[Str, Error] {
  for entry in process.signals() {
    if entry.number == number { return Ok(entry.name) }
  }
  Err(invalid(f"unknown signal {number}"))
}

proc repr_bytes(data: Bytes) -> Str {
  var out = "b'"
  for index in range(data.len()) {
    let byte = data.byte_at(index) ?? 0
    if byte == 92 { out += "\\\\" } else if byte == 39 { out += "\\'" } else if byte == 10 { out += "\\n" } else if byte == 13 { out += "\\r" } else if byte == 9 { out += "\\t" } else if byte >= 32 and byte < 127 { out += f"{byte}" } else {
      let hex_digits = "0123456789abcdef"
      out += "\\x" + hex_digits[byte / 16..byte / 16 + 1] + hex_digits[byte % 16..byte % 16 + 1]
    }
  }
  out + "'"
}

proc quote_arg(word: Str) -> Str {
  "\"" + word.replace("\\", with: "\\\\").replace("\"", with: "\\\"") + "\""
}

proc repr_argv(argv: List[Str]) -> Str {
  "[" + [quote_arg(word) for word in argv].join(separator: ", ") + "]"
}

proc bytes_slice(data: Bytes, length: Int) -> Bytes {
  let count = if data.len() < length { data.len() } else { length }
  data[0..count]
}

proc config_effects(fixture: Fixture, environment: Map[Bytes], home: Str) -> Result[Map[Bytes], Error] {
  let probe_env = environment.set("HOME", bytes.from_text(home))
  let result = run_program(["/bin/sh", "-c", ". \"$HOME/.config/sh/config.sh\" 2>/dev/null; exec /usr/bin/env -0"], probe_env, fixture.work, b"", SHELL_TIMEOUT, [])?
  if result.status != 0 {
    return Err(invalid(f"config probe failed: {result.status}"))
  }
  let after = parse_env(result.out)?
  var effects: Map[Bytes] = {}
  for {key, value} in after {
    if key in CONFIG_NOISE { continue }
    let before = match environment.get(key) { Ok(held) => held, Err(_) => bytes.from_text("") }
    let had = match environment.get(key) { Ok(_) => true, Err(_) => false }
    if !had or before != value {
      effects = effects.set(key, value)
    }
  }
  Ok(effects)
}

proc parse_env(blob: Bytes) -> Result[Map[Bytes], Error] {
  var result: Map[Bytes] = {}
  for entry in blob.split(b"\0") {
    let equals = entry.find(b"=")
    if let at = equals {
      let key = entry[0..at].utf8()?
      result = result.set(key, entry[at + 1..entry.len()])
    }
  }
  Ok(result)
}

proc post_config_path(fixture: Fixture, environment: Map[Bytes], home: Str) -> Result[Str, Error] {
  let effects = config_effects(fixture, environment, home)?
  match effects.get("PATH") {
    Ok(value) => Ok(value.utf8()?)
    Err(_) => Ok(env_value(environment, "PATH", ""))
  }
}

proc resolve_real(name: Str, path: Str, home: Str, self_dir: Str) -> Str? {
  let effective = if path == "" { "/usr/bin:/bin" } else { path }
  for directory in effective.split(":") {
    let dir = if directory == "" { "." } else { directory }
    let candidate = join_name(dir, name)
    if candidate.starts_with(home + "/.local/bin/") or candidate.starts_with(self_dir + "/") { continue }
    if path_is_executable_file(Path(candidate)) { return candidate }
  }
  null
}

proc build_chains(fixture: Fixture) -> Result[ChainList, Error] {
  var chains: List[Chain] = []
  var skipped: List[Str] = []
  for name in SHIM_NAMES {
    let shim = fp"{fixture.bin}/{name}"
    if !path_exists(shim) {
      skipped = skipped.push(f"{name}: shim source absent")
      continue
    }
    let path = post_config_path(fixture, fixture.base_env, fixture.home.display())?
    let real = resolve_real(name, path, fixture.home.display(), fixture.bin.display())
    if real == null {
      skipped = skipped.push(f"{name}: no real shell on PATH")
      continue
    }
    var environment = fixture.base_env
    var prefix: List[Str] = []
    let agent_wrap = name == "zsh"
    if agent_wrap {
      environment = env_set(environment, "CLAUDECODE", "1")
      prefix = ["-o", "SH_WORD_SPLIT"]
    }
    chains = chains.push(Chain(name: name, shim: shim.display(), real: real ?? "", env: environment, prefix: prefix, agent_wrap: agent_wrap, fallback: false))
  }
  let bash_shim = fp"{fixture.alpine_home}/.local/bin/bash"
  if path_is_symlink(bash_shim) and path_exists(Path("/bin/sh")) {
    var alpine_env = fixture.base_env
    alpine_env = alpine_env.set("HOME", bytes.from_text(fixture.alpine_home.display()))
    alpine_env = alpine_env.set("PATH", bytes.from_text([fp"{fixture.alpine_home}/.local/bin".display(), fixture.tools.display()].join(separator: ":")))
    let path = post_config_path(fixture, alpine_env, fixture.alpine_home.display())?
    if resolve_real("bash", path, fixture.alpine_home.display(), bash_shim.parent().display()) == null {
      chains = chains.push(Chain(name: "bash-no-bash", shim: bash_shim.display(), real: "/bin/sh", env: alpine_env, prefix: [], agent_wrap: false, fallback: true))
    } else {
      skipped = skipped.push("bash-no-bash: a bash is reachable from the emulated PATH")
    }
  } else {
    skipped = skipped.push("bash-no-bash: shim or /bin/sh absent")
  }
  Ok(ChainList(chains: chains, skipped: skipped))
}

proc rewrite_alpine(flags: List[Str]) -> List[Str] {
  var result: List[Str] = []
  var rewriting = true
  for arg in flags {
    if rewriting {
      if arg == "-l" or arg == "--login" { continue }
      if arg == "-lc" or arg == "-cl" {
        result = result.push("-c")
        rewriting = false
        continue
      } else if arg == "-c" {
        rewriting = false
      }
    }
    result = result.push(arg)
  }
  result
}

proc make_case(name: Str, script: Str, args: List[Str] = [], stdin: Bytes? = b"", env: Map[Bytes] = {}, unset: List[Str] = [],
               cwd: Path? = null, mode: Str = "pipe", signal: Int = 0, ignore: List[Int] = [],
               flavors: List[List[Str]] = [["-c"], ["-lc"]], expect_status: Int? = null, mask_pids: Bool = false) -> Case {
  Case(name: name, script: script, args: args, stdin: stdin, env: env, unset: unset, cwd: cwd, mode: mode, signal: signal, ignore: ignore,
       flavors: flavors, chains: [], expect_status: expect_status, mask_pids: mask_pids)
}

proc stdin_blob() -> Result[Bytes, Error] {
  let chunk = bytes.from_ints([index for index in range(256)])?
  Ok(bytes.concat([chunk for _index in range(4096)]))
}

proc case_env_map() -> Map[Bytes] {
  var environment: Map[Bytes] = {}
  environment = environment.set("USR_T_SPACE", bytes.from_text("with space"))
  environment = environment.set("USR_T_EMPTY", bytes.from_text(""))
  environment = environment.set("USR_T_UNI", bytes.from_text("ünï"))
  environment = environment.set("USR_T_NL", bytes.from_text("a\nb"))
  environment = environment.set("USR_T_EQ", bytes.from_text("a=b=c"))
  environment = environment.set("USR_T_QUOTE", bytes.from_text("'\"$`\\"))
  environment
}

proc case_env_overrides() -> Map[Bytes] {
  var environment: Map[Bytes] = {}
  environment = environment.set("EDITOR", bytes.from_text("keep-me"))
  environment = environment.set("PAGER", bytes.from_text("keep-me"))
  environment = environment.set("XDG_CACHE_HOME", bytes.from_text("/keep"))
  environment
}

proc case_path_env(value: Str) -> Map[Bytes] {
  var environment: Map[Bytes] = {}
  environment = environment.set("PATH", bytes.from_text(value))
  environment
}

proc case_list(fixture: Fixture) -> Result[List[Case], Error] {
  let blob = stdin_blob()?
  let odd = ["a b", "", "$HOME", "*", "-n", "--", "'q'", "\"dq\"", "multi\nline", "ünï", "\\", "-", "~", "a;b", "&", "$(echo no)", "`echo no`"]
  let long_arg = ["x" for _index in range(100000)].join(separator: "")
  let long_script = "printf '%s' \"$1\" | wc -c | tr -d ' '"
  Ok([
    make_case("argv-quoting", "printf '<%s>' \"$@\"; printf '\\n%s\\n' \"$0\"; printf '%s' \"$#\"", ["name"] + odd),
    make_case("argv-no-args", "printf '%s|%s' \"$0\" \"$#\"", ["only-name"]),
    make_case("argv-dash-leading-script", "echo ok", ["-x", "--version"]),
    make_case("argv-long-script", long_script, ["n", long_arg]),
    make_case("argv-multiline-script", "echo one\necho 'two  spaces'\n  echo \"$1\"\n", ["n", "three"]),
    make_case("wordsplit", "v='a b  c'; for x in $v; do printf '<%s>' \"$x\"; done; echo"),
    make_case("shell-identity", "printf \"%s|%s|%s\" \"$" + "{BASH_VERSION-}\" \"$" + "{ZSH_VERSION-}\" \"$0\"", ["n"]),
    make_case("stdout-only-no-newline", "printf 'no newline'"),
    make_case("exit-0", "exit 0", expect_status: 0),
    make_case("exit-1", "exit 1", expect_status: 1),
    make_case("exit-2", "exit 2", expect_status: 2),
    make_case("exit-42", "exit 42", expect_status: 42),
    make_case("exit-126", "exit 126", expect_status: 126),
    make_case("exit-255", "exit 255", expect_status: 255),
    make_case("exit-last-command", "/usr/bin/false", expect_status: 1),
    make_case("exit-not-found", "no_such_command_for_shell_check", expect_status: 127),
    make_case("exit-not-executable", ": > \"$1\"; ./\"$1\"", ["n", "not-executable-file"], expect_status: 126),
    make_case("exit-syntax-error", "if then"),
    make_case("exit-subshell-chain", "(exit 3) || exit $(( $? + 1 ))", expect_status: 4),
    make_case("signal-self-term", "kill -TERM $$"),
    make_case("signal-self-kill", "kill -KILL $$"),
    make_case("signal-self-hup", "kill -HUP $$"),
    make_case("signal-child-exit", "sh -c 'kill -9 $$'; echo \"$?\"", mask_pids: true),
    make_case("signal-trap", "trap 'echo got-term; exit 7' TERM; echo ready; sleep 5 >/dev/null 2>&1 & wait $!", mode: "signal", signal: 15),
    make_case("signal-ignored-inherited", "kill -HUP $$; echo survived", ignore: [1]),
    make_case("cwd", "pwd -P; pwd; cd / && pwd; echo \"$" + "{PWD}\"", cwd: fixture.work),
    make_case("cwd-relative-file", "echo data > rel.txt; cat rel.txt; rm rel.txt", cwd: fixture.work),
    make_case("env-exported", ENV_PROBE, env: case_env_map()),
    make_case("env-not-exported", "unset USR_T_LOCAL; USR_T_LOCAL=1; /usr/bin/env | grep -c USR_T_LOCAL; true"),
    make_case("env-overridden-by-config", ENV_PROBE, env: case_env_overrides()),
    make_case("env-caller-unset-home-vars", ENV_PROBE, unset: ["TMPDIR", "LC_ALL"]),
    make_case("env-export-in-script", "export USR_T_CHILD=1; /usr/bin/env | grep USR_T_CHILD"),
    make_case("stdin-binary", "cat", stdin: blob),
    make_case("stdin-devnull", "cat; echo \"$?\"", stdin: null),
    make_case("stdin-read-line", "read line; printf 'got:%s\\n' \"$line\"; cat", stdin: b"first\nsecond\nthird\n"),
    make_case("stdout-stderr-bytes", r"printf 'out\001\377\000x'; printf 'err\377\000y' >&2"),
    make_case("stdout-stderr-large", "yes abc | head -c 300000; yes err | head -c 300000 >&2"),
    make_case("stdout-closed-early", "yes | head -c 5"),
    make_case("path-passthrough", "printf '%s\\n' \"$PATH\"", env: case_path_env("/usr/bin:/bin")),
    make_case("path-pinned-first", "printf '%s\\n' \"$PATH\"", env: case_path_env("/opt/homebrew/bin:/usr/bin:/bin")),
    make_case("path-duplicates-and-empty", "printf '%s\\n' \"$PATH\"", env: case_path_env("/usr/bin::/bin:/usr/bin:")),
    make_case("path-resolution", "command -v cat env; type cat >/dev/null && echo found"),
    make_case("path-shim-dirs-excluded", "command -v sh bash zsh 2>/dev/null | grep -c '/home dir/.local/bin' || true"),
    make_case("tty-all", "for fd in 0 1 2; do if [ -t $fd ]; then echo tty$fd; else echo notty$fd; fi; done; tty", mode: "pty"),
    make_case("tty-stdin-only", "for fd in 0 1 2; do if [ -t $fd ]; then echo tty$fd; else echo notty$fd; fi; done", stdin: b""),
  ])
}

proc case_env(chain: Chain, case: Case) -> Map[Bytes] {
  var environment = chain.env
  for {key, value} in case.env {
    environment = environment.set(key, value)
  }
  for key in case.unset {
    environment = environment.remove(key)
  }
  environment
}

proc direct_env(fixture: Fixture, chain: Chain, environment: Map[Bytes]) -> Result[Map[Bytes], Error] {
  let home = Path(chain.shim).parent().parent().parent().display()
  let effects = config_effects(fixture, environment, home)?
  var result = environment
  for {key, value} in effects {
    result = result.set(key, value)
  }
  Ok(result)
}

# The darwin zsh shim runs an agent's -c command through this wrapper under zsh's sh emulation; it mirrors `wrap` in dotfiles/darwin/.local/bin/zsh.
const AGENT_WRAP = "__usr_agent_cmd=\$1; shift; __usr_agent_opts=; for __usr_agent_opt in errexit nounset pipefail xtrace verbose noglob noexec; do [[ -o \$__usr_agent_opt ]] && __usr_agent_opts=\"\$__usr_agent_opts -o \$__usr_agent_opt\"; done; emulate sh -c \"unset __usr_agent_cmd __usr_agent_opts __usr_agent_opt; \${__usr_agent_opts:+set\$__usr_agent_opts;} \$__usr_agent_cmd\""

pure takes_command(flags: List[Str]) -> Bool {
  for flag in flags {
    if flag.starts_with("-") and !flag.starts_with("--") and "c" in flag { return true }
  }
  false
}

pure modeled_argv(chain: Chain, flags: List[Str], script: Str, rest: List[Str]) -> List[Str] {
  if chain.agent_wrap and takes_command(flags) {
    let tail = if rest.len() == 0 { ["zsh", script] } else { [rest[0], script] + rest[1..] }
    return [chain.real] + flags + [AGENT_WRAP] + tail
  }
  [chain.real] + chain.prefix + flags + [script] + rest
}

proc direct_argv(chain: Chain, flags: List[Str], case: Case) -> List[Str] {
  let effective = if chain.fallback { rewrite_alpine(flags) } else { flags }
  modeled_argv(chain, effective, case.script, case.args)
}

proc run_program(argv: List[Str], environment: Map[Bytes], cwd: Path, stdin: Bytes?, timeout_seconds: Int, ignore: List[Int]) -> Result[Outcome, Error] {
  let work = work_directory()?
  work.mkdir(parents: true)?
  let pid = process.current_pid()?
  let out = fp"{work}/.run-{pid}.out"
  let err = fp"{work}/.run-{pid}.err"
  defer {
    let _ = out.remove()
    let _ = err.remove()
  }
  let timeout = time.millis(timeout_seconds * 1000)
  let ignore_hup = 1 in ignore
  let plan = if let data = stdin {
    process.command_argv(argv[0], argv, cwd: cwd, env: environment, env_clear: true, stdin: data, stdout: out, stderr: err,
                         timeout: timeout, ignore_hup: ignore_hup)
  } else {
    process.command_argv(argv[0], argv, cwd: cwd, env: environment, env_clear: true, stdin: p"/dev/null", stdout: out, stderr: err,
                         timeout: timeout, ignore_hup: ignore_hup)
  }
  let status = match try { process.run(plan)? } {
    Ok(value) => value
    Err(is Timeout) => { return Err(invalid("timed out: " + repr_argv(argv))) }
    Err(error) => { return Err(error) }
  }
  let out_bytes = out.read_bytes()?
  let err_bytes = err.read_bytes()?
  Ok(Outcome(status: status_code(status), out: out_bytes, err: err_bytes))
}

type Reaped = {status: Status?, exited: Bool}

proc reap_one(pid: Int, timeout_ms: Int) -> Result[Reaped, Error] {
  let deadline = time.monotonic()? + timeout_ms * 1000000
  while time.monotonic()? < deadline {
    for event in unix.reap_child_events()? {
      if event.pid == pid {
        return Ok({status: event.status, exited: true})
      }
    }
    time.sleep(time.millis(5))?
  }
  Ok({status: null, exited: false})
}

proc run_pty(argv: List[Str], environment: Map[Bytes], cwd: Path) -> Result[Outcome, Error] {
  let pty = unix.open_pty()?
  let plan = process.command_argv(argv[0], argv, cwd: cwd, env: environment, env_clear: true)
  let child = unix.spawn_with_tty(plan, pty.name)?
  unix.close_fd(pty.replica)?
  var chunks: List[Bytes] = []
  var ended: Status? = null
  let deadline = time.monotonic()? + SHELL_TIMEOUT * 1000000 * 1000
  var closed = false
  defer {
    let _ = unix.close_fd(pty.master)
    let _ = process.kill_group(child.pid, "KILL")
  }
  while time.monotonic()? < deadline and !closed {
    let ready = unix.poll_fds([{fd: pty.master, events: ["readable"]}], timeout: time.millis(200))?
    if !ready.is_empty() {
      match unix.read_fd(pty.master, 65536) {
        Ok(chunk) => {
          if chunk.is_empty() {
            closed = true
          } else {
            chunks = chunks + [chunk]
          }
        }
        Err(_) => { closed = true }
      }
    } else {
      for event in unix.reap_child_events()? {
        if event.pid == child.pid { ended = event.status }
      }
      if ended != null { break }
    }
  }
  if ended == null {
    let remaining = (deadline - time.monotonic()?) / 1000000
    let waited = reap_one(child.pid, if remaining > 0 { remaining } else { 0 })?
    if let status = waited.status { ended = status }
  }
  if let status = ended {
    return Ok(Outcome(status: status_code(status), out: normalize_tty(bytes.concat(chunks)), err: b""))
  }
  let _ = process.kill_group(child.pid, "KILL")
  let waited = reap_one(child.pid, 5000)?
  if let status = waited.status {
    return Ok(Outcome(status: status_code(status), out: normalize_tty(bytes.concat(chunks)), err: b""))
  }
  Err(invalid("timed out: " + repr_argv(argv)))
}

proc normalize_tty(data: Bytes) -> Bytes {
  let prefix = b"/dev/tty"
  var chunks: List[Bytes] = []
  var index = 0
  var plain_start = 0
  while index + prefix.len() <= data.len() {
    if data[index..index + prefix.len()] == prefix {
      let mut_start = index + prefix.len()
      var end = mut_start
      while end < data.len() {
        let byte = data.byte_at(end) ?? 0
        if (byte >= 97 and byte <= 122) or (byte >= 48 and byte <= 57) {
          end += 1
        } else {
          break
        }
      }
      if end > mut_start {
        if index > plain_start {
          chunks = chunks + [data[plain_start..index]]
        }
        chunks = chunks + [prefix]
        index = end
        plain_start = end
        continue
      }
    }
    index += 1
  }
  if plain_start < data.len() {
    chunks = chunks + [data[plain_start..data.len()]]
  }
  bytes.concat(chunks)
}

proc run_signalled(argv: List[Str], environment: Map[Bytes], cwd: Path, number: Int) -> Result[Outcome, Error] {
  let work = work_directory()?
  work.mkdir(parents: true)?
  let pid_now = process.current_pid()?
  let out = fp"{work}/.signal-{pid_now}.out"
  let err = fp"{work}/.signal-{pid_now}.err"
  defer {
    let _ = out.remove()
    let _ = err.remove()
  }
  let plan = process.command_argv(argv[0], argv, cwd: cwd, env: environment, env_clear: true, stdin: p"/dev/null", stdout: out,
                                 stderr: err, new_session: true)
  let child = spawn plan?
  let name = signal_name(number)?
  let deadline = time.monotonic()? + SHELL_TIMEOUT * 1000000 * 1000
  var ready = false
  while time.monotonic()? < deadline and !ready {
    let content = match out.read_bytes() {
      Ok(data) => data
      Err(_) => b""
    }
    if let at = content.find(b"\n") {
      if content[0..at + 1] != b"ready\n" {
        return Err(invalid("shell never reported ready: " + repr_argv(argv)))
      }
      ready = true
      break
    }
    if let _done = process.wait_timeout([child], time.millis(0))? {
      break
    }
    time.sleep(time.millis(5))?
  }
  if !ready {
    let _ = try { child.cancel(signal: "KILL") }
    return Err(invalid("shell never reported ready: " + repr_argv(argv)))
  }
  let child_pid = child.pid
  process.kill(child_pid, name)?
  var ended: Status? = null
  let exit_deadline = time.monotonic()? + SHELL_TIMEOUT * 1000000 * 1000
  while time.monotonic()? < exit_deadline {
    if let done = process.wait_timeout([child], time.millis(100))? {
      ended = done.status
      break
    }
  }
  if ended == null {
    let _ = try { child.cancel(signal: "KILL") }
    return Err(invalid(f"shell ignored signal {number}: {repr_argv(argv)}"))
  }
  let _ = try { process.kill_group(child_pid, "KILL") }
  let stdout_bytes = out.read_bytes()?
  let stderr_bytes = err.read_bytes()?
  let rest = if stdout_bytes.len() >= 6 { stdout_bytes[6..stdout_bytes.len()] } else { b"" }
  let status = ended
  Ok(Outcome(status: status_code(status), out: rest, err: stderr_bytes))
}

proc execute_case(case: Case, argv: List[Str], environment: Map[Bytes], cwd: Path) -> Result[Outcome, Error] {
  if case.mode == "pty" { return run_pty(argv, environment, cwd) }
  if case.mode == "signal" { return run_signalled(argv, environment, cwd, case.signal) }
  run_program(argv, environment, cwd, case.stdin, SHELL_TIMEOUT, case.ignore)
}

proc differ(direct: Outcome, shim: Outcome) -> Str? {
  var parts: List[Str] = []
  if direct.status != shim.status {
    parts = parts.push(f"status direct={direct.status} shim={shim.status}")
  }
  if direct.out != shim.out {
    let left = bytes_slice(direct.out, 120)
    let right = bytes_slice(shim.out, 120)
    parts = parts.push(f"stdout direct={repr_bytes(left)}({direct.out.len()}) shim={repr_bytes(right)}({shim.out.len()})")
  }
  if direct.err != shim.err {
    let left = bytes_slice(direct.err, 200)
    let right = bytes_slice(shim.err, 200)
    parts = parts.push(f"stderr direct={repr_bytes(left)}({direct.err.len()}) shim={repr_bytes(right)}({shim.err.len()})")
  }
  if parts.is_empty() { null } else { parts.join(separator: "; ") }
}

proc normalise(case: Case, result: Outcome) -> Result[Outcome, Error] {
  var out = result.out
  var err = result.err
  if case.script == ENV_PROBE {
    var kept: List[Bytes] = []
    for entry in out.split(b"\0") {
      if entry.is_empty() { continue }
      let equals = entry.find(b"=")
      let key = if let at = equals { entry[0..at] } else { entry }
      if key == b"_" or key == b"SHLVL" { continue }
      kept = kept.push(entry)
    }
    kept = sort_bytes(kept)
    out = bytes_join(kept, b"\0")
  }
  if case.mask_pids {
    err = mask_pids_bytes(err)
  }
  Ok(Outcome(status: result.status, out: out, err: err))
}

proc bytes_less(left: Bytes, right: Bytes) -> Bool {
  let limit = if left.len() < right.len() { left.len() } else { right.len() }
  for index in range(limit) {
    let a = left.byte_at(index) ?? 0
    let b = right.byte_at(index) ?? 0
    if a < b { return true }
    if a > b { return false }
  }
  left.len() < right.len()
}

proc sort_bytes(values: List[Bytes]) -> List[Bytes] {
  if values.len() < 2 { return values }
  let half = values.len() / 2
  merge_bytes(sort_bytes(values[0..half]), sort_bytes(values[half..values.len()]))
}

proc merge_bytes(left: List[Bytes], right: List[Bytes]) -> List[Bytes] {
  var out: List[Bytes] = []
  var i = 0
  var j = 0
  while i < left.len() and j < right.len() {
    if bytes_less(right[j], left[i]) {
      out = out.push(right[j])
      j += 1
    } else {
      out = out.push(left[i])
      i += 1
    }
  }
  while i < left.len() {
    out = out.push(left[i])
    i += 1
  }
  while j < right.len() {
    out = out.push(right[j])
    j += 1
  }
  out
}

proc bytes_join(parts: List[Bytes], separator: Bytes) -> Bytes {
  var chunks: List[Bytes] = []
  var first = true
  for part in parts {
    if !first { chunks = chunks.push(separator) }
    chunks = chunks.push(part)
    first = false
  }
  bytes.concat(chunks)
}

proc is_word_byte(byte: Int) -> Bool {
  (byte >= 48 and byte <= 57) or (byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122) or byte == 95
}

proc mask_pids_bytes(data: Bytes) -> Bytes {
  var chunks: List[Bytes] = []
  var index = 0
  var plain_start = 0
  while index < data.len() {
    let byte = data.byte_at(index) ?? 0
    if byte >= 48 and byte <= 57 {
      var end = index
      while end < data.len() {
        let next = data.byte_at(end) ?? 0
        if next < 48 or next > 57 { break }
        end += 1
      }
      let length = end - index
      let before_ok = index == 0 or !is_word_byte(data.byte_at(index - 1) ?? 0)
      let after_ok = end == data.len() or !is_word_byte(data.byte_at(end) ?? 0)
      if length >= 2 and length <= 8 and before_ok and after_ok {
        if index > plain_start {
          chunks = chunks + [data[plain_start..index]]
        }
        chunks = chunks + [b"PID"]
        plain_start = end
      }
      index = end
      continue
    }
    index += 1
  }
  if plain_start < data.len() {
    chunks = chunks + [data[plain_start..data.len()]]
  }
  bytes.concat(chunks)
}

proc check_case(fixture: Fixture, chain: Chain, case: Case, flags: List[Str]) -> Result[Failure?, Error] {
  let label = f"{chain.name} {flags.join(separator: " ")} {case.name}"
  let cwd = case.cwd ?? fixture.work
  let environment = case_env(chain, case)
  let outcome = try {
    let reference_env = direct_env(fixture, chain, environment)?
    let reference_env_fixed = reference_env.remove("_")
    let reference = direct_argv(chain, flags, case)
    let direct = normalise(case, execute_case(case, reference, reference_env_fixed, cwd)?)?
    let shim = normalise(case, execute_case(case, [chain.shim] + flags + [case.script] + case.args, environment, cwd)?)?
    var reason = differ(direct, shim)
    if reason != null and differ(direct, normalise(case, execute_case(case, reference, reference_env_fixed, cwd)?)?) != null {
      reason = "reference is not deterministic: " + (reason ?? "")
    }
    if reason != null {
      Failure(case_name: label, reason: reason ?? "")
    } else if let expected = case.expect_status {
      if direct.status != expected {
        Failure(case_name: label, reason: f"expected status {expected}, got {direct.status}")
      } else {
        null
      }
    } else {
      null
    }
  }
  match outcome {
    Ok(failure) => Ok(failure)
    Err(ShellError.Invalid {message}) => Ok(Failure(case_name: label, reason: message))
    Err(error) => { Err(error) }
  }
}

proc check_missing_config(fixture: Fixture, chain: Chain) -> Result[List[Failure], Error] {
  let environment = chain.env.set("XDG_CONFIG_HOME", bytes.from_text(f"{fixture.root}/nowhere"))
  let direct = run_program(modeled_argv(chain, ["-c"], "printf '<%s>' \"$@\"", ["n", "a b"]), environment, fixture.work, b"", SHELL_TIMEOUT, [])?
  let shim = run_program([chain.shim, "-c", "printf '<%s>' \"$@\"", "n", "a b"], environment, fixture.work, b"", SHELL_TIMEOUT, [])?
  var failures: List[Failure] = []
  if shim.status != direct.status or shim.out != direct.out {
    failures = failures.push(Failure(case_name: f"{chain.name} missing-config", reason: differ(direct, shim) ?? "differs"))
  }
  if shim.err.find(b"not readable; continuing") == null {
    failures = failures.push(Failure(case_name: f"{chain.name} missing-config-diagnostic", reason: f"stderr {repr_bytes(shim.err)}"))
  }
  Ok(failures)
}

proc format_outcome(result: Outcome) -> Str {
  f"Outcome(status={result.status}, out={repr_bytes(result.out)}, err={repr_bytes(result.err)})"
}

proc check_fallback(fixture: Fixture, chain: Chain, cases: List[Case]) -> Result[ChainAdded, Error] {
  var cases_count = 0
  var failures: List[Failure] = []
  for flags in [["-c"], ["-lc"], ["-cl"], ["-l", "-c"], ["--login", "-c"]] {
    for case in [cases[0], cases[5]] {
      cases_count += 1
      match check_case(fixture, chain, case, flags)? {
        null => {}
        failure => {
          if let item = failure { failures = failures.push(item) }
        }
      }
    }
  }
  let script = fp"{fixture.work}/script.sh"
  script.write("echo hi\n")?
  cases_count += 1
  let result = run_program([chain.shim, script.display()], chain.env, fixture.work, b"", SHELL_TIMEOUT, [])?
  if result.status != 127 or result.err.find(b"no system shell found") == null or !result.out.is_empty() {
    failures = failures.push(Failure(case_name: f"{chain.name} script-without-c", reason: f"expected 127 and a diagnostic, got {format_outcome(result)}"))
  }
  cases_count += 1
  let noargs = run_program([chain.shim], chain.env, fixture.work, b"", SHELL_TIMEOUT, [])?
  if noargs.status != 127 {
    failures = failures.push(Failure(case_name: f"{chain.name} no-args", reason: f"expected 127, got {noargs.status}"))
  }
  Ok(ChainAdded(cases: cases_count, failures: failures))
}

proc elapsed_tenths(ns: Int) -> Float {
  let tenths = (ns + 50000000) / 100000000
  tenths.float() / 10.0
}

## Check every shim chain against a direct exec of the real shell it resolves to.
export proc run_check(shims: Map[Path]? = null, only: List[Str] = []) -> Result[Report, Error] {
  let started = time.monotonic()?
  let root = repo_root()?
  let work = work_directory()?
  work.mkdir(parents: true)?
  let base = fs.tempdir_in(work)?
  defer { let _ = try { base.close() } }
  let scratch_root = base.host_path()?
  let shim_map = if let given = shims { given } else { shim_source_paths()? }
  let fixture = new_fixture(root, scratch_root, shim_map)?
  let built = build_chains(fixture)?
  let chains = [chain for chain in built.chains if only.is_empty() or chain.name in only]
  let chain_names = [chain.name for chain in chains]
  if chains.is_empty() {
    return Err(invalid("no shim chain is available to check"))
  }
  let cases = case_list(fixture)?
  var cases_count = 0
  var failures: List[Failure] = []
  for chain in chains {
    for case in cases {
      for flags in case.flavors {
        if flags != ["-c"] and chain.fallback { continue }
        if case.mode != "pipe" and flags != ["-c"] { continue }
        cases_count += 1
        match check_case(fixture, chain, case, flags)? {
          null => {}
          failure => {
            if let item = failure { failures = failures.push(item) }
          }
        }
      }
    }
    let missing = check_missing_config(fixture, chain)?
    cases_count += 1
    failures = failures + missing
    if chain.fallback {
      let added = check_fallback(fixture, chain, cases)?
      cases_count += added.cases
      failures = failures + added.failures
    }
  }
  let elapsed = elapsed_tenths(time.monotonic()? - started)
  Ok(Report(cases: cases_count, failures: failures, skipped: built.skipped, chains: chain_names, elapsed_s: elapsed))
}

proc usage_text() -> Str {
  "usage: shell.xsh check\n       shell.xsh bench [--rounds ROUNDS] [--per-round PER_ROUND] [--lane-rounds LANE_ROUNDS] [--seed SEED] [--only ONLY]"
}

proc bench_usage() -> Str {
  "usage: shell.xsh bench [-h] [--rounds ROUNDS] [--per-round PER_ROUND] [--lane-rounds LANE_ROUNDS] [--seed SEED] [--only ONLY]"
}

proc fail_usage(line: Str, message: Str) -> Unit {
  eprint $line
  eprint f"shell.xsh: error: {message}"
  exit 2
}

proc parse_int_option(name: Str, value: Str) -> Int {
  match value.parse_int() {
    Ok(number) => number
    Err(_) => {
      fail_usage(bench_usage(), f"argument {name}: invalid int value: '{value}'")
      0
    }
  }
}

proc main_check_cli() -> Result[Unit, Error] {
  match run_check() {
    Ok(report) => {
      let payload: Any = {mode: "shell", chains: report.chains, cases: report.cases, skipped: report.skipped,
                          failures: [{case: failure.case_name, reason: failure.reason} for failure in report.failures],
                          elapsed_s: report.elapsed_s}
      print (json.encode(payload, pretty: true)?)
      for failure in report.failures {
        eprint f"FAIL {failure.case_name}: {failure.reason}"
      }
      eprint f"shell: {report.cases} runs over {report.chains.join(separator: ", ")}, {report.failures.len()} failures, {report.elapsed_s.format(1)} s"
      if report.failures.is_empty() { exit 0 } else { exit 1 }
    }
    Err(ShellError.Invalid {message}) => {
      eprint f"check: {message}"
      exit 1
    }
    Err(error) => { return Err(error) }
  }
}

proc main(...argv: List[Str]) -> Result[Unit, Error] {
  if argv.is_empty() {
    fail_usage(usage_text(), "the following arguments are required: command")
  }
  let command = argv[0]
  if command == "-h" or command == "--help" {
    print usage_text()
    exit 0
  }
  if command == "check" {
    let rest = argv[1..argv.len()]
    if !rest.is_empty() {
      if rest.len() == 1 and (rest[0] == "-h" or rest[0] == "--help") {
        print "usage: shell.xsh check"
        exit 0
      }
      fail_usage("usage: shell.xsh check", "unrecognized arguments: " + rest.join(separator: " "))
    }
    return main_check_cli()
  }
  if command == "bench" {
    let rest = argv[1..]
    var rounds = 8
    var per_round = 10
    var lane_rounds = 3
    var seed = 1
    var only_text = ""
    var index = 0
    while index < rest.len() {
      let word = rest[index]
      if word == "-h" or word == "--help" {
        print (bench_usage())
        exit 0
      }
      let equals = word.find("=")
      let name = if word.starts_with("--") and equals != null { word[0..equals ?? 0] } else { word }
      let inline: Str? = if word.starts_with("--") and equals != null { word[(equals ?? 0) + 1..word.byte_len()] } else { null }
      if name in ["--rounds", "--per-round", "--lane-rounds", "--seed", "--only"] {
        var value = ""
        if let given = inline {
          value = given
        } else if index + 1 < rest.len() {
          index += 1
          value = rest[index]
        } else {
          fail_usage(bench_usage(), f"argument {name}: expected one argument")
        }
        if name == "--rounds" { rounds = parse_int_option(name, value) } else if name == "--per-round" { per_round = parse_int_option(name, value) } else if name == "--lane-rounds" { lane_rounds = parse_int_option(name, value) } else if name == "--seed" { seed = parse_int_option(name, value) } else { only_text = value }
      } else {
        fail_usage(bench_usage(), "unrecognized arguments: " + word)
      }
      index += 1
    }
    if rounds < 1 or per_round < 1 or lane_rounds < 1 {
      fail_usage(bench_usage(), "--rounds, --per-round and --lane-rounds must be at least 1")
    }
    let only = [token for token in only_text.split(",") if token != ""]
    match run_bench(rounds, per_round, seed, lane_rounds, only) {
      Ok(report) => {
        print (json.encode(report, pretty: true)?)
        eprint render_bench(report)
        exit 0
      }
      Err(error) => {
        eprint f"bench: {error.message}"
        exit 1
      }
    }
  }
  fail_usage(usage_text(), f"argument command: invalid choice: '{command}' (choose from 'check', 'bench')")
}

proc any_token(text: Str, tokens: List[Str]) -> Bool {
  for token in tokens {
    if token in text { return true }
  }
  false
}

proc map_has_expected(table: Map[Expected], key: Str) -> Bool {
  match table.get(key) {
    Ok(_) => true
    Err(_) => false
  }
}

proc map_has_rounds(table: Map[List[List[Float]]], key: Str) -> Bool {
  match table.get(key) {
    Ok(_) => true
    Err(_) => false
  }
}

proc expected_for(table: Map[Expected], name: Str) -> Result[Expected, Error] {
  match table.get(name) {
    Ok(value) => Ok(value)
    Err(_) => Err(invalid(f"{name}: no reference sample"))
  }
}

proc arm_name(arm: Arm) -> Str {
  var flag = arm.flags.join(separator: "")
  while flag.starts_with("-") {
    flag = flag[1..]
  }
  let kind = if arm.via_shim { "shim" } else { "direct" }
  f"{arm.workload.name}:{arm.chain.name}-{flag}:{kind}"
}

proc arm_argv(arm: Arm, script: Str?) -> List[Str] {
  let body = script ?? arm.workload.script
  if arm.via_shim {
    [arm.chain.shim] + arm.flags + [body]
  } else {
    modeled_argv(arm.chain, arm.flags, body, [])
  }
}

proc all_available(needs: List[Str], available: List[Str]) -> Bool {
  for need in needs {
    if need not in available { return false }
  }
  true
}

proc workloads(fixture: Fixture) -> Result[WorkloadList, Error] {
  tool_repo(fixture)?
  var notes: List[Str] = []
  for tool in ["git", "rg", "fd"] {
    if link_tool(fixture, tool)? == null {
      notes = notes.push(f"{tool}: not installed, workload skipped")
    }
  }
  let available = [child.name for child in fs.children(fixture.tools)?]
  let items = [
    Workload(name: "external", script: "/bin/echo ok", cwd: fixture.work, expect_status: 0, needs: []),
    Workload(name: "builtin", script: "printf '%s\\n' ok", cwd: fixture.work, expect_status: 0, needs: []),
    Workload(name: "git", script: "git status --porcelain", cwd: fixture.repo, expect_status: 0, needs: ["git"]),
    Workload(name: "rg", script: "rg --sort path -n --no-heading 'needle 3' src", cwd: fixture.repo, expect_status: 0, needs: ["rg"]),
    Workload(name: "fd", script: "fd -j 1 -t f 'file1[0-9]\\.txt' src", cwd: fixture.repo, expect_status: 0, needs: ["fd"]),
    Workload(name: "file", script: "printf 'hello\\n' > f.txt; cat f.txt; rm f.txt", cwd: fixture.work, expect_status: 0, needs: []),
    Workload(name: "failing", script: "/usr/bin/false", cwd: fixture.work, expect_status: 1, needs: []),
    Workload(name: "pipeline", script: "printf 'a\\nb\\nc\\n' | wc -l | tr -d ' '", cwd: fixture.work, expect_status: 0, needs: []),
  ]
  Ok(WorkloadList(items: [item for item in items if all_available(item.needs, available)], notes: notes))
}

proc build_arms(chains: List[Chain], items: List[Workload]) -> List[Arm] {
  var arms: List[Arm] = []
  for item in items {
    for chain in chains {
      if chain.fallback { continue }
      var flag_sets: List[List[Str]] = [["-c"]]
      if chain.name == "zsh" { flag_sets = flag_sets.push(["-lc"]) }
      for flags in flag_sets {
        for via_shim in [false, true] {
          arms = arms.push(Arm(workload: item, chain: chain, flags: flags, via_shim: via_shim))
        }
      }
    }
  }
  arms
}

proc ordered_floats(values: List[Float]) -> List[Float] {
  if values.len() < 2 { return values }
  let half = values.len() / 2
  merge_floats(ordered_floats(values[0..half]), ordered_floats(values[half..values.len()]))
}

proc merge_floats(left: List[Float], right: List[Float]) -> List[Float] {
  var out: List[Float] = []
  var i = 0
  var j = 0
  while i < left.len() and j < right.len() {
    if right[j] < left[i] {
      out = out.push(right[j])
      j += 1
    } else {
      out = out.push(left[i])
      i += 1
    }
  }
  while i < left.len() {
    out = out.push(left[i])
    i += 1
  }
  while j < right.len() {
    out = out.push(right[j])
    j += 1
  }
  out
}

proc median_floats(values: List[Float]) -> Result[Float, Error] {
  if values.is_empty() { return Err(invalid("median of no samples")) }
  let ordered = ordered_floats(values)
  let middle = ordered.len() / 2
  if ordered.len() % 2 == 1 { Ok(ordered[middle]) } else { Ok((ordered[middle - 1] + ordered[middle]) / 2.0) }
}

proc round_to(value: Float, places: Int) -> Result[Float, Error] {
  var factor = 1.0
  for _index in range(places) { factor *= 10.0 }
  let rounded = (value * factor).round()?
  Ok(rounded.float() / factor)
}

proc percentile_value(ordered: List[Float], fraction: Float) -> Result[Float, Error] {
  let n = ordered.len()
  let raw = (fraction * n.float()).floor()?
  let index = if raw >= n { n - 1 } else { raw }
  Ok(ordered[index])
}

proc summarise(samples: List[Float]) -> Result[Summarised, Error] {
  let ordered = ordered_floats(samples)
  let n = ordered.len()
  let middle = n / 2
  let median = if n % 2 == 1 { ordered[middle] } else { (ordered[middle - 1] + ordered[middle]) / 2.0 }
  var total = 0.0
  for value in ordered { total += value }
  let mean = total / n.float()
  let p95 = percentile_value(ordered, 0.95)?
  let p99 = percentile_value(ordered, 0.99)?
  Ok(Summarised(n: n, p50: round_to(median, 3)?, p95: round_to(p95, 3)?, p99: round_to(p99, 3)?, min: round_to(ordered[0], 3)?,
                mean: round_to(mean, 3)?))
}

proc sample(argv: List[Str], environment: Map[Bytes], cwd: Path) -> Result[Sampled, Error] {
  let work = work_directory()?
  work.mkdir(parents: true)?
  let pid = process.current_pid()?
  let out = fp"{work}/.sample-{pid}.out"
  let err = fp"{work}/.sample-{pid}.err"
  defer {
    let _ = out.remove()
    let _ = err.remove()
  }
  let began = time.monotonic()?
  let plan = process.command_argv(argv[0], argv, cwd: cwd, env: environment, env_clear: true, stdin: p"/dev/null", stdout: out, stderr: err,
                                 timeout: time.millis(SHELL_TIMEOUT * 1000))
  let status = process.run(plan)?
  let out_bytes = out.read_bytes()?
  let err_bytes = err.read_bytes()?
  let elapsed_ns = time.monotonic()? - began
  let usage = status.usage()?
  Ok(Sampled(outcome: Outcome(status: status_code(status), out: out_bytes, err: err_bytes),
             elapsed_ms: elapsed_ns.float() / 1000000.0, cpu_ns: usage.user_ns + usage.system_ns))
}

proc gate(flags: List[Str]) -> Int? {
  var tool = ""
  if let located = which_search("perf-gate-ready", current_path()) {
    tool = located
  } else {
    let root = match repo_root() {
      Ok(value) => value
      Err(_) => { return null }
    }
    tool = fp"{root}/dotfiles/base/.local/bin/perf-gate-ready".display()
  }
  let plan = process.command_argv(tool, [tool] + flags, stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null",
                                  timeout: time.millis(GATE_TIMEOUT * 1000))
  match process.run(plan) {
    Ok(status) => status_code(status)
    Err(_) => null
  }
}

proc rng_next(state: Int) -> Int {
  state * 48271 % 2147483647
}

proc shuffled_indices(n: Int, seed_state: Int) -> Shuffled {
  var order = [index for index in range(n)]
  let magnitude = if seed_state < 0 { -seed_state } else { seed_state }
  var state = if magnitude == 0 { 1 } else { magnitude % 2147483646 + 1 }
  var i = n - 1
  while i > 0 {
    state = rng_next(state)
    let j = state % (i + 1)
    let held = order[i]
    order[i] = order[j]
    order[j] = held
    i -= 1
  }
  Shuffled(order: order, state: state)
}

proc flatten_rounds(rounds: List[List[Float]]) -> List[Float] {
  var all: List[Float] = []
  for chunk in rounds { all = all + chunk }
  all
}

proc overhead_table(arms: List[Arm], by_round: Map[List[List[Float]]]) -> Result[List[OverheadRow], Error] {
  var rows: List[OverheadRow] = []
  var seen: List[Str] = []
  for arm in arms {
    if arm.via_shim { continue }
    let direct_name = arm_name(arm)
    let shim = Arm(workload: arm.workload, chain: arm.chain, flags: arm.flags, via_shim: true)
    let shim_name = arm_name(shim)
    if !map_has_rounds(by_round, shim_name) or direct_name in seen { continue }
    seen = seen.push(direct_name)
    let direct_rounds = by_round.get(direct_name)?
    let shim_rounds = by_round.get(shim_name)?
    var diffs: List[Float] = []
    for index in range(direct_rounds.len()) {
      let direct_median = median_floats(direct_rounds[index])?
      let shim_median = median_floats(shim_rounds[index])?
      diffs = diffs.push(shim_median - direct_median)
    }
    let direct_all = flatten_rounds(direct_rounds)
    let shim_all = flatten_rounds(shim_rounds)
    let direct_p50_raw = median_floats(direct_all)?
    let shim_p50_raw = median_floats(shim_all)?
    var rounded_diffs: List[Float] = []
    for value in diffs { rounded_diffs = rounded_diffs.push(round_to(value, 2)?) }
    var slower = 0
    for value in diffs {
      if value > 0.0 { slower += 1 }
    }
    let chain_label = f"{arm.chain.name}{arm.flags.join(separator: "")}"
    rows = rows.push(OverheadRow(workload: arm.workload.name, chain: chain_label, direct_p50_ms: round_to(direct_p50_raw, 3)?,
                                 shim_p50_ms: round_to(shim_p50_raw, 3)?, overhead_ms: round_to(shim_p50_raw - direct_p50_raw, 3)?,
                                 overhead_pct: round_to(100.0 * (shim_p50_raw / direct_p50_raw - 1.0), 1)?, round_overhead_ms: rounded_diffs,
                                 rounds_shim_slower: slower, rounds: diffs.len()))
  }
  Ok(rows)
}

proc lane_bench(fixture: Fixture, chains: List[Chain], rounds: Int, seed_state: Int) -> Result[List[LaneRow], Error] {
  var cells: List[LaneCell] = []
  for chain in chains {
    if chain.fallback { continue }
    for lanes in [1, 4, 16, 64] {
      for via_shim in [false, true] {
        cells = cells.push(LaneCell(chain: chain, lanes: lanes, via_shim: via_shim))
      }
    }
  }
  var states: List[LaneState] = [LaneState(chain: cell.chain.name, lanes: cell.lanes, via_shim: cell.via_shim, latency: [], throughput: [],
                                            calls: 0) for cell in cells]
  var rng_state = seed_state
  let workload = Workload(name: "external", script: "/bin/echo ok", cwd: fixture.work, expect_status: 0, needs: [])
  for _round in range(rounds) {
    let shuffled = shuffled_indices(cells.len(), rng_state)
    rng_state = shuffled.state
    for cell_index in shuffled.order {
      let cell = cells[cell_index]
      let lanes = cell.lanes
      let calls = if lanes * 4 > 48 { lanes * 4 } else { 48 }
      let lane_dir = fp"{fixture.root}/lanes-{cell_index}"
      if !path_is_dir(lane_dir) { lane_dir.mkdir(parents: true)? }
      let arm = Arm(workload: workload, chain: cell.chain, flags: ["-c"], via_shim: cell.via_shim)
      let arm_label = arm_name(arm)
      var active: List[ProcessHandle] = []
      var starts: List[Int] = []
      var slots: List[Int] = []
      var latencies: List[Float] = []
      var next_call = 0
      let began = time.monotonic()?
      while next_call < calls or !active.is_empty() {
        while next_call < calls and active.len() < lanes {
          var slot = 0
          while slot in slots { slot += 1 }
          let out = fp"{lane_dir}/out-{slot}"
          let err = fp"{lane_dir}/err-{slot}"
          let argv = arm_argv(arm, null)
          let plan = process.command_argv(argv[0], argv, cwd: fixture.work, env: cell.chain.env, env_clear: true, stdin: p"/dev/null",
                                         stdout: out, stderr: err, timeout: time.millis(SHELL_TIMEOUT * 1000))
          let started = time.monotonic()?
          let handle = spawn plan?
          active = active.push(handle)
          starts = starts.push(started)
          slots = slots.push(slot)
          next_call += 1
        }
        let done = process.wait_any(active)?
        let completed_at = time.monotonic()?
        let index = done.index
        let slot = slots[index]
        let out = fp"{lane_dir}/out-{slot}"
        let err = fp"{lane_dir}/err-{slot}"
        let out_bytes = out.read_bytes()?
        let err_bytes = err.read_bytes()?
        let code = status_code(done.status)
        if code != 0 or out_bytes != b"ok\n" or !err_bytes.is_empty() {
          return Err(invalid(f"{arm_label}: invalid lane sample status={code} out={repr_bytes(out_bytes)} err={repr_bytes(err_bytes)}"))
        }
        latencies = latencies.push((completed_at - starts[index]).float() / 1000000.0)
        active = active[0..index] + active[index + 1..active.len()]
        starts = starts[0..index] + starts[index + 1..starts.len()]
        slots = slots[0..index] + slots[index + 1..slots.len()]
      }
      let wall_ns = time.monotonic()? - began
      let throughput = calls.float() / (wall_ns.float() / 1000000000.0)
      let old = states[cell_index]
      states[cell_index] = LaneState(chain: old.chain, lanes: old.lanes, via_shim: old.via_shim, latency: old.latency + latencies,
                                    throughput: old.throughput.push(throughput), calls: old.calls + calls)
    }
  }
  var rows: List[LaneRow] = []
  for state in states {
    let summary = summarise(state.latency)?
    let throughput = median_floats(state.throughput)?
    rows = rows.push(LaneRow(chain: state.chain, lanes: state.lanes, arm: if state.via_shim { "shim" } else { "direct" }, calls: state.calls,
                             calls_per_s: round_to(throughput, 1)?, latency_p50_ms: summary.p50, latency_p95_ms: summary.p95,
                             latency_p99_ms: summary.p99))
  }
  Ok(rows)
}

proc is_zero(value: Int?) -> Bool {
  if let number = value { number == 0 } else { false }
}

proc pad_left(text: Str, width: Int) -> Str {
  let missing = width - text.count_chars()
  if missing > 0 { repeat_text(" ", missing) + text } else { text }
}

proc pad_right(text: Str, width: Int) -> Str {
  let missing = width - text.count_chars()
  if missing > 0 { text + repeat_text(" ", missing) } else { text }
}

proc repeat_text(text: Str, count: Int) -> Str {
  [text for _index in range(count)].join(separator: "")
}

proc opt_text(value: Int?) -> Str {
  if let number = value { f"{number}" } else { "None" }
}

proc py_bool(value: Bool) -> Str {
  if value { "True" } else { "False" }
}

proc fixed(value: Float, precision: Int) -> Str {
  value.format(precision)
}

proc render_bench(report: BenchReport) -> Str {
  let host = report.host
  var lines: List[Str] = [
    f"perf-gate-ready before={opt_text(host.perf_gate_before)} after={opt_text(host.perf_gate_after)} quiet={py_bool(host.quiet)}",
    f"samples per arm {report.config.samples_per_arm} ({report.config.rounds} rounds x {report.config.per_round}); spawn floor p50 {report.spawn_floor_ms.p50} ms (/usr/bin/true, no shell)",
  ]
  lines = lines.push(pad_right("workload", 10) + " " + pad_right("chain", 8) + " " + pad_left("direct p50", 10) + " " +
                     pad_left("shim p50", 9) + " " + pad_left("overhead", 9) + " " + pad_left("pct", 6) + "  slower-rounds")
  for row in report.overhead {
    lines = lines.push(pad_right(row.workload, 10) + " " + pad_right(row.chain, 8) + " " + pad_left(fixed(row.direct_p50_ms, 2), 10) + " " +
                       pad_left(fixed(row.shim_p50_ms, 2), 9) + " " + pad_left(fixed(row.overhead_ms, 2), 9) + " " +
                       pad_left(fixed(row.overhead_pct, 1), 5) + "%  " + f"{row.rounds_shim_slower}/{row.rounds}")
  }
  lines = lines.push(pad_right("chain", 8) + " " + pad_left("lanes", 5) + " " + pad_right("arm", 6) + " " + pad_left("calls/s", 8) + " " +
                     pad_left("p50", 8) + " " + pad_left("p95", 8) + " " + pad_left("p99", 8))
  for row in report.lanes {
    lines = lines.push(pad_right(row.chain, 8) + " " + pad_left(f"{row.lanes}", 5) + " " + pad_right(row.arm, 6) + " " +
                       pad_left(fixed(row.calls_per_s, 1), 8) + " " + pad_left(fixed(row.latency_p50_ms, 1), 8) + " " +
                       pad_left(fixed(row.latency_p95_ms, 1), 8) + " " + pad_left(fixed(row.latency_p99_ms, 1), 8))
  }
  for note in report.skipped {
    lines = lines.push(f"skipped: {note}")
  }
  lines.join(separator: "\n")
}

proc run_bench(rounds: Int, per_round: Int, seed: Int, lane_rounds: Int, only: List[Str]) -> Result[BenchReport, Error] {
  let before = gate([])
  let root = repo_root()?
  let work = work_directory()?
  work.mkdir(parents: true)?
  let base = fs.tempdir_in(work)?
  defer { let _ = try { base.close() } }
  let fixture = new_fixture(root, base.host_path()?, shim_source_paths()?)?
  let built = build_chains(fixture)?
  let listed = workloads(fixture)?
  var arms = build_arms(built.chains, listed.items)
  if !only.is_empty() {
    arms = [arm for arm in arms if any_token(arm_name(arm), only)]
  }
  var expected: Map[Expected] = {}
  for arm in arms {
    if !arm.via_shim and !map_has_expected(expected, arm.workload.name) {
      let sampled = sample(arm_argv(arm, null), arm.chain.env, arm.workload.cwd)?
      expected = expected.set(arm.workload.name, Expected(status: sampled.outcome.status, out: sampled.outcome.out))
    }
  }
  for arm in arms {
    let wanted = expected_for(expected, arm.workload.name)?
    if arm.workload.expect_status != wanted.status and !arm.via_shim {
      return Err(invalid(f"{arm_name(arm)}: reference returned {wanted.status}, wanted {arm.workload.expect_status}"))
    }
  }
  var times: Map[List[Float]] = {}
  var by_round: Map[List[List[Float]]] = {}
  var cpu_ns: Map[Int] = {}
  for arm in arms {
    let name = arm_name(arm)
    times = times.set(name, [])
    by_round = by_round.set(name, [])
    cpu_ns = cpu_ns.set(name, 0)
  }
  for _warm in range(2) {
    for arm in arms {
      let _ = sample(arm_argv(arm, null), arm.chain.env, arm.workload.cwd)?
    }
  }
  var rng_state = seed
  for _round in range(rounds) {
    for arm in arms {
      let name = arm_name(arm)
      let held = by_round.get(name)?
      by_round = by_round.set(name, held.push([]))
    }
    var pairs: List[Int] = []
    for arm_index in range(arms.len()) {
      for _repeat in range(per_round) { pairs = pairs.push(arm_index) }
    }
    let shuffled = shuffled_indices(pairs.len(), rng_state)
    rng_state = shuffled.state
    for position in shuffled.order {
      let arm = arms[pairs[position]]
      let name = arm_name(arm)
      let sampled = sample(arm_argv(arm, null), arm.chain.env, arm.workload.cwd)?
      let wanted = expected_for(expected, arm.workload.name)?
      if sampled.outcome.status != wanted.status or sampled.outcome.out != wanted.out or
         (!sampled.outcome.err.is_empty() and arm.workload.expect_status == 0) {
        return Err(invalid(f"{name}: invalid sample {format_outcome(sampled.outcome)}"))
      }
      let held_cpu = cpu_ns.get(name)?
      cpu_ns = cpu_ns.set(name, held_cpu + sampled.cpu_ns)
      let held_times = times.get(name)?
      times = times.set(name, held_times.push(sampled.elapsed_ms))
      let rounds_held = by_round.get(name)?
      let last = rounds_held.len() - 1
      let chunk = rounds_held[last]
      by_round = by_round.set(name, rounds_held[0..last] + [chunk.push(sampled.elapsed_ms)])
    }
  }
  var arm_report: Map[ArmSummary] = {}
  for arm in arms {
    let name = arm_name(arm)
    let summary = summarise(times.get(name)?)?
    let total_cpu = cpu_ns.get(name)?
    let cpu_ms = round_to(total_cpu.float() / 1000000.0 / summary.n.float(), 3)?
    arm_report = arm_report.set(name, ArmSummary(n: summary.n, p50: summary.p50, p95: summary.p95, p99: summary.p99, min: summary.min,
                                                 mean: summary.mean, cpu_ms_per_call: cpu_ms))
  }
  var floor_samples: List[Float] = []
  for _index in range(rounds * per_round) {
    let sampled = sample(["/usr/bin/true"], fixture.base_env, fixture.work)?
    floor_samples = floor_samples.push(sampled.elapsed_ms)
  }
  let floor_summary = summarise(floor_samples)?
  let overhead = overhead_table(arms, by_round)?
  let lanes = lane_bench(fixture, built.chains, lane_rounds, rng_state)?
  let after = gate(["-1"])
  let host = HostInfo(cpus: cpu.count(), perf_gate_before: before, perf_gate_after: after, quiet: is_zero(before) and is_zero(after))
  let config = BenchConfig(rounds: rounds, per_round: per_round, samples_per_arm: rounds * per_round, seed: seed, lane_rounds: lane_rounds)
  Ok(BenchReport(host: host, config: config, chains: [chain.name for chain in built.chains], skipped: built.skipped + listed.notes,
                 spawn_floor_ms: floor_summary, arms: arm_report, overhead: overhead, lanes: lanes))
}
