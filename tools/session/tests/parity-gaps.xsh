##! Check byte-for-byte report parity for the two ignored-field cases against a prechange checkout.
##!
##! Usage (macOS arm64 shown; pick the host's triple from bootstrap/xsh-runtime.lock):
##!   JAQ=/path/to/jaq sh bootstrap/xsh-run aarch64-apple-darwin bootstrap/xsh-runtime.lock \
##!     tools/session/tests/parity-gaps.xsh /path/to/checkout
##!
##! With a checkout of 7008648d as the baseline and the pinned jaq 3.1.2 executable as JAQ,
##! the witness compares this checkout's cost report with the baseline's for an invalid UTF-8
##! byte and an integer outside the signed 64-bit range in an ignored field, with the current
##! consumer running without jaq on PATH. The witness checks the jaq SHA-256 before running.

error ParityError = Failed(message: Str)

const JAQ_SHA256 = "93231fd047d59f98538095c74cb1f22bb38bf95b845275543a823c8556a22ef7"
const SINCE = "2026-12-20T00:00:00Z"
const USAGE = "usage: JAQ=/path/to/jaq parity-gaps.xsh BASELINE (a prechange checkout root)"

type Outcome = {code: Int, out: Str}

proc need(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(ParityError.Failed(detail)) when !condition
  Ok(())
}

## The repository root above this script, named by its path under tools/session/tests.
proc source_root() -> Result[Path, Error] {
  let script = module.path() ?? p"tools/session/tests/parity-gaps.xsh"
  Ok(script.parent().parent().parent().parent())
}

proc user_cache() -> Result[Str, Error] {
  let explicit = env.get_or("SYNC_XSH_CACHE", "")?
  if explicit != "" { return Ok(explicit) }
  let xdg = env.get_or("XDG_CACHE_HOME", "")?
  if xdg != "" { return Ok(f"{xdg}/usr-xsh") }
  Ok(f"{env.get_or("HOME", "")?}/.cache/usr-xsh")
}

proc run_report(checkout: Path, home: Path, cache: Str, bin: Path) -> Result[Outcome, Error] {
  let launcher = checkout / "dotfiles/base/.local/bin/session-inspect"
  let path = f"{bin.display()}:/usr/bin:/bin:/usr/sbin:/sbin"
  let ran = run.capture --text env -i HOME=$home SYNC_XSH_CACHE=$cache USR_ADMISSION=off PATH=$path sh $launcher cost pi --since $SINCE --json --home $home
  Ok(Outcome(code: ran.status.exit_code()?, out: ran.stdout))
}

proc model_of(report: Str) -> Result[Str, Error] {
  let decoded = json.decode(report)?
  let model = json.get(decoded, ["models", 0, "model"], null)
  need(model is Str, f"no model in the report: {report}")?
  Ok(model.require(Str)?)
}

proc same_report(name: Str, before: Outcome, after: Outcome) -> Result[Unit, Error] {
  need(before.code == 0, f"the baseline rejects {name} (exit {before.code})")?
  need(after.code == 0, f"the current consumer rejects {name} (exit {after.code})")?
  need(before.out == after.out, f"{name}: the current report differs from the baseline")
  Ok(())
}

proc witness() -> Result[Unit, Error] {
  let baseline = Path(args[0]).resolve()?
  let jaq = Path(env.get_or("JAQ", "")?).resolve()?
  need(jaq.read_bytes()?.sha256().hex() == JAQ_SHA256, f"{jaq.display()}: sha256 does not match the pinned jaq 3.1.2 executable")?
  let root = source_root()?
  let cache = user_cache()?
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let temp = scratch.host_path()?
  let home = temp / "home"
  let bin = temp / "bin"
  (home / ".pi/agent/sessions/p").mkdir(true)?
  bin.mkdir(true)?
  let link = bin / "jaq"
  link.symlink(to: jaq)?
  let file = home / ".pi/agent/sessions/p/case.jsonl"

  let head = b"{\"type\":\"message\",\"timestamp\":\"2026-12-21T00:00:00Z\",\"ignored\":\""
  let tail = b"\",\"message\":{\"role\":\"assistant\",\"model\":\"m\",\"usage\":{\"input\":1}}}\n"
  file.write(bytes.concat([head, b"\xff", tail]))?
  let before = run_report(baseline, home, cache, bin)?
  link.unlink()?
  let after = run_report(root, home, cache, bin)?
  same_report("invalid UTF-8 in an ignored field", before, after)?
  need(model_of(before.out)? == "m", "the baseline does not count the call")?
  link.symlink(to: jaq)?

  let oversized = b"{\"type\":\"message\",\"timestamp\":\"2026-12-21T00:00:00Z\",\"ignored\":999999999999999999999999999999999999,\"message\":{\"role\":\"assistant\",\"model\":\"m\",\"usage\":{\"input\":1}}}\n"
  file.write(oversized)?
  let before_big = run_report(baseline, home, cache, bin)?
  link.unlink()?
  let after_big = run_report(root, home, cache, bin)?
  same_report("oversized integer in an ignored field", before_big, after_big)?
  let decoded = json.decode(before_big.out)?
  let models = json.get(decoded, ["models"], null)
  need(models is List[Any] and models.require(List[Any])?.len() == 1, "the baseline does not count one model")?
  print "Pi ignored fields match the pinned baseline for invalid UTF-8 and oversized integers"
  Ok(())
}

proc entry() -> Int {
  if args.is_empty() {
    eprint $USAGE
    return 2
  }
  if env.get_or("JAQ", "")? == "" {
    eprint $USAGE
    eprint "parity-gaps: pass the pinned jaq executable as JAQ"
    return 2
  }
  match witness() {
    Ok(_) => 0
    Err(failure) => {
      eprint f"parity-gaps: {failure.message}"
      1
    }
  }
}

exit entry()
