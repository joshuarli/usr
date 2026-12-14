##! Shared fixture for the Pi OpenAI launcher tests: a scratch repository and home, a verified runtime release and fake vault and node programs.
use xsh_test

## One scratch world for a launcher run.
export type Rig = {root: Path, repo: Path, home: Path, bin: Path, runtime: Path, python: Str, base: Map[Str]}

## The credential the fake vault returns.
export pure secret() -> Str {
  "sk-fixture-vault-key-not-real"
}

const vault_source = r"""
import json
import os
import sys
from pathlib import Path

Path(os.environ["FIXTURE_VAULT_CALL"]).write_text(json.dumps(sys.argv[1:]))
assert sys.argv[1:] == ["get", "CODEX_API_KEY"]
assert "OPENAI_API_KEY" not in os.environ
assert "CODEX_API_KEY" not in os.environ
if os.environ.get("FIXTURE_REQUIRE_TTY") == "1":
    with open("/dev/tty", "rb") as tty:
        assert os.tcgetpgrp(tty.fileno()) == os.getpgrp()
if os.environ.get("FIXTURE_VAULT_EXIT"):
    sys.exit(int(os.environ["FIXTURE_VAULT_EXIT"]))
print(os.environ.get("FIXTURE_KEY", "sk-fixture-vault-key-not-real"))
"""
const pin_template = r"""{"schema": 1, "release_url": "https://example.invalid/release", "builder_revision": "BUILDER", "profile": "headless-usr", "version": "VERSION", "provenance_sha256": "PROVENANCE", "targets": {"TARGET": {"archive": "pi-headless-usr-VERSION-TRIPLE.tar.xz", "sha256": "ARCHIVE", "bytes": 1}}}"""

const receipt_template = r"""{"pin": PIN, "target": "TARGET", "files": {"fixture": {"sha256": "DIGEST", "mode": 420}}}"""

proc cache_root() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

pure repeated(character: Str, count: Int) -> Str {
  [character for _ in range(count)].join("")
}

type RuntimePin = {version: Str}

## The version the repository pins for the Pi runtime; the rig's fake release carries it.
export proc pin_version() -> Result[Str, Error] {
  Ok(json.decode(fp"{p".".resolve()?}/tools/pi/runtime.pin.json".read_text()?)?.require(RuntimePin)?.version)
}

proc platform() -> Result[List[Str], Error] {
  let kernel = run.text uname -s
  let machine = run.text uname -m
  match [kernel.trim(), machine.trim()] {
    ["Darwin", "arm64"] => Ok(["darwin-arm64", "aarch64-apple-darwin"])
    ["Linux", "x86_64"] => Ok(["linux-x64", "x86_64-unknown-linux-musl"])
    ["Linux", "aarch64"] => Ok(["linux-arm64", "aarch64-unknown-linux-musl"])
    else => Err(xsh_test.TestError.Failed(f"unsupported host {kernel.trim()} {machine.trim()}"))
  }
}

## Writes an executable Python program named name into the rig's bin directory.
export proc stub(rig: Rig, name: Str, body: Str) -> Result[Unit, Error] {
  xsh_test.write_exec(fp"{rig.bin}/{name}", f"#!{rig.python}\n" + body)
}

proc git_in(root: Path, argv: List[Str]) -> Result[Unit, Error] {
  let result = xsh_test.exec(["git"] + argv, root)?
  xsh_test.same_int(f"git {argv.join(" ")}: {result.err}", result.code, 0)
}

## Builds the rig under root with the given fake node program.
export proc build(root: Path, node_source: Str) -> Result[Rig, Error] {
  let repo = fp"{root}/repo"
  let home = fp"{root}/home"
  let bin = fp"{root}/bin"
  repo.mkdir()?
  home.mkdir()?
  bin.mkdir()?
  git_in(root, ["init", "-q", repo.display()])?
  git_in(root, ["-C", repo.display(), "-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid", "commit", "--allow-empty", "-qm", "fixture"])?
  let python = process.which("python3")?.display()
  let base: Map[Str] = {
    HOME: home.display(), PATH: f"{bin}:{env.get_or("PATH", "/usr/bin:/bin")?}", XDG_DATA_HOME: f"{home}/data", TMPDIR: root.display(), SYNC_XSH_CACHE: cache_root(),
    OPENAI_API_KEY: "inherited-not-the-vault-key", CODEX_API_KEY: "inherited-code-key", OPENAI_BASE_URL: "https://wrong.invalid",
    OPENAI_PROJECT_ID: "wrong-project", OPENAI_ORG_ID: "wrong-organization", OPENAI_IDENTITY_TOKEN_FILE: "/bad-token",
    PI_CODING_AGENT_DIR: f"{home}/wrong-agent", PI_SUBAGENT_DEPTH: "9", PI_SUBAGENTS_EXTRA_AGENT_DIRS: "/wrong-agents",
    NODE_OPTIONS: "--import /bad.mjs", NODE_PATH: "/wrong-modules", FIXTURE_CAPTURE: f"{root}/capture.json",
    FIXTURE_VAULT_CALL: f"{root}/vault-call.json", FIXTURE_CHILD_STOPPED: f"{root}/child-stopped",
    FIXTURE_DESCENDANT_STOPPED: f"{root}/descendant-stopped", USR_PI_RUNTIME_PIN: f"{root}/pin.json",
  }
  let layout = platform()?
  let version = pin_version()?
  let pin = pin_template.replace("VERSION", with: version).replace("BUILDER", with: repeated("b", 40)).replace("PROVENANCE", with: repeated("c", 64))
                        .replace("TARGET", with: layout[0]).replace("TRIPLE", with: layout[1]).replace("ARCHIVE", with: repeated("a", 64))
  fp"{root}/pin.json".write(pin)?
  let prefix = fp"{home}/data/pi-runtime"
  let runtime = fp"{prefix}/releases/{repeated("a", 64)}"
  runtime.mkdir(parents: true)?
  let content = "verified content"
  fp"{runtime}/fixture".write(content, mode: 0o644)?
  let digest = bytes.from_text(content).sha256().hex()
  fp"{runtime}/.usr-pi-release.json".write(receipt_template.replace("TARGET", with: layout[0]).replace("DIGEST", with: digest).replace("PIN", with: pin))?
  fp"{prefix}/current".symlink(to: Path(f"releases/{repeated("a", 64)}"))?
  let rig = Rig(root: root, repo: repo, home: home, bin: bin, runtime: runtime, python: python, base: base)
  stub(rig, "node", node_source)?
  stub(rig, "vault", vault_source)?
  Ok(rig)
}

## The rig's environment with extra entries added.
export pure environment(rig: Rig, extra: Map[Str] = {}) -> Map[Str] {
  var merged = rig.base
  for {key, value} in extra {
    merged[key] = value
  }
  merged
}

## Runs the launcher with the POSIX shell, from the scratch repository.
export proc invoke(rig: Rig, launcher: Path, argv: List[Str], extra: Map[Str] = {}) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(["/bin/sh", launcher.display()] + argv, rig.repo, overlay: environment(rig, extra), limit: 60s)
}

## Paths of the job logs under the scratch repository.
export proc logs(rig: Rig) -> Result[List[Path], Error] {
  rig.repo.glob(".work/logs/*.jsonl")
}

## Mode bits of a path.
export proc permissions(location: Path) -> Result[Int, Error] {
  Ok(location.metadata()?.mode % 512)
}
