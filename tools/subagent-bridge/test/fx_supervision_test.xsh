use fx_supervision as fx

proc expect(condition: Bool, message: Str) -> Result[Unit, Error] {
  if condition { Ok() } else { fail message }
}

proc main() -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { let _ = scratch.close() }
  let root = scratch.host_path()?
  let session = root / "session"
  session.mkdir()?
  let log = session / "log.jsonl"
  let failed = "{\"v\":1,\"seq\":2,\"ts\":1798000000000,\"type\":\"model_call\",\"data\":{\"outcome\":\"failed\",\"failure\":\"quota_exhausted\",\"retry_after_s\":60}}\n"
  log.write(failed)?
  var watch = fx.exhaustion_watcher(fx.ExhaustionWatch(dir: root.display(), retry_after_seconds: 5))?
  let completed = "{\"v\":1,\"seq\":3,\"ts\":1798100000000,\"type\":\"model_call\",\"data\":{\"outcome\":\"completed\"}}\n"
  log.write(log.read_text()? + completed)?
  let hit = fx.exhaustion_hit(watch)?
  watch = hit.watcher
  expect(hit.spent == null, "a baselined quota failure must not count as a hit")?
  let ended = fx.exhaustion_ended(watch)?
  watch = ended.watcher
  expect(ended.spent == null, "a baselined quota failure must not fail a later completion")?
  log.write(log.read_text()? + "{\"v\":1,\"seq\":4,\"ts\":1798200000000,\"type\":\"model_call\",\"data\":{\"outcome\":\"failed\",\"failure\":\"quota_exhausted\",\"retry_after_s\":60}}\n")?
  let ended2 = fx.exhaustion_ended(watch)?
  let spent = ended2.spent ?? fx.Exhaustion(resets_at: null)
  expect(spent.resets_at == "2026-12-25T12:01:00.000Z", "a later turn quota failure must report its reset time")?
  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"fx_supervision_test: {failure.message}"
    exit 1
  }
}
