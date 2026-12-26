##! sync_host host and kache tasks on disposable homes, replayed against fixtures recorded from Python sync.

use sync_locked
use xsh_prepared as xp

const MODULE = "test_xsh_host"
const TAG = "release-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const NEWER = "release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const FEED = "https://github.com/joshuarli/kache/releases.atom"
const SKIPPED = ["usr/.work", "home/.local/state/sync/dl-owned.lock"]
const INSTALLS = "HostTaskTests.test_kache_installs_records_and_reports_current"
const NEWER_CASE = "HostTaskTests.test_kache_moves_to_a_newer_release"
const STAYS = "HostTaskTests.test_kache_stays_current_unless_the_release_feed_names_another_release"
const VOUCH = "HostTaskTests.test_kache_release_record_must_vouch_for_both_binaries"
const FOREIGN = "HostTaskTests.test_kache_refuses_a_foreign_or_modified_binary"
const PROOF = "HostTaskTests.test_kache_ownership_proof_needs_record_and_kind"
const EXECUTABLE = "HostTaskTests.test_kache_unmanaged_binary_must_be_executable"
const BEHIND_BUT_COMPLETE = "HostTaskTests.test_kache_stays_current_when_the_newest_release_cannot_install"
const FAILURES = "HostTaskTests.test_kache_setup_failures"
const OVERRIDES = "HostTaskTests.test_kache_paths_and_overrides"
const SCRIPTS = "HostTaskTests.test_host_setup_scripts"
const BREW = "HostTaskTests.test_homebrew_is_looked_up_beneath_the_host_root_then_on_path"
const RELATIVE = "HostTaskTests.test_relative_host_root_is_refused_without_the_launcher"
const CORRUPTED = "HostTaskTests.test_a_corrupted_fixture_fails_the_replay"

const SETUP_KACHE = r"""#!/bin/sh
set -eu
bin="${CARGO_HOME:-$HOME/.cargo}/bin"
if [ "${1:-}" = --print-release ]; then
  [ "${FAKE_RESOLVED:-}" != fail ] || { echo "setup-kache: no release" >&2; exit 1; }
  echo "${FAKE_RESOLVED:-release-bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb}"
  exit 0
fi
echo "setup-kache $FAKE_KACHE"
case "$FAKE_KACHE" in
  fail)
    echo "earlier progress line" >&2
    echo "setup-kache: kache-aarch64-apple-darwin is not available in release-a35e8c63" >&2
    exit 3 ;;
  noisy)
    line=
    for _ in 1 2 3 4 5 6 7 8 9 10; do line="$line-0123456789abcdefghijklmnopqrstuvwxyz"; done
    echo "$line" >&2
    exit 3 ;;
  noop) exit 0 ;;
esac
mkdir -p "$bin"
rm -f "$bin/kache" "$bin/kache-engine"
if [ "$FAKE_KACHE" = symlink ]; then
  printf '#!/bin/sh\n' > "$bin/real"
  chmod 755 "$bin/real"
  ln -s real "$bin/kache"
  exit 0
fi
printf '#!/bin/sh\necho kache\n' > "$bin/kache"
printf '#!/bin/sh\n' > "$bin/kache-engine"
chmod 755 "$bin/kache" "$bin/kache-engine"
{
  echo "release-aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  for name in kache kache-engine; do
    printf '%s  %s\n' "$( (sha256sum "$bin/$name" 2>/dev/null || shasum -a 256 "$bin/$name") | cut -d' ' -f1)" "$name"
  done
} > "$bin/.kache-release"
"""

const SCRIPT = r"""#!/bin/sh
echo "$0 $*"
exit "${FAKE_STATUS:-0}"
"""
const SHELL_HEAD = "#!/bin/sh\n"
const UNBOUND_CHECK = r"""#!/bin/sh
[ "$1" = "$SYNC_HOST_ROOT/etc/unbound/unbound.conf" ] || exit 9
exit "${FAKE_STATUS:-0}"
"""
const BREW_BODY = r"""echo TAG "$1 $2" >> "$HOME/brew-calls"
exit "${FAKE_STATUS:-0}"
"""

proc install_script(c: xp.Case, relative: Str, text: Str) -> Result[Unit, Error] {
  let target = fp"{c.root}/usr/{relative}"
  target.parent().mkdir(parents: true)?
  target.write(text, 0o755)
}

proc prepare(c: xp.Case) -> Result[Map[Str], Error] {
  install_script(c, "dotfiles/base/.local/bin/setup-kache", SETUP_KACHE)?
  install_script(c, "host/setup-linux", SCRIPT)?
  install_script(c, "host/macos/setup-macos", SCRIPT)?
  fp"{c.root}/home/.cargo/bin".mkdir(parents: true)?
  fp"{c.root}/home/.local/state/sync".mkdir(parents: true)?
  Ok({FAKE_KACHE: "ok"})
}

proc rustup(c: xp.Case) -> Result[Unit, Error] {
  fp"{c.root}/home/.cargo/bin/rustup".write(SHELL_HEAD, 0o755)
}

proc last_line(text: Str) -> Str {
  let pieces = text.split("\n")
  let kept = if text.ends_with("\n") { pieces[0..pieces.len() - 1] } else { pieces }
  kept[kept.len() - 1]
}

proc run_task(c: xp.Case, extra: Map[Str], task: Str, action: Str, platform: Str = "linux", unchecked: List[Str] = [], drop: List[Str] = []) -> Result[List[Str], Error] {
  var variables: Map[Str] = {SYNC_HOST_ROOT: f"{c.root}/host"}
  for pair in extra {
    variables = variables.set(pair.key, pair.value.replace("<HOME>", with: f"{c.root}/home").replace("<LANE>", with: c.root.display()))
  }
  let found = xp.environment(c.root, variables, drop: drop, search: [fp"{c.root}/bin"], unchecked: unchecked)?
  let ownership = f"{c.root}/home/.local/state/sync/dl-owned"
  let ran = xp.run_script(fp"{xp.source()?}/test_host_driver.xsh", [f"{c.root}/usr", ownership, platform, task, action], found, c.root, limit: 60s)?
  xp.same_int(f"driver status: {ran.err}", ran.code, 0)?
  let root = c.root.display()
  Ok([ran.out.replace(root, with: "<LANE>"), ran.err.replace(root, with: "<LANE>")])
}

proc step(c: xp.Case, extra: Map[Str], task: Str, action: Str, platform: Str = "linux") -> Result[Str, Error] {
  let seen = run_task(c, extra, task, action, platform)?
  xp.check(c.fixture, {stdout: seen[0], stderr: seen[1], tree: xp.tree(c.root, c.root, SKIPPED)?})?
  Ok(last_line(seen[0]))
}

proc publish(c: xp.Case, tags: List[Str], status: Int = 200) -> Result[Unit, Error] {
  var entries = ""
  for index in range(tags.len()) {
    entries += f"<entry><updated>2026-01-{10 + index}T00:00:00Z</updated><link rel=\"alternate\" href=\"https://github.com/joshuarli/kache/releases/tag/{tags[index]}\"/></entry>"
  }
  let feed = fp"{c.root}/feed.atom"
  feed.write("<feed>" + entries + "</feed>")?
  let served = "{" + json.encode(FEED)? + ": {\"path\": " + json.encode(feed.display())? + f", \"status\": {status}}}}}"
  fp"{c.root}/offline-urls.json".write(served)
}

proc sha_of(location: Path) -> Result[Str, Error] {
  Ok(hash.sha256(location.read_bytes()?).hex())
}

proc clear_bin(c: xp.Case, keep: Str = "") -> Result[Unit, Error] {
  for entry in fs.children(fp"{c.root}/home/.cargo/bin")? {
    if entry.name != keep { entry.path.unlink()? }
  }
  Ok()
}

proc kache_installs_records_and_reports_current(c: xp.Case) -> Result[Unit, Error] {
  let extra = prepare(c)?
  rustup(c)?
  xp.same("missing", step(c, extra, "kache", "status")?, "false kache missing")?
  xp.same("applied", step(c, extra, "kache", "apply")?, "ok")?
  xp.same("installed", step(c, extra, "kache", "status")?, "true kache installed")?
  let manifest = json.read(fp"{c.root}/home/.local/state/sync/dl-owned.verified.json")?.require(Map[Any])?
  xp.same_json("proofs", manifest.get("entries")?.require(Map[Any])?.keys(), [f"{c.root}/home/.cargo/bin/kache"])?
  let record = fp"{c.root}/home/.local/state/sync/dl-owned".read_text()?
  for dir in [fp"{c.root}/home/.local/lib", fp"{c.root}/home/.local/lib/kache"] {
    xp.expect(f"E\t{dir}" in record, f"the kache setup does not own {dir}")?
  }
  xp.same("applied again", step(c, extra, "kache", "apply")?, "ok")?
  xp.same("darwin", step(c, extra, "kache", "status", "darwin")?, "true kache installed")
}

proc kache_verifies_under_the_default_nightly_from_any_caller_directory(c: xp.Case) -> Result[Unit, Error] {
  let extra = prepare(c)?
  rustup(c)?
  let recording = SETUP_KACHE.replace("echo \"setup-kache $FAKE_KACHE\"", with: "printf '%s|%s\\n' \"$PWD\" \"$*\" > \"$HOME/kache-invocation\"")?
  install_script(c, "dotfiles/base/.local/bin/setup-kache", recording)?
  let foreign = fp"{c.root}/foreign"
  foreign.mkdir(parents: true)?
  fp"{foreign}/rust-toolchain.toml".write("[toolchain]\nchannel = \"nightly-2099-01-01\"\n")?
  fp"{c.root}/usr/rust-toolchain.toml".write("[toolchain]\nchannel = \"nightly-2099-01-01\"\n")?
  xp.same("applied", step(c, extra, "kache", "apply")?, "ok")?
  let invocation = fp"{c.root}/home/kache-invocation".read_text()?.trim()
  xp.same("invocation", invocation, f"{c.root}/usr|--nightly default")?
  Ok()
}

proc kache_moves_to_a_newer_release(c: xp.Case) -> Result[Unit, Error] {
  let extra = prepare(c)?
  rustup(c)?
  publish(c, [TAG])?
  xp.same("applied", step(c, extra, "kache", "apply")?, "ok")?
  xp.same("installed", step(c, extra, "kache", "status")?, "true kache installed")?
  publish(c, [TAG, NEWER])?
  xp.same("behind", step(c, extra, "kache", "status")?, f"false kache {TAG} is behind {NEWER}")?
  install_script(c, "dotfiles/base/.local/bin/setup-kache", SETUP_KACHE.replace(TAG, with: NEWER))?
  xp.same("moved", step(c, extra, "kache", "apply")?, "ok")?
  xp.same("record", fp"{c.root}/home/.cargo/bin/.kache-release".read_text()?.split("\n")[0], NEWER)?
  xp.same("current", step(c, extra, "kache", "status")?, "true kache installed")
}

proc kache_is_behind_while_an_earlier_daemon_runs(c: xp.Case) -> Result[Unit, Error] {
  let extra = prepare(c)?
  rustup(c)?
  let answering = SETUP_KACHE.replace("#!/bin/sh\\necho kache\\n", with: "#!/bin/sh\\n[ \"$*\" = \"daemon status --json\" ] || exit 1\\n/bin/cat \"$HOME/daemon.json\"\\n")?
  install_script(c, "dotfiles/base/.local/bin/setup-kache", answering)?
  publish(c, [TAG])?
  xp.same("applied", last_line(run_task(c, extra, "kache", "apply")?[0]), "ok")?
  for pair in [["{\"epoch\": 7, \"daemon_epoch\": 7}", "true kache installed"], ["{\"epoch\": 7, \"daemon_epoch\": null}", "true kache installed"],
               ["{\"epoch\": 7, \"daemon_epoch\": 0}", "true kache installed"], ["no daemon", "true kache installed"], ["{\"epoch\": 7}", "true kache installed"],
               ["{\"epoch\": 7, \"daemon_epoch\": 6}", "false kache still runs the daemon of an earlier install"]] {
    fp"{c.root}/home/daemon.json".write(pair[0])?
    xp.same(pair[0], last_line(run_task(c, extra, "kache", "status")?[0]), pair[1])?
  }
  fp"{c.root}/home/daemon.json".remove()?
  xp.same("a kache that cannot say", last_line(run_task(c, extra, "kache", "status")?[0]), "true kache installed")
}

proc kache_stays_current_unless_the_release_feed_names_another_release(c: xp.Case) -> Result[Unit, Error] {
  var extra = prepare(c)?
  rustup(c)?
  xp.same("applied", step(c, extra, "kache", "apply")?, "ok")?
  xp.same("installed", step(c, extra, "kache", "status")?, "true kache installed")?
  publish(c, [NEWER], status: 503)?
  xp.same("feed down", step(c, extra, "kache", "status")?, "true kache installed")?
  publish(c, ["nightly-2026-09-15"])?
  xp.same("nightly", step(c, extra, "kache", "status")?, "true kache installed")?
  publish(c, [NEWER, TAG])?
  xp.same("older newest", step(c, extra, "kache", "status")?, "true kache installed")?
  publish(c, [TAG, NEWER])?
  extra = extra.set("KACHE_VERSION", TAG)
  xp.same("pinned", step(c, extra, "kache", "status")?, "true kache installed")?
  extra = extra.set("KACHE_VERSION", NEWER)
  xp.same("pinned newer", step(c, extra, "kache", "status")?, f"false kache {TAG} is behind {NEWER}")
}

proc kache_release_record_must_vouch_for_both_binaries(c: xp.Case) -> Result[Unit, Error] {
  let extra = prepare(c)?
  rustup(c)?
  let _ = step(c, extra, "kache", "apply")?
  let record = fp"{c.root}/home/.cargo/bin/.kache-release"
  record.unlink()?
  xp.same("missing", step(c, extra, "kache", "status")?, "false kache release record missing")?
  record.write("release-short\n")?
  xp.same("no tag", step(c, extra, "kache", "status")?, "false kache release record has no release tag")?
  record.write(f"{TAG}\n")?
  xp.same("no digest", step(c, extra, "kache", "status")?, "false kache release record lists no digest for kache")?
  var lines = f"{TAG}\n"
  for name in ["kache", "kache-engine"] {
    let digest = sha_of(fp"{c.root}/home/.cargo/bin/{name}")?
    lines += f"{digest}  {name}\n"
  }
  record.write(lines)?
  xp.same("vouched", step(c, extra, "kache", "status")?, "true kache installed")?
  fp"{c.root}/home/.cargo/bin/kache-engine".write("changed\n")?
  xp.same("changed", step(c, extra, "kache", "status")?, "false kache-engine does not match the kache release record")?
  fp"{c.root}/home/.cargo/bin/kache-engine".unlink()?
  xp.same("removed", step(c, extra, "kache", "status")?, "false kache-engine is missing")
}

const REFUSAL = "refusing to adopt pre-existing or modified kache"

proc kache_refuses_a_foreign_or_modified_binary(c: xp.Case) -> Result[Unit, Error] {
  let extra = prepare(c)?
  rustup(c)?
  let kache = fp"{c.root}/home/.cargo/bin/kache"
  kache.write(SHELL_HEAD, 0o755)?
  xp.same("foreign", step(c, extra, "kache", "status")?, "true kache installed outside sync; left unmanaged")?
  xp.has("foreign apply", step(c, extra, "kache", "apply")?, REFUSAL)?
  kache.unlink()?
  let _ = step(c, extra, "kache", "apply")?
  kache.write("#!/bin/sh\necho modified\n")?
  xp.same("modified", step(c, extra, "kache", "status")?, "true kache installed outside sync; left unmanaged")?
  xp.has("modified apply", step(c, extra, "kache", "apply")?, REFUSAL)
}

proc kache_ownership_proof_needs_record_and_kind(c: xp.Case) -> Result[Unit, Error] {
  let extra = prepare(c)?
  rustup(c)?
  let _ = step(c, extra, "kache", "apply")?
  let manifest = fp"{c.root}/home/.local/state/sync/dl-owned.verified.json"
  let value = json.read(manifest)?.require(Map[Any])?
  var relabeled: Map[Any] = {}
  for pair in value.get("entries")?.require(Map[Any])? {
    relabeled = relabeled.set(pair.key, pair.value.require(Map[Any])?.set("kind", "F"))
  }
  manifest.write(json.encode(value.set("entries", relabeled))?)?
  xp.same("relabeled", step(c, extra, "kache", "status")?, "true kache installed outside sync; left unmanaged")?
  xp.has("relabeled apply", step(c, extra, "kache", "apply")?, REFUSAL)?
  manifest.unlink()?
  fp"{c.root}/home/.cargo/bin/kache".unlink()?
  xp.same("reinstalled", step(c, extra, "kache", "apply")?, "ok")?
  fp"{c.root}/home/.local/state/sync/dl-owned".write("")?
  xp.same("no record", step(c, extra, "kache", "status")?, "true kache installed")?
  xp.has("no record apply", step(c, extra, "kache", "apply")?, REFUSAL)
}

proc kache_unmanaged_binary_must_be_executable(c: xp.Case) -> Result[Unit, Error] {
  let extra = prepare(c)?
  fp"{c.root}/home/.cargo/bin/kache".write(SHELL_HEAD)?
  xp.same("not executable", step(c, extra, "kache", "status")?, "false kache installed outside sync; left unmanaged")
}

const NO_RUSTUP = "error: RuntimeError: rustup is required for kache, and ~/.cargo/config.toml runs cargo through kache; install rustup, then rerun sync"
const FAILED_WITH_STDERR = "error: RuntimeError: kache setup failed with status 3: earlier progress line; setup-kache: kache-aarch64-apple-darwin is not available in release-a35e8c63"
const NOT_REGULAR = "error: RuntimeError: kache setup did not install a regular executable: <LANE>/home/.cargo/bin/kache"

proc kache_setup_failures(c: xp.Case) -> Result[Unit, Error] {
  var extra = prepare(c)?
  xp.same("darwin", step(c, extra, "kache", "apply", "darwin")?, "ok")?
  clear_bin(c)?
  fp"{c.root}/home/.local/state/sync/dl-owned".unlink()?
  fp"{c.root}/home/.local/state/sync/dl-owned.verified.json".unlink()?
  xp.same("no rustup", step(c, extra, "kache", "apply")?, NO_RUSTUP)?
  rustup(c)?
  let rows: List[List[Str]] = [["fail", FAILED_WITH_STDERR], ["noop", NOT_REGULAR], ["symlink", NOT_REGULAR]]
  for row in rows {
    extra = extra.set("FAKE_KACHE", row[0])
    xp.same(row[0], step(c, extra, "kache", "apply")?, row[1])?
    clear_bin(c, keep: "rustup")?
  }
  extra = extra.set("FAKE_KACHE", "noisy")
  let noisy = step(c, extra, "kache", "apply")?
  xp.has("noisy keeps the end", noisy, "xyz")?
  xp.expect(noisy.count_chars() < 500, f"a long stderr line was not bounded: {noisy.count_chars()} characters")?
  clear_bin(c, keep: "rustup")?
  extra = extra.set("FAKE_KACHE", "ok")
  xp.same("recovered", step(c, extra, "kache", "apply", "darwin")?, "ok")
}

proc kache_stays_current_when_the_newest_release_cannot_install(c: xp.Case) -> Result[Unit, Error] {
  var extra = prepare(c)?
  rustup(c)?
  xp.same("applied", step(c, extra, "kache", "apply")?, "ok")?
  publish(c, [TAG, NEWER])?
  extra = extra.set("FAKE_RESOLVED", TAG)
  xp.same("newest lacks this platform", step(c, extra, "kache", "status")?, "true kache installed")?
  extra = extra.set("FAKE_RESOLVED", NEWER)
  xp.same("newest installable", step(c, extra, "kache", "status")?, f"false kache {TAG} is behind {NEWER}")?
  extra = extra.set("FAKE_RESOLVED", "fail")
  xp.same("resolution fails", step(c, extra, "kache", "status")?, f"false kache {TAG} is behind {NEWER}")
}

proc kache_paths_and_overrides(c: xp.Case) -> Result[Unit, Error] {
  var extra = prepare(c)?
  rustup(c)?
  extra = extra.set("CARGO_HOME", "relative/cargo")
  xp.same("relative", step(c, extra, "kache", "status")?, "error: ValueError: CARGO_HOME must be an absolute path")?
  extra = extra.set("CARGO_HOME", "<LANE>/opt/cargo")
  xp.same("outside", step(c, extra, "kache", "apply")?, "error: ValueError: managed kache must be installed beneath HOME")?
  extra = extra.set("CARGO_HOME", "<HOME>/cargo")
  xp.same("beneath", step(c, extra, "kache", "apply")?, "ok")?
  xp.same("installed", step(c, extra, "kache", "status")?, "true kache installed")?
  extra = extra.remove("CARGO_HOME").set("KACHE", "<HOME>/elsewhere/kache")
  xp.same("missing", step(c, extra, "kache", "status")?, "false kache missing")?
  xp.same("override", step(c, extra, "kache", "apply")?, "error: RuntimeError: KACHE override differs from the managed kache install path")
}

proc host_setup_scripts(c: xp.Case) -> Result[Unit, Error] {
  var extra = prepare(c)?
  xp.same("alpine", step(c, extra, "alpine", "apply")?, "ok")?
  xp.same("mac", step(c, extra, "mac", "apply", "darwin")?, "ok")?
  extra = extra.set("FAKE_STATUS", "4")
  xp.same("alpine fails", step(c, extra, "alpine", "apply")?, "error: RuntimeError: Alpine host setup failed with status 4")?
  xp.same("mac fails", step(c, extra, "mac", "apply", "darwin")?, "error: RuntimeError: Homebrew setup failed with status 4")?
  xp.same("unconfigured", step(c, extra, "alpine", "status")?, "false Alpine Unbound not configured")?
  let config = fp"{c.root}/host/etc/unbound/unbound.conf"
  config.parent().mkdir(parents: true)?
  config.write("server:\n")?
  let validator = fp"{c.root}/host/usr/sbin/unbound-checkconf"
  validator.parent().mkdir(parents: true)?
  validator.write(UNBOUND_CHECK, 0o755)?
  xp.same("invalid", step(c, extra, "alpine", "status")?, "false Unbound config invalid")?
  extra = extra.remove("FAKE_STATUS")
  xp.same("valid", step(c, extra, "alpine", "status")?, "true Unbound config valid")
}

proc fake_brew(c: xp.Case, location: Str, tag: Str) -> Result[Unit, Error] {
  let program = fp"{c.root}/{location}"
  program.parent().mkdir(parents: true)?
  program.write(SHELL_HEAD + BREW_BODY.replace("TAG", with: tag), 0o755)
}

proc brew_calls(c: xp.Case) -> Result[List[Str], Error] {
  let text = fp"{c.root}/home/brew-calls".read_text()?
  let pieces = text.split("\n")
  let calls = if text.ends_with("\n") { pieces[0..pieces.len() - 1] } else { pieces }
  xp.check(c.fixture, calls)?
  Ok(calls)
}

proc homebrew_is_looked_up_beneath_the_host_root_then_on_path(c: xp.Case) -> Result[Unit, Error] {
  var extra = prepare(c)?
  fake_brew(c, "bin/brew", "path")?
  xp.same("path", step(c, extra, "mac", "status", "darwin")?, "true Brewfile packages installed")?
  xp.same_json("path calls", brew_calls(c)?, ["path bundle check"])?
  fake_brew(c, "host/usr/local/bin/brew", "usr-local")?
  xp.same("usr local", step(c, extra, "mac", "status", "darwin")?, "true Brewfile packages installed")?
  fake_brew(c, "host/opt/homebrew/bin/brew", "opt")?
  extra = extra.set("FAKE_STATUS", "1")
  xp.same("opt", step(c, extra, "mac", "status", "darwin")?, "false Brewfile packages missing")?
  xp.same_json("calls", brew_calls(c)?, ["path bundle check", "usr-local bundle check", "opt bundle check"])?
  fp"{c.root}/host/opt/homebrew/bin/brew".unlink()?
  fp"{c.root}/host/usr/local/bin/brew".unlink()?
  fp"{c.root}/bin/brew".unlink()?
  xp.same("absent", step(c, extra, "mac", "status", "darwin")?, "false Homebrew absent")
}

proc relative_host_root_is_refused_without_the_launcher(c: xp.Case) -> Result[Unit, Error] {
  let extra = prepare(c)?.set("SYNC_HOST_ROOT", "host")
  let seen = run_task(c, extra, "alpine", "status", unchecked: ["SYNC_HOST_ROOT"])?
  let failure = last_line(seen[0]).replace("error: ValueError: ", with: "error: ")
  xp.check(c.fixture, failure)?
  xp.same("refused", failure, "error: SYNC_HOST_ROOT must be an absolute path")
}

proc replay(c: xp.Case, fixture: xp.Fixture, extra: Map[Str]) -> Result[Unit, Error] {
  let replaying = xp.Case(name: c.name, scratch: c.scratch, root: c.root, fixture: fixture)
  let _ = step(replaying, extra, "kache", "apply")?
  Ok()
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  let recorded = json.read(fp"{xp.fixtures()?}/{MODULE}/{INSTALLS}.json")?.require(List[Any])?[1].require(Map[Any])?
  let extra = prepare(c)?
  rustup(c)?
  let stdout = recorded.get("stdout")?.require(Str)?
  let tree = recorded.get("tree")?.require(Map[Any])?
  var entry = ""
  for pair in tree {
    if entry == "" and pair.value.require(Str)?.starts_with("file") { entry = pair.key }
  }
  let documents: List[Any] = [
    recorded,
    recorded.set("stdout", stdout + "x"),
    recorded.set("stderr", "x"),
    recorded.set("tree", tree.set("extra", "dir 755")),
    recorded.set("tree", tree.remove(entry)),
    recorded.set("tree", tree.set(entry, tree.get(entry)?.require(Str)? + "0")),
  ]
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  for index in range(documents.len()) {
    fp"{directory}/{INSTALLS}.json".write(json.encode([documents[index]])?)?
    let fixture = xp.open_fixture(MODULE, INSTALLS, c.root, fp"{c.scratch}/corrupted-observed-{index}", directory)?
    let outcome = replay(c, fixture, extra)
    if index == 0 { outcome? } else { xp.refused(f"corrupted recording {index}", outcome)? }
  }
  Ok()
}

const DAEMON_CASE = "HostTaskTests.test_kache_is_behind_while_an_earlier_daemon_runs"
const TMPDIR_CASE = "HostTaskTests.test_step_tmpdir_creates_the_default_scratch_directory"
proc step_tmpdir_creates_the_default_scratch_directory(c: xp.Case) -> Result[Unit, Error] {
  let extra = prepare(c)?
  install_script(c, "host/setup-linux", "#!/bin/sh\nset -eu\nscratch=$(mktemp -d)\nrmdir \"$scratch\"\n")?
  let work = fp"{c.root}/usr/.work"
  xp.expect(!sync_locked.lexists(work), "the test checkout already has .work")?
  let with_caller = run_task(c, extra, "alpine", "apply")?
  xp.same("caller TMPDIR", last_line(with_caller[0]), "ok")?
  xp.expect(!sync_locked.lexists(work), "a caller TMPDIR must not create .work")?
  let without_caller = run_task(c, extra, "alpine", "apply", unchecked: ["TMPDIR"], drop: ["TMPDIR"])?
  xp.same("default scratch", last_line(without_caller[0]), "ok")?
  let scratch = fp"{work}/tmp"
  xp.expect(sync_locked.followed_dir(scratch), "step_tmpdir did not create the checkout scratch directory")
}

const PROGRESS = "HostTaskTests.test_host_setup_progress_does_not_reopen_stderr"

proc host_setup_progress_does_not_reopen_stderr(c: xp.Case) -> Result[Unit, Error] {
  let _ = prepare(c)?
  let variables: Map[Str] = {SYNC_HOST_ROOT: f"{c.root}/host", XSH_MODULE_PATH: xp.module_path()?}
  let found = xp.environment(c.root, variables, search: [fp"{c.root}/bin"])?
  let ownership = f"{c.root}/home/.local/state/sync/dl-owned"
  let codefile = fp"{c.root}/driver-code"
  let progress = fp"{c.root}/driver-progress"
  let shell = r""": > "$8"
exec 4>"$8"
chmod 000 "$8"
"$1" "$2" -- "$3" "$4" "$5" "$6" "$7" progress 2>&4
code=$?
chmod 644 "$8"
printf '%s\n' "$code" > "$9"
"""
  let ran = xp.exec(["/bin/sh", "-c", shell, "sh", xp.runtime()?.exe, fp"{xp.source()?}/test_host_driver.xsh".display(), f"{c.root}/usr", ownership,
                     "linux", "alpine", "apply", progress.display(), codefile.display()], found, c.root, limit: 60s)?
  xp.same("driver output", ran.out, "ok\n")?
  xp.same("driver status", codefile.read_text()?, "0\n")?
  xp.has("progress on stderr", progress.read_text()?, "/usr/host/setup-linux ")
}

const CASES = [INSTALLS, NEWER_CASE, BEHIND_BUT_COMPLETE, STAYS, VOUCH, FOREIGN, PROOF, EXECUTABLE, FAILURES, OVERRIDES, SCRIPTS, BREW, RELATIVE, TMPDIR_CASE, PROGRESS, DAEMON_CASE,
  "HostTaskTests.test_kache_verifies_under_the_default_nightly_from_any_caller_directory"]
const REPLAY_CASES = [CORRUPTED]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "HostTaskTests.test_kache_installs_records_and_reports_current" => kache_installs_records_and_reports_current(c)
    "HostTaskTests.test_kache_moves_to_a_newer_release" => kache_moves_to_a_newer_release(c)
    "HostTaskTests.test_kache_is_behind_while_an_earlier_daemon_runs" => kache_is_behind_while_an_earlier_daemon_runs(c)
    "HostTaskTests.test_kache_verifies_under_the_default_nightly_from_any_caller_directory" => kache_verifies_under_the_default_nightly_from_any_caller_directory(c)
    "HostTaskTests.test_kache_stays_current_when_the_newest_release_cannot_install" => kache_stays_current_when_the_newest_release_cannot_install(c)
    "HostTaskTests.test_kache_stays_current_unless_the_release_feed_names_another_release" => kache_stays_current_unless_the_release_feed_names_another_release(c)
    "HostTaskTests.test_kache_release_record_must_vouch_for_both_binaries" => kache_release_record_must_vouch_for_both_binaries(c)
    "HostTaskTests.test_kache_refuses_a_foreign_or_modified_binary" => kache_refuses_a_foreign_or_modified_binary(c)
    "HostTaskTests.test_kache_ownership_proof_needs_record_and_kind" => kache_ownership_proof_needs_record_and_kind(c)
    "HostTaskTests.test_kache_unmanaged_binary_must_be_executable" => kache_unmanaged_binary_must_be_executable(c)
    "HostTaskTests.test_kache_setup_failures" => kache_setup_failures(c)
    "HostTaskTests.test_kache_paths_and_overrides" => kache_paths_and_overrides(c)
    "HostTaskTests.test_host_setup_scripts" => host_setup_scripts(c)
    "HostTaskTests.test_homebrew_is_looked_up_beneath_the_host_root_then_on_path" => homebrew_is_looked_up_beneath_the_host_root_then_on_path(c)
    "HostTaskTests.test_relative_host_root_is_refused_without_the_launcher" => relative_host_root_is_refused_without_the_launcher(c)
    "HostTaskTests.test_step_tmpdir_creates_the_default_scratch_directory" => step_tmpdir_creates_the_default_scratch_directory(c)
    "HostTaskTests.test_host_setup_progress_does_not_reopen_stderr" => host_setup_progress_does_not_reopen_stderr(c)
    "HostTaskTests.test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, REPLAY_CASES, dispatch, args)
