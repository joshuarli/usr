use score

const BASE = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const HEAD = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const HASH = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
const OTHER = "ffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffffff"

type Row = {profile: Str, id: Str, reference: Str, expected: Str, observed: Str, artifact: Str, outcome: Str, reason: Str, applicable: Bool}

pure row(id: Str, outcome: Str, artifact = HASH, applicable = true, observed = "ok") -> Row {
  {profile: "cli", id, reference: HASH, expected: "ok", observed, artifact, outcome, reason: "fixture", applicable}
}

proc save(file: Path, revision: Str, cases: List[Row], version = 1, evaluator = HASH, corpus = HASH) {
  file.write(json.encode({version, evaluator, corpus, subject: revision, cases})?)
}

tempdir dir {
  let accepted = dir / "accepted.json"
  let candidate = dir / "candidate.json"
  let pass = row("version", "native")
  let pending = row("ask", "untested", artifact: "")
  let gained = row("ask", "native")
  save(accepted, BASE, [row("version", "untested", artifact: ""), pending])
  save(candidate, HEAD, [gained, pass])
  assert score.compare(accepted, BASE, candidate, HEAD)?.gained == ["cli:ask", "cli:version"]
  save(accepted, BASE, [pass, pending])
  save(candidate, HEAD, [gained, pass])
  let xsh = applet.current_exe()?
  let compare = p"tools/hillclimb/compare.xsh"
  let full = run.capture --text $xsh $compare -- $accepted $BASE $candidate $HEAD --qualify
  assert full.status.ok
  let delta = score.compare(accepted, BASE, candidate, HEAD)?
  assert full.stdout.trim() == json.encode(delta)?
  save(candidate, HEAD, [pending, pass])
  let partial = run.capture --text $xsh $compare -- $accepted $BASE $candidate $HEAD --qualify
  assert partial.status.exit_code()? == 1
  assert delta.required == 2 and delta.native == 2 and delta.gained == ["cli:ask"] and delta.remaining.is_empty()
  assert score.compare(accepted, BASE, candidate, BASE) is Err(_)
  for status in ["incorrect", "delegated", "blocked", "unsupported", "untested", "reference_failure"] {
    save(candidate, HEAD, [pass, row("ask", status)])
    let unchanged = score.compare(accepted, BASE, candidate, HEAD)?
    assert unchanged.native == 1 and unchanged.remaining == ["cli:ask"] and unchanged.gained.is_empty()
  }
  for invalid in [
    [pass], [pass, pass], [pass, row("other", "native")], [row("version", "incorrect"), gained],
    [pass, row("ask", "native", artifact: OTHER)], [pass, row("ask", "native", observed: "rejected")],
    [pass, row("ask", "excluded", applicable: false)], [pass, row("ask", "unknown")],
  ] {
    save(candidate, HEAD, invalid)
    assert score.compare(accepted, BASE, candidate, HEAD) is Err(_)
  }
  save(candidate, HEAD, [pass, gained], version: 2)
  assert score.compare(accepted, BASE, candidate, HEAD) is Err(_)
  save(candidate, HEAD, [pass, gained], evaluator: OTHER)
  assert score.compare(accepted, BASE, candidate, HEAD) is Err(_)
  save(candidate, HEAD, [pass, gained], corpus: OTHER)
  assert score.compare(accepted, BASE, candidate, HEAD) is Err(_)
  save(accepted, BASE, [])
  save(candidate, HEAD, [])
  assert score.compare(accepted, BASE, candidate, HEAD) is Err(_)
}
