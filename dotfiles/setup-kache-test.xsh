use xsh_test

type Rig = {root: Path, home: Path, fixture: Path, fakes: Path, cargo_bin: Path, base: Map[Str]}
type Outcome = {out: Str, runs: List[Str]}
type Replacement = {original: Str, expected: Str}

let source = p".".resolve()?
let script = fp"{source}/dotfiles/base/.local/bin/setup-kache"
let python = process.which("python3")?
let tag = "release-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
let triple = "x86_64-unknown-linux-musl-static"
let fake_kache = r"""#!/bin/sh
case "$1" in
    --version) echo "kache 9.9.9" ;;
    doctor) echo '{"issues": 0}'; echo "doctor:${RUSTUP_TOOLCHAIN-}" >> "$FIXTURE/toolchains" ;;
esac
"""
# A kache whose daemon runs the program of the time in $FIXTURE/running, as long as that file is there.
let fake_kache_with_daemon = r"""#!/bin/sh
engine=${0%/*}/kache-engine
case "$1 $2" in
    "--version ") echo "kache 9.9.9" ;;
    "doctor --json") echo '{"issues": 0}' ;;
    "daemon status")
        installed=$(stat -c %Y "$engine" 2>/dev/null || stat -f %m "$engine")
        running=$(cat "$FIXTURE/running" 2>/dev/null) || running=null
        printf '{\n  "version": "9.9.9",\n  "epoch": %s,\n  "daemon_version": "9.9.9",\n  "daemon_epoch": %s,\n  "socket": "/home/x/.cache/kache/daemon.sock"\n}\n' "$installed" "$running" ;;
    "daemon restart")
        echo restart >> "$FIXTURE/daemon-log"
        [ ! -f "$FIXTURE/stuck" ] || { echo "still draining" >&2; exit 1; }
        stat -c %Y "$engine" > "$FIXTURE/running" 2>/dev/null || stat -f %m "$engine" > "$FIXTURE/running" ;;
esac
"""
# The sockets of the host: the daemon's own, one of another daemon, and that of a compile for as many calls as $FIXTURE/busy says.
let fake_sockets = r"""#!/bin/sh
case "${0##*/} $*" in
    "cat /proc/net/unix") line='0000000000000000: 00000003 00000000 00000000 0001 03 4242 ' ;;
    "lsof -n -P -U -F n") echo p701; line=n ;;
    cat*) exec /bin/cat "$@" ;;
    *) exit 1 ;;
esac
[ ! -f "$FIXTURE/unknown" ] || exit 1
busy=$(/bin/cat "$FIXTURE/busy" 2>/dev/null) || busy=0
echo "$line/home/x/other/daemon.sock"
echo "$line/home/x/.cache/kache/daemon.sock"
echo "$line/home/x/.cache/kache/daemon.sock.old"
if [ "$busy" -gt 0 ]; then
    echo $((busy - 1)) > "$FIXTURE/busy"
    echo busy >> "$FIXTURE/daemon-log"
    echo "$line/home/x/.cache/kache/daemon.sock"
else
    echo idle >> "$FIXTURE/daemon-log"
fi
"""
let fake_curl = r"""#!/bin/sh
out=
auth=
report=
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift 2 ;;
        -w) report=$2; shift 2 ;;
        --header|-H) auth=$2; shift 2 ;;
        -*) shift ;;
        *) url=$1; shift ;;
    esac
done
echo "$url" >> "$FIXTURE/requests"
echo "$url ${auth:-none}" >> "$FIXTURE/headers"
case "$url" in
    */releases.atom) cat "$FIXTURE/releases.atom" ;;
    *) cp "$FIXTURE/assets/${url##*/}" "$out" ;;
esac
"""
# Serves releases.atom plus each release's files from $FIXTURE/releases/TAG; a missing file fails like a 404.
let fake_release_curl = r"""#!/bin/sh
out=
auth=
report=
while [ $# -gt 0 ]; do
    case "$1" in
        -o) out=$2; shift 2 ;;
        -w) report=$2; shift 2 ;;
        --header|-H) auth=$2; shift 2 ;;
        -*) shift ;;
        *) url=$1; shift ;;
    esac
done
echo "$url" >> "$FIXTURE/requests"
echo "$url ${auth:-none}" >> "$FIXTURE/headers"
case "$url" in
    */releases.atom) cat "$FIXTURE/releases.atom" ;;
    */releases/download/*)
        release=${url%/*}
        release=${release##*/}
        status=200
        [ -e "$FIXTURE/releases/$release/${url##*/}" ] || status=404
        [ ! -e "$FIXTURE/releases/$release/busy" ] || status=429
        [ -z "$report" ] || printf '%s' "$status"
        [ "$status" = 200 ] || exit 22
        cp "$FIXTURE/releases/$release/${url##*/}" "$out" ;;
    *) exit 22 ;;
esac
"""
let fake_rustup = r"""#!/bin/sh
case "$1" in
    toolchain) echo "nightly-2026-09-15-host" ;;
    run) RUSTUP_TOOLCHAIN=$2; export RUSTUP_TOOLCHAIN; shift 2; exec "$@" ;;
esac
"""
let fake_uname = r"""#!/bin/sh
case "$1" in
    -s) echo Linux ;;
    -m) echo x86_64 ;;
esac
"""
let fake_cargo = r"""#!/bin/sh
if [ "$1" = build ]; then
    echo "probe:${RUSTUP_TOOLCHAIN-}" >> "$FIXTURE/toolchains"
    mkdir -p target/debug
    printf '#!/bin/sh\n' > target/debug/kache_probe
    chmod +x target/debug/kache_probe
fi
"""
let fake_rustc = "#!/bin/sh\necho 'host: x86_64-unknown-linux-musl'\n"
let counting_version = r"""case "$0" in */cargo) exit 0 ;; esac; n=0; [ ! -f "$FIXTURE/version-count" ] || n=$(cat "$FIXTURE/version-count"); n=$((n + 1)); echo "$n" > "$FIXTURE/version-count"; echo "kache 9.9.9"; [ "$n" -ne FAILING ] ;;"""
let archive_builder = r"""
import io, json, sys, tarfile, zipfile
spec = json.loads(sys.argv[1])
data = spec["content"].encode()
buffer = io.BytesIO()
if spec["kind"] == "zip":
    with zipfile.ZipFile(buffer, "w") as archive:
        if spec["executable"]:
            info = zipfile.ZipInfo(spec["member"])
            info.external_attr = 0o755 << 16
            archive.writestr(info, data)
        else:
            archive.writestr(spec["member"], data)
else:
    with tarfile.open(fileobj=buffer, mode="w:xz") as archive:
        info = tarfile.TarInfo(spec["member"])
        info.mode, info.size = 0o755, len(data)
        archive.addfile(info, io.BytesIO(data))
open(spec["dest"], "wb").write(buffer.getvalue())
"""

pure env_argv(vars: Map[Str]) -> List[Str] {
  ["/usr/bin/env", "-i"] + [f"{key}={value}" for {key, value} in vars]
}

pure with_vars(vars: Map[Str], extra: Map[Str]) -> Map[Str] {
  var all = vars
  for {key, value} in extra {
    all[key] = value
  }
  all
}

proc shell(command: Str, dir: Path = source) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(["sh", "-c", command], dir)
}

proc make_archive(dest: Path, kind: Str, member: Str, content: Str, executable: Bool) -> Result[Unit, Error] {
  let spec: Map[Any] = {kind: kind, dest: dest.display(), member: member, content: content, executable: executable}
  let built = xsh_test.exec([python.display(), "-I", "-c", archive_builder, json.encode(spec)?], source)?
  xsh_test.same_int(built.err, built.code, 0)
}

proc digest(location: Path) -> Result[Str, Error] {
  Ok(location.read_bytes()?.sha256().hex())
}

proc replace_first_asset(rig: Rig, kind: Str, content: Str, executable: Bool) -> Result[Unit, Error] {
  let member = f"kache-{triple}"
  let asset = f"{member}.{kind}"
  make_archive(fp"{rig.fixture}/assets/{asset}", kind, member, content, executable)?
  let sums = fp"{rig.fixture}/assets/SHA256SUMS"
  let lines = sums.read_text()?.lines()
  let line = f"{digest(fp"{rig.fixture}/assets/{asset}")?}  {asset}"
  sums.write(([line] + lines[1..lines.len()]).join("\n") + "\n")?
  Ok()
}

proc build(root: Path) -> Result[Rig, Error] {
  let home = fp"{root}/home"
  let fixture = fp"{root}/fixture"
  let fakes = fp"{root}/bin"
  home.mkdir(parents: true)?
  fp"{fixture}/assets".mkdir(parents: true)?
  fakes.mkdir(parents: true)?
  xsh_test.write_exec(fp"{fakes}/curl", fake_curl)?
  xsh_test.write_exec(fp"{fakes}/rustup", fake_rustup)?
  xsh_test.write_exec(fp"{fakes}/cargo", fake_cargo)?
  xsh_test.write_exec(fp"{fakes}/uname", fake_uname)?
  xsh_test.write_exec(fp"{fakes}/rustc", fake_rustc)?
  var sums = ""
  for name in ["kache", "kache-engine"] {
    let member = f"{name}-{triple}"
    make_archive(fp"{fixture}/assets/{member}.zip", "zip", member, fake_kache + f"# {name}\n", true)?
    sums = sums + f"{digest(fp"{fixture}/assets/{member}.zip")?}  {member}.zip\n"
  }
  fp"{fixture}/assets/SHA256SUMS".write(sums)?
  let base: Map[Str] = {HOME: home.display(), PATH: f"{home}/.cargo/bin:{fakes}:/usr/bin:/bin:/usr/sbin:/sbin", TMPDIR: root.display(), FIXTURE: fixture.display()}
  Ok(Rig(root: root, home: home, fixture: fixture, fakes: fakes, cargo_bin: fp"{home}/.cargo/bin", base: base))
}

proc run_script(rig: Rig, args: List[Str], extra: Map[Str] = {}, dir: Path = source) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(env_argv(with_vars(rig.base, extra)) + ["sh", script.display()] + args, dir, limit: 30s)
}

proc fake(rig: Rig, name: Str, body: Str) -> Result[Unit, Error] {
  xsh_test.write_exec(fp"{rig.fakes}/{name}", body)
}

proc not_ready(label: Str, result: xsh_test.Run) -> Result[Unit, Error] {
  xsh_test.expect(result.code != 0, f"{label}: expected a failure")?
  xsh_test.lacks(label, result.out, "ready, verified")
}

proc run_in(rig: Rig, cwd: Path, args: List[Str] = [], extra: Map[Str] = {}) -> Result[Outcome, Error] {
  let toolchains = fp"{rig.fixture}/toolchains"
  if toolchains.exists()? { toolchains.remove()? }
  let result = run_script(rig, ["--version", tag] + args, extra, dir: cwd)?
  xsh_test.same_int(result.err, result.code, 0)?
  Ok(Outcome(out: result.out, runs: [line for line in toolchains.read_text()?.lines() if !line.is_empty()]))
}

proc checkout(rig: Rig, body: Str, pinned: Bool) -> Result[Path, Error] {
  let root = fp"{rig.root}/checkout"
  fp"{root}/src".mkdir(parents: true)?
  if pinned { fp"{root}/rust-toolchain.toml".write(body)? }
  Ok(fp"{root}/src")
}

proc same_words(label: Str, got: List[Str], want: List[Str]) -> Result[Unit, Error] {
  xsh_test.expect(got == want, f"{label}: expected {json.encode(want)?}, got {json.encode(got)?}")
}

proc distinct(runs: List[Str]) -> List[Str] {
  var seen: List[Str] = []
  for entry in runs {
    if entry not in seen { seen = seen + [entry] }
  }
  seen
}

proc verifies_under_the_channel_the_checkout_pins(rig: Rig) -> Result[Unit, Error] {
  let cwd = checkout(rig, "[toolchain]\nchannel = \"nightly-2026-10-20\" # pinned\ncomponents = [\"rust-src\"]\n", true)?
  let outcome = run_in(rig, cwd)?
  xsh_test.has("stdout", outcome.out, "verified under nightly-2026-10-20")?
  same_words("runs", outcome.runs, ["doctor:nightly-2026-10-20", "doctor:nightly-2026-10-20", "probe:nightly-2026-10-20"])
}

proc pin_in_single_quotes_is_read(rig: Rig) -> Result[Unit, Error] {
  let cwd = checkout(rig, "[toolchain]\nchannel = 'nightly-2026-10-21'\n", true)?
  xsh_test.has("stdout", run_in(rig, cwd)?.out, "verified under nightly-2026-10-21")
}

proc explicit_toolchain_beats_the_checkout_pin(rig: Rig) -> Result[Unit, Error] {
  let cwd = checkout(rig, "[toolchain]\nchannel = \"nightly-2026-10-20\"\n", true)?
  let flagged = run_in(rig, cwd, ["--nightly", "nightly-2026-08-01"])?
  xsh_test.has("stdout", flagged.out, "verified under nightly-2026-08-01")?
  same_words("flagged runs", distinct(flagged.runs), ["doctor:nightly-2026-08-01", "probe:nightly-2026-08-01"])?
  xsh_test.has("stdout", run_in(rig, cwd, [], xsh_test.single("KACHE_NIGHTLY", "nightly-2026-08-02"))?.out, "verified under nightly-2026-08-02")
}

proc default_nightly_flag_ignores_the_checkout_pin(rig: Rig) -> Result[Unit, Error] {
  let cwd = checkout(rig, "[toolchain]\nchannel = \"nightly-2026-10-20\"\n", true)?
  let flagged = run_in(rig, cwd, ["--nightly", "default"])?
  xsh_test.has("stdout", flagged.out, "verified under nightly-2026-11-09")?
  same_words("runs", distinct(flagged.runs), ["doctor:nightly-2026-11-09", "probe:nightly-2026-11-09"])
}

proc default_is_the_current_pin_without_a_checkout_pin(rig: Rig) -> Result[Unit, Error] {
  let cwd = checkout(rig, "", false)?
  let outcome = run_in(rig, cwd)?
  xsh_test.has("stdout", outcome.out, "verified under nightly-2026-11-09")?
  same_words("runs", distinct(outcome.runs), ["doctor:nightly-2026-11-09", "probe:nightly-2026-11-09"])
}

proc failed_release_feed_is_not_accepted(rig: Rig) -> Result[Unit, Error] {
  fake(rig, "curl", "#!/bin/sh\nprintf \"<entry><updated>2026</updated><link href=\\\"x/releases/tag/release-a\\\" /></entry>\\n\"\nexit 47\n")?
  not_ready("release feed", run_script(rig, [])?)
}

proc failed_installed_version_does_not_publish_record(rig: Rig) -> Result[Unit, Error] {
  replace_first_asset(rig, "zip", fake_kache.replace("echo \"kache 9.9.9\" ;;", with: "echo \"kache 9.9.9\"; exit 47 ;;"), false)?
  let result = run_script(rig, ["--version", tag])?
  not_ready("installed version", result)?
  xsh_test.expect(!fp"{rig.cargo_bin}/.kache-release".exists()?, "the record was published")
}

proc failed_later_version_calls_stop_setup(rig: Rig) -> Result[Unit, Error] {
  for failing in ["2", "3"] {
    let count = fp"{rig.fixture}/version-count"
    if count.exists()? { count.remove()? }
    replace_first_asset(rig, "zip", fake_kache.replace("echo \"kache 9.9.9\" ;;", with: counting_version.replace("FAILING", with: failing)), false)?
    let result = run_script(rig, ["--version", tag, "--force"])?
    not_ready(f"failing call {failing}", result)?
    if failing == "2" {
      xsh_test.expect(!fp"{rig.cargo_bin}/.kache-release".exists()?, "the record was published")?
    }
  }
  Ok()
}

proc failed_key_insertion_stops_setup(rig: Rig) -> Result[Unit, Error] {
  fake(rig, "awk", "#!/bin/sh\ncase \"$2\" in line=rustdoc*) exit 47 ;; esac\nexec /usr/bin/awk \"$@\"\n")?
  not_ready("key insertion", run_script(rig, ["--version", tag])?)
}

proc failed_version_does_not_remove_binary(rig: Rig) -> Result[Unit, Error] {
  rig.cargo_bin.mkdir(parents: true)?
  for name in ["kache", "kache-engine"] {
    let binary = fp"{rig.cargo_bin}/{name}"
    xsh_test.write_exec(binary, "#!/bin/sh\n[ \"$1\" != --version ] || { echo \"kache fake\"; exit 1; }\n")?
    let result = run_script(rig, ["uninstall"])?
    xsh_test.expect(result.code != 0, f"{name}: uninstall succeeded")?
    xsh_test.expect(binary.exists()?, f"{name} was removed")?
    xsh_test.lacks(name, result.out, "uninstalled.")?
    binary.remove()?
  }
  Ok()
}

proc failed_checksum_does_not_publish_record(rig: Rig) -> Result[Unit, Error] {
  var checksum = ""
  for directory in ["/usr/bin", "/bin", "/usr/sbin", "/sbin"] {
    if checksum.is_empty() and fp"{directory}/sha256sum".exists()? { checksum = f"{directory}/sha256sum" }
  }
  xsh_test.expect(!checksum.is_empty(), "sha256sum is required for the checksum fixture")?
  fake(rig, "sha256sum", "#!/bin/sh\ncase \"$*\" in *unpack*|*/bin/kache*) exit 1 ;; esac\nexec '" + checksum + "' \"$@\"\n")?
  let result = run_script(rig, ["--version", tag])?
  not_ready("checksum", result)?
  xsh_test.expect(!fp"{rig.cargo_bin}/.kache-release".exists()?, "the record was published")
}

proc failed_strip_preserves_config_and_reports_failure(rig: Rig) -> Result[Unit, Error] {
  let config = fp"{rig.home}/.cargo/config.toml"
  config.parent().mkdir(parents: true)?
  let original = "[profile.release]\nopt-level = 3\n[build]\nrustc-wrapper = \"kache\"\n"
  config.write(original)?
  fake(rig, "awk", "#!/bin/sh\nexit 2\n")?
  let result = run_script(rig, ["uninstall"])?
  xsh_test.expect(result.code != 0, "uninstall succeeded")?
  xsh_test.same("config", config.read_text()?, original)?
  xsh_test.lacks("stdout", result.out, "uninstalled.")
}

proc strip_preserves_unrelated_config(rig: Rig) -> Result[Unit, Error] {
  let config = fp"{rig.home}/.cargo/config.toml"
  config.parent().mkdir(parents: true)?
  for entry in [Replacement(original: "[profile.release]\nopt-level = 3\n", expected: "[profile.release]\nopt-level = 3\n"),
                Replacement(original: "[build]\nrustc-wrapper = \"kache\"\n", expected: ""),
                Replacement(original: "[build]\nrustc-wrapper = \"kache\"\njobs = 4\n[env]\nHOST_CC = \"kache cc\"\n[profile.release]\nopt-level = 3\n",
                            expected: "[build]\njobs = 4\n[profile.release]\nopt-level = 3\n")] {
    config.write(entry.original)?
    let result = run_script(rig, ["uninstall"])?
    xsh_test.same_int(result.err, result.code, 0)?
    xsh_test.same("config", config.read_text()?, entry.expected)?
  }
  Ok()
}

# cargo can read the file at any moment, and setup can be stopped at any moment.
proc cargo_config_is_never_half_written(rig: Rig) -> Result[Unit, Error] {
  let config = fp"{rig.home}/.cargo/config.toml"
  let seen = fp"{rig.root}/seen"
  config.parent().mkdir(parents: true)?
  config.write("[build]\nrustc-wrapper = \"/old/kache\"\njobs = 4\n[net]\noffline = true\n", mode: 0o640)?
  seen.write("")?
  fake(rig, "cat", f"#!/bin/sh\ncase \"$1\" in *setup-kache.toml*) if grep -q '^offline = true$' '{config}'; then echo whole; else echo broken; fi >>'{seen}' ;; esac\nexec /bin/cat \"$@\"\n")?
  let _ = setup_kache(rig)?
  xsh_test.has("while the file is changed", seen.read_text()?, "whole")?
  xsh_test.lacks("while the file is changed", seen.read_text()?, "broken")?
  xsh_test.same_int("its mode", mode_of(config)?, 0o640)?
  let written = config.read_text()?
  for line in ["jobs = 4", "offline = true", f"rustc-wrapper = \"{rig.cargo_bin}/kache\""] { xsh_test.has("the settings", written, line + "\n")? }
  seen.write("")?
  let _ = setup_kache(rig)?
  xsh_test.same("writes of an unchanged file", seen.read_text()?, "")?

  let linked = fp"{rig.root}/linked.toml"
  config.rename(to: linked, overwrite: false)?
  config.symlink(to: linked)?
  let result = run_script(rig, ["uninstall"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.lacks("while the settings are removed", seen.read_text()?, "broken")?
  xsh_test.expect(config.is_symlink()?, "uninstall replaced the link")?
  xsh_test.same("the linked file", linked.read_text()?, "[build]\njobs = 4\n[net]\noffline = true\n\n")?
  xsh_test.same_int("files beside it", [entry for entry in fs.children(rig.root)? if entry.name.starts_with("linked.toml")].len(), 1)
}

# A second [build] table stops cargo everywhere: "duplicate key".
proc a_header_with_a_comment_is_the_same_section(rig: Rig) -> Result[Unit, Error] {
  let config = fp"{rig.home}/.cargo/config.toml"
  config.parent().mkdir(parents: true)?
  let original = "[build] # this Mac\njobs = 4\n[env]  # for build scripts\nCFLAGS = \"-O2\"\n[net] # offline\noffline = true\n"
  config.write(original)?
  let _ = setup_kache(rig)?
  let written = config.read_text()?
  let headers = [line for line in written.lines() if line.starts_with("[")]
  same_words("the sections", headers, ["[build] # this Mac", "[env]  # for build scripts", "[net] # offline"])?
  xsh_test.has("the wrapper", written, f"rustc-wrapper = \"{rig.cargo_bin}/kache\"\n")?
  let result = run_script(rig, ["uninstall"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("after uninstall", config.read_text()?, original)
}

proc mode_of(location: Path) -> Result[Int, Error] {
  Ok(fs.stat(location)?.mode.bit_and(0o777))
}

proc help_examples(rig: Rig) -> Result[Unit, Error] {
  for args in [["-h"], ["uninstall", "-h"]] {
    let result = run_script(rig, args)?
    xsh_test.same_int(result.err, result.code, 0)?
    xsh_test.has("help", result.out, "\nExamples:\n")?
    let examples = [line for line in result.out.lines() if line.starts_with("  setup-kache ")]
    xsh_test.expect(examples.len() > 0, "the help has no examples")?
    let options = result.out.split("Examples:")[0]
    for example in examples {
      for word in [entry for entry in example.split(" ") if !entry.is_empty()] {
        if word.starts_with("-") { xsh_test.has(example, options, word)? }
      }
    }
  }
  Ok()
}

proc setup_kache(rig: Rig) -> Result[List[Str], Error] {
  let requests = fp"{rig.fixture}/requests"
  if requests.exists()? { requests.remove()? }
  let result = run_script(rig, ["--version", tag])?
  xsh_test.same_int(result.err, result.code, 0)?
  if requests.exists()? { Ok([line for line in requests.read_text()?.lines() if !line.is_empty()]) } else { Ok([]) }
}

proc fetched(requests: List[Str], suffix: Str) -> Bool {
  [url for url in requests if url.ends_with(suffix)].len() > 0
}

proc expected_record(rig: Rig) -> Result[Str, Error] {
  var text = f"{tag}\n"
  for name in ["kache", "kache-engine"] {
    text = text + f"{digest(fp"{rig.cargo_bin}/{name}")?}  {name}\n"
  }
  Ok(text)
}

proc record_lists_installed_digests_and_detects_replacement(rig: Rig) -> Result[Unit, Error] {
  xsh_test.expect(fetched(setup_kache(rig)?, ".zip"), "the first run downloaded no archive")?
  let record = fp"{rig.cargo_bin}/.kache-release"
  xsh_test.same("record", record.read_text()?, expected_record(rig)?)?
  xsh_test.expect(!fetched(setup_kache(rig)?, ".zip"), "an unchanged install downloaded an archive")?
  fp"{rig.cargo_bin}/kache".write(fake_kache + "# replaced\n")?
  xsh_test.expect(fetched(setup_kache(rig)?, ".zip"), "a replaced binary was not reinstalled")?
  xsh_test.has("kache", fp"{rig.cargo_bin}/kache".read_text()?, "# kache\n")?
  xsh_test.same("record", record.read_text()?, expected_record(rig)?)
}

proc cargo_shim_links_only_cargo_to_kache_and_uninstall_removes_it(rig: Rig) -> Result[Unit, Error] {
  let _ = setup_kache(rig)?
  let shims = fp"{rig.home}/.local/lib/kache/cargo-shim"
  let listed = shell(f"ls -A '{shims}'")?
  same_words("shim entries", listed.out.lines(), ["cargo"])?
  xsh_test.expect(fp"{shims}/cargo".resolve()? == fp"{rig.cargo_bin}/kache".resolve()?, "the shim does not resolve to kache")?
  let result = run_script(rig, ["uninstall"])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.expect(!shims.exists()?, "the shim directory remains")
}

proc executable(location: Path) -> Result[Bool, Error] {
  let mode = location.metadata()?.mode % 512
  Ok(mode / 64 % 2 == 1 or mode / 8 % 2 == 1 or mode % 2 == 1)
}

proc tar_xz_install(rig: Rig) -> Result[Unit, Error] {
  var sums = ""
  for name in ["kache", "kache-engine"] {
    let member = f"{name}-{triple}"
    let asset = f"{member}.tar.xz"
    make_archive(fp"{rig.fixture}/assets/{asset}", "tar.xz", member, fake_kache + f"# {name}\n", true)?
    sums = sums + f"{digest(fp"{rig.fixture}/assets/{asset}")?}  {asset}\n"
  }
  fp"{rig.fixture}/assets/SHA256SUMS".write(sums)?
  xsh_test.expect(fetched(setup_kache(rig)?, ".tar.xz"), "no tar.xz archive was downloaded")?
  xsh_test.expect(executable(fp"{rig.cargo_bin}/kache")?, "kache is not executable")?
  xsh_test.expect(executable(fp"{rig.cargo_bin}/kache-engine")?, "kache-engine is not executable")
}

const OTHER_PLATFORM = "aarch64-unknown-linux-musl-static"
const DUMMY_DIGEST = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"

## Publish releases newest first. A tag in `partial` lists only another platform's archives; one in `pending` has no SHA256SUMS yet; the rest are complete.
proc publish(rig: Rig, tags: List[Str], partial: List[Str], pending: List[Str] = []) -> Result[Unit, Error] {
  var feed = "<feed>\n"
  for index in range(tags.len()) {
    let name = tags[index]
    feed += f"<entry><updated>2026-12-18T10:{59 - index:02}:00Z</updated><link href=\"https://example.test/releases/tag/{name}\" /></entry>\n"
    let directory = fp"{rig.fixture}/releases/{name}"
    directory.mkdir(parents: true)?
    if name in pending { continue }
    if name in partial {
      var lines = ""
      for stem in ["kache", "kache-engine"] {
        lines += f"{DUMMY_DIGEST}  {stem}-{OTHER_PLATFORM}.tar.xz\n"
      }
      fp"{directory}/SHA256SUMS".write(lines)?
    } else {
      for stem in ["kache", "kache-engine"] {
        let member = f"{stem}-{triple}"
        if !fp"{directory}/{member}.zip".exists()? { fp"{rig.fixture}/assets/{member}.zip".copy(to: fp"{directory}/{member}.zip")? }
      }
      fp"{directory}/SHA256SUMS".write(fp"{rig.fixture}/assets/SHA256SUMS".read_text()?)?
    }
  }
  fp"{rig.fixture}/releases.atom".write(feed + "</feed>\n")?
  fake(rig, "curl", fake_release_curl)
}

proc recorded_tag(rig: Rig) -> Result[Str, Error] {
  Ok(fp"{rig.cargo_bin}/.kache-release".read_text()?.lines()[0])
}

proc requests_of(rig: Rig) -> Result[List[Str], Error] {
  let log = fp"{rig.fixture}/requests"
  if log.exists()? { Ok([line for line in log.read_text()?.lines() if !line.is_empty()]) } else { Ok([]) }
}

proc headers_of(rig: Rig) -> Result[List[Str], Error] {
  let log = fp"{rig.fixture}/headers"
  if log.exists()? { Ok([line for line in log.read_text()?.lines() if !line.is_empty()]) } else { Ok([]) }
}

proc forge_routes_feed_and_downloads_with_its_token(rig: Rig) -> Result[Unit, Error] {
  publish(rig, ["release-newest"], [])?
  let requests = fp"{rig.fixture}/requests"
  let headers = fp"{rig.fixture}/headers"
  for path in [requests, headers] { if path.exists()? { path.remove()? } }
  let forge_env: Map[Str] = {GH_HOST: "Forge.Example", GH_ENTERPRISE_TOKEN: "forge-tok", GITHUB_TOKEN: "gh-tok", GH_TOKEN: "gh-tok"}
  let forge_run = run_script(rig, ["--force"], forge_env)?
  xsh_test.same_int(forge_run.err, forge_run.code, 0)?
  let forge_urls = requests_of(rig)?
  xsh_test.expect(forge_urls.len() >= 4, f"expected feed, SHA256SUMS and archive requests, got {forge_urls.join(separator: ", ")}")?
  for url in forge_urls {
    xsh_test.expect(url.starts_with("https://forge.example/joshuarli/kache/"), f"unexpected forge URL: {url}")?
  }
  let forge_headers = headers_of(rig)?
  xsh_test.same_int("one header log per request", forge_headers.len(), forge_urls.len())?
  for line in forge_headers {
    xsh_test.expect(line.ends_with(" Authorization: Bearer forge-tok"), f"forge request lacked its token: {line}")?
  }
  for path in [requests, headers] { if path.exists()? { path.remove()? } }
  let fallback_run = run_script(rig, ["--force"], {GH_HOST: "forge.example", GITHUB_ENTERPRISE_TOKEN: "fallback-tok", GITHUB_TOKEN: "gh-tok"})?
  xsh_test.same_int(fallback_run.err, fallback_run.code, 0)?
  let fallback_headers = headers_of(rig)?
  xsh_test.expect(fallback_headers.len() > 0, "fallback run made no requests")?
  for line in fallback_headers {
    xsh_test.expect(line.ends_with(" Authorization: Bearer fallback-tok"), f"fallback token was not used: {line}")?
  }
  for host in ["", "github.com"] {
    for path in [requests, headers] { if path.exists()? { path.remove()? } }
    let plain = run_script(rig, ["--force"], {GH_HOST: host, GH_ENTERPRISE_TOKEN: "forge-tok", GITHUB_TOKEN: "gh-tok"})?
    xsh_test.same_int(plain.err, plain.code, 0)?
    let github_urls = requests_of(rig)?
    xsh_test.expect(github_urls.len() >= 4, "github run made no requests")?
    for url in github_urls {
      xsh_test.expect(url.starts_with("https://github.com/joshuarli/kache/"), f"github URL changed for GH_HOST={host}: {url}")?
    }
    let github_headers = headers_of(rig)?
    xsh_test.same_int("github header logs", github_headers.len(), github_urls.len())?
    for line in github_headers {
      xsh_test.expect(line.ends_with(" none"), f"github request sent a credential for GH_HOST={host}: {line}")?
    }
  }
  let bad = run_script(rig, ["--force"], {GH_HOST: "forge.example/x"})?
  xsh_test.expect(bad.code != 0, "an invalid GH_HOST was accepted")?
  xsh_test.has("invalid host message", bad.err, "GH_HOST forge.example/x is not a host name or host:port")
}

proc newest_release_without_this_platform_is_skipped(rig: Rig) -> Result[Unit, Error] {
  publish(rig, ["release-newest", "release-middle", "release-oldest"], ["release-newest"])?
  let first = run_script(rig, [])?
  xsh_test.same_int(first.err, first.code, 0)?
  xsh_test.same("installed", recorded_tag(rig)?, "release-middle")?
  xsh_test.has("stdout", first.out, "kache release release-middle")?
  xsh_test.has("skip line", first.err, f"release-newest has no {triple} archives (it has: {OTHER_PLATFORM})")?
  xsh_test.has("skip line", first.err, "using release-middle")?
  let printed = run_script(rig, ["--print-release"])?
  xsh_test.same_int(printed.err, printed.code, 0)?
  xsh_test.same("printed", printed.out, "release-middle\n")?
  # A host already on the older complete release neither downloads nor reinstalls it.
  fp"{rig.fixture}/requests".remove()?
  let again = run_script(rig, [])?
  xsh_test.same_int(again.err, again.code, 0)?
  xsh_test.has("stdout", again.out, "already at release-middle")?
  xsh_test.expect([url for url in requests_of(rig)? if url.ends_with(".zip")].len() == 0, "an unchanged install downloaded an archive")?
  # Once the newest release gains its archives, it is installed.
  publish(rig, ["release-newest", "release-middle", "release-oldest"], [])?
  let upgraded = run_script(rig, [])?
  xsh_test.same_int(upgraded.err, upgraded.code, 0)?
  xsh_test.lacks("stderr", upgraded.err, "skipped")?
  xsh_test.same("upgraded", recorded_tag(rig)?, "release-newest")
}

proc release_without_checksums_yet_is_skipped(rig: Rig) -> Result[Unit, Error] {
  publish(rig, ["release-newest", "release-middle"], [], ["release-newest"])?
  let result = run_script(rig, [])?
  xsh_test.same_int(result.err, result.code, 0)?
  xsh_test.same("installed", recorded_tag(rig)?, "release-middle")?
  xsh_test.has("skip line", result.err, "release-newest has no SHA256SUMS")
}

proc release_that_cannot_be_read_stops_the_choice(rig: Rig) -> Result[Unit, Error] {
  publish(rig, ["release-newest", "release-middle"], [])?
  fp"{rig.fixture}/releases/release-newest/busy".write("")?
  let result = run_script(rig, [])?
  xsh_test.expect(result.code != 0, "an older release was installed")?
  xsh_test.has("message", result.err, "cannot read the SHA256SUMS of release-newest (HTTP status 429)")?
  xsh_test.expect([url for url in requests_of(rig)? if "release-middle" in url].len() == 0, "an older release was asked for")
}

proc no_release_with_this_platform_names_the_triple_and_releases(rig: Rig) -> Result[Unit, Error] {
  publish(rig, ["release-newest", "release-middle", "release-oldest"], ["release-newest", "release-middle", "release-oldest"])?
  let result = run_script(rig, [])?
  xsh_test.expect(result.code != 0, "setup succeeded with no usable release")?
  xsh_test.has("message", result.err, f"no release checked has kache archives for {triple}")?
  for name in ["release-newest", "release-middle", "release-oldest"] {
    xsh_test.has("message", result.err, name)?
  }
  xsh_test.has("message", result.err, "pending, cancelled or failed")?
  xsh_test.expect(!fp"{rig.cargo_bin}/kache".exists()?, "kache was installed")
}

proc only_the_newest_ten_releases_are_checked(rig: Rig) -> Result[Unit, Error] {
  let tags = [f"release-{index:02}" for index in range(12)]
  publish(rig, tags, tags[0..11])?
  let result = run_script(rig, [])?
  xsh_test.expect(result.code != 0, "setup installed a release beyond the scan limit")?
  let checked = [url for url in requests_of(rig)? if url.ends_with("/SHA256SUMS")]
  xsh_test.expect(checked.len() == 10, f"expected 10 SHA256SUMS requests, got {checked.len()}")?
  xsh_test.lacks("message", result.err, "release-10")
}

proc explicit_version_stays_strict_and_names_what_the_release_has(rig: Rig) -> Result[Unit, Error] {
  publish(rig, ["release-newest", "release-middle"], ["release-newest"])?
  let result = run_script(rig, ["--version", "release-newest"])?
  xsh_test.expect(result.code != 0, "an explicit incomplete release was installed")?
  xsh_test.has("message", result.err, f"kache-{triple} is not available in release-newest")?
  xsh_test.has("message", result.err, f"it has archives for: {OTHER_PLATFORM}")?
  xsh_test.has("message", result.err, f"its {triple} build may still be pending or may have failed")?
  let pinned = run_script(rig, [], xsh_test.single("KACHE_VERSION", "release-newest"))?
  xsh_test.expect(pinned.code != 0, "KACHE_VERSION did not stay strict")?
  xsh_test.has("message", pinned.err, "is not available in release-newest")
}

const NEXT_TAG = "release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"

# Publish the two programs of a release for `platform`.
proc daemon_release(rig: Rig, platform: Str, release: Str) -> Result[Unit, Error] {
  var sums = ""
  for name in ["kache", "kache-engine"] {
    let member = f"{name}-{platform}"
    make_archive(fp"{rig.fixture}/assets/{member}.zip", "zip", member, fake_kache_with_daemon + f"# {name} {release}\n", true)?
    sums += f"{digest(fp"{rig.fixture}/assets/{member}.zip")?}  {member}.zip\n"
  }
  fp"{rig.fixture}/assets/SHA256SUMS".write(sums)?
}

# Install `release` and return what setup did to the daemon meanwhile, repeats of one word dropped.
proc daemon_steps(rig: Rig, release: Str, args: List[Str] = []) -> Result[Outcome, Error] {
  let log = fp"{rig.fixture}/daemon-log"
  log.write("")?
  let result = run_script(rig, ["--version", release] + args)?
  xsh_test.same_int(result.err, result.code, 0)?
  Ok(Outcome(out: result.out + result.err, runs: [line for line in log.read_text()?.lines() if !line.is_empty()]))
}

proc daemon_of_another_release_is_restarted_once_it_is_idle(rig: Rig) -> Result[Unit, Error] {
  for name in ["cat", "lsof"] { fake(rig, name, fake_sockets)? }
  fake(rig, "sleep", "#!/bin/sh\n")?
  for host in [{os: "Linux", arch: "x86_64", platform: triple}, {os: "Darwin", arch: "arm64", platform: "aarch64-apple-darwin"}] {
    fake(rig, "uname", f"#!/bin/sh\ncase \"$1\" in -s) echo {host.os} ;; -m) echo {host.arch} ;; esac\n")?
    let engine = fp"{rig.cargo_bin}/kache-engine"
    let running = fp"{rig.fixture}/running"
    let busy = fp"{rig.fixture}/busy"
    let cleared = shell(f"rm -rf '{rig.cargo_bin}' '{running}' '{busy}'")?
    xsh_test.same_int(cleared.err, cleared.code, 0)?

    daemon_release(rig, host.platform, "one")?
    same_words(f"{host.os}: no daemon", daemon_steps(rig, tag)?.runs, [])?
    let aged = shell(f"touch -t 202601020304 '{engine}' && '{rig.cargo_bin}/kache' daemon status | sed -n 's/^  \"epoch\": \\([0-9]*\\),$/\\1/p' > '{running}'")?
    xsh_test.same_int(aged.err, aged.code, 0)?
    let first = running.read_text()?
    same_words(f"{host.os}: the same release", daemon_steps(rig, tag)?.runs, [])?
    same_words(f"{host.os}: the same release forced", daemon_steps(rig, tag, ["--force"])?.runs, [])?

    daemon_release(rig, host.platform, "two")?
    busy.write("4\n")?
    same_words(f"{host.os}: another release", daemon_steps(rig, NEXT_TAG)?.runs, ["busy", "busy", "busy", "busy", "idle", "idle", "idle", "restart"])?
    xsh_test.expect(running.read_text()? != first, f"{host.os}: the old daemon runs")?
    same_words(f"{host.os}: that release again", daemon_steps(rig, NEXT_TAG)?.runs, [])?

    # Builds that never pause keep their daemon, and a later run restarts it.
    running.write(first)?
    busy.write("1000\n")?
    let kept = daemon_steps(rig, NEXT_TAG)?
    xsh_test.has(host.os, kept.out, "run 'kache daemon restart' when no build is running")?
    xsh_test.has(host.os, kept.out, "ready, verified")?
    same_words(f"{host.os}: busy", distinct(kept.runs), ["busy"])?
    busy.write("0\n")?
    same_words(f"{host.os}: idle later", daemon_steps(rig, NEXT_TAG)?.runs, ["idle", "idle", "idle", "restart"])?

    running.write(first)?
    fp"{rig.fixture}/stuck".write("")?
    xsh_test.has(host.os, daemon_steps(rig, NEXT_TAG)?.out, "the old kache daemon is still running")?
    fp"{rig.fixture}/stuck".remove()?

    fp"{rig.fixture}/unknown".write("")?
    same_words(f"{host.os}: sockets unknown", daemon_steps(rig, NEXT_TAG)?.runs, [])?
    fp"{rig.fixture}/unknown".remove()?
  }
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = build(scratch.host_path()?)?
  match name {
    "verifies-under-the-channel-the-checkout-pins" => verifies_under_the_channel_the_checkout_pins(rig)
    "pin-in-single-quotes-is-read" => pin_in_single_quotes_is_read(rig)
    "explicit-toolchain-beats-the-checkout-pin" => explicit_toolchain_beats_the_checkout_pin(rig)
    "default-nightly-flag-ignores-the-checkout-pin" => default_nightly_flag_ignores_the_checkout_pin(rig)
    "default-is-the-current-pin-without-a-checkout-pin" => default_is_the_current_pin_without_a_checkout_pin(rig)
    "failed-release-feed-is-not-accepted" => failed_release_feed_is_not_accepted(rig)
    "failed-installed-version-does-not-publish-record" => failed_installed_version_does_not_publish_record(rig)
    "failed-later-version-calls-stop-setup" => failed_later_version_calls_stop_setup(rig)
    "failed-key-insertion-stops-setup" => failed_key_insertion_stops_setup(rig)
    "failed-version-does-not-remove-binary" => failed_version_does_not_remove_binary(rig)
    "failed-checksum-does-not-publish-record" => failed_checksum_does_not_publish_record(rig)
    "failed-strip-preserves-config-and-reports-failure" => failed_strip_preserves_config_and_reports_failure(rig)
    "strip-preserves-unrelated-config" => strip_preserves_unrelated_config(rig)
    "cargo-config-is-never-half-written" => cargo_config_is_never_half_written(rig)
    "a-header-with-a-comment-is-the-same-section" => a_header_with_a_comment_is_the_same_section(rig)
    "help-examples" => help_examples(rig)
    "record-lists-installed-digests-and-detects-replacement" => record_lists_installed_digests_and_detects_replacement(rig)
    "cargo-shim-links-only-cargo-to-kache-and-uninstall-removes-it" => cargo_shim_links_only_cargo_to_kache_and_uninstall_removes_it(rig)
    "tar-xz-install" => tar_xz_install(rig)
    "newest-release-without-this-platform-is-skipped" => newest_release_without_this_platform_is_skipped(rig)
    "release-without-checksums-yet-is-skipped" => release_without_checksums_yet_is_skipped(rig)
    "release-that-cannot-be-read-stops-the-choice" => release_that_cannot_be_read_stops_the_choice(rig)
    "no-release-with-this-platform-names-the-triple-and-releases" => no_release_with_this_platform_names_the_triple_and_releases(rig)
    "only-the-newest-ten-releases-are-checked" => only_the_newest_ten_releases_are_checked(rig)
    "explicit-version-stays-strict-and-names-what-the-release-has" => explicit_version_stays_strict_and_names_what_the_release_has(rig)
    "forge-routes-feed-and-downloads-with-its-token" => forge_routes_feed_and_downloads_with_its_token(rig)
    "daemon-of-another-release-is-restarted-once-it-is-idle" => daemon_of_another_release_is_restarted_once_it_is_idle(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "verifies-under-the-channel-the-checkout-pins", "pin-in-single-quotes-is-read", "explicit-toolchain-beats-the-checkout-pin",
  "default-nightly-flag-ignores-the-checkout-pin", "default-is-the-current-pin-without-a-checkout-pin", "failed-release-feed-is-not-accepted",
  "failed-installed-version-does-not-publish-record", "failed-later-version-calls-stop-setup", "failed-key-insertion-stops-setup",
  "failed-version-does-not-remove-binary", "failed-checksum-does-not-publish-record",
  "failed-strip-preserves-config-and-reports-failure", "strip-preserves-unrelated-config", "cargo-config-is-never-half-written",
  "a-header-with-a-comment-is-the-same-section",
  "help-examples",
  "record-lists-installed-digests-and-detects-replacement", "cargo-shim-links-only-cargo-to-kache-and-uninstall-removes-it",
  "tar-xz-install", "newest-release-without-this-platform-is-skipped", "release-without-checksums-yet-is-skipped", "release-that-cannot-be-read-stops-the-choice",
  "no-release-with-this-platform-names-the-triple-and-releases", "only-the-newest-ten-releases-are-checked",
  "explicit-version-stays-strict-and-names-what-the-release-has", "forge-routes-feed-and-downloads-with-its-token",
  "daemon-of-another-release-is-restarted-once-it-is-idle",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
