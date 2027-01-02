##! The repository check registry: each check `sync check` can run, the areas that group them in the docs table, and the suite `make test` runs.
##!
##! Checks are data. The planner in `check_driver` selects them from changed paths, the runners execute them, and the docs generator renders them, so none of those reads a check by name.

## The host operating systems a check can be limited to; `Everywhere` places no limit.
export enum Platform: Str { Everywhere = "any", Darwin = "darwin", Linux = "linux" }


## One row of the generated table in docs/development.md: what changed, and a note appended to the commands that cover it.
export type Area = {label: Str, note: Str = ""}

## A check: its identifier, the areas it is listed under, the command, the changed-path patterns that select it, and how it runs.
export type Check = {
  id: Str,
  areas: List[Area],
  argv: List[Str],
  covers: List[Str],
  cwd: Str = ".",
  tmpdir: Bool = false,
  needs: List[Str] = [],
  platform: Platform = Everywhere,
  per_file: Bool = false,
  sh_shebang: Bool = false,
  lint: Bool = false,
  xsh: Bool = false,
  slow: Bool = false,
  note: Str = "",
}

type Pins = {ruff: Str, ty: Str}

pure chk(id: Str, areas: List[Area], argv: List[Str], covers: List[Str], cwd: Str = ".", tmpdir: Bool = false, needs: List[Str] = [],
         platform: Platform = Everywhere, per_file: Bool = false, sh_shebang: Bool = false, lint: Bool = false, xsh: Bool = false,
         slow: Bool = false, note: Str = "") -> Check {
  Check(id: id, areas: areas, argv: argv, covers: covers, cwd: cwd, tmpdir: tmpdir, needs: needs, platform: platform, per_file: per_file,
        sh_shebang: sh_shebang, lint: lint, xsh: xsh, slow: slow, note: note)
}

pure stem(name: Str) -> Str {
  let file = name.split("/")
  file[file.len() - 1].split(".")[0]
}

pure xs(source: Str, tests: List[Str]) -> List[Str] {
  ["sh", "tools/sync/run-xsh.sh", stem(source), @tests]
}

pure xt(name: Str, cases: List[Str]) -> List[Str] {
  ["sh", "dotfiles/xsh-test.sh", name, @cases]
}

const SBX = Area(label: "`dotfiles/base/.local/bin/sbx` or its policy spec")
const DECIDE = Area(label: "`tools/decide`")
const GUARD = Area(label: "Pi Git tool-call guard")
const PI_RELEASE = Area(label: "Pi release pin, installer, launcher, or SDK closure")
const CPUGUARD = Area(label: "`cpu-guard`")
const CPUWATCH = Area(label: "`cpu-watch`")
const CPUSLOT = Area(label: "`cpu-slot`")
const MEMFREE = Area(label: "`macos-free-memory`")
const HELIUM = Area(label: "`helium` and `agent-helium` launchers")
const ALPINE = Area(label: "Alpine provisioner (`host/alpine`)", note: "run `sh host/alpine/tests/vm.sh` for behavior changes")
const PI_BRIDGE_INSTALL = Area(label: "Pi bridge installation or MCP registration")
const MAIL_CLIENT = Area(label: "Agent mail hub, clients, and hooks")
const BRIDGE = Area(label: "`tools/subagent-bridge`")
const PI_PROFILE = Area(label: "Pi profile and extensions")
const DAG = Area(label: "`sync` DAG/bootstrap")
const CHECK_PLANNING = Area(label: "`sync check` planner and check registry")
const WORK = Area(label: "compact work intake")
const INSTALLER = Area(label: "Private tool installer")
const OWNED_HELP = Area(label: "owned shell tool help")
const CTRS = Area(label: "`docker` (ctrs) launcher, ctrs install, or shell PATH")
const KACHE = Area(label: "`kache` setup")
const WORKFLOW_LOCK = Area(label: "GitHub Actions workflows and lockfile")
const WORKFLOW_LINT = Area(label: "`workflow-lint` and GitHub Actions workflow and action metadata")
const YTDLP = Area(label: "`yt-dlp` shim")
const GREPFIND = Area(label: "`grep` and `find` translation shims")
const PK = Area(label: "`pk` process picker")
const SPKILL = Area(label: "`spkill` safe pkill")
const XSHT = Area(label: "`xsht` pinned checker")
const AGENT_ADMIT = Area(label: "`agent-admit` host resource admission")
const AGENT_ADMIT_STATS = Area(label: "`agent-admit-stats` job reports to Stats (`tools/admission-stats`)")
const XFX_STATS = Area(label: "`xfx-stats` XFX telemetry reports to Stats (`tools/xfx-stats`)")
const DSH = Area(label: "DeepSeek launcher")
const CLAUDE_API = Area(label: "Claude API launcher")
const CLAUDE_GATEWAYS = Area(label: "Claude gateway launcher (`claude-ds`)")
const CODEX_API = Area(label: "Codex API launcher")
const PI_CODEX_API = Area(label: "Pi direct OpenAI API launcher")
const CLI_STATUS = Area(label: "CLI failure propagation")
const HARNESS_SHIMS = Area(label: "Lean harness launchers and shell PATH")
const GHOSTTY = Area(label: "`ghostty-fda-check`")
const CLEANUP_SESSIONS = Area(label: "`cleanup-sessions`")
const MODEL_ATTEST = Area(label: "`model-attest`")
const SESSION_SUPERVISOR = Area(label: "`session-supervisor`")
const DRIVE_ARTIFACTS = Area(label: "`drive-artifacts` Drive-staged artifact registry")
const SWEEP = Area(label: "`sweep`")
const SKILLS = Area(label: "a skill or agent definition",
  note: "`sh tools/skills/skills.sh generate` refreshes invocation adapters; use the focused check for other agent configuration")
const POLICY = Area(label: "model routes, native Pi policy, or generated policy blocks", note: "use `make generate` to refresh projections")
const ORCHESTRATE = Area(label: "`orchestrate` skill")
const INSTRUCTIONS = Area(label: "instruction profiles and their harness adapters")
const HOOKS = Area(label: "git hooks and worktree helpers")
const PUSH_GUARD = Area(label: "the repository pre-push hook (`.githooks`)")
const PY_ALLOWLIST = Area(label: "a Python file, a Python-shebang script or the Python allowlist (`tools/python-allowlist`)")
const JS_ALLOWLIST = Area(label: "a TypeScript or JavaScript file or its allowlist (`tools/js-allowlist`)")
const XSH_FS_LINT = Area(label: "an XSH file under `tools/sync` or the file-system lint baseline (`tools/xsh-fs-lint`)")
const ZSH = Area(label: "zsh shim")
const SH_SHIM = Area(label: "`sh` shim and shared shell environment")
const MDTOOL = Area(label: "a hook or `mdtool`")
const PERF_GATE = Area(label: "`perf-gate-ready`")
const GPU_GATE = Area(label: "`gpu-gate-ready`")
const WOL = Area(label: "`src/wol.xsh`")
const SU_EXEC = Area(label: "`src/su-exec.c`", note: "x86-64 and ARM64 acquire the Buildlib-pinned Laputa SDK and compiler in `.work/tmp/su-exec-compiler`. Identity checks require root in a private mount namespace")
const WIFI = Area(label: "`wifi` benchmark and SSID profiles (`wifi/`)")
const SETUP_LINUX = Area(label: "`host/setup-linux`")
const HOST_UPDATE = Area(label: "`host/update` and `make update`")
const MACOS_SYNC = Area(label: "macOS sync side effects")
const POWER = Area(label: "Linux `power-policy` or its test harness")
const SHELL = Area(label: "a shell script")
const PYTHON = Area(label: "a Python script",
  note: "both read `ruff.toml` and `ty.toml`; `bootstrap/python-lint.pin` pins their versions for these checks and `./lint`")
const MACOS_TOOLS = Area(label: "macOS tools")
const BENCH = Area(label: "`make bench` workloads (`tools/bench`)", note: "run `make bench` for a timed run")
const EXPERIMENT = Area(label: "`tools/experiment` candidate-versus-accepted runner", note: "run `experiment run --hypothesis TEXT`")
const CI_CAMPAIGN = Area(label: "`ci-campaign` GitHub Actions evidence and experiment records")
const SESSION = Area(label: "`tools/session` session inspector")
const XFX_ADOPT = Area(label: "`xfx-adopt` legacy FX session adoption (`tools/xfx-adopt`)")
const XFX_ADOPTION = Area(label: "XFX + XD adoption campaign corpus and inventory (`tools/xfx-adoption`)")
const GROK = Area(label: "`tools/grok-pilot` Grok Build runner, lab and qualification gates")
const TODO = Area(label: "`todo` backlog tool (`tools/todo`)")
const AGENT_RUN = Area(label: "`agent-run` lane launcher (`tools/agent-run`)")
const SWARM = Area(label: "`swarm` agents in boxes environments (`tools/swarm`)",
  note: "`sh tools/swarm/tests/test.sh attacks HOST` needs a machine where boxes runs containers")
const USAGE_TOOL = Area(label: "`usage` quota reader (`tools/usage`)")
const INSTABOX_SKILLS = Area(label: "instabox setup and repo-move skills")
const INSTABOX_SETUP = Area(label: "instabox setup (`tools/instabox`)")
const CLOSE_STALE_PRS = Area(label: "`close-stale-prs`")
const STANDARDS = Area(label: "coding standards or the `standards` selector")
const WORKFLOW_SCRIPTS = Area(label: "CI release helpers (`tools/sync/github-release.sh`)")
const USR_HOOK = Area(label: "`usr-hook` native hooks (`tools/usr-hook`)")
const DEBLOAT_MAC = Area(label: "`debloat-mac` macOS userspace atlas (`tools/debloat-mac`)")
const HOOK_FASTPATH = Area(label: "tool-call hooks or their replay oracle (`tools/hook-fastpath`)",
  note: "run `sh tools/hook-fastpath/replay.sh bench --reference` for a timed run")
const CODE_MODE = Area(label: "Claude Code Mode toggle or qualification probe (`tools/code-mode`)",
  note: "run `sh tools/code-mode/probe check --claude --native` for the real interactive startup; `sh tools/code-mode/ci-pi.sh host` (or `linux/arm64`, which needs docker) installs the pinned Pi runtime and runs `check --pi` as CI does")
const EXPORT_COOKIES = Area(label: "`export-cookies`")
const MARKDOWN = Area(label: "Markdown", note: "see below for `mdtool refs`, `router`, and `check`")
const XSH = Area(label: "XSH `sync` executor (`tools/sync/*.xsh`), its runtime pins or its test environment",
  note: "a check is skipped when the pinned XSH runtime cannot be obtained, and `--changed` names a slow one instead of running it: run those before merging an executor change")
const SKILL_PATHS = ["dotfiles/base/.agents/skills/", ".agents/skills/", "tools/skills/", "SKILLS.md"]
const CONTRACT_PROJECTIONS = ["dotfiles/base/.copilot/copilot-instructions.md",
  "dotfiles/base/.config/devin/AGENTS.md", "dotfiles/base/.config/muse/AGENTS.md", "dotfiles/base/.config/opencode/AGENTS.md",
  "dotfiles/base/.dsh/AGENTS.md", "dotfiles/base/.fx/AGENTS.md", "dotfiles/base/.gemini/config/AGENTS.md", "dotfiles/base/.grok/AGENTS.md", "dotfiles/base/.pi/agent/AGENTS.md"]
const CONTRACTS = ["dotfiles/base/.agents/instructions/", "dotfiles/base/.codex/AGENTS.override.md", "dotfiles/base/.claude/CLAUDE.md",
  @CONTRACT_PROJECTIONS]
const GENERATED_POLICY = [@CONTRACT_PROJECTIONS, "dotfiles/darwin/.config/river-pilot/AGENTS.md", "dotfiles/base/.agents/instructions/lean.md", "dotfiles/base/.agents/instructions/lean.claude.md",
  "dotfiles/base/.agents/instructions/normal.claude.md", "dotfiles/base/.agents/instructions/AGENTS.md",
  "dotfiles/base/.agents/skills/orchestrate/SKILL.md", "dotfiles/base/.copilot/agents/",
  "dotfiles/base/.config/devin/agents/", "dotfiles/base/.gemini/config/agents/", "dotfiles/base/.pi/agent/", "dotfiles/base/.codex/config.toml",
  "dotfiles/base/.config/devin/config.json", "dotfiles/base/.config/opencode/opencode.json", "tools/subagent-bridge/README.md", "docs/pi.md",
  "docs/agent-setup.md", "tools/sync/fx-settings.json", "dotfiles/base/.fx/profiles/",
  "dotfiles/base/.agents/instructions/child.claude.md", "tools/owned-git-hook/hook.xsh"]
const POLICY_TESTS = ["harnesses.json", "tools/policy/", "dotfiles/base/.fx/profiles/", "tools/sync/sync_json_text.xsh", "dotfiles/xsh_test.xsh", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"]
const HARNESS_SWITCHES = ["harnesses.json", "tools/sync/harnesses.xsh", "tools/sync/harness_enabled.xsh",
                          "dotfiles/base/.local/bin/harness-enabled"]
const DEVIN_GUARD = Area(label: "Devin native bridge guard")
const STANDARDS_INPUTS = ["tools/standards/", "dotfiles/base/.local/bin/standards", "dotfiles/base/.agents/standards/",
  "dotfiles/base/.agents/instructions/coding-standards.md", "tools/sync/sync_json_text.xsh", "bootstrap/xsh-runtime.lock", "bootstrap/xsh-run",
  ".agents/standards.toml"]
const XSH_RUNTIME = ["bootstrap/xsh-runtime.lock", "bootstrap/xsh-runtime-portable.lock", "bootstrap/xsh-library.lock", "bootstrap/xsh-run", "bootstrap/xsh-library-run",
  "tools/sync/test_runtime_driver.xsh"]
const WORKFLOW_LINT_INPUTS = ["tools/workflow-lint/", "dotfiles/base/.local/bin/workflow-lint", "bootstrap/xsh-runtime.lock", "bootstrap/xsh-run"]
const PI_FIXTURE = ["harnesses.json", "dotfiles/base/.pi/agent/settings.json", "host/alpine/tools-server.txt", "host/macos/Brewfile"]
const HOME_FIXTURE = ["harnesses.json", "host/alpine/tools-server.txt", "host/macos/Brewfile"]
const XSH_TEST = ["dotfiles/xsh-test.sh", "dotfiles/xsh_test.xsh", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"]

pure xsh_check(id: Str, script: Str, tests: List[Str], fixture: List[Str] = [], slow: Bool = false, replayed: Bool = false,
               platform: Platform = Everywhere) -> Check {
  let source = f"tools/sync/{script}"
  let launcher = ["sync", @XSH_RUNTIME, "tools/sync/*.xsh", "tools/sync/run-xsh.sh"]
  let recordings = if replayed { [@launcher, f"tools/sync/fixtures/{stem(script)}/", "tools/sync/fixtures/update"] } else { launcher }
  chk(id, [XSH], xs(source, tests), [@recordings, @fixture, source], tmpdir: true, xsh: true, slow: slow, platform: platform)
}

proc lint_pins(root: Path) -> Result[Pins, Error] {
  var found: Map[Str] = {}
  for line in fp"{root}/bootstrap/python-lint.pin".read_lines()? {
    let words = line.fields()
    if words.len() == 2 { found = found.set(words[0], words[1]) }
  }
  Ok(Pins(ruff: found.get("ruff")?, ty: found.get("ty")?))
}

## The linter versions pinned in bootstrap/python-lint.pin, which the ruff and ty checks run at.
export proc linter_pins(root: Path) -> Result[Map[Str], Error] {
  let pins = lint_pins(root)?
  Ok({ruff: pins.ruff, ty: pins.ty})
}

## Every check, in the order the planner and the docs table list them. The usr-hook release inputs and the linter pins come from files under root.
export proc registry(root: Path) -> Result[List[Check], Error] {
  let pins = lint_pins(root)?
  let RUFF = f"ruff@{pins.ruff}"
  let TY = f"ty@{pins.ty}"
  let USR_HOOK_RELEASE_INPUTS = [if entry == "tools/usr-hook" { "tools/usr-hook/" } else { entry } for entry in fp"{root}/tools/sync/usr-hook-release-inputs.txt".read_text()?.fields()]
  Ok([
    chk("work-intake", [WORK], ["sh", "tools/work/test.sh"], ["tools/work/", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "bootstrap/xsh-checker.lock", "dotfiles/base/.local/bin/xsht"], tmpdir: true),
    chk("sync-checks", [CHECK_PLANNING], ["sh", "tools/checks/tests/test.sh"], ["tools/checks/", "bootstrap/python-lint.pin", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock", "dotfiles/xsh_test.xsh", "docs/development.md", "Makefile", ".github/workflows/ci.yml", ".github/workflows/pi-offline-verify.yml", "lint"], tmpdir: true),
    chk("sbx", [SBX], xt("sbx", []), ["dotfiles/base/.local/bin/sbx", "tools/sbx/", "dotfiles/sbx-test.xsh", @XSH_TEST, "docs/sbx-spec.md"], tmpdir: true),
    chk("sbx-live", [SBX], xt("sbx", ["--live"]), ["dotfiles/base/.local/bin/sbx", "tools/sbx/", "dotfiles/sbx-test.xsh", @XSH_TEST, "docs/sbx-spec.md"], tmpdir: true,
      platform: Darwin),
    chk("decide", [DECIDE], ["sh", "tools/decide/tests/test.sh"], ["tools/decide/", "dotfiles/base/.local/bin/decide", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock", "tools/sync/sync_json_text.xsh", @CONTRACTS, "dotfiles/base/.agents/skills/do/",
      "dotfiles/base/.agents/skills/orchestrate/"], tmpdir: true),
    chk("pi-extensions", [GUARD, PI_PROFILE, HOOKS], xt("pi-extensions", []), ["dotfiles/base/.pi/agent/extensions/disk-pressure.js",
      "dotfiles/base/.pi/agent/extensions/git-execution-guard.js", "dotfiles/base/.pi/agent/extensions/shell-rule.js",
      "dotfiles/base/.pi/agent/extensions/provider-switches.js",
      "tools/pi/extension-host.mjs", "dotfiles/pi-extensions-test.xsh", @XSH_TEST], tmpdir: true, needs: ["node"], note: "no Pi login or network"),
    chk("shell-guard", [GUARD], xt("shell-guard", []), ["dotfiles/shell-guard-test.xsh", "tools/subagent-bridge/src/shell_guard.xsh",
      "tools/subagent-bridge/test/shell-guard-corpus.json", "dotfiles/base/.pi/agent/extensions/git-execution-guard.js",
      "dotfiles/base/.pi/agent/extensions/shell-rule.js", "tools/usr-hook/", @XSH_TEST], tmpdir: true, xsh: true),
    chk("pi-release-install", [PI_RELEASE], xs("tools/sync/test_pi_release_install.xsh", []), ["tools/pi/", "sync", @XSH_RUNTIME, "tools/sync/*.xsh",
      "tools/sync/run-xsh.sh"], tmpdir: true),
    chk("pi-offline", [PI_RELEASE], ["sh", "tools/pi/tests/test.sh", "offline"], ["tools/pi/", "tools/api-launchers/", "tools/sync/sync_*.xsh", @XSH_TEST, @XSH_RUNTIME],
      tmpdir: true),
    chk("pi-runtime-profiles", [PI_RELEASE], ["sh", "tools/pi/tests/test.sh", "runtime_profiles"], ["tools/pi/tests/", "tools/pi/runtime.pin.json",
      "tools/sync/sync_*.xsh", @XSH_TEST, @XSH_RUNTIME], tmpdir: true),
    chk("pi-sync-bridge-offline", [PI_BRIDGE_INSTALL], xs("tools/sync/test_pi_bridge_offline.xsh", []), [@HARNESS_SWITCHES, @XSH_RUNTIME,
      "sync", "tools/sync/*.xsh", "tools/sync/run-xsh.sh", "tools/pi/runtime.pin.json"], tmpdir: true, note: "in a disposable checkout"),
    chk("mail", [MAIL_CLIENT], xt("mail", []), ["tools/mail/", "dotfiles/base/.local/bin/agent-mail",
      "dotfiles/base/.local/bin/agent-mail-check", "docs/mail.md", "dotfiles/base/.pi/agent/extensions/agent-mail.js", "tools/pi/extension-host.mjs",
      "dotfiles/mail-test.xsh", "dotfiles/base/.codex/config.toml", "dotfiles/base/.claude/settings.json", "harnesses.json", @XSH_TEST],
      tmpdir: true, xsh: true),
    chk("bridge-pi-sdk", [BRIDGE], ["sh", "tools/pi/tests/test.sh", "bridge_worker"], ["tools/subagent-bridge/src/", "tools/policy/", "harnesses.json",
      "dotfiles/base/.pi/", "dotfiles/base/.local/bin/subagent-bridge", "dotfiles/bridge_checkout.xsh", "dotfiles/bridge_pi.xsh", "tools/pi/tests/test_bridge_worker.xsh",
      "tools/pi/tests/sdk_cases.xsh", "tools/pi/tests/test.sh", "tools/pi/sdk_host.xsh", "tools/pi/loopback-only.mjs", "tools/pi/runtime.pin.json", @XSH_TEST],
      tmpdir: true, needs: ["node"], xsh: true, note: "uses the installed Pi runtime; no provider requests"),
    chk("bridge-native", [BRIDGE], xt("bridge-native", []), ["tools/subagent-bridge/src/", "tools/subagent-bridge/test/", "dotfiles/base/.local/bin/subagent-bridge", "tools/policy/",
      "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "harnesses.json", "dotfiles/base/.fx/hooks.json", "dotfiles/bridge-native-test.xsh", "dotfiles/bridge_lab.xsh",
      "dotfiles/bridge_checkout.xsh", "dotfiles/bridge_pi.xsh", "dotfiles/base/.pi/", @XSH_TEST], tmpdir: true, xsh: true, note: "with every JavaScript command trapped"),
    chk("bridge-pi-host", [BRIDGE], xt("pi-host", []), ["tools/subagent-bridge/src/", "dotfiles/base/.local/bin/subagent-bridge", "tools/policy/", "harnesses.json",
      "dotfiles/pi-host-test.xsh", "dotfiles/bridge_checkout.xsh", "dotfiles/bridge_pi.xsh", "dotfiles/base/.pi/", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-scope-check", [BRIDGE], xt("bridge-scope-check", []), ["tools/subagent-bridge/src/", "dotfiles/base/.local/bin/subagent-bridge", "tools/policy/",
      "harnesses.json", "dotfiles/bridge-scope-check-test.xsh", "dotfiles/bridge_checkout.xsh", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-provider-access", [BRIDGE], xt("provider-access", []), ["dotfiles/provider-access-test.xsh", "tools/subagent-bridge/src/provider_access.xsh",
      "tools/subagent-bridge/src/json_record.xsh", "tools/subagent-bridge/src/node_program.xsh", "tools/policy/policy_data.xsh", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-host-admission", [BRIDGE], xt("host-admission", []), ["dotfiles/host-admission-test.xsh", "tools/subagent-bridge/src/host_admission.xsh",
      "tools/subagent-bridge/src/provider_access.xsh", "tools/subagent-bridge/src/json_record.xsh", "tools/subagent-bridge/src/process_table.xsh",
      "dotfiles/base/.local/bin/agent-admit", "tools/sync/hosts.json", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-codex-worker", [BRIDGE], xt("codex-worker", []), ["tools/subagent-bridge/src/", "tools/policy/", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock",
      "harnesses.json", "dotfiles/base/.fx/hooks.json", "dotfiles/codex-worker-test.xsh", "dotfiles/bridge_checkout.xsh", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-fx-worker", [BRIDGE], xt("fx-worker", []), ["tools/subagent-bridge/src/", "tools/subagent-bridge/test/fx-acp-fixture.sh", "tools/policy/", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock", "harnesses.json", "dotfiles/base/.fx/hooks.json", "dotfiles/fx-worker-test.xsh", "dotfiles/bridge_checkout.xsh", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-xfx-worker", [BRIDGE], xt("xfx-worker", []), ["tools/subagent-bridge/src/", "tools/subagent-bridge/test/xfx-acp-fixture.xsh",
      "tools/subagent-bridge/test/xfx-subscription-fixture.xsh", "tools/policy/", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock", "harnesses.json", "tools/sync/xfx.pin.json", "dotfiles/base/.local/bin/subagent-bridge", "dotfiles/base/.fx/hooks.json",
      "dotfiles/base/.fx/profiles/", "dotfiles/base/.agents/instructions/",
      "dotfiles/base/.pi/", "tools/agent-goal/", "dotfiles/base/.local/bin/agent-goal", "dotfiles/xfx-worker-test.xsh", "dotfiles/bridge_checkout.xsh", "dotfiles/bridge_lab.xsh", "dotfiles/bridge_pi.xsh", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-fx", [BRIDGE], xt("bridge-fx", []), ["tools/subagent-bridge/src/fx_acp_supervisor.xsh", "tools/subagent-bridge/src/fx_worker.xsh", "tools/subagent-bridge/src/fx_run.xsh", "tools/subagent-bridge/src/session_record.xsh",
      "tools/subagent-bridge/experiment/fx/", "tools/policy/policy_json.xsh", "dotfiles/base/.fx/hooks.json", "dotfiles/bridge-fx-test.xsh", "dotfiles/bridge_lab.xsh", "dotfiles/bridge_checkout.xsh"], tmpdir: true, needs: ["fx"], xsh: true, slow: true, note: "uses the installed FX release; no provider requests"),
    chk("bridge-pi-worker", [BRIDGE], xt("pi-worker", []), ["tools/subagent-bridge/src/", "tools/policy/", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock",
      "harnesses.json", "dotfiles/pi-worker-test.xsh", "dotfiles/bridge_checkout.xsh", "dotfiles/bridge_pi.xsh", "dotfiles/base/.pi/", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-stores", [BRIDGE], xt("bridge-stores", []), ["tools/subagent-bridge/src/", "tools/policy/policy_data.xsh", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock", "dotfiles/bridge-stores-test.xsh", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-fx-supervisors", [BRIDGE], xt("fx-supervisors", []), ["tools/subagent-bridge/src/fx_acp_supervisor.xsh", "tools/subagent-bridge/src/process_supervisor.xsh",
      "tools/subagent-bridge/src/fx_supervision.xsh", "tools/subagent-bridge/src/process_table.xsh", "tools/subagent-bridge/src/process_tree.xsh", "tools/subagent-bridge/src/shell_guard.xsh", "tools/subagent-bridge/src/bridge_access.xsh", "tools/subagent-bridge/src/json_record.xsh",
      "tools/subagent-bridge/test/fx-acp-fixture.sh", "tools/subagent-bridge/test/fx-supervisors-expected.json", "tools/policy/policy_data.xsh", "dotfiles/fx-supervisors-test.xsh", @XSH_TEST],
      tmpdir: true, xsh: true),
    chk("bridge-cli", [BRIDGE], xt("bridge-cli", []), ["tools/subagent-bridge/src/", "dotfiles/base/.local/bin/subagent-bridge", "tools/policy/",
      "harnesses.json", "dotfiles/bridge-cli-test.xsh", "dotfiles/bridge_checkout.xsh", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-mcp", [BRIDGE], xt("bridge-mcp", []), ["tools/subagent-bridge/src/", "dotfiles/base/.local/bin/subagent-bridge", "tools/policy/",
      "harnesses.json", "dotfiles/bridge-mcp-test.xsh", "dotfiles/bridge_checkout.xsh", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-worker", [BRIDGE], xt("bridge-worker", []), ["tools/subagent-bridge/src/", "dotfiles/base/.local/bin/subagent-bridge", "tools/policy/", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock", "harnesses.json", "dotfiles/base/.fx/hooks.json", "dotfiles/bridge-worker-test.xsh", "dotfiles/bridge_lab.xsh", "dotfiles/bridge_checkout.xsh", "dotfiles/bridge_pi.xsh", "dotfiles/base/.pi/", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-routes", [BRIDGE], xt("bridge-routes", []), ["tools/subagent-bridge/src/", "dotfiles/base/.local/bin/subagent-bridge", "tools/policy/", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock", "harnesses.json", "dotfiles/base/.fx/hooks.json", "dotfiles/bridge-routes-test.xsh", "dotfiles/bridge_lab.xsh", "dotfiles/bridge_checkout.xsh", "dotfiles/bridge_pi.xsh", "dotfiles/base/.pi/", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-effects", [BRIDGE], xt("bridge-effects", []), ["tools/subagent-bridge/src/", "dotfiles/base/.local/bin/subagent-bridge", "tools/policy/", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock", "harnesses.json", "dotfiles/base/.fx/hooks.json", "dotfiles/bridge-effects-test.xsh", "dotfiles/bridge_lab.xsh", "dotfiles/bridge_checkout.xsh", "dotfiles/bridge_pi.xsh", "dotfiles/base/.pi/", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-records", [BRIDGE], xt("bridge-records", []), ["tools/subagent-bridge/src/", "tools/subagent-bridge/test/session-records-expected.json", "dotfiles/base/.local/bin/subagent-bridge",
      "tools/policy/", "harnesses.json", "dotfiles/bridge-records-test.xsh", "dotfiles/bridge_checkout.xsh", @XSH_TEST], tmpdir: true, xsh: true),
    chk("bridge-sessions", [BRIDGE], xt("bridge-sessions", []), ["tools/subagent-bridge/src/", "dotfiles/base/.local/bin/subagent-bridge", "tools/policy/",
      "harnesses.json", "dotfiles/bridge-sessions-test.xsh", "dotfiles/bridge_checkout.xsh", @XSH_TEST], tmpdir: true, xsh: true),
    chk("pi-profile", [PI_PROFILE], xt("pi", []), ["dotfiles/base/.pi/", "dotfiles/pi-test.xsh", "docs/pi.md", @XSH_TEST, "tools/policy/policy.generated.json", "tools/policy/policy_data.xsh",
      "dotfiles/base/.agents/skills/orchestrate/"]),
    chk("pi-provider-switches-sdk", [PI_PROFILE], ["sh", "tools/pi/tests/test.sh", "provider_switches"], [@HARNESS_SWITCHES,
      "tools/policy/policy_data.xsh",
      "dotfiles/base/.pi/agent/extensions/provider-switches.js", "tools/pi/tests/test_provider_switches.xsh",
      "tools/pi/tests/sdk_cases.xsh", "tools/pi/tests/test.sh", "tools/pi/sdk-host.mjs", "tools/pi/sdk_host.xsh",
      "tools/pi/loopback-only.mjs", @XSH_RUNTIME],
      tmpdir: true, needs: ["node"], xsh: true, note: "uses the installed Pi runtime; no provider requests"),
    chk("alpine-tuning", [ALPINE], ["sh", "host/alpine/tests/static.sh", "tuning"], ["host/alpine/tuning.xsh", "host/alpine/tuning-test.xsh",
      "host/alpine/tests/static.sh", "host/alpine/config/sysctl.conf", @XSH_RUNTIME], tmpdir: true),
    chk("alpine-provision", [ALPINE], ["sh", "host/alpine/provision.sh", "--test"], ["host/alpine/*.xsh", "host/alpine/*.sh", "host/alpine/*.txt", "host/setup.sh",
      "host/alpine/config/*", "host/alpine/services/*", "tools/sync/ctrs.pin.json", "tools/sync/launcher.pin.json", "tools/sync/hosts.json", "dotfiles/base/.local/bin/docker", "sync",
      "tools/sync/*.xsh", "tools/sync/tools.lock.json", @XSH_RUNTIME], tmpdir: true),
    chk("alpine-vm-helpers", [ALPINE], ["sh", "host/alpine/vm/module.sh", "run", "host/alpine/tests/vm-test.xsh"], ["host/alpine/vm/*", "host/alpine/tests/vm*",
      "host/alpine/launcher_pins.xsh", "tools/sync/launcher.pin.json",
      "host/alpine/build/ghostty.sh", "host/alpine/build/helium.sh", "host/alpine/disk.sh", ".github/workflows/alpine-vm.yml", @XSH_RUNTIME], tmpdir: true),
    chk("alpine-upgrade", [ALPINE], ["sh", "host/alpine/upgrade.sh", "--test"], ["host/alpine/upgrade.xsh", "host/alpine/upgrade-test.xsh",
      "host/alpine/upgrade.sh", "host/alpine/upgrade-main.xsh", "host/alpine/prov_cli.xsh", "host/alpine/prov_sys.xsh", "host/alpine/tuning.xsh",
      @XSH_RUNTIME], tmpdir: true),
    chk("alpine-xfs-root", [ALPINE], ["sh", "host/alpine/xfs-root.sh", "--test"], ["host/alpine/xfs_layout.xsh", "host/alpine/xfs-root-test.xsh",
      "host/alpine/xfs-root.sh", @XSH_RUNTIME]),
    chk("alpine-continue", [ALPINE], ["sh", "host/alpine/continue.sh", "--test"], ["host/alpine/continue_state.xsh", "host/alpine/continue.xsh",
      "host/alpine/continue-test.xsh", "host/alpine/continue.sh", "host/alpine/xfs_stage.xsh", "host/alpine/xfs-root.xsh",
      "host/alpine/xfs_files.xsh", "host/alpine/xfs_layout.xsh", "host/alpine/prov_tasks.xsh", "host/alpine/prov_sys.xsh", @XSH_RUNTIME], tmpdir: true),
    chk("alpine-setup", [ALPINE], ["sh", "host/setup-test.sh"], ["host/setup.sh", "host/setup-test.sh"], tmpdir: true),
    chk("cpu-guard", [CPUGUARD], xt("cpu-guard", []), ["dotfiles/base/.local/bin/cpu-guard", "tools/cpu-guard/", "dotfiles/cpu-guard-test.xsh", @XSH_TEST], tmpdir: true),
    chk("cpu-watch", [CPUWATCH], xt("cpu-watch", []), ["dotfiles/base/.local/bin/cpu-watch", "tools/cpu-guard/", "dotfiles/cpu-watch-test.xsh", @XSH_TEST,
      "dotfiles/linux/.config/systemd/user/cpu-watch.service", "dotfiles/linux/.config/systemd/user/cpu-watch.timer",
      "dotfiles/darwin/Library/LaunchAgents/com.joshuarli.cpu-watch.plist", "docs/cpu-watch.md"], tmpdir: true),
    chk("cpu-slot", [CPUSLOT], xt("cpu-slot", []), ["dotfiles/linux/.local/bin/cpu-slot", "tools/cpu-slot/", "dotfiles/cpu-slot-test.xsh", @XSH_TEST, "docs/cpu-slot.md"],
      tmpdir: true, platform: Linux),
    chk("macos-free-memory", [MEMFREE], xt("macos-free-memory", []), ["dotfiles/darwin/.local/bin/macos-free-memory", "tools/macos-free-memory/", "dotfiles/macos-free-memory-test.xsh", @XSH_TEST], tmpdir: true),
    chk("agent-helium", [HELIUM], xt("agent-helium", []), ["dotfiles/darwin/.local/bin/helium", "dotfiles/darwin/.local/bin/agent-helium", "tools/agent-helium/", "dotfiles/agent-helium-test.xsh", @XSH_TEST], tmpdir: true),
    chk("sync-sh-syntax", [DAG], ["sh", "-n", "sync"], ["sync"]),
    chk("xsh-run", [XSH], ["sh", "bootstrap/xsh-run-test.sh"], ["bootstrap/xsh-run", "bootstrap/xsh-run-test.sh"], tmpdir: true),
    xsh_check("xsh-lock", "test_xsh_lock.xsh", []),
    xsh_check("xsh-grok-tools", "test_xsh_tools_grok.xsh", [], fixture: ["tools/sync/grok.pin.json"]),
    xsh_check("xsh-progress", "test_xsh_progress.xsh", []),
    chk("sync-launcher", [DAG], xs("tools/sync/test_launcher.xsh", []), ["sync", @XSH_RUNTIME, "tools/sync/test_launcher.xsh",
      "tools/sync/sync_inventory.xsh", "tools/sync/run-xsh.sh", "tools/sync/xsh_prepared.xsh"], tmpdir: true, xsh: true),
    xsh_check("xsh-inventory", "test_xsh_inventory_report.xsh", [], fixture: [
      @HOME_FIXTURE, "tools/sync/tools.lock.json", "host/alpine/packages*.txt",
      "dotfiles/base/.config/ish/config.ish", "dotfiles/base/.config/xshi/config.ish",
      "dotfiles/base/.local/bin/", "dotfiles/linux/.local/bin/", "dotfiles/darwin/.local/bin/",
    ]),
    xsh_check("xsh-json-text", "test_json_text.xsh", [], replayed: true),
    xsh_check("xsh-prepared", "test_xsh_prepared.xsh", [], replayed: true),
    xsh_check("xsh-bridge-worker", "test_xsh_bridge_worker.xsh", [], fixture: ["harnesses.json", "tools/pi/runtime.pin.json"]),
    xsh_check("xsh-capabilities", "test_xsh_capabilities.xsh", [], replayed: true, fixture: ["tools/policy/capabilities.xsh",
      "tools/policy/policy.generated.json", "harnesses.json"]),
    xsh_check("xsh-auth", "test_xsh_auth.xsh", [], replayed: true),
    xsh_check("xsh-pi-tasks", "test_xsh_pi_tasks.xsh", [], replayed: true),
    xsh_check("xsh-host", "test_xsh_host.xsh", [], replayed: true),
    xsh_check("xsh-fleet", "test_xsh_fleet.xsh", [], fixture: ["tools/sync/hosts.json"], replayed: true),
    xsh_check("xsh-uninstall", "test_xsh_uninstall.xsh", [], replayed: true),
    xsh_check("xsh-recovery", "test_xsh_recovery.xsh", [], fixture: HOME_FIXTURE, replayed: true),
    xsh_check("xsh-rollback", "test_xsh_rollback.xsh", [], fixture: HOME_FIXTURE, replayed: true),
    xsh_check("xsh-tools-bundles", "test_xsh_tools_bundles.xsh", [], fixture: ["harnesses.json"], replayed: true),
    xsh_check("xsh-tools-harness-a", "test_xsh_tools_harness_a.xsh", [], replayed: true),
    xsh_check("xsh-tools-harness-b", "test_xsh_tools_harness_b.xsh", [], replayed: true),
    xsh_check("xsh-tools-node", "test_xsh_tools_node.xsh", [], fixture: ["harnesses.json"], replayed: true),
    xsh_check("xsh-tools-pi", "test_xsh_tools_pi.xsh", [], fixture: PI_FIXTURE, replayed: true),
    xsh_check("xsh-tools-release", "test_xsh_tools_release.xsh", [], fixture: ["harnesses.json"], replayed: true),
    xsh_check("xsh-tools-xfx", "test_xsh_tools_xfx.xsh", [], fixture: ["tools/sync/xfx.pin.json", "harnesses.json"]),
    xsh_check("xsh-ownership", "test_xsh_ownership.xsh", [], replayed: true),
    xsh_check("xsh-concurrency", "test_xsh_concurrency.xsh", [], fixture: HOME_FIXTURE, replayed: true),
    xsh_check("xsh-acquire", "test_xsh_acquire.xsh", [], fixture: ["sync", "harnesses.json", "tools/sync/tools.lock.json", "host/alpine/tools-server.txt"]),
    xsh_check("xsh-links", "test_links.xsh", [], replayed: true),
    xsh_check("xsh-integration", "test_integration.xsh", [], fixture: ["host/laputa/*.txt"], replayed: true),
    xsh_check("xsh-bridges", "test_xsh_bridges.xsh", [], slow: true, replayed: true),
    xsh_check("xsh-doctor", "test_xsh_doctor.xsh", [], slow: true, replayed: true),
    xsh_check("xsh-tools-archive", "test_xsh_tools_archive.xsh", [], fixture: ["harnesses.json", "tools/sync/build.pin.json"], slow: true,
      replayed: true),
    xsh_check("xsh-tools-stats", "test_xsh_stats.xsh", [], platform: Darwin),
    chk("usr-hook-release", [INSTALLER], ["sh", "tools/sync/usr-hook-release.sh", "--test"], ["tools/sync/usr-hook-release.sh",
      "tools/sync/usr_hook_release.xsh", "tools/sync/usr_hook_release_cli.xsh", "tools/sync/test_usr_hook_release.xsh",
      "tools/sync/usr-hook-release-inputs.txt", "tools/sync/sync_usr_hook.xsh", "tools/sync/sync_fetch.xsh", "tools/sync/usr-hook.pin.json",
      ".github/workflows/usr-hook-release.yml", "tools/sync/github_release.xsh", "bootstrap/xsh-library-run", "bootstrap/xsh-library.lock",
      "bootstrap/xsh-runtime.lock", "bootstrap/xsh-run", @USR_HOOK_RELEASE_INPUTS], tmpdir: true, xsh: true),
    chk("owned-help", [OWNED_HELP], ["sh", "dotfiles/owned-help-test.sh"], ["dotfiles/base/.local/bin/agent-admit", "dotfiles/base/.local/bin/drive-artifacts", "dotfiles/base/.local/bin/pk",
      "dotfiles/base/.local/bin/memtop", "dotfiles/base/.local/bin/ecount", "dotfiles/base/.local/bin/gr", "dotfiles/base/.local/bin/git-bench",
      "dotfiles/base/.local/bin/git-tune", "dotfiles/base/.local/bin/gh-cancel-pr-runs",
      "dotfiles/base/.local/bin/ghostty-fda-check", "dotfiles/base/.local/bin/gpu-gate-ready", "dotfiles/base/.local/bin/perf-gate-ready",
      "dotfiles/base/.local/bin/reset-agent-home", "dotfiles/base/.local/bin/reset-agents", "dotfiles/base/.local/bin/setup-git-client.sh",
      "dotfiles/base/.local/bin/setup-kache", "dotfiles/base/.local/bin/worktree-create", "dotfiles/base/.local/bin/worktree-remove",
      "dotfiles/owned-help-test.sh"]),
    chk("owned-version", [OWNED_HELP], xt("owned-version", []), ["dotfiles/base/.local/bin/", "dotfiles/linux/.local/bin/cpu-slot",
      "tools/repo-commands/version.sh", "tools/experiment/", "tools/session/", "tools/sync/harness_enabled.xsh",
      "dotfiles/owned-version-test.xsh", @XSH_TEST], tmpdir: true),
    chk("ctrs-docker", [CTRS], xt("ctrs-docker", []), ["dotfiles/base/.local/bin/docker", "dotfiles/darwin/.local/bin/docker",
      "dotfiles/ctrs-docker-test.xsh", @XSH_TEST, "dotfiles/base/.config/ish/config.ish", "dotfiles/base/.config/sh/config.sh"], tmpdir: true),
    chk("setup-kache", [KACHE], xt("setup-kache", []), ["dotfiles/base/.local/bin/setup-kache", "dotfiles/setup-kache-test.xsh", @XSH_TEST], tmpdir: true),
    chk("cargo-wrappers", [KACHE], ["sh", "dotfiles/cargo-wrappers-test.sh"], ["dotfiles/cargo-wrappers-test.sh", "dotfiles/base/.cargo/config.toml"]),
    chk("actions-lock", [WORKFLOW_LOCK], ["gh", "actions-lock", "--verify-local", "--fail-on-warning"], [".github/workflows/"], needs: ["gh"]),
    chk("workflow-lint-parity", [WORKFLOW_LINT], ["sh", "tools/workflow-lint/check.sh", "parity"], WORKFLOW_LINT_INPUTS, tmpdir: true),
    chk("workflow-lint", [WORKFLOW_LINT], ["sh", "tools/workflow-lint/check.sh", "default"], [@WORKFLOW_LINT_INPUTS, ".github/workflows/", "action.yml",
      "action.yaml", "*/action.yml", "*/action.yaml"], tmpdir: true),
    chk("yt-dlp", [YTDLP], ["sh", "dotfiles/yt-dlp-shim-test.sh"], ["dotfiles/base/.local/bin/yt-dlp", "dotfiles/yt-dlp-shim-test.sh"]),
    chk("yt-dlp-shellcheck", [YTDLP], ["shellcheck", "-s", "sh", "dotfiles/base/.local/bin/yt-dlp", "dotfiles/yt-dlp-shim-test.sh"],
      ["dotfiles/base/.local/bin/yt-dlp", "dotfiles/yt-dlp-shim-test.sh"], needs: ["shellcheck"]),
    chk("grep-find-shims", [GREPFIND], ["sh", "dotfiles/grep-find-shims-test.sh"], ["dotfiles/base/.local/bin/grep",
      "dotfiles/base/.local/bin/find", "dotfiles/grep-find-shims-test.sh"]),
    chk("grep-find-shims-shellcheck", [GREPFIND], ["shellcheck", "-s", "sh", "dotfiles/base/.local/bin/grep", "dotfiles/base/.local/bin/find",
      "dotfiles/grep-find-shims-test.sh"], ["dotfiles/base/.local/bin/grep", "dotfiles/base/.local/bin/find",
      "dotfiles/grep-find-shims-test.sh"], needs: ["shellcheck"]),
    chk("cleanup-sessions", [CLEANUP_SESSIONS], xt("cleanup-sessions", []), ["tools/cleanup-sessions/", "dotfiles/base/.local/bin/cleanup-sessions",
      "dotfiles/cleanup-sessions-test.xsh", @XSH_TEST], tmpdir: true),
    chk("session-supervisor", [SESSION_SUPERVISOR], xt("session-supervisor", []), ["dotfiles/base/.local/bin/session-supervisor",
      "tools/session-supervisor/", "dotfiles/session-supervisor-test.xsh", @XSH_TEST], tmpdir: true),
    chk("model-attest", [MODEL_ATTEST], xt("model-attest", []), ["dotfiles/base/.local/bin/model-attest", "tools/model-attest/main.xsh", "dotfiles/model-attest-test.xsh", @XSH_TEST]),
    chk("sweep", [SWEEP], xt("sweep", []), ["dotfiles/base/.local/bin/sweep", "tools/sweep/", "dotfiles/sweep-test.xsh", @XSH_TEST], tmpdir: true),
    chk("export-cookies", [EXPORT_COOKIES], xt("export-cookies", []), ["tools/export-cookies/", "dotfiles/darwin/.local/bin/export-cookies",
      "dotfiles/export-cookies-test.xsh", @XSH_TEST], tmpdir: true, platform: Darwin),
    chk("pk", [PK], xt("pk", []), ["dotfiles/base/.local/bin/pk", "dotfiles/pk-test.xsh", @XSH_TEST], tmpdir: true),
    chk("spkill", [SPKILL], xt("spkill", []), ["tools/spkill/", "dotfiles/base/.local/bin/spkill", "dotfiles/spkill-test.xsh", @XSH_TEST], xsh: true),
    chk("xsht", [XSHT], xt("xsht", []), ["dotfiles/base/.local/bin/xsht", "bootstrap/xsh-checker.lock", "bootstrap/xsh-checker-portable.lock", "dotfiles/base/.agents/instructions/xsh.md", "dotfiles/xsht-test.xsh", @XSH_TEST],
      tmpdir: true),
    chk("agent-admit", [AGENT_ADMIT], xt("agent-admit", []), ["dotfiles/base/.local/bin/agent-admit", "dotfiles/agent-admit-test.xsh", @XSH_TEST],
      tmpdir: true),
    chk("agent-admit-stats", [AGENT_ADMIT_STATS], xt("agent-admit-stats", []), ["dotfiles/base/.local/bin/agent-admit-stats", "tools/admission-stats/",
      "dotfiles/base/.local/bin/agent-admit", "dotfiles/agent-admit-stats-test.xsh", @XSH_TEST], tmpdir: true),
    chk("xfx-stats", [XFX_STATS], xt("xfx-stats", []), ["dotfiles/base/.local/bin/xfx-stats", "tools/xfx-stats/", "tools/xfx-telemetry/",
      "tools/session/", "tools/admission-stats/tests/fake_stats.xsh", "dotfiles/xfx-stats-test.xsh", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock", @XSH_TEST], tmpdir: true),
    chk("pk-sh-syntax", [PK], ["sh", "-n", "dotfiles/base/.local/bin/pk"], ["dotfiles/base/.local/bin/pk"]),
    chk("pk-dash-syntax", [PK], ["dash", "-n", "dotfiles/base/.local/bin/pk"], ["dotfiles/base/.local/bin/pk"], needs: ["dash"]),
    chk("pk-shellcheck", [PK], ["shellcheck", "-s", "sh", "dotfiles/base/.local/bin/pk"], ["dotfiles/base/.local/bin/pk"], needs: ["shellcheck"]),
    chk("dsh", [DSH], ["sh", "dotfiles/dsh-launcher-test.sh"], ["dotfiles/base/.local/bin/dsh", "dotfiles/dsh-launcher-test.sh"]),
    chk("dsh-shellcheck", [DSH], ["shellcheck", "-s", "sh", "dotfiles/base/.local/bin/dsh", "dotfiles/dsh-launcher-test.sh"],
      ["dotfiles/base/.local/bin/dsh", "dotfiles/dsh-launcher-test.sh"], needs: ["shellcheck"]),
    chk("claude-api", [CLAUDE_API], ["sh", "dotfiles/claude-api-test.sh"], ["dotfiles/base/.local/bin/claude-api", "dotfiles/claude-api-test.sh"]),
    chk("claude-api-shellcheck", [CLAUDE_API], ["shellcheck", "-s", "sh", "dotfiles/base/.local/bin/claude-api", "dotfiles/claude-api-test.sh"],
      ["dotfiles/base/.local/bin/claude-api", "dotfiles/claude-api-test.sh"], needs: ["shellcheck"]),
    chk("claude-gateways", [CLAUDE_GATEWAYS], ["sh", "dotfiles/claude-gateways-test.sh"], ["dotfiles/base/.local/bin/claude-ds", "dotfiles/claude-gateways-test.sh"]),
    chk("codex-api", [CODEX_API], xt("codex-api", []), ["dotfiles/base/.local/bin/codex-api", "dotfiles/codex-api-test.xsh", @XSH_TEST,
      "tools/api-launchers/", "tools/policy/policy.generated.json", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"], tmpdir: true),
    chk("pi-codex-api", [PI_CODEX_API], xt("pi-codex-api", []), ["dotfiles/base/.local/bin/pi-codex-api", "dotfiles/pi-codex-api-test.xsh",
      "dotfiles/pi_launcher.xsh", @XSH_TEST, "tools/pi/runtime.pin.json", "tools/pi/codex-api*.mjs", "tools/api-launchers/",
      "tools/program-resume/", "tools/sync/*.xsh", "bootstrap/xsh-library-run", "bootstrap/xsh-library.lock", "harnesses.json"], tmpdir: true),
    chk("pi-codex-api-interactive", [PI_CODEX_API], xt("pi-codex-api-interactive", []), ["dotfiles/base/.local/bin/pi-codex-api*",
      "dotfiles/pi-codex-api-interactive-test.xsh", "dotfiles/pi_launcher.xsh", @XSH_TEST, "tools/pi/runtime.pin.json", "tools/pi/codex-api*.mjs",
      "tools/api-launchers/", "tools/program-resume/", "tools/sync/*.xsh", "bootstrap/xsh-library-run", "bootstrap/xsh-library.lock",
      "harnesses.json"], tmpdir: true),
    chk("cli-status", [CLI_STATUS], xt("cli-status", []), ["dotfiles/cli-status-test.xsh", @XSH_TEST, "dotfiles/base/.local/bin/ecount",
      "tools/repo-commands/ecount.xsh",
      "dotfiles/base/.local/bin/optimize-epubs", "tools/repo-commands/optimize_epubs.xsh",
      "dotfiles/base/.local/bin/encode", "dotfiles/base/.local/bin/stream", "dotfiles/base/.local/bin/memtop", "dotfiles/base/.local/bin/git-bench",
      "dotfiles/base/.local/bin/optimize-epub", "dotfiles/base/.local/bin/git-review",
      "dotfiles/base/.local/bin/subagent-bridge-reload", "dotfiles/base/.local/bin/gh-cancel-pr-runs"], tmpdir: true),
    chk("daily-commands", [CLI_STATUS], xt("daily-commands", []), ["dotfiles/daily-commands-test.xsh", @XSH_TEST, "dotfiles/base/.local/bin/ecount",
      "tools/repo-commands/ecount.xsh",
      "dotfiles/base/.local/bin/git-review", "dotfiles/base/.local/bin/stream", "dotfiles/darwin/.local/bin/freeport", "dotfiles/darwin/.local/bin/safari-cloud-tabs", "dotfiles/base/.local/bin/vdl", "dotfiles/base/.local/bin/mdl",
      "dotfiles/base/.local/bin/optimize-epub", "dotfiles/base/.local/bin/git-bench", "dotfiles/base/.local/bin/git-tune", "dotfiles/base/.config/git/config",
      "dotfiles/base/.config/tmux/tmux.conf", "dotfiles/base/.local/bin/subagent-bridge-reload", "tailscale/Makefile"], tmpdir: true),
    chk("harness-lean", [HARNESS_SHIMS], xt("harness-lean", []), [@HARNESS_SWITCHES, "dotfiles/base/.local/lib/harness-shims/", "dotfiles/base/.local/bin/agent-admit",
      "dotfiles/harness-lean-test.xsh", @XSH_TEST, "dotfiles/base/.config/sh/config.sh", "dotfiles/base/.config/ish/config.ish",
      "dotfiles/base/.config/xshi/config.ish"], tmpdir: true),
    chk("harness-shims-shellcheck", [HARNESS_SHIMS], ["shellcheck", "-s", "sh", "{file}"], ["dotfiles/base/.local/lib/harness-shims/*"],
      needs: ["shellcheck"], per_file: true),
    chk("devin-guard", [DEVIN_GUARD], xt("devin-guard", []), ["dotfiles/base/.config/devin/config.json", "dotfiles/base/.config/devin/hooks/",
      "dotfiles/devin-guard-test.xsh", @XSH_TEST], xsh: true),
    chk("ghostty-fda", [GHOSTTY], ["sh", "dotfiles/ghostty-fda-test.sh"], ["dotfiles/base/.local/bin/ghostty-fda-check", "dotfiles/ghostty-fda-test.sh"]),
    chk("ghostty-fda-shellcheck", [GHOSTTY], ["shellcheck", "-s", "sh", "dotfiles/base/.local/bin/ghostty-fda-check", "dotfiles/ghostty-fda-test.sh"],
      ["dotfiles/base/.local/bin/ghostty-fda-check", "dotfiles/ghostty-fda-test.sh"], needs: ["shellcheck"]),
    chk("drive-artifacts", [DRIVE_ARTIFACTS], ["sh", "dotfiles/drive-artifacts-test.sh"], ["dotfiles/base/.local/bin/drive-artifacts",
      "dotfiles/drive-artifacts-test.sh"]),
    chk("drive-artifacts-shellcheck", [DRIVE_ARTIFACTS], ["shellcheck", "-s", "sh", "dotfiles/base/.local/bin/drive-artifacts",
      "dotfiles/drive-artifacts-test.sh"], ["dotfiles/base/.local/bin/drive-artifacts", "dotfiles/drive-artifacts-test.sh"], needs: ["shellcheck"]),
    chk("skills", [SKILLS], ["sh", "tools/skills/skills.sh", "check"], SKILL_PATHS),
    chk("project-skills", [SKILLS], ["sh", "tools/skills/skills.sh", "check", "--root", ".agents/skills"], SKILL_PATHS),
    chk("skills-tool", [SKILLS], xt("skills-tool", []), ["tools/skills/", "dotfiles/skills-tool-test.xsh"]),
    chk("skills-campaign", [SKILLS], xt("skills-campaign", ["content"]), [@SKILL_PATHS, @CONTRACTS, "dotfiles/skills-campaign-test.xsh",
      "dotfiles/skill_fixtures.xsh", "dotfiles/scratch-check.sh", @XSH_TEST], tmpdir: true),
    chk("skills-fixtures", [SKILLS], xt("skills-campaign", ["fixtures"]), ["dotfiles/skills-campaign-test.xsh", "dotfiles/skill_fixtures.xsh",
      "dotfiles/skill-evals/", "dotfiles/scratch-check.sh", ".agents/skills/verify-usr/", @XSH_TEST], tmpdir: true),
    chk("sentry-deploy-watch", [SKILLS], xt("sentry-deploy-watch", []), ["dotfiles/base/.agents/skills/sentry-deploy-watch/",
      "dotfiles/sentry-deploy-watch-test.xsh", @XSH_TEST], tmpdir: true),
    chk("repo-commands", [SKILLS], xt("repo-commands", []), ["tools/repo-commands/", "dotfiles/base/.local/bin/gh-thread",
      "dotfiles/base/.local/bin/pr-watch", "dotfiles/base/.local/bin/repo-status", "dotfiles/base/.local/bin/archive-branch",
      "dotfiles/repo-commands-test.xsh", @XSH_TEST], tmpdir: true),
    chk("standards", [STANDARDS], ["dotfiles/base/.local/bin/standards", "check"], STANDARDS_INPUTS, tmpdir: true),
    chk("standards-manifest", [STANDARDS], ["dotfiles/base/.local/bin/standards", "manifest", "--check"], STANDARDS_INPUTS, tmpdir: true),
    chk("standards-xsh", [STANDARDS], ["sh", "tools/standards/reference-corpus.sh", "check"], STANDARDS_INPUTS),
    chk("standards-declared", [STANDARDS], ["sh", "tools/standards/declared-test.sh"], STANDARDS_INPUTS, tmpdir: true),
    chk("policy-generated", [POLICY], ["sh", "tools/policy/policy.sh", "generate", "--check"], ["harnesses.json", "tools/policy/",
      "tools/sync/sync_json_text.xsh", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "dotfiles/base/.agents/instructions/bootstrap.md", @GENERATED_POLICY]),
    chk("policy-generator", [POLICY], ["sh", "tools/policy/tests/run.sh", "generate"], POLICY_TESTS, tmpdir: true, xsh: true),
    chk("policy-pins", [POLICY], ["sh", "tools/policy/tests/run.sh", "pins"], POLICY_TESTS, tmpdir: true, xsh: true),
    chk("policy-toggles", [POLICY], ["sh", "tools/policy/tests/run.sh", "toggle"], POLICY_TESTS, tmpdir: true, xsh: true),
    chk("policy-claim", [POLICY], xt("policy-claim", []), ["tools/policy/claim.xsh", "tools/policy/claim_core.xsh",
      "tools/policy/claim.sh", "tools/policy/policy.sh", "tools/policy/policy_cli.xsh", "tools/policy/tests/render.xsh",
      "dotfiles/policy-claim-test.xsh", @XSH_TEST], tmpdir: true, xsh: true),
    chk("orchestrate", [ORCHESTRATE], xt("orchestrate", []), ["dotfiles/base/.agents/skills/orchestrate/", "dotfiles/orchestrate-test.xsh", @XSH_TEST,
      @CONTRACTS, "tools/policy/policy.generated.json", "dotfiles/base/.copilot/",
      "dotfiles/base/.codex/config.toml", "dotfiles/base/.claude/settings.json", "dotfiles/base/.config/opencode/opencode.json",
      "dotfiles/base/.config/devin/"], tmpdir: true),
    chk("instructions", [INSTRUCTIONS], xt("instructions", []), [@CONTRACTS, "tools/agent-instructions/", "dotfiles/base/.local/bin/agent-instructions",
      "tools/policy/generate_core.xsh", "tools/policy/policy_cli.xsh", "dotfiles/darwin/.config/river-pilot/AGENTS.md",
      "dotfiles/instructions-test.xsh", "dotfiles/base/.claude/settings.json", "dotfiles/base/.codex/config.toml", "dotfiles/scratch-check.sh",
      @XSH_TEST, "harnesses.json"], tmpdir: true),
    chk("reset-agents", [HOOKS], ["sh", "dotfiles/reset-agents-test.sh"], ["dotfiles/base/.local/bin/reset-agents",
      "dotfiles/base/.local/bin/reset-agent-home", "dotfiles/reset-agents-test.sh"]),
    chk("owned-git-hook", [HOOKS], xt("owned-git-hook", []), ["dotfiles/base/.config/git/", "owned-hooks.toml", "tools/owned-git-hook/", "dotfiles/owned-git-hook-test.xsh", @XSH_TEST], tmpdir: true),
    chk("owned-git-hook-shellcheck", [HOOKS], ["shellcheck", "-s", "sh", "dotfiles/base/.config/git/owned-hook"], ["dotfiles/base/.config/git/owned-hook"],
      needs: ["shellcheck"]),
    chk("pre-push-checks", [PUSH_GUARD], ["sh", ".githooks/pre-push-test.sh"], [".githooks/"], tmpdir: true),
    chk("python-allowlist", [PY_ALLOWLIST], ["sh", "tools/python-allowlist/check.sh"], ["*", "tools/python-allowlist/"], lint: true),
    chk("python-allowlist-test", [PY_ALLOWLIST], ["sh", "tools/python-allowlist/check-test.sh"], ["tools/python-allowlist/"], tmpdir: true),
    chk("js-allowlist", [JS_ALLOWLIST], ["sh", "tools/js-allowlist/check.sh"], ["*", "tools/js-allowlist/"], lint: true),
    chk("js-allowlist-test", [JS_ALLOWLIST], ["sh", "tools/js-allowlist/check-test.sh"], ["tools/js-allowlist/"], tmpdir: true),
    chk("xsh-fs-lint", [XSH_FS_LINT], ["sh", "tools/xsh-fs-lint/check.sh"], ["tools/sync/*.xsh", "tools/xsh-fs-lint/"], lint: true),
    chk("xsh-fs-lint-test", [XSH_FS_LINT], ["sh", "tools/xsh-fs-lint/check-test.sh"], ["tools/xsh-fs-lint/"], tmpdir: true),
    chk("worktree-remove", [HOOKS], ["sh", "worktree-remove-test.sh"], ["dotfiles/base/.local/bin/worktree-remove",
      "dotfiles/base/.local/bin/worktree-retire", "tools/worktree-retire/", "dotfiles/worktree-remove-test.sh"], cwd: "dotfiles"),
    chk("worktree-retire", [HOOKS], xt("worktree-retire", []), ["dotfiles/base/.local/bin/worktree-create", "dotfiles/base/.local/bin/worktree-retire",
      "tools/worktree-retire/", "dotfiles/worktree-retire-test.xsh", @XSH_TEST], tmpdir: true),
    chk("worktree-prepare", [HOOKS], xt("worktree-prepare", []), ["dotfiles/base/.local/bin/worktree-create", "dotfiles/base/.local/bin/worktree-prepare",
      "tools/worktree-prepare/", "dotfiles/worktree-prepare-test.xsh", @XSH_TEST, "docs/worktree-cow.md", "docs/sync.md"], tmpdir: true),
    chk("disk-pressure", [HOOKS], xt("disk-pressure", []), ["dotfiles/base/.local/bin/agent-disk-pressure", "tools/agent-disk-pressure/", "dotfiles/disk-pressure-test.xsh", @XSH_TEST,
      "dotfiles/base/.codex/config.toml", "dotfiles/base/.claude/settings.json", "docs/agent-disk-pressure.md"], tmpdir: true),
    chk("campaign-closeout", [HOOKS], ["sh", "dotfiles/codex-campaign-closeout-test.sh"], ["dotfiles/base/.local/bin/codex-campaign-closeout",
      "dotfiles/base/.local/bin/codex_campaign_closeout.xsh", "dotfiles/codex-campaign-closeout-test.sh", "dotfiles/codex-campaign-closeout-test.xsh",
      "tools/sync/sync_json_text.xsh", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"], tmpdir: true),
    chk("claude-osc7577", [HOOKS], xt("claude-osc7577", []), ["dotfiles/base/.local/bin/claude-osc7577", "dotfiles/claude-osc7577-test.xsh",
      "tools/program-resume/", "dotfiles/base/.claude/settings.json", @XSH_TEST], tmpdir: true),
    chk("claude-osc7577-shellcheck", [HOOKS], ["shellcheck", "-s", "sh", "dotfiles/base/.local/bin/claude-osc7577"],
      ["dotfiles/base/.local/bin/claude-osc7577"], needs: ["shellcheck"]),
    chk("sh-shim", [SH_SHIM], ["sh", "dotfiles/sh-shim-test.sh"], ["dotfiles/base/.local/bin/sh", "dotfiles/base/.config/sh/config.sh",
      "dotfiles/sh-shim-test.sh", "dotfiles/dsh-launcher-test.sh", "dotfiles/base/.local/bin/dsh"]),
    chk("zshenv", [ZSH], ["sh", "zshenv-test.sh"], ["dotfiles/base/.zshenv", "dotfiles/base/.zprofile", "dotfiles/base/.config/sh/config.sh",
      "dotfiles/zshenv-test.sh"], cwd: "dotfiles"),
    chk("zsh-shim", [ZSH], ["sh", "zsh-shim-test.sh"], ["dotfiles/darwin/.local/bin/zsh", "dotfiles/base/.local/bin/bash",
      "dotfiles/base/.config/sh/config.sh", "dotfiles/zsh-shim-test.sh"], cwd: "dotfiles"),
    chk("mdtool-selftest", [MDTOOL], ["dotfiles/base/.local/bin/mdtool", "selftest"], ["tools/mdtool/", "dotfiles/base/.local/bin/mdtool"]),
    chk("mdtool-suite", [MDTOOL], ["sh", "tools/mdtool/tests/mdtool-test.sh"], ["tools/mdtool/", "bootstrap/xsh-runtime.lock",
      "dotfiles/base/.local/bin/mdtool"]),
    chk("perf-gate-ready", [PERF_GATE], ["sh", "dotfiles/perf-gate-ready-test.sh"], ["dotfiles/base/.local/bin/perf-gate-ready",
      "dotfiles/perf-gate-ready-test.sh"]),
    chk("perf-gate-ready-dash", [PERF_GATE], ["dash", "dotfiles/perf-gate-ready-test.sh"], ["dotfiles/base/.local/bin/perf-gate-ready",
      "dotfiles/perf-gate-ready-test.sh"], needs: ["dash"]),
    chk("gpu-gate-ready", [GPU_GATE], ["sh", "dotfiles/gpu-gate-ready-test.sh"], ["dotfiles/base/.local/bin/gpu-gate-ready",
      "dotfiles/gpu-gate-ready-test.sh"]),
    chk("gpu-gate-ready-dash", [GPU_GATE], ["dash", "dotfiles/gpu-gate-ready-test.sh"], ["dotfiles/base/.local/bin/gpu-gate-ready",
      "dotfiles/gpu-gate-ready-test.sh"], needs: ["dash"]),
    chk("wol", [WOL], xt("wol", []), ["src/wol.xsh", "dotfiles/wol-test.xsh", @XSH_TEST], tmpdir: true, xsh: true),
    chk("su-exec", [SU_EXEC], xt("su-exec", []), ["src/su-exec.c", "dotfiles/su-exec-test.xsh", "bootstrap/xsh-library-run", "bootstrap/xsh-library.lock", @XSH_TEST], tmpdir: true, platform: Linux, xsh: true),
    chk("wifi", [WIFI], xt("wifi", []), ["wifi/bin/", "dotfiles/wifi-test.xsh", @XSH_TEST], tmpdir: true, platform: Darwin),
    chk("host-update", [HOST_UPDATE], ["sh", "host/update-test.sh"], ["host/update", "host/update-test.sh", "Makefile"], tmpdir: true),
    chk("host-update-shellcheck", [HOST_UPDATE], ["shellcheck", "-s", "sh", "host/update", "host/update-test.sh"],
      ["host/update", "host/update-test.sh"], needs: ["shellcheck"]),
    chk("setup-linux", [SETUP_LINUX], ["sh", "host/setup-linux-test.sh"], ["host/setup-linux", "host/setup-linux-test.sh"]),
    chk("setup-linux-shellcheck", [SETUP_LINUX], ["shellcheck", "-s", "sh", "host/setup-linux", "host/setup-linux-test.sh"], ["host/setup-linux",
      "host/setup-linux-test.sh"], needs: ["shellcheck"]),
    chk("macos-sync", [MACOS_SYNC], ["sh", "host/macos/test.sh", "sync-test.xsh"], ["host/macos/", "tools/sync/sync_host.xsh", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock"], tmpdir: true),
    chk("power-policy", [POWER], ["sh", "dotfiles/power-policy-test.sh"], ["dotfiles/linux/.local/bin/power-policy", "dotfiles/power-policy-test.sh"]),
    chk("power-policy-dash", [POWER], ["dash", "dotfiles/power-policy-test.sh"], ["dotfiles/linux/.local/bin/power-policy",
      "dotfiles/power-policy-test.sh"], needs: ["dash"]),
    chk("power-policy-busybox", [POWER], ["busybox", "ash", "dotfiles/power-policy-test.sh"], ["dotfiles/linux/.local/bin/power-policy",
      "dotfiles/power-policy-test.sh"], needs: ["busybox"]),
    chk("power-policy-shellcheck", [POWER], ["shellcheck", "-s", "sh", "dotfiles/linux/.local/bin/power-policy", "dotfiles/power-policy-test.sh"],
      ["dotfiles/linux/.local/bin/power-policy", "dotfiles/power-policy-test.sh"], needs: ["shellcheck"]),
    chk("shellcheck", [SHELL], ["shellcheck", "-S", "warning", "-e", "SC3013", "-s", "sh", "{file}"], ["*"], needs: ["shellcheck"], per_file: true,
      sh_shebang: true),
    chk("instabox-deps-shellcheck", [SHELL], ["shellcheck", "-S", "warning", "-e", "SC3013", "-s", "bash",
      "dotfiles/base/.agents/skills/instabox-move-repo/scripts/deps.sh"],
      ["dotfiles/base/.agents/skills/instabox-move-repo/scripts/deps.sh"], needs: ["shellcheck"]),
    chk("ruff", [PYTHON], ["uvx", RUFF, "check", "{file}"], ["*.py"], needs: ["uvx"], per_file: true, lint: true),
    chk("ty", [PYTHON], ["uvx", TY, "check", "{file}"], ["*.py"], needs: ["uvx"], per_file: true, lint: true),
    chk("ty-config", [Area(label: "Python type-checker configuration (`ty.toml`)")], ["uvx", TY, "check"], ["ty.toml"], needs: ["uvx"], lint: true),
    chk("markdown-deleted-paths", [MARKDOWN], ["dotfiles/base/.local/bin/mdtool", "refs", "--untracked", "--quiet", "--ignore", "R001", "--ignore", "R002",
      "--ignore", "R003", "--ignore", "R004", "--ignore", "R005", "--ignore", "R006"], ["*"], lint: true),
    chk("markdown-links", [MARKDOWN], ["dotfiles/base/.local/bin/mdtool", "links", "--untracked", "{file}"], ["*.md"], per_file: true),
    chk("hook-fastpath", [HOOK_FASTPATH], ["sh", "tools/hook-fastpath/tests/test.sh"], ["tools/hook-fastpath/", "harnesses.json",
      "dotfiles/base/.claude/settings.json", "dotfiles/base/.codex/config.toml", "dotfiles/base/.config/devin/",
      "dotfiles/base/.fx/hooks.json", "dotfiles/base/.local/bin/agent-disk-pressure", "tools/agent-disk-pressure/", "dotfiles/base/.local/bin/standards", "dotfiles/base/.local/bin/agent-mail",
      "tools/mail/", "tools/standards/", "dotfiles/base/.agents/standards/"], tmpdir: true, xsh: true),
    chk("instabox-setup-skill", [INSTABOX_SKILLS], xt("instabox-setup-skill", []), ["dotfiles/base/.agents/skills/instabox-basic-setup/",
      "dotfiles/instabox-setup-skill-test.xsh", "dotfiles/fixtures/instabox-setup/", @XSH_RUNTIME, @XSH_TEST], tmpdir: true, xsh: true),
    chk("instabox-move-skill", [INSTABOX_SKILLS], xt("instabox-move-skill", []), ["dotfiles/base/.agents/skills/instabox-move-repo/",
      "dotfiles/instabox-move-skill-test.xsh", @XSH_RUNTIME, @XSH_TEST], tmpdir: true, xsh: true),
    chk("github-release", [WORKFLOW_SCRIPTS], xs("tools/sync/test_github_release.xsh", []), ["tools/sync/github-release.sh", "tools/sync/github_release.xsh",
      "tools/sync/test_github_release.xsh", "tools/sync/sync_net.xsh", ".github/workflows/usr-hook-release.yml", @XSH_RUNTIME], tmpdir: true, xsh: true),
    chk("usr-hook", [USR_HOOK], ["env", "CARGO_TARGET_DIR=.work/target-usr-hook-test", "cargo", "test", "--quiet", "--release", "--locked",
      "--manifest-path", "tools/usr-hook/Cargo.toml"], ["tools/usr-hook/"], needs: ["cargo"]),
    chk("debloat-mac", [DEBLOAT_MAC], ["env", "CARGO_TARGET_DIR=.work/target-debloat-mac-test", "cargo", "test", "--quiet", "--release", "--locked",
      "--manifest-path", "tools/debloat-mac/Cargo.toml"], ["tools/debloat-mac/"], needs: ["cargo"]),
    chk("usr-hook-notices", [USR_HOOK], xt("notices", []), ["tools/usr-hook/", "dotfiles/notices-test.xsh", @XSH_TEST], tmpdir: true, needs: ["cargo"], xsh: true),
    chk("usr-hook-standards-files", [USR_HOOK, STANDARDS], xt("standards-native", ["files"]), ["tools/usr-hook/", "tools/standards/",
      "dotfiles/base/.local/bin/standards", "dotfiles/base/.agents/standards/", "dotfiles/standards-native-test.xsh", @XSH_TEST], tmpdir: true,
      needs: ["cargo"], xsh: true),
    chk("usr-hook-standards-rules", [USR_HOOK, STANDARDS], xt("standards-native", ["rules"]), ["tools/usr-hook/", "tools/standards/",
      "dotfiles/base/.local/bin/standards", "dotfiles/base/.agents/standards/", "dotfiles/standards-native-test.xsh", @XSH_TEST], tmpdir: true,
      needs: ["cargo"], xsh: true),
    chk("code-mode-toggle", [CODE_MODE], ["sh", "tools/code-mode/tests/test.sh", "toggle"], ["tools/code-mode/", "dotfiles/base/.claude/settings.json",
      "dotfiles/base/.local/lib/harness-shims/claude", @XSH_TEST], tmpdir: true),
    chk("code-mode-admission", [CODE_MODE], ["sh", "tools/code-mode/tests/test.sh", "admission"], ["tools/code-mode/", @XSH_TEST], tmpdir: true),
    chk("code-mode-fx", [CODE_MODE], ["sh", "tools/code-mode/tests/test.sh", "fx"], ["tools/code-mode/", "tools/subagent-bridge/experiment/fx/pin.json", @XSH_TEST], tmpdir: true, xsh: true,
      needs: ["fx"]),
    chk("code-mode-xfx", [CODE_MODE], ["sh", "tools/code-mode/tests/test.sh", "xfx"], ["tools/code-mode/", "tools/sync/xfx.pin.json",
      "tools/policy/policy_data.xsh", "tools/policy/xfx_profiles.xsh", "tools/policy/policy.generated.json", "dotfiles/base/.fx/profiles/",
      "tools/session/", @XSH_TEST], tmpdir: true, xsh: true,
      note: "offline cases run always; XFX_REAL_ARTIFACT adds the pinned-artifact checks, four-arm replay and toolbox policy toggle"),
    chk("code-mode-probe", [CODE_MODE], ["sh", "tools/code-mode/tests/test.sh", "probe"], ["tools/code-mode/", @XSH_TEST], tmpdir: true),
    chk("code-mode-journey", [CODE_MODE], ["sh", "tools/code-mode/tests/test.sh", "journey"], ["tools/code-mode/", @XSH_TEST], tmpdir: true),
    chk("code-mode-lifecycle", [CODE_MODE], ["sh", "tools/code-mode/tests/test.sh", "lifecycle"], ["tools/code-mode/", @XSH_TEST], tmpdir: true),
    chk("code-mode-matrix", [CODE_MODE], ["sh", "tools/code-mode/tests/test.sh", "matrix"], ["tools/code-mode/", @XSH_TEST], tmpdir: true),
    chk("code-mode-tools", [CODE_MODE], ["sh", "tools/code-mode/tests/test.sh", "tools"], ["tools/code-mode/", "tools/todo/",
      "dotfiles/base/.local/bin/todo", @XSH_TEST], tmpdir: true),
    chk("todo", [TODO], ["sh", "tools/todo/tests/parity.sh"], ["tools/todo/", "tools/work/", "dotfiles/base/.local/bin/todo", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock", "tools/sync/sync_json_text.xsh"], tmpdir: true),
    chk("agent-run", [AGENT_RUN], ["sh", "tools/agent-run/tests/test.sh"], ["tools/agent-run/", "tools/repo-commands/pr_arm.xsh", "dotfiles/base/.local/bin/agent-run", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock", "tools/sync/sync_json_text.xsh", "tools/sync/sync_fetch.xsh", "tools/policy/policy.generated.json",
      "tools/code-mode/bench/xfx_harness.xsh", "tools/code-mode/bench/fx_harness.xsh", "tools/sync/xfx.pin.json", "dotfiles/xsh_test.xsh"], tmpdir: true),
    chk("swarm", [SWARM], ["sh", "tools/swarm/tests/test.sh"], ["tools/swarm/", "tools/agent-run/src/", "tools/repo-commands/pr_arm.xsh",
      "dotfiles/base/.local/bin/swarm", "dotfiles/base/.local/bin/agent-run", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock",
      "tools/sync/sync_fetch.xsh", "tools/policy/policy.generated.json"], tmpdir: true),
    chk("usage", [USAGE_TOOL], xt("usage", []), ["tools/usage/", "dotfiles/base/.local/bin/usage", "dotfiles/usage-test.xsh", "tools/session/observe.xsh",
      "tools/session/instant.xsh", "tools/session/transcript.xsh", "tools/session/view.xsh", "tools/xfx-telemetry/", @XSH_TEST], tmpdir: true),
    chk("instabox-setup", [INSTABOX_SETUP], xt("instabox", []), ["tools/instabox/", "dotfiles/instabox-test.xsh", @XSH_TEST], tmpdir: true),
    chk("close-stale-prs", [CLOSE_STALE_PRS], xt("close-stale-prs", []), ["tools/close-stale-prs/", "dotfiles/base/.local/bin/close-stale-prs",
      "dotfiles/close-stale-prs-test.xsh", @XSH_TEST], tmpdir: true),
    chk("bench", [BENCH], ["sh", "tools/bench/tests/test.sh"], ["tools/bench/", "tools/sync/sync_inventory.xsh", "tools/sync/sync_links.xsh",
      "tools/sync/sync_ownership.xsh", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"], tmpdir: true),
    chk("experiment", [EXPERIMENT], ["sh", "tools/experiment/tests/test.sh"], ["tools/experiment/", "experiments/", "dotfiles/base/.local/bin/experiment",
      "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"], tmpdir: true),
    chk("ci-campaign", [CI_CAMPAIGN], ["sh", "tools/ci-campaign/tests/test.sh"], ["tools/ci-campaign/", "dotfiles/base/.local/bin/ci-campaign",
      "dotfiles/base/.agents/skills/optimize-ci/", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "tools/sync/sync_json_text.xsh"], tmpdir: true),
    chk("session", [SESSION], ["sh", "tools/session/tests/test.sh"], ["tools/session/", "dotfiles/base/.local/bin/session-inspect", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock", "dotfiles/base/.agents/skills/resume-session/", "dotfiles/base/.agents/skills/session-handoff/"], tmpdir: true),
    chk("xfx-adopt", [XFX_ADOPT], ["sh", "tools/xfx-adopt/tests/test.sh"], ["tools/xfx-adopt/", "docs/xfx-xd-state.md",
      "tools/sync/xfx.pin.json", "tools/session/", "dotfiles/base/.local/bin/session-inspect", "dotfiles/base/.local/bin/cleanup-sessions",
      "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"], tmpdir: true),
    chk("xfx-adoption", [XFX_ADOPTION], ["sh", "tools/xfx-adoption/tests/test.sh", "inventory"], ["tools/xfx-adoption/",
      "docs/xfx-xd-retirement-corpus.json", "docs/verification/xfx-xd-inventory-2026-12-26.md", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock"], tmpdir: true),
    chk("xfx-adoption-qualify", [XFX_ADOPTION], ["sh", "tools/xfx-adoption/tests/test.sh", "qualify", "--lint"], ["tools/xfx-adoption/",
      "docs/xfx-xd-retirement-corpus.json", "docs/verification/xfx-xd-retirement-2026-12-26.md", "tools/checks/check_registry.xsh", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock"], tmpdir: true),
    chk("xfx-adoption-d6", [XFX_ADOPTION], ["sh", "tools/xfx-adoption-d6/test.sh"], ["tools/xfx-adoption-d6/",
      "tools/subagent-bridge/src/", "tools/subagent-bridge/test/fx-acp-fixture.sh", "harnesses.json", "tools/policy/policy_data.xsh",
      "dotfiles/base/.fx/hooks.json", "dotfiles/bridge_checkout.xsh", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"], tmpdir: true),
    chk("xfx-adoption-xd", [XFX_ADOPTION], ["sh", "tools/xfx-adoption-xd/test.sh"], ["tools/xfx-adoption-xd/",
      "tools/subagent-bridge/src/", "tools/policy/policy_data.xsh", "harnesses.json", "dotfiles/base/.fx/profiles/",
      "dotfiles/bridge_checkout.xsh", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"], tmpdir: true),
    chk("xfx-telemetry", [XFX_ADOPTION], ["sh", "tools/xfx-telemetry/tests/test.sh"], ["tools/xfx-telemetry/", "bootstrap/xsh-run",
      "bootstrap/xsh-runtime.lock"], tmpdir: true),
    chk("grok-pilot", [GROK], ["sh", "tools/grok-pilot/tests/test.sh"], ["tools/grok-pilot/", "dotfiles/base/.grok/", "tools/sync/grok.pin.json",
      "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock"], tmpdir: true),
    chk("macos-tool", [MACOS_TOOLS], ["sh", "host/macos/test.sh", "macos-test.xsh"], ["host/macos/macos", "host/macos/macos.xsh",
      "host/macos/macos_args.xsh", "host/macos/macos_prefs.xsh", "host/macos/plist.xsh", "host/macos/lean.xsh", "host/macos/lean-worker.xsh",
      "host/macos/macos-test.xsh", "host/macos/test.sh", @XSH_RUNTIME], tmpdir: true),
    chk("macos-lean", [MACOS_TOOLS], ["sh", "host/macos/test.sh", "lean-test.xsh"], ["host/macos/lean.xsh", "host/macos/lean-worker.xsh",
      "host/macos/plist.xsh", "host/macos/lean-test.xsh", "host/macos/test.sh", @XSH_RUNTIME], tmpdir: true)
  ])
}

# What each long check takes from a 4-CPU CI runner, in seconds of one of its four check slots: the duration in a CI run's suite summary, or more for a check that keeps several CPUs busy. Runs start the costliest first and shards balance on it; a check missing here counts as SHORT. Add a check that takes more than about 10 seconds.
const COSTS: Map[Int] = {
  "usr-hook-standards-files": 420, "usr-hook-standards-rules": 420, "ci-campaign": 210, "hook-fastpath": 200, "pi-offline": 150,
  "xsh-tools-bundles": 115, "xsh-tools-harness-a": 110, "xsh-tools-harness-b": 95, "xsh-tools-pi": 90, "xsh-tools-node": 88, "xsh-acquire": 87,
  "xfx-adoption-qualify": 10, "xfx-adoption-d6": 45, "xfx-adoption-xd": 45, "xfx-telemetry": 10, "xfx-stats": 20, "xsh-tools-xfx": 45,
  swarm: 130, "agent-run": 70, "xsh-tools-release": 60, "sync-checks": 45, "xsh-uninstall": 40, "xsh-integration": 38, "xsh-recovery": 35, mail: 34,
  "session-supervisor": 33, "xsh-fleet": 31, "xsh-ownership": 28, experiment: 26, "code-mode-journey": 25, "harness-lean": 22, "xsh-concurrency": 22,
  "policy-generator": 25, "skills-fixtures": 18, "code-mode-admission": 14, todo: 14, instructions: 12, usage: 12, "markdown-deleted-paths": 11, "disk-pressure": 10,
  "grok-pilot": 31, "bridge-sessions": 15, "bridge-mcp": 15, "pi-sync-bridge-offline": 15, session: 14, "policy-toggles": 13, "policy-claim": 10, "worktree-retire": 10,
  "shell-guard": 20,
  "bridge-fx-supervisors": 40,
  "bridge-fx-worker": 30,
  "bridge-xfx-worker": 40,
  "bridge-pi-worker": 30,
  "bridge-native": 20,
  "bridge-pi-host": 40,
  "bridge-pi-sdk": 60,
  "bridge-stores": 15,
  "bridge-worker": 60,
  "bridge-routes": 25,
  "bridge-records": 60,
  "bridge-effects": 15,
}
const SHORT = 3

## The seconds a check is expected to hold a check slot on a CI runner.
export pure cost(id: Str) -> Int {
  COSTS.get(id) ?? SHORT
}

## The checks with a recorded cost.
export pure costed() -> List[Str] {
  COSTS.keys()
}

## The checks `make test` runs.
export const SUITE = [
  "work-intake", "ci-campaign", "xsh-tools-pi", "xsh-tools-harness-b", "xsh-tools-bundles", "xsh-tools-harness-a", "xsh-tools-node", "xsh-acquire",
  "xsh-tools-release", "xsh-tools-xfx", "experiment", "xsh-recovery", "pi-offline", "xsh-fleet", "mail", "xsh-links", "xsh-ownership", "skills-campaign", "skills-fixtures",
  "xsh-uninstall", "xsh-integration", "xsh-concurrency", "worktree-retire", "harness-lean", "pi-sync-bridge-offline", "pi-release-install", "repo-commands",
  "pk-sh-syntax", "pk", "export-cookies", "pi-runtime-profiles", "macos-sync", "xsh-json-text", "xsh-lock", "xsh-progress", "xsh-prepared", "xsh-capabilities",
  "xsh-bridge-worker", "xsh-auth", "xsh-pi-tasks", "xsh-host", "xsh-rollback", "pi-extensions", "shell-guard", "actions-lock", "workflow-lint-parity",
  "workflow-lint", "pi-profile", "policy-generated", "policy-generator", "policy-pins", "policy-toggles", "policy-claim", "bridge-native", "bridge-pi-host", "bridge-scope-check", "bridge-provider-access", "bridge-host-admission", "bridge-codex-worker", "bridge-fx-worker", "bridge-xfx-worker", "bridge-pi-worker", "bridge-stores", "bridge-fx-supervisors", "bridge-cli", "bridge-mcp", "bridge-worker", "bridge-routes", "bridge-effects", "bridge-records", "bridge-sessions", "orchestrate",
  "instructions", "sbx", "reset-agents", "owned-git-hook", "owned-git-hook-shellcheck", "pre-push-checks", "python-allowlist", "python-allowlist-test", "js-allowlist", "js-allowlist-test", "xsh-fs-lint",
  "xsh-fs-lint-test", "worktree-remove", "disk-pressure", "campaign-closeout", "claude-osc7577", "zsh-shim", "zshenv", "mdtool-suite", "markdown-deleted-paths", "decide",
  "session", "xfx-adopt", "xfx-adoption-d6", "xfx-adoption-xd", "xfx-telemetry", "xfx-stats", "agent-run", "swarm", "skills", "project-skills", "standards", "wol", "su-exec", "wifi", "grok-pilot", "xsh-grok-tools",
]
