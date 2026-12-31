##! Build the Darwin hook on Linux ARM64 and run the unchanged test binary inside Darling.

let launcher = args[0]
let tools = fp"{launcher}".parent().parent() / "toolchain"
# The action exports the toolchain on GITHUB_PATH for the following step.
if args.len() == 2 and args[1] == "setup" {
  run sh $tools/setup_cross.sh
  exit 0
}
let guest = fp"{e"HOME" ?? ""}/.s/hook"
let target = "aarch64-apple-darwin"
run mkdir -p $guest
run zig cc -target aarch64-macos.27.0 $tools/../qualification/usr/guest_shell.c -o $guest/shell
run sh bootstrap/xsh-run aarch64-unknown-linux-musl bootstrap/xsh-runtime.lock tools/usr-hook/notices.xsh --check
let linker = f"CARGO_TARGET_AARCH64_APPLE_DARWIN_LINKER={tools}/zigcc"
cd (p"tools/usr-hook") {
  let messages = run.text env $linker cargo test --locked --release --target $target --target-dir ../../target --no-run --message-format=json-render-diagnostics
  var binaries: List[Str] = []
  for line in messages.lines() {
    let artifact = json.decode(line)?.require(Map[Any])?
    if let Ok(path) = artifact.get("executable") {
      if let Ok(binary) = path.require(Str) { binaries = binaries + [binary] }
    }
  }
  if binaries.len() != 1 { exit 1 }
  let binary = binaries[0]
  run cp $binary $guest/tests
  run env $linker cargo build --locked --release --target $target --target-dir ../../target --bin usr-hook
}?
run cp target/$target/release/usr-hook $guest/usr-hook

# The headless guest lacks a login session's user processes. Give ps and
# proc_pidinfo real same-user children to inspect across both snapshots.
let session = r"""
set -eu
children=""
trap 'kill $children 2>/dev/null || :; wait' EXIT
for n in 1 2 3 4; do
  /bin/sleep 320 &
  children="$children $!"
done
ps -axo pid=,ppid=,uid=,comm=
./tests --test-threads=1
"""
cd (guest) {
  run $launcher run --timeout 300 -- ./shell -c $session
  let version = run.text $launcher run --timeout 60 -- ./usr-hook --version
  if !rx"^usr-hook [0-9]".matches(version) { exit 1 }
  print $version
}?
