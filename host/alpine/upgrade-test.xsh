use prov_cli
use prov_sys
use tuning
use upgrade

error TestError = Failed

type Rig = {here: Str, usr: Str, scratch: Str}
type Sand = {dir: Str, root: Str, bin: Str}

const EDGE = "https://dl-cdn.alpinelinux.org/alpine/edge"

proc expect(condition: Bool, detail: Str) -> Result[Unit, TestError] {
  return Err(TestError.Failed(detail)) when !condition
  Ok()
}

proc same(label: Str, got: Str, want: Str) -> Result[Unit, Error] {
  expect(got == want, f"{label}: expected [{want}], got [{got}]")
}

proc sand(rig: Rig, name: Str) -> Result[Sand, Error] {
  let dir = fp"{rig.scratch}/{name}"
  fp"{dir}/root".mkdir(parents: true)?
  fp"{dir}/bin".mkdir(parents: true)?
  Ok(Sand(dir: dir.display(), root: fp"{dir}/root".display(), bin: fp"{dir}/bin".display()))
}

proc put(box: Sand, location: Str, text: Str) -> Result[Unit, Error] {
  let target = Path(box.root + location)
  target.parent().mkdir(parents: true)?
  target.write(text)?
  Ok()
}

## A fake `apk` answering only the subcommands `gather` and `apply` use,
## logging every invocation to `$APK_LOG` so a test can prove what ran.
## `VERSION` holds the `apk version` fixture; `UPDATE_RC` fails `apk update`.
proc fake_apk(box: Sand) -> Result[Unit, Error] {
  fp"{box.bin}/apk".write(f"""#!/bin/sh
printf '%s\\n' "$*" >> "$APK_LOG"
case "${{1:-}}" in
  update) [ "${{UPDATE_RC:-0}}" -eq 0 ] ;;
  info) if [ -n "$AFTER_INFO" ] && [ -e "$UPGRADED" ]; then cat "$AFTER_INFO"; else cat "$INFO"; fi ;;
  version)
    if [ "${{2:-}}" = "linux-stable" ]; then
      cat "$KERNEL_VERSION"
    else
      cat "$VERSION"
    fi
    ;;
  upgrade) : > "$UPGRADED" ;;
  *) exit 2 ;;
esac
""", 0o755)?
  Ok()
}

proc context(rig: Rig, root: Str) -> Result[prov_sys.Context, Error] {
  let me = unix.id()?
  Ok(prov_sys.Context(mode: "", user: prov_sys.Account(name: "", uid: 0, gid: 0, home: Path("/")),
                     arch: "x86_64", cpu: tuning.parse_cpuinfo("x86_64", ""), authkey: "", root: root,
                     usr: rig.usr, here: rig.here, owner_uid: me.uid, owner_gid: me.gid, pause: 0ms, skipped: []))
}

proc path_with(box: Sand, rig: Rig) -> Result[Map[Str], Error] {
  Ok({PATH: f"{box.bin}:{env.get_or("PATH", "/usr/bin:/bin")?}",
      APK_LOG: fp"{box.dir}/apk.log".display(),
      INFO: fp"{box.dir}/info.txt".display(),
      AFTER_INFO: fp"{box.dir}/after-info.txt".display(),
      UPGRADED: fp"{box.dir}/upgraded".display(),
      VERSION: fp"{box.dir}/version.txt".display(),
      KERNEL_VERSION: fp"{box.dir}/kernel-version.txt".display()})
}

proc base_box(rig: Rig, name: Str) -> Result[Sand, Error] {
  let box = sand(rig, name)?
  put(box, "/etc/os-release", "NAME=\"Alpine Linux\"\nID=alpine\n")?
  put(box, "/etc/apk/repositories", f"{EDGE}/main\n{EDGE}/community\n")?
  fake_apk(box)?
  fp"{box.dir}/info.txt".write("")?
  fp"{box.dir}/after-info.txt".write("")?
  put(box, "/etc/apk/world", "")?
  fp"{box.dir}/version.txt".write("")?
  fp"{box.dir}/kernel-version.txt".write("")?
  Ok(box)
}

proc parses_outdated() -> Result[Unit, Error] {
  let installed = upgrade.parse_installed_versions("ada-libs-4.0.0-r0\nbusybox-1.38.0-r8\napk-tools-3.0.9-r0\nagetty-2.42.4-r3\nagetty-openrc-0.63.2-r1\n")
  expect(installed.get("ada-libs")? == "4.0.0-r0", "installed version splits at the version digit")
  expect(installed.get("busybox")? == "1.38.0-r8", "installed version keeps the revision")
  let text = "ada-libs-4.0.0-r0 < 4.1.1-r0\napk-tools-3.0.9-r0 = 3.0.9-r0\nbusybox-1.38.0-r8 < 1.38.0-r9\nbare-name\nsingle-1.0\n"
  let found = upgrade.parse_outdated(text, installed)
  expect(found.len() == 2, f"expected 2 outdated, got {found.len()}")
  expect(found[0].name == "ada-libs" and found[0].installed == "4.0.0-r0" and found[0].available == "4.1.1-r0", "first outdated package is misparsed")
  expect(found[1].name == "busybox" and found[1].installed == "1.38.0-r8" and found[1].available == "1.38.0-r9", "second outdated package is misparsed")
  expect(upgrade.parse_outdated("", installed).is_empty(), "empty version output has no outdated packages")
  expect(upgrade.parse_outdated("a-1 = 1\n", installed).is_empty(), "current packages are not outdated")
  expect(upgrade.split_name_version("ada-libs-4.0.0-r0", installed.keys().to_set()) == ["ada-libs", "4.0.0-r0"], "name splits against the installed set")
  expect(upgrade.split_name_version("agetty-openrc-0.63.2-r1", installed.keys().to_set()) == ["agetty-openrc", "0.63.2-r1"], "longest installed name wins over its prefix")
  expect(upgrade.split_name_version("ghost-1.0", installed.keys().to_set()).is_empty(), "unknown names do not split")
  print "ok: apk version output parses only '<' rows, names against the installed set"
  Ok()
}

proc kernel_staleness() -> Result[Unit, Error] {
  expect(upgrade.kernel_stale("7.3.1-0-stable", "7.3.1-r1"), "a newer revision of the same kernel version is stale")
  expect(!upgrade.kernel_stale("7.3.1-0-stable", "7.3.1-r0"), "the same revision is current")
  expect(upgrade.kernel_stale("7.3.1-0-stable", "7.3.9-r0"), "a newer kernel version is stale")
  expect(!upgrade.kernel_stale("", "7.3.9-r0"), "unknown running kernel is not reported stale")
  expect(!upgrade.kernel_stale("7.3.1-0-stable", ""), "unknown installed kernel is not reported stale")
  print "ok: kernel staleness compares version and revision"
  Ok()
}

proc argv_shape() -> Result[Unit, Error] {
  let clean = upgrade.Upgrade(outdated: [upgrade.Outdated(name: "ada-libs", installed: "4.0.0-r0", available: "4.1.1-r0")], pinned: [], running_kernel: "")
  let argv = upgrade.upgrade_argv(clean)
  expect(argv.len() == 2, f"upgrade runs {argv.len()} commands, want 2")
  expect(argv[0] == ["apk", "update"], "first command refreshes the index")
  expect(argv[1] == ["apk", "upgrade", "--cache-predownload", "--no-progress"], "second command is a predownloaded upgrade")
  expect("--available" not in argv[1].join(" "), "--available resets world constraints; never use it")
  expect("--force-broken-world" not in argv[1].join(" ") and "--force-overwrite" not in argv[1].join(" "), "no force flag may silently rewrite world or files")
  let pinned = upgrade.Upgrade(outdated: clean.outdated + [upgrade.Outdated(name: "nodejs-current", installed: "26.13.1-r0", available: "26.15.1-r0")],
                                pinned: [upgrade.Outdated(name: "nodejs-current", installed: "26.13.1-r0", available: "26.15.1-r0")], running_kernel: "")
  expect(upgrade.upgrade_argv(pinned)[1] == ["apk", "upgrade", "--cache-predownload", "--no-progress", "--ignore", "nodejs-current"], "exact world pins are held with --ignore")
  expect(upgrade.pinned_subset(["nodejs-current=26.13.1-r0", "clang>=23"], pinned.outdated).len() == 1, "only exact = pins hold, not >= floors")
  expect(upgrade.held_names(pinned) == ["nodejs-current"], "held names list the pinned packages")
  print "ok: upgrade argv refreshes, predownloads, holds pins and never forces"
  Ok()
}

proc parse_ok(argv: List[Str]) -> Result[Str, Error] {
  match upgrade.parse(argv) {
    Ok(found) => Ok(found)
    Err(stop) => Err(TestError.Failed(f"expected a command, got usage exit {stop.code}: {stop.message}"))
  }
}

proc parse_exit(argv: List[Str]) -> Result[upgrade.Exit, Error] {
  match upgrade.parse(argv) {
    Ok(found) => Err(TestError.Failed(f"expected a usage exit, got command {found}"))
    Err(stop) => Ok(stop)
  }
}

proc parses_command_line() -> Result[Unit, Error] {
  expect(parse_ok([])? == "plan", "no arguments plan")
  expect(parse_ok(["plan"])? == "plan", "plan parses")
  expect(parse_ok(["apply"])? == "apply", "apply parses")
  let help = parse_exit(["--help"])?
  expect(help.code == 0 and help.message == "usage: upgrade [-h] {plan,apply}", "--help exits 0 with usage")
  expect(parse_exit(["frobnicate"])?.code == 2, "unknown command exits 2")
  expect(parse_exit(["apply", "extra"])?.code == 2, "extra argument exits 2")
  print "ok: upgrade command line"
  Ok()
}

proc gathers_outdated(rig: Rig) -> Result[Unit, Error] {
  let box = base_box(rig, "gather")?
  fp"{box.dir}/info.txt".write("ada-libs-4.0.0-r0\napk-tools-3.0.9-r0\n")?
  fp"{box.dir}/version.txt".write("ada-libs-4.0.0-r0 < 4.1.1-r0\napk-tools-3.0.9-r0 = 3.0.9-r0\n")?
  let c = context(rig, box.root)?
  let state = env (path_with(box, rig)?) { upgrade.gather(c, 0, "7.3.1-0-stable")? }
  expect(state.outdated.len() == 1 and state.outdated[0].name == "ada-libs", "gather reports only outdated packages")
  expect(fp"{box.dir}/apk.log".read_text()? == "update\ninfo -v\nversion\n", "gather refreshes the index before reading versions")
  print "ok: gather refreshes then reports outdated packages"
  Ok()
}

proc refused(result: Result[Unit, Error], needle: Str, detail: Str) -> Result[Unit, Error> {
  match result {
    Ok(_) => Err(TestError.Failed(detail))
    Err(failure) => expect(needle in failure.message, f"{detail}: {failure.message}")
  }
}

proc refuse_gather(box: Sand, rig: Rig, c: prov_sys.Context, euid: Int, needle: Str, detail: Str) -> Result[Unit, Error> {
  let outer = env (path_with(box, rig)?) { upgrade.gather(c, euid, "7.3.1-0-stable") }
  let inner = match outer {
    Ok(found) => found
    Err(failure) => { expect(needle in failure.message, f"{detail}: {failure.message}")?; return Err(TestError.Failed(detail)) }
  }
  match inner {
    Ok(_) => Err(TestError.Failed(detail))
    Err(failure) => expect(needle in failure.message, f"{detail}: {failure.message}")
  }
}

proc refuses_before_change(rig: Rig) -> Result[Unit, Error] {
  let box = base_box(rig, "refuse")?
  let c = context(rig, box.root)?
  refuse_gather(box, rig, c, 1000, "root", "non-root gather must be refused")?
  put(box, "/etc/os-release", "ID=debian\n")?
  refuse_gather(box, rig, c, 0, "Alpine", "non-Alpine gather must be refused")?
  put(box, "/etc/os-release", "ID=alpine\n")?
  put(box, "/etc/apk/repositories", "https://dl-cdn.alpinelinux.org/alpine/v3.24/main\n")?
  refuse_gather(box, rig, c, 0, "only edge", "stable gather must be refused")?
  expect(!(fp"{box.dir}/apk.log".exists() ?? false), "refused gathers run no apk command")
  print "ok: gather refuses non-root, non-Alpine and stable hosts before running apk"
  Ok()
}

proc update_failure_stops(rig: Rig) -> Result[Unit, Error] {
  let box = base_box(rig, "update-fails")?
  fp"{box.dir}/version.txt".write("ada-libs-4.0.0-r0 < 4.1.1-r0\n")?
  let c = context(rig, box.root)?
  let base = path_with(box, rig)?
  let failing = {PATH: base.get("PATH")?, APK_LOG: base.get("APK_LOG")?, VERSION: base.get("VERSION")?,
                 KERNEL_VERSION: base.get("KERNEL_VERSION")?, UPDATE_RC: "1"}
  let outer = env (failing) { upgrade.gather(c, 0, "7.3.1-0-stable") }
  let inner = match outer {
    Ok(found) => found
    Err(failure) => { expect("apk" in failure.message, f"update failure: {failure.message}")?; return Err(TestError.Failed("a failed apk update must stop the gather")) }
  }
  match inner {
    Ok(_) => { return Err(TestError.Failed("a failed apk update must stop the gather")) }
    Err(failure) => { expect("apk" in failure.message, f"update failure names apk: {failure.message}")? }
  }
  expect(fp"{box.dir}/apk.log".read_text()? == "update\n", "a failed update runs no version read")
  print "ok: a failed apk update stops the gather"
  Ok()
}

proc applies_predownloaded(rig: Rig) -> Result[Unit, Error] {
  let box = base_box(rig, "apply")?
  fp"{box.dir}/info.txt".write("ada-libs-4.0.0-r0\nlinux-stable-7.3.1-r0\n")?
  fp"{box.dir}/after-info.txt".write("ada-libs-4.1.1-r0\nlinux-stable-7.3.1-r1\n")?
  fp"{box.dir}/version.txt".write("ada-libs-4.0.0-r0 < 4.1.1-r0\nlinux-stable-7.3.1-r0 < 7.3.1-r1\n")?
  let c = context(rig, box.root)?
  let message = env (path_with(box, rig)?) { upgrade.apply(c, 0, "7.3.1-0-stable")? }?
  expect(message == "home: upgraded; the running kernel is stale; reboot to use the new linux-stable", f"apply warns about a stale kernel: {message}")
  expect(fp"{box.dir}/apk.log".read_text()? == "update\ninfo -v\nversion\nupgrade --cache-predownload --no-progress\ninfo -v\n", "apply refreshes, reads, upgrades, then re-reads the kernel")
  print "ok: apply runs the predownloaded upgrade and flags a stale kernel"
  Ok()
}

proc applies_without_kernel(rig: Rig) -> Result[Unit, Error] {
  let box = base_box(rig, "apply-no-kernel")?
  fp"{box.dir}/info.txt".write("ada-libs-4.0.0-r0\nlinux-stable-7.3.1-r0\n")?
  fp"{box.dir}/after-info.txt".write("ada-libs-4.1.1-r0\nlinux-stable-7.3.1-r0\n")?
  fp"{box.dir}/version.txt".write("ada-libs-4.0.0-r0 < 4.1.1-r0\n")?
  let c = context(rig, box.root)?
  let message = env (path_with(box, rig)?) { upgrade.apply(c, 0, "7.3.1-0-stable")? }?
  expect(message == "home: upgraded to the latest edge packages", f"apply without a kernel upgrade is plain: {message}")
  print "ok: apply without a kernel upgrade needs no reboot"
  Ok()
}

proc applies_holding_pin(rig: Rig) -> Result[Unit, Error] {
  let box = base_box(rig, "apply-pin")?
  put(box, "/etc/apk/world", "ada-libs\nnodejs-current=26.13.1-r0\n")?
  fp"{box.dir}/info.txt".write("ada-libs-4.0.0-r0\nnodejs-current-26.13.1-r0\n")?
  fp"{box.dir}/after-info.txt".write("ada-libs-4.1.1-r0\nnodejs-current-26.13.1-r0\n")?
  fp"{box.dir}/version.txt".write("ada-libs-4.0.0-r0 < 4.1.1-r0\nnodejs-current-26.13.1-r0 < 26.15.1-r0\n")?
  let c = context(rig, box.root)?
  let message = env (path_with(box, rig)?) { upgrade.apply(c, 0, "7.3.1-0-stable")? }?
  expect(message == "home: upgraded to the latest edge packages", f"pinned apply is plain: {message}")
  expect(fp"{box.dir}/apk.log".read_text()? == "update\ninfo -v\nversion\nupgrade --cache-predownload --no-progress --ignore nodejs-current\ninfo -v\n", "apply holds the exact world pin")
  print "ok: apply holds an exact world pin with --ignore"
  Ok()
}

proc current_is_noop(rig: Rig) -> Result[Unit, Error] {
  let box = base_box(rig, "current")?
  fp"{box.dir}/info.txt".write("apk-tools-3.0.9-r0\n")?
  fp"{box.dir}/version.txt".write("apk-tools-3.0.9-r0 = 3.0.9-r0\n")?
  let c = context(rig, box.root)?
  let message = env (path_with(box, rig)?) { upgrade.apply(c, 0, "7.3.1-0-stable")? }?
  expect(message == "home: already at the latest edge packages; nothing to upgrade", f"current apply is a no-op: {message}")
  expect(fp"{box.dir}/apk.log".read_text()? == "update\ninfo -v\nversion\n", "current apply runs no upgrade")
  print "ok: a current system is a no-op"
  Ok()
}

proc plan_exit_codes(rig: Rig) -> Result[Unit, Error] {
  let box = base_box(rig, "plan-exit")?
  fp"{box.dir}/info.txt".write("ada-libs-4.0.0-r0\n")?
  fp"{box.dir}/version.txt".write("ada-libs-4.0.0-r0 < 4.1.1-r0\n")?
  let c = context(rig, box.root)?
  let outdated = env (path_with(box, rig)?) { upgrade.entry(["plan"], c, 0, "7.3.1-0-stable")? }
  expect(outdated.code == 1, "plan exits 1 when packages are outdated")
  fp"{box.dir}/info.txt".write("apk-tools-3.0.9-r0\n")?
  fp"{box.dir}/version.txt".write("apk-tools-3.0.9-r0 = 3.0.9-r0\n")?
  let current = env (path_with(box, rig)?) { upgrade.entry([], c, 0, "7.3.1-0-stable")? }
  expect(current.code == 0, "plan exits 0 when current")
  print "ok: plan exits 1 outdated, 0 current"
  Ok()
}

proc note(failures: List[Str], name: Str, outcome: Result[Unit, Error]) -> List[Str] {
  match outcome {
    Ok(_) => failures
    Err(failure) => {
      eprint f"FAIL {name}: {failure.message}"
      failures + [name]
    }
  }
}

proc suite(rig: Rig) -> Result[List[Str], Error] {
  fp"{rig.scratch}".mkdir(parents: true)?
  var failed: List[Str] = []
  failed = note(failed, "parse outdated", parses_outdated())
  failed = note(failed, "argv shape", argv_shape())
  failed = note(failed, "kernel staleness", kernel_staleness())
  failed = note(failed, "command line", parses_command_line())
  failed = note(failed, "gather", gathers_outdated(rig))
  failed = note(failed, "refusals", refuses_before_change(rig))
  failed = note(failed, "update failure", update_failure_stops(rig))
  failed = note(failed, "apply", applies_predownloaded(rig))
  failed = note(failed, "apply no kernel", applies_without_kernel(rig))
  failed = note(failed, "apply pin", applies_holding_pin(rig))
  failed = note(failed, "current no-op", current_is_noop(rig))
  failed = note(failed, "plan exits", plan_exit_codes(rig))
  Ok(failed)
}

match suite(Rig(here: args[0], usr: args[1], scratch: args[2])) {
  Ok(failed) => {
    if failed.is_empty() {
      print "upgrade tests passed"
      exit 0
    }
    eprint f"upgrade tests failed: {failed.join(", ")}"
    exit 1
  }
  Err(failure) => {
    eprint f"upgrade tests could not run: {failure.message}"
    exit 1
  }
}
