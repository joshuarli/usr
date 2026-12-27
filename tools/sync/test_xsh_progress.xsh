##! Check that a worker's download notice reaches the caller before the worker returns.
use sync_locked
use xsh_prepared as xp

if args.len() == 1 {
  let output = Path(args[0])
  let site = sync_locked.site(p".", p"lock", "linux", p"ownership")?
  let visible = ["one", "two"] |> par-map(jobs: 2) { |name|
    sync_locked.fetching(site, name)
    name in (output.read_text() ?? "")
  } |> collect()
  exit 1 when false in visible
  exit 0
}

let scratch = fs.tempdir()?
defer { scratch.close()? }
let exe = xp.runtime()?.exe
for mode in ["", "json"] {
  let output = fp"{scratch.host_path()?}/progress"
  let argv = [exe, f"{xp.source()?}/test_xsh_progress.xsh", "--", output.display()]
  let status = process.run(process.command_argv(exe, argv, env: {SYNC_JSON_PROGRESS: mode, DL_COLOR: "never"},
                       stdout: if mode == "" { output } else { p"/dev/null" }, stderr: if mode == "" { p"/dev/null" } else { output }))?
  xp.expect(status.exited_with(0), f"buffered worker progress ({mode})")?
}
