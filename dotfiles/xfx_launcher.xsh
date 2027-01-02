##! Shared fixture for the XFX direct-API launcher tests: a scratch repository and home, a stub vault, and a stub xfx that checks the private profile and key file.

use xsh_test

## One scratch world for a launcher run.
export type Rig = {root: Path, repo: Path, home: Path, bin: Path, base: Map[Str]}

## The credential the fake vault returns.
export pure secret() -> Str {
  "sk-fixture-vault-key-not-real"
}

const vault_source = r"""#!/bin/sh
set -eu
printf '%s\n' "$*" >> "$FIXTURE_VAULT_LOG"
[ "$*" = "get CODEX_API_KEY" ] || exit 1
for name in OPENAI_API_KEY CODEX_API_KEY FX_MODEL XFX_BROKER_KEY NODE_OPTIONS; do
    eval "value=\${$name:-}"
    if [ -n "$value" ]; then
        printf 'vault inherited %s\n' "$name" >&2
        exit 9
    fi
done
if [ -n "${FIXTURE_VAULT_EXIT:-}" ]; then
    exit "$FIXTURE_VAULT_EXIT"
fi
printf '%s\n' "${FIXTURE_KEY-sk-fixture-vault-key-not-real}"
"""

const xfx_source = r"""import json, os, signal, sys
from pathlib import Path

args = sys.argv[1:]
if args == ["--version"]:
    print(os.environ.get("FIXTURE_VERSION", "0.0.21"))
    sys.exit(0)
key = os.environ.get("FIXTURE_KEY", "sk-fixture-vault-key-not-real")
home = Path(os.environ["FX_HOME"])
settings_path = home / "settings.json"
settings = json.loads(settings_path.read_text())
provider = settings["provider"]
connection = settings["providers"][provider]
key_path = Path(connection["auth"]["path"])
key_text = key_path.read_text()
profile = {
    "argv": args,
    "settings_provider": provider,
    "settings_protocol": connection["protocol"],
    "settings_base_url": connection["base_url"],
    "settings_models": list(connection["model_metadata"].keys()),
    "settings_default_model": settings["models"][provider],
    "settings_effort": settings["effort"],
    "settings_tools": settings["tools"],
    "settings_permission": settings["permission"],
    "settings_subagent": settings.get("subagent"),
    "settings_interactive": settings["interactive"],
    "key_path": str(key_path),
    "key_text": key_text,
    "key_mode": key_path.stat().st_mode & 0o777,
    "settings_mode": settings_path.stat().st_mode & 0o777,
    "home_mode": home.stat().st_mode & 0o777,
    "key_in_home": str(key_path).startswith(str(home) + "/"),
    "env": {k: v for k, v in os.environ.items() if k.startswith(("OPENAI_", "CODEX_", "PI_", "AZURE_", "FX_", "XFX_", "NODE_", "OSC"))},
    "command": args[0] if args else "",
}
Path(os.environ["FIXTURE_CAPTURE"]).write_text(json.dumps(profile))
started = os.environ.get("FIXTURE_STARTED")
if started:
    Path(started).write_text("started")
if not args:
    sys.exit(2)
if args[0] == "ask":
    mode = os.environ.get("FIXTURE_MODE", "success")
    if mode == "block":
        print("ready", flush=True)
        signal.pause()
        sys.exit(1)
    if mode == "secret":
        print(json.dumps({"final_output": "key " + key, "exit_code": 0, "usage": {"input_tokens": 1, "output_tokens": 1}}, separators=(",", ":")))
        print("stderr echoes " + key, file=sys.stderr)
        sys.exit(0)
    if mode == "error":
        print(json.dumps({"final_output": "", "exit_code": 1, "error": "provider rejected " + key, "usage": {"input_tokens": 4, "output_tokens": 2}}, separators=(",", ":")))
        sys.exit(0)
    if mode == "nonzero":
        sys.exit(7)
    if mode == "empty":
        sys.exit(0)
    print(json.dumps({"output": "Fixture completed.", "final_output": "Fixture completed.", "exit_code": 0, "model": "gpt-6.2-sol",
                      "session_id": "", "steps": 2, "usage": {"input_tokens": 100, "output_tokens": 7, "cache_read_tokens": 80, "cache_write_tokens": 0},
                      "tool_calls": []}))
    sys.exit(0)
if args[0] == "tui":
    mode = os.environ.get("FIXTURE_MODE", "success")
    if mode == "block":
        print("ready", flush=True)
        signal.pause()
        sys.exit(1)
    sys.exit(int(os.environ.get("FIXTURE_EXIT", "0")))
sys.exit(2)
"""

proc cache_root() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

proc git_in(root: Path, argv: List[Str]) -> Result[Unit, Error] {
  let result = xsh_test.exec(["git"] + argv, root)?
  xsh_test.same_int(f"git {argv.join(" ")}: {result.err}", result.code, 0)
}

## Builds the scratch repository, home, bin and environment for one test.
export proc build(root: Path) -> Result[Rig, Error] {
  let repo = root / "repo"
  let home = root / "home"
  let bin = root / "bin"
  repo.mkdir()?
  home.mkdir()?
  bin.mkdir()?
  git_in(root, ["init", "-q", repo.display()])?
  git_in(root, ["-C", repo.display(), "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-qm", "fixture"])?
  xsh_test.write_exec(bin / "vault", vault_source)?
  xsh_test.write_exec(bin / "xfx", "#!" + process.which("python3")?.display() + "\n" + xfx_source)?
  let base: Map[Str] = {
    HOME: home.display(), PATH: f"{bin}:{env.get_or("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")?}", TMPDIR: root.display(), SYNC_XSH_CACHE: cache_root(),
    XDG_STATE_HOME: f"{home}/state", XDG_DATA_HOME: f"{home}/data",
    FIXTURE_CAPTURE: f"{root}/capture.json", FIXTURE_VAULT_LOG: f"{root}/vault-call.log",
    OPENAI_API_KEY: "inherited-not-the-vault-key", CODEX_API_KEY: "inherited-code-key",
    OPENAI_BASE_URL: "https://wrong.invalid", OPENAI_PROJECT_ID: "wrong-project", PI_CODING_AGENT_DIR: f"{home}/wrong",
    FX_MODEL: "wrong-model", FX_PROVIDER: "wrong-provider", FX_HOME: f"{home}/wrong-fx", XFX_STATE_HOME: f"{home}/wrong-state",
    XFX_BROKER_KEY: "wrong-broker", NODE_OPTIONS: "--import /bad.mjs", NODE_PATH: "/wrong-modules",
  }
  Ok(Rig(root:, repo:, home:, bin:, base:))
}

## The rig's environment with extra entries added.
export pure environment(rig: Rig, extra: Map[Str] = {}) -> Map[Str] {
  var merged = rig.base
  for {key, value} in extra {
    merged[key] = value
  }
  merged
}

## Runs a launcher with the POSIX shell from the scratch repository.
export proc invoke(rig: Rig, launcher: Path, argv: List[Str], extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(["/bin/sh", launcher.display()] + argv, rig.repo, overlay: environment(rig, extra), limit: 60s)
}

## The recorded launch capture.
export proc captured(rig: Rig) -> Result[Map[Any], Error] {
  json.decode(fp"{rig.root}/capture.json".read_text()?)?.require(Map[Any])
}

## Whether the fake vault was called.
export proc vault_called(rig: Rig) -> Result[Bool, Error] {
  fp"{rig.root}/vault-call.log".exists()?
}

## Fails when the fake vault was called.
export proc no_vault(label: Str, rig: Rig) -> Result[Unit, Error] {
  xsh_test.expect(!vault_called(rig)?, f"{label}: the vault was unlocked")
  Ok(())
}

## Mode bits of a path.
export proc permissions(location: Path) -> Result[Int, Error] {
  Ok(location.metadata()?.mode % 512)
}

## Paths of the job logs under the scratch repository.
export proc logs(rig: Rig) -> Result[List[Path], Error] {
  rig.repo.glob(".work/logs/*.jsonl")
}
