##! A copied checkout for the XSH tests of the subagent-bridge commands.

use xsh_test

const DIRECTORIES = ["dotfiles/base/.local/bin", "dotfiles/base/.fx", "dotfiles/base/.fx/profiles/scout", "dotfiles/base/.fx/profiles/mechanic",
                     "dotfiles/base/.fx/profiles/stencil",
                     "dotfiles/base/.fx/profiles/worker", "dotfiles/base/.fx/profiles/expert", "dotfiles/base/.fx/profiles/interactive", "dotfiles/base/.fx/profiles/subscription",
                     "dotfiles/base/.fx/profiles/gateway", "dotfiles/base/.fx/profiles/openrouter", "dotfiles/base/.agents/instructions",
                     "bootstrap", "tools/policy", "tools/policy/tests/fixtures", "tools/subagent-bridge/src", "tools/session", "tools/claude-agent-guard", "tools/pi", "tools/api-launchers"]
const FILES = [
  "tools/pi/codex-api-transport.mjs", "tools/api-launchers/api_job.xsh",
  "dotfiles/base/.local/bin/subagent-bridge", "dotfiles/base/.local/bin/claude-agent-guard", "bootstrap/xsh-run", "bootstrap/xsh-runtime.lock", "tools/policy/policy_data.xsh",
  "tools/policy/capabilities.xsh", "tools/policy/delegation.xsh", "tools/policy/orchestration.xsh", "tools/policy/policy_json.xsh", "tools/policy/xfx_profiles.xsh",
  "dotfiles/base/.fx/hooks.json", "tools/policy/tests/fixtures/xfx-hooks-trust.json",
  "dotfiles/base/.fx/profiles/scout/settings.json", "dotfiles/base/.fx/profiles/mechanic/settings.json",
  "dotfiles/base/.fx/profiles/worker/settings.json", "dotfiles/base/.fx/profiles/expert/settings.json", "dotfiles/base/.fx/profiles/interactive/settings.json", "dotfiles/base/.fx/profiles/subscription/settings.json",
  "dotfiles/base/.fx/profiles/stencil/settings.json",
  "dotfiles/base/.fx/profiles/gateway/settings.json", "dotfiles/base/.fx/profiles/openrouter/settings.json",
  "tools/policy/policy.generated.json", "harnesses.json",
  "tools/session/xd_records.xsh", "tools/session/observe.xsh", "tools/session/instant.xsh", "tools/session/transcript.xsh", "tools/session/view.xsh",
  "tools/session/boss_adapter.xsh", "tools/session/boss_command.xsh", "tools/session/boss_xfx.xsh",
]

## Variables that mark a native parent or redirect Git, removed from every fixture command.
export const MARKERS = ["USR_NATIVE_PARENT", "USR_DEVIN_NATIVE", "DEVIN_SESSION_ID", "AI_AGENT", "USR_DELEGATION", "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE"]

## Copies the bridge sources, launcher and pinned runtime entry from source into checkout and turns the bridge on.
export proc install(source: Path, checkout: Path) -> Result[Unit, Error] {
  for directory in DIRECTORIES { fp"{checkout}/{directory}".mkdir()? }
  let modules = [f"tools/subagent-bridge/src/{entry.name}" for entry in fs.children(fp"{source}/tools/subagent-bridge/src")? if entry.kind == "file"]
  let guard_modules = [f"tools/claude-agent-guard/{entry.name}" for entry in fs.children(fp"{source}/tools/claude-agent-guard")? if entry.kind == "file"]
  for name in FILES + modules + guard_modules { fp"{source}/{name}".copy(to: fp"{checkout}/{name}")? }
  let instructions = "dotfiles/base/.agents/instructions"
  for entry in fs.children(fp"{source}/{instructions}")? {
    if entry.kind == "file" { entry.path.copy(to: fp"{checkout}/{instructions}/{entry.name}")? }
  }
  set_bridge(checkout, true)
}

## Sets the bridge switch of the copied checkout.
export proc set_bridge(checkout: Path, enabled: Bool) -> Result[Unit, Error] {
  let location = fp"{checkout}/harnesses.json"
  location.write(json.encode(json.set(json.read(location)?, ["subagent-bridge"], enabled)?)?)?
  Ok()
}

## The launcher of the copied checkout.
export pure launcher(checkout: Path) -> Str {
  f"{checkout}/dotfiles/base/.local/bin/subagent-bridge"
}

## Runs a bridge command from the copied checkout without the caller's markers.
export proc bridge(checkout: Path, argv: List[Str], dir: Path, overlay: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([launcher(checkout), @argv], dir, overlay:, drop: [name for name in MARKERS if name not in overlay])
}

## Runs Git in root as a fixture author and returns its trimmed output.
export proc git(root: Path, argv: List[Str]) -> Result[Str, Error] {
  let ran = xsh_test.exec(["git", "-c", "user.name=t", "-c", "user.email=t@example.invalid", @argv], root, drop: MARKERS)?
  xsh_test.same_int(f"git {argv.join(" ")}: {ran.err}", ran.code, 0)?
  Ok(ran.out.trim())
}
