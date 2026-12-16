use xsh_test

let source = p".".resolve()?
const LAUNCHER = "tools/instabox/setup"
const LOGIN = "octotest"
const TOKEN = "fake-token-value"

const INSTABOX_STUB = r"""#!/bin/sh
printf 'instabox %s\n' "$*" >> "$IB_LOG"
json_list() {
  [ -n "$1" ] || { printf '[]'; return; }
  printf '["%s"]' "$(printf '%s' "$1" | sed 's/,/","/g')"
}
case "$1" in
  whoami)
    [ -f "$IB_FIX/signed-in" ] || { echo 'not signed in' >&2; exit 3; }
    printf '{"org":{"id":"org_test"}}\n' ;;
  get)
    [ -f "$IB_FIX/machine" ] || { echo 'not found' >&2; exit 4; }
    printf '{"id":"m_test","orgId":"org_test","state":"%s"}\n' "$(cat "$IB_FIX/machine-state")" ;;
  create)
    touch "$IB_FIX/machine"
    printf 'running' > "$IB_FIX/machine-state"
    printf '{}\n' ;;
  start)
    printf 'running' > "$IB_FIX/machine-state"
    printf '{}\n' ;;
  exec)
    [ -f "$IB_FIX/selection" ] || exit 1
    grep -q 'GH_TOKEN' "$IB_FIX/selection" || exit 1
    [ "$(cat "$IB_FIX/machine-state")" = "running" ] || exit 1
    printf 'octotest\n' ;;
  secrets)
    case "$2" in
      ls)
        if [ -f "$IB_FIX/secret" ]; then
          printf '{"items":[{"name":"GH_TOKEN","delivery":"%s","hosts":%s}]}\n' "$(cat "$IB_FIX/secret-delivery")" "$(cat "$IB_FIX/secret-hosts")"
        else
          printf '{"items":[]}\n'
        fi ;;
      set)
        token=$(cat)
        [ -n "$token" ] || { echo 'empty value' >&2; exit 1; }
        printf 'token-bytes %s\n' "${#token}" >> "$IB_LOG"
        hosts=""
        shift 2
        for word in "$@"; do
          case "$word" in
            --host) mode=host ;;
            --org) mode=org ;;
            --json) ;;
            *) if [ "$mode" = "host" ]; then hosts="${hosts:+$hosts,}$word"; mode=""; fi ;;
          esac
        done
        touch "$IB_FIX/secret"
        printf 'proxy' > "$IB_FIX/secret-delivery"
        json_list "$hosts" > "$IB_FIX/secret-hosts"
        printf '{}\n' ;;
      show)
        state=applied
        [ -f "$IB_FIX/not-applied" ] && state=pending
        names=""
        [ -f "$IB_FIX/selection" ] && names=$(cat "$IB_FIX/selection")
        printf '{"secrets":%s,"proxy":{"state":"%s"},"guest":{"state":"%s"}}\n' "$(json_list "$names")" "$state" "$state" ;;
      select)
        for last in "$@"; do :; done
        printf '%s' "$last" > "$IB_FIX/selection"
        touch "$IB_FIX/not-applied"
        printf '{}\n' ;;
      push)
        rm -f "$IB_FIX/not-applied"
        printf '{}\n' ;;
      *) echo "stub: unknown secrets $2" >&2; exit 1 ;;
    esac ;;
  *) echo "stub: unknown command $1" >&2; exit 1 ;;
esac
"""

const GH_STUB = r"""#!/bin/sh
case "$1 $2" in
  "auth token") printf 'fake-token-value\n' ;;
  "api user") printf 'octotest\n' ;;
  *) echo "stub gh: unknown $*" >&2; exit 1 ;;
esac
"""

const NPX_STUB = r"""#!/bin/sh
printf 'npx %s\n' "$*" >> "$IB_LOG"
case "$*" in
  *skills*) exit 0 ;;
  *) touch "$IB_FIX/signed-in"; exit 0 ;;
esac
"""

type Rig = {root: Path, home: Path, stubs: Path, fix: Path, log: Path}

proc xsh_cache() -> Str {
  let given = env.get("SYNC_XSH_CACHE") ?? ""
  if given != "" { return given }
  let xdg = env.get("XDG_CACHE_HOME") ?? ""
  if xdg != "" { return f"{xdg}/usr-xsh" }
  f"{env.get("HOME") ?? ""}/.cache/usr-xsh"
}

proc make_rig(scratch: Path) -> Result[Rig, Error] {
  let rig = Rig(root: scratch, home: fp"{scratch}/home", stubs: fp"{scratch}/stubs", fix: fp"{scratch}/fix", log: fp"{scratch}/log")
  rig.home.mkdir(parents: true)?
  rig.stubs.mkdir(parents: true)?
  rig.fix.mkdir(parents: true)?
  rig.log.write("")?
  xsh_test.write_exec(fp"{rig.stubs}/instabox", INSTABOX_STUB)?
  xsh_test.write_exec(fp"{rig.stubs}/gh", GH_STUB)?
  xsh_test.write_exec(fp"{rig.stubs}/npx", NPX_STUB)?
  Ok(rig)
}

proc overlay(rig: Rig) -> Map[Str] {
  var values = xsh_test.single("PATH", f"{rig.stubs}:/usr/bin:/bin")
  values["HOME"] = rig.home.display()
  values["SYNC_XSH_CACHE"] = xsh_cache()
  values["IB_FIX"] = rig.fix.display()
  values["IB_LOG"] = rig.log.display()
  values
}

proc run_setup(rig: Rig, argv: List[Str]) -> Result[xsh_test.Run, Error] {
  xsh_test.exec(["sh", f"{source}/{LAUNCHER}"] + argv, rig.root, overlay: overlay(rig), drop: ["INSTABOX_API_KEY"], limit: 180s)
}

proc seed(rig: Rig, name: Str, text: Str) -> Result[Unit, Error] {
  fp"{rig.fix}/{name}".write(text)
}

proc seed_signed_in(rig: Rig) -> Result[Unit, Error] {
  seed(rig, "signed-in", "")
}

proc seed_converged(rig: Rig) -> Result[Unit, Error] {
  seed_signed_in(rig)?
  seed(rig, "machine", "")?
  seed(rig, "machine-state", "running")?
  seed(rig, "secret", "")?
  seed(rig, "secret-delivery", "proxy")?
  seed(rig, "secret-hosts", "[\"api.github.com\",\"github.com\"]")?
  seed(rig, "selection", "GH_TOKEN")
}

proc call_count(rig: Rig, needle: Str) -> Result[Int, Error] {
  let text = rig.log.read_text()?
  Ok(text.split(needle).len() - 1)
}

proc mutations(rig: Rig) -> Result[Int, Error] {
  var total = 0
  for needle in [" create ", "secrets set", "secrets select", "secrets push", " start"] {
    total += call_count(rig, needle)?
  }
  Ok(total)
}

proc help_and_usage(rig: Rig) -> Result[Unit, Error] {
  let help = run_setup(rig, ["--help"])?
  xsh_test.same_int("help exit", help.code, 0)?
  xsh_test.has("help names the Secret hosts", help.out, "api.github.com and github.com")?
  xsh_test.has("help shows an example", help.out, "instabox-setup --check")?
  xsh_test.has("help ends with the maintainer footer", help.out, "Maintained by Joshua Li: https://github.com/joshuarli/usr")?
  let version = run_setup(rig, ["--version"])?
  xsh_test.same_int("version exit", version.code, 0)?
  xsh_test.same("version on a pipe has no footer", version.out.trim(), "instabox-setup 0.1.0 (source tree)")?
  seed_signed_in(rig)?
  let equals = run_setup(rig, ["--dry-run", "--machine=work"])?
  xsh_test.same_int(f"--machine= exit ({equals.out} {equals.err})", equals.code, 0)?
  let bad = run_setup(rig, ["--bogus"])?
  xsh_test.same_int("bogus exit", bad.code, 2)?
  xsh_test.has("bogus flag named", bad.err, "--bogus")?
  Ok()
}

proc check_passes_when_converged(rig: Rig) -> Result[Unit, Error] {
  seed_converged(rig)?
  let checked = run_setup(rig, ["--check"])?
  xsh_test.same_int(f"check exit ({checked.out} {checked.err})", checked.code, 0)?
  xsh_test.has("check ok line", checked.out, "ok: instabox setup matches the desired state")?
  xsh_test.same_int("check mutates nothing", mutations(rig)?, 0)?
  xsh_test.same_int("check runs no npx", call_count(rig, "npx")?, 0)?
  Ok()
}

proc apply_converges_twice(rig: Rig) -> Result[Unit, Error] {
  seed_signed_in(rig)?
  let first = run_setup(rig, [])?
  xsh_test.same_int(f"first apply exit ({first.out} {first.err})", first.code, 0)?
  let created = rig.log.read_text()?
  xsh_test.has("created without Vault", created, "create --name work --org org_test --no-vault --secrets none")?
  xsh_test.has("GH_TOKEN saved for both hosts", created, "secrets set GH_TOKEN --org org_test --host api.github.com --host github.com")?
  xsh_test.has("GH_TOKEN selected", created, "secrets select work --secrets GH_TOKEN")?
  xsh_test.lacks("token value never logged", created, TOKEN)?
  xsh_test.lacks("token value never printed", first.out + first.err, TOKEN)?
  let again = run_setup(rig, [])?
  xsh_test.same_int(f"second apply exit ({again.out} {again.err})", again.code, 0)?
  xsh_test.same_int("machine created once", call_count(rig, " create ")?, 1)?
  xsh_test.same_int("Secret saved once", call_count(rig, "secrets set")?, 1)?
  xsh_test.same_int("Secret selected once", call_count(rig, "secrets select")?, 1)?
  let checked = run_setup(rig, ["--check"])?
  xsh_test.same_int(f"check after apply exit ({checked.out} {checked.err})", checked.code, 0)?
  Ok()
}

proc dry_run_changes_nothing(rig: Rig) -> Result[Unit, Error] {
  seed_signed_in(rig)?
  let planned = run_setup(rig, ["--dry-run"])?
  xsh_test.same_int(f"dry-run exit ({planned.out} {planned.err})", planned.code, 0)?
  xsh_test.has("dry-run would create", planned.out, "would create machine work")?
  xsh_test.has("dry-run would save", planned.out, "would save org Secret GH_TOKEN")?
  xsh_test.same_int("dry-run mutates nothing", mutations(rig)?, 0)?
  xsh_test.expect(!fp"{rig.fix}/machine".exists()?, "dry-run created a machine")?
  xsh_test.expect(!fp"{rig.fix}/secret".exists()?, "dry-run saved a Secret")?
  Ok()
}

proc drift_is_reported_and_fixed(rig: Rig) -> Result[Unit, Error] {
  seed_converged(rig)?
  seed(rig, "selection", "GH_TOKEN")?
  seed(rig, "secret-hosts", "[\"api.github.com\"]")?
  let checked = run_setup(rig, ["--check"])?
  xsh_test.same_int("drift check exit", checked.code, 1)?
  xsh_test.has("drift names the hosts", checked.out, "hosts differ")?
  let fixed = run_setup(rig, [])?
  xsh_test.same_int(f"fix exit ({fixed.out} {fixed.err})", fixed.code, 0)?
  xsh_test.has("Secret re-saved", rig.log.read_text()?, "secrets set GH_TOKEN")?
  let after = run_setup(rig, ["--check"])?
  xsh_test.same_int(f"check after fix exit ({after.out} {after.err})", after.code, 0)?
  Ok()
}

proc existing_selection_is_kept(rig: Rig) -> Result[Unit, Error] {
  seed_converged(rig)?
  seed(rig, "selection", "OTHER_API_KEY")?
  let applied = run_setup(rig, [])?
  xsh_test.same_int(f"apply exit ({applied.out} {applied.err})", applied.code, 0)?
  xsh_test.has("GH_TOKEN added to the existing selection", rig.log.read_text()?, "secrets select work --secrets OTHER_API_KEY,GH_TOKEN")?
  xsh_test.same_int("Secret not re-saved", call_count(rig, "secrets set")?, 0)?
  Ok()
}

proc sign_in_is_required(rig: Rig) -> Result[Unit, Error] {
  let checked = run_setup(rig, ["--check"])?
  xsh_test.same_int("check without sign-in exit", checked.code, 3)?
  let applied = run_setup(rig, [])?
  xsh_test.same_int("apply without sign-in exit", applied.code, 3)?
  xsh_test.has("apply names the remedy", applied.err, "INSTABOX_API_KEY")?
  xsh_test.same_int("nothing mutated while signed out", mutations(rig)?, 0)?
  let logged = run_setup(rig, ["--login"])?
  xsh_test.same_int(f"--login exit ({logged.out} {logged.err})", logged.code, 0)?
  xsh_test.has("device-code sign-in ran", rig.log.read_text()?, "npx instabox@latest --device-code --no-browser -y")?
  Ok()
}

proc run_case(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let rig = make_rig(scratch.host_path()?)?
  match name {
    "help-and-usage" => help_and_usage(rig)
    "check-passes-when-converged" => check_passes_when_converged(rig)
    "apply-converges-twice" => apply_converges_twice(rig)
    "dry-run-changes-nothing" => dry_run_changes_nothing(rig)
    "drift-is-reported-and-fixed" => drift_is_reported_and_fixed(rig)
    "existing-selection-is-kept" => existing_selection_is_kept(rig)
    "sign-in-is-required" => sign_in_is_required(rig)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

let cases = if args.len() > 0 { args } else {[
  "help-and-usage",
  "check-passes-when-converged",
  "apply-converges-twice",
  "dry-run-changes-nothing",
  "drift-is-reported-and-fixed",
  "existing-selection-is-kept",
  "sign-in-is-required",
]}
var failures = 0
for name in cases {
  if !xsh_test.report(name, run_case(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{cases.len()} cases passed"
