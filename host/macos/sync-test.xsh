error SyncTestError = Failed

proc expect(condition: Bool, detail: Str) -> Result[Unit, Error] {
  return Err(SyncTestError.Failed(detail)) when !condition
  Ok()
}

proc run_suite(root: Path) -> Result[Unit, Error] {
  let planner = fp"{root}/tools/sync/sync_host.xsh".read_text()?
  let setup = fp"{root}/host/macos/setup-macos".read_text()?

  expect("fp\"{context.root}/host/macos/setup-macos\".display(), \"brew\", \"packages\"" in planner, "the macOS sync planner does not run only the brew and packages setup steps")?
  expect(!("\"brew\", \"packages\", \"dns\"" in planner), "macOS sync applies the DNS configuration")?
  print "ok: macos sync does not apply dns configuration"

  expect("dns)        step_dns ;;" in setup, "DNS is not an explicit setup step")?
  print "ok: dns remains an explicit setup step"

  expect("set -- brew packages touchid posix-sh dns" in setup, "the default setup sequence changed")?
  expect("tailscale)  step_tailscale ;;" in setup, "Tailscale SSH is not an explicit setup step")?
  print "ok: tailscale ssh remains an explicit setup step"

  expect("sudo-cache) step_sudo_cache ;;" in setup, "sudo-cache is not an explicit setup step")?
  expect("Defaults:%s timestamp_timeout=%s, timestamp_type=global" in setup, "sudo-cache does not set a shared credential cache")?
  print "ok: sudo-cache remains an explicit setup step"
  Ok()
}

match run_suite(Path(args[0])) {
  Ok(_) => exit 0
  Err(failure) => {
    eprint f"FAIL: {failure.message}"
    exit 1
  }
}
