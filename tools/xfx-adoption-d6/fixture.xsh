##! Builds an isolated XFX/XD D6 namespace under <repo>/.work/tmp, drives one bounded worker through the
##! real usr bridge admission path with a scratch `fx` wrapper around a candidate `xfx acp` stand-in,
##! and proves the run never touches the caller's HOME or the production bridge state.

use bridge_checkout
use xsh_test

error FixtureError = Failed(message: Str)

const DIGEST = rx"(binarySha256: \x22)[0-9a-f]{64}"
const D6_DROP = [
  "OPENROUTER_API_KEY", "VERCEL_TOKEN_PASS_API_KEY", "AI_GATEWAY_API_KEY", "OPENCODE_API_KEY", "USR_CONTRIBUTOR_MODE",
  "USR_BRIDGE_OWNER_ID", "USR_BRIDGE_OWNER_GENERATION", "XFX_STATE_HOME", "XD_STATE_HOME", "XDG_RUNTIME_DIR",
]
const FX_WRAPPER = r"""#!/bin/sh
set -eu
[ -f "$HOME/.xfx-d6-namespace" ] || { printf 'fx-d6: refusing a non-namespace HOME\n' >&2; exit 78; }
case "${1-}" in
  --version) printf '%s\n' "${XFX_D6_RUNTIME_VERSION:-0.0.21}"; exit 0 ;;
  hook)
    [ "${2-}" = "trust" ] || { printf 'fx-d6: unexpected hook command\n' >&2; exit 2; }
    exit 0
    ;;
  acp)
    export XFX_STATE_HOME="${XFX_STATE_HOME:-$HOME/.local/state/xfx}"
    export XD_STATE_HOME="${XD_STATE_HOME:-$HOME/.local/state/xd}"
    case "$XFX_STATE_HOME" in "$HOME"/*) ;; *) printf 'fx-d6: XFX state outside namespace HOME\n' >&2; exit 78 ;; esac
    case "$XD_STATE_HOME" in "$HOME"/*) ;; *) printf 'fx-d6: XD state outside namespace HOME\n' >&2; exit 78 ;; esac
    exec "$HOME/.local/bin/xfx" "$@"
    ;;
  *) printf 'fx-d6: unexpected invocation: %s\n' "${1-}" >&2; exit 2 ;;
esac
"""
const FAKE_XFX = r"""#!/bin/sh
set -eu
[ -f "$HOME/.xfx-d6-namespace" ] || { printf 'fx-d6: refusing a non-namespace HOME\n' >&2; exit 78; }
[ "${1-}" = "acp" ] || { printf 'fx-d6: xfx only supports acp here\n' >&2; exit 2; }
shift
case "${XFX_STATE_HOME:?}" in "$HOME"/*) ;; *) printf 'fx-d6: XFX state outside namespace HOME\n' >&2; exit 78 ;; esac
case "${XD_STATE_HOME:?}" in "$HOME"/*) ;; *) printf 'fx-d6: XD state outside namespace HOME\n' >&2; exit 78 ;; esac
mode=$(cat "$HOME/xfx-mode" 2>/dev/null || printf 'end-turn')
log=""
provider=""
model=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --log-file) log=${2-}; shift 2 ;;
    --provider) provider=${2-}; shift 2 ;;
    --model) model=${2-}; shift 2 ;;
    --effort) shift 2 ;;
    *) shift ;;
  esac
done
[ -n "$log" ] || { printf 'fx-d6: xfx acp missing --log-file\n' >&2; exit 2; }
export FIXTURE_PROVIDER="$provider" FIXTURE_MODEL="$model"
mkdir -p "$XFX_STATE_HOME" "$XD_STATE_HOME"
printf 'acp %s\n' "$mode" > "$XFX_STATE_HOME/acp-invoked"
printf 'owner\n' > "$XD_STATE_HOME/state-marker"
exec sh "$HOME/fx-acp-fixture.sh" "$mode" "$log" "$FX_HOME"
"""

pure failed(message: Str) -> Error {
  FixtureError.Failed(message)
}

pure at(value: Any, place: List[Any]) -> Str {
  let found = json.get(value, place, null)
  if found is Str { found } else if found == null { "" } else { json.encode(found) ?? "" }
}

proc host_triple() -> Result[Str, Error] {
  let host = system.uname()?
  let machine = if host.machine in ["arm64", "aarch64"] { "aarch64" } else { "x86_64" }
  if host.sysname == "Darwin" { return Ok(f"{machine}-apple-darwin") }
  Ok(f"{machine}-unknown-linux-musl")
}

proc runtime_digest(repo: Path, triple: Str) -> Result[Str, Error] {
  for line in (repo / "bootstrap/xsh-runtime.lock").read_text()?.split("\n") {
    let fields = line.split(" ")
    if fields.len() >= 5 and fields[0] == triple { return Ok(fields[3]) }
  }
  Err(failed(f"no pinned XSH runtime for {triple} in bootstrap/xsh-runtime.lock"))
}

proc fingerprint_dir(root: Path, relative: Str) -> Result[List[Str], Error] {
  let place = if relative == "" { root } else { root / relative }
  let names = [entry.name for entry in fs.children(place)?] |> sort
  var found: List[Str] = []
  for name in names {
    let rel = if relative == "" { name } else { f"{relative}/{name}" }
    let path = root / rel
    let info = fs.stat(path, follow_symlinks: false)?
    if info.kind == "dir" {
      found += [f"{rel}/"]
      found += fingerprint_dir(root, rel)?
    } else {
      found += [f"{rel} {info.kind} {info.size} {info.mtime_ns}"]
    }
  }
  Ok(found)
}

proc fingerprint(location: Path) -> Result[List[Str], Error] {
  if !(location.exists() ?? false) { return Ok(["<absent>"]) }
  fingerprint_dir(location, "")
}

proc inside(label: Str, parent: Str, candidate: Str) -> Result[Unit, Error] {
  return Err(failed(f"{label} is outside the namespace: {candidate}")) when !candidate.starts_with(parent + "/")
  Ok()
}

proc bridge(checkout: Path, repository: Path, argv: List[Str], overlay: Map[Str], drop: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec([bridge_checkout.launcher(checkout), @argv], repository, overlay:, drop:)
}

proc wait_terminal(checkout: Path, repository: Path, id: Str, overlay: Map[Str], drop: List[Str]) -> Result[Map[Any], Error] {
  for _ in range(60) {
    let ran = bridge(checkout, repository, ["status", repository.display(), id], overlay, drop)?
    if ran.code == 0 {
      let found = json.decode(ran.out)?.require(Map[Any])?
      if at(found, ["state"]) not in ["running", "queued", "idle_or_queued"] { return Ok(found) }
    }
    time.sleep(100ms)?
  }
  Err(failed("the worker did not reach a terminal state"))
}

proc wait_receipt(record_path: Path, ns: Path) -> Result[Unit, Error] {
  for _ in range(400) {
    if record_path.exists()? {
      let record = json.read(record_path)?.require(Map[Any])?
      let output = at(record, ["execution", "run", "output"])
      if output != "" and output.starts_with(ns.display() + "/") and fp"{output}".exists()? {
        let info = fs.stat(fp"{output}", follow_symlinks: false)?
        if info.kind == "file" and info.size > 0 {
          match json.read(fp"{output}") {
            Ok(_) => return Ok()
            Err(_) => ()
          }
        }
      }
    }
    time.sleep(50ms)?
  }
  Err(failed("the supervisor did not publish its receipt within 20 seconds"))
}

proc wait_native_output(record_path: Path, ns: Path) -> Result[Str, Error] {
  for _ in range(200) {
    if record_path.exists()? {
      let record = json.read(record_path)?.require(Map[Any])?
      let output = at(record, ["execution", "run", "output"])
      if output != "" and output.starts_with(ns.display() + "/") and fp"{output}.native.json".exists()? { return Ok(output) }
    }
    time.sleep(50ms)?
  }
  Err(failed("the supervisor did not publish its native identity within 10 seconds"))
}

proc main() -> Result[Unit, Error] {
  if args.len() < 2 { return Err(failed("usage: fixture.xsh REPO NAMESPACE [end-turn|cancel]")) }
  let repo = fp"{args[0]}".resolve()?
  let scenario = if args.len() > 2 { args[2] } else { "end-turn" }
  if scenario not in ["end-turn", "cancel"] { return Err(failed(f"unsupported scenario: {scenario}")) }
  let base = repo / ".work/tmp"
  base.mkdir(parents: true)?
  let base_real = base.resolve()?
  let ns = fp"{args[1]}".resolve()?
  return Err(failed(f"namespace must be beneath {base_real.display()}/")) when !ns.display().starts_with(base_real.display() + "/")
  if [entry.name for entry in fs.children(ns)?] != [] { return Err(failed("namespace must be an empty directory")) }

  let common = bridge_checkout.git(repo, ["rev-parse", "--path-format=absolute", "--git-common-dir"])?
  let production_journal = fp"{common}".parent() / ".work/worker-bridge"
  let production_before = fingerprint(production_journal)?
  let policy_before = (repo / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex()
  let harnesses_before = (repo / "harnesses.json").read_bytes()?.sha256().hex()

  let home = ns / "home"
  let tmp = ns / "tmp"
  let inputs = ns / "input"
  let checkout = ns / "checkout"
  let repository = home / "repository"
  let work = repository / ".work/wt/lane"
  let state = repository / ".work/worker-bridge"
  let cache = ns / "cache/usr-xsh"
  let bin = home / ".local/bin"
  for directory in [
    home, tmp, inputs, checkout, repository, repository / ".work/wt", state, cache, bin,
    home / ".local/state/xfx", home / ".local/state/xd", home / ".cache",
  ] {
    directory.mkdir(parents: true)?
    directory.chmod(0o700)
  }

  (home / ".xfx-d6-namespace").write("isolated\n", mode: 0o600)?
  let mode = if scenario == "cancel" { "hold" } else { "end-turn" }
  (home / "xfx-mode").write(mode + "\n", mode: 0o600)?

  let triple = host_triple()?
  let digest = runtime_digest(repo, triple)?
  var active = env.get_or("XFX_D6_RUNTIME_CACHE", "") ?? ""
  if active == "" {
    let caller_home = env.get("HOME")?
    let xdg = env.get_or("XDG_CACHE_HOME", f"{caller_home}/.cache") ?? f"{caller_home}/.cache"
    active = f"{xdg}/usr-xsh"
  }
  let source_product = fp"{active}/{digest}"
  return Err(failed(f"pinned XSH runtime is not installed at {source_product}; run one pinned XSH command first")) when !(source_product.exists() ?? false)
  let product = cache / digest
  source_product.copy(to: product)?
  product.chmod(0o700)?

  bridge_checkout.install(repo, checkout)?
  # The fixture drives the FX route through its emulated `fx` wrapper, so it turns the FX routes on and the XFX
  # worker routes off in its isolated checkout (the branch ships xfx-worker on and fx off).
  var isolated_switches = json.read(checkout / "harnesses.json")?.require(Map[Any])?
  for name in ["fx", "fx-worker", "opencode-go", "subagent-bridge"] { isolated_switches = isolated_switches.set(name, true) }
  for name in ["xfx", "xfx-worker"] { isolated_switches = isolated_switches.set(name, false) }
  (checkout / "harnesses.json").write(json.encode(isolated_switches)?)?
  xsh_test.write_exec(bin / "fx", FX_WRAPPER)?
  xsh_test.write_exec(bin / "xfx", FAKE_XFX)?
  (repo / "tools/subagent-bridge/test/fx-acp-fixture.sh").copy(to: home / "fx-acp-fixture.sh")?
  (home / "fx-acp-fixture.sh").chmod(0o700)?
  let policy = checkout / "tools/policy/policy_data.xsh"
  policy.write(DIGEST.replace(policy.read_text()?, with: r"""${1}""" + bytes.from_text(FX_WRAPPER).sha256().hex())?)?

  let _ = bridge_checkout.git(repository, ["init", "-q", "."])?
  (repository / ".gitignore").write(".work/\n")?
  (repository / "README").write("D6 isolated fixture repository\n")?
  let _ = bridge_checkout.git(repository, ["add", "."])?
  let _ = bridge_checkout.git(repository, ["commit", "-qm", "init"])?
  let _ = bridge_checkout.git(repository, ["worktree", "add", "-qb", "lane-a", work.display()])?
  let base_revision = bridge_checkout.git(work, ["rev-parse", "HEAD"])?

  let scope: Map[Any] = {
    base_revision: base_revision, writable_paths: ["src/"], acceptance_proof: "fixture bounded worker meets its acceptance", attempt_limit: 1,
    stop_on: "scope expansion; new dependency",
  }
  let scope_path = inputs / "scope.json"
  scope_path.write(json.encode(scope)?, mode: 0o600)?
  let brief_path = inputs / "brief.txt"
  brief_path.write("D6 isolated fixture task\n", mode: 0o600)?

  var overlay: Map[Str] = {
    HOME: home.display(), TMPDIR: tmp.display(), SYNC_XSH_CACHE: cache.display(),
    XDG_CACHE_HOME: f"{home}/.cache", XDG_STATE_HOME: f"{home}/.local/state",
    USR_ADMISSION: "off", USR_BRIDGE_PARENT_ID: "xd-d6-fixture",
    PATH: f"{bin.display()}:{env.get_or("PATH", "/usr/bin:/bin") ?? "/usr/bin:/bin"}",
  }
  let drop = [name for name in [@bridge_checkout.MARKERS, @D6_DROP] if name not in overlay]

  let started = bridge(checkout, repository,
    ["start", work.display(), "Lane", "worker", scope_path.display(), brief_path.display()], overlay, drop)?
  return Err(failed(f"worker start failed ({started.code}): {started.err}")) when started.code != 0
  let admission = json.decode(started.out)?.require(Map[Any])?
  if at(admission, ["status"]) != "admitted" { return Err(failed(f"worker was not admitted: {started.out}")) }
  let id = at(admission, ["session_id"])
  let record_path = state / f"{id}.json"

  var cancel_receipt: Str = ""
  if scenario == "cancel" {
    let _ = wait_native_output(record_path, ns)?
    let cancelled = bridge(checkout, repository, ["cancel", repository.display(), id], overlay, drop)?
    return Err(failed(f"cancel failed ({cancelled.code}): {cancelled.err}")) when cancelled.code != 0
    cancel_receipt = cancelled.out.trim()
  }
  wait_receipt(record_path, ns)?

  let terminal = wait_terminal(checkout, repository, id, overlay, drop)?
  let snapshot = bridge(checkout, repository, ["status", repository.display(), id], overlay, drop)?
  return Err(failed(f"terminal status failed ({snapshot.code}): {snapshot.err}")) when snapshot.code != 0
  let final = json.read(record_path)?.require(Map[Any])?
  let output = at(final, ["execution", "run", "output"])
  let cwd = at(final, ["cwd"])
  let lease = state / f".active-worktree-{bytes.from_text(cwd).sha256().hex()}"
  let lease_released = !(lease.exists() ?? false)
  let job = json.read(fp"{output}.job.json")?.require(Map[Any])?
  let native = json.read(fp"{output}.native.json")?.require(Map[Any])?
  let receipt = json.read(fp"{output}")?.require(Map[Any])?

  inside("session worktree", home.display(), cwd)?
  inside("session output", state.display(), output)?
  inside("FX_HOME", state.display(), at(job, ["fxHome"]))?
  inside("supervisor log", state.display(), at(job, ["acp_log"]))?
  inside("candidate XFX state", home.display(), f"{home}/.local/state/xfx")?
  inside("candidate XD state", home.display(), f"{home}/.local/state/xd")?
  if !(home / ".local/state/xfx/acp-invoked").exists()? { return Err(failed("candidate XFX state was not written inside the namespace")) }
  if !(home / ".local/state/xd/state-marker").exists()? { return Err(failed("candidate XD state was not written inside the namespace")) }
  if !lease_released { return Err(failed("the ended worker retained its worktree lease")) }

  let production_after = fingerprint(production_journal)?
  if production_after != production_before { return Err(failed("the production bridge journal changed during the isolated run")) }
  if (repo / "tools/policy/policy_data.xsh").read_bytes()?.sha256().hex() != policy_before { return Err(failed("the source policy changed during the isolated run")) }
  if (repo / "harnesses.json").read_bytes()?.sha256().hex() != harnesses_before { return Err(failed("the source harnesses.json changed during the isolated run")) }

  let state_name = at(terminal, ["state"])
  if scenario == "end-turn" and state_name != "succeeded" { return Err(failed(f"expected succeeded, got {state_name}: {snapshot.out}")) }
  if scenario == "end-turn" and at(terminal, ["acceptance_claim"]) != "met" { return Err(failed(f"expected acceptance met: {snapshot.out}")) }
  if scenario == "cancel" and state_name != "cancelled" { return Err(failed(f"expected cancelled, got {state_name}: {snapshot.out}")) }
  if scenario == "end-turn" and at(receipt, ["reason"]) != "end_turn" { return Err(failed(f"expected end_turn receipt: {json.encode(receipt)?}")) }
  if scenario == "cancel" and at(receipt, ["reason"]) != "cancelled" { return Err(failed(f"expected cancelled receipt: {json.encode(receipt)?}")) }
  if at(receipt, ["termination"]) != "verified" { return Err(failed(f"unverified termination: {json.encode(receipt)?}")) }

  let cancel_value: Any = if cancel_receipt == "" { null } else { json.decode(cancel_receipt) ?? cancel_receipt }
  let wrapper_path = (bin / "fx").display()
  let candidate_path = (bin / "xfx").display()
  let summary: Map[Any] = {
    fixture: "xd-d6", scenario: scenario, status: state_name, admission_status: at(admission, ["status"]),
    session_id: id, namespace: ns.display(), home: home.display(), repository: repository.display(),
    worktree: cwd, state_directory: state.display(), record: record_path.display(),
    record_schema_version: json.get(final, ["schema_version"]) ?? null, plan_kind: at(final, ["plan", "kind"]),
    backend: at(final, ["backend"]), tier: at(final, ["tier"]), attempts: json.get(final, ["attempts"]) ?? null,
    native_session: at(native, ["session_id"]), receipt_reason: at(receipt, ["reason"]),
    receipt_termination: at(receipt, ["termination"]), lease_released: f"{lease_released}",
    cancel_receipt: cancel_value,
    wrapper: wrapper_path, wrapper_sha256: bytes.from_text(FX_WRAPPER).sha256().hex(),
    candidate: candidate_path, xfx_state_home: f"{home}/.local/state/xfx", xd_state_home: f"{home}/.local/state/xd",
    production_journal_unchanged: true, source_checkout_unchanged: true,
    harnesses_sha256: harnesses_before, policy_sha256: policy_before,
  }
  (ns / "summary.json").write(json.encode(summary, pretty: true)? + "\n", mode: 0o600)?
  print (json.encode(summary)?)
  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    io.write_stderr(f"fx-d6: {failure.message}\n")?
    exit 1
  }
}
