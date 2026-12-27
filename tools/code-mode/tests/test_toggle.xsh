##! Behavior tests for the Code Mode toggle and the Claude harness shim's pass-through of the opt-in.

use rig
use toggle
use xsh_test

const OTHER_HARNESS = ["dotfiles/base/.codex/config.toml", "harnesses.json"]
const ON_LINE = ",\n    \"CLAUDE_CODE_EXPERIMENTAL_CODE_MODE\": \"1\""

type Fixture = {repo: Path, source: Path}

proc shipped_off(source: Path) -> Result[Str, Error] {
  let shipped = fp"{source}/{toggle.SETTINGS}".read_text()?
  Ok(shipped.replace(ON_LINE, with: ""))
}

proc checkout(base: Path, source: Path, settings: Str?, tag: Str = "main") -> Result[Fixture, Error] {
  let repo = fp"{base}/checkout-{tag}"
  repo.mkdir(parents: true)?
  rig.copy_files(source, repo, [toggle.SETTINGS] + OTHER_HARNESS)?
  let text = match settings {
    null => shipped_off(source)?
    else => settings ?? ""
  }
  fp"{repo}/{toggle.SETTINGS}".write(text)?
  fp"{repo}/owner-staged.txt".write("before\n")?
  rig.git_ok(repo, ["init", "-q"])?
  rig.commit_all(repo, "fixture")?
  Ok(Fixture(repo: repo, source: source))
}

proc read(fixture: Fixture, relative: Str = toggle.SETTINGS) -> Result[Str, Error] {
  Ok(fp"{fixture.repo}/{relative}".read_text()?)
}

proc staged(fixture: Fixture) -> Result[List[Str], Error] {
  Ok(rig.git(fixture.repo, ["diff", "--cached", "--name-only"])?.fields())
}

proc without_env(text: Str) -> Result[Str, Error] {
  var kept: Map[Any] = {}
  for {key, value} in json.decode(text)?.require(Map[Any])? {
    if key != "env" { kept[key] = value }
  }
  Ok(json.encode(kept)?)
}

proc env_json(text: Str) -> Result[Str, Error] {
  Ok(json.encode(toggle.env_of(text)?)?)
}

proc test_on_adds_only_the_variable_and_stages_only_settings(base: Path, source: Path) -> Result[Unit, Error] {
  let fixture = checkout(base, source, null)?
  let original = read(fixture)?
  var others: Map[Str] = {}
  for relative in OTHER_HARNESS { others[relative] = read(fixture, relative)? }
  xsh_test.expect(!toggle.enabled(original)?, "the fixture starts with Code Mode off")?
  xsh_test.expect(toggle.apply(fixture.repo)?, "the toggle turns Code Mode on")?
  let after = read(fixture)?
  var expected = toggle.env_of(original)?
  expected[toggle.VARIABLE] = "1"
  xsh_test.same("env", env_json(after)?, json.encode(expected)?)?
  xsh_test.same("everything but env", without_env(after)?, without_env(original)?)?
  xsh_test.same("telemetry kept", json.encode(toggle.env_of(after)?.get("DISABLE_TELEMETRY") ?? null)?, "\"1\"")?
  xsh_test.same("staged", (staged(fixture)?).join(","), toggle.SETTINGS)?
  let listing = rig.git(fixture.repo, ["diff", "--cached", "-U0", "--", toggle.SETTINGS])?
  let changed = [line for line in listing.lines() if (line.starts_with("+") or line.starts_with("-")) and !line.starts_with("+++") and !line.starts_with("---")]
  let last = "    \"CLAUDE_CODE_MAX_SUBAGENT_SPAWN_DEPTH\": \"3\""
  xsh_test.same("changed lines", changed.join("|"), f"-{last}|+{last},|+    \"{toggle.VARIABLE}\": \"1\"")?
  for relative in OTHER_HARNESS { xsh_test.same(relative, read(fixture, relative)?, others[relative])? }
  Ok()
}

proc test_shipped_settings_are_the_toggles_own_output(base: Path, source: Path) -> Result[Unit, Error] {
  let fixture = checkout(base, source, null)?
  let shipped = fp"{source}/{toggle.SETTINGS}".read_text()?
  xsh_test.expect(!toggle.enabled(read(fixture)?)?, "the fixture starts with Code Mode off")?
  if toggle.enabled(shipped)? {
    xsh_test.expect(toggle.apply(fixture.repo)?, "the toggle turns Code Mode on")?
  }
  xsh_test.same("settings", read(fixture)?, shipped)
}

proc test_on_off_on_restores_bytes(base: Path, source: Path) -> Result[Unit, Error] {
  let fixture = checkout(base, source, null)?
  let original = read(fixture)?
  xsh_test.expect(toggle.apply(fixture.repo)?, "first toggle is on")?
  let enabled_text = read(fixture)?
  xsh_test.expect(!toggle.apply(fixture.repo)?, "second toggle is off")?
  xsh_test.same("restored", read(fixture)?, original)?
  xsh_test.same_int("staged after restore", (staged(fixture)?).len(), 0)?
  xsh_test.expect(toggle.apply(fixture.repo)?, "third toggle is on")?
  xsh_test.same("on again", read(fixture)?, enabled_text)
}

proc test_off_when_the_variable_is_not_last(base: Path, source: Path) -> Result[Unit, Error] {
  let settings = "{\n  \"env\": {\n    \"CLAUDE_CODE_EXPERIMENTAL_CODE_MODE\": \"1\",\n    \"DISABLE_TELEMETRY\": \"1\"\n  }\n}\n"
  let fixture = checkout(base, source, settings)?
  xsh_test.expect(!toggle.apply(fixture.repo)?, "the toggle turns Code Mode off")?
  xsh_test.same("settings", read(fixture)?, "{\n  \"env\": {\n    \"DISABLE_TELEMETRY\": \"1\"\n  }\n}\n")
}

proc test_leaves_existing_staged_work_alone(base: Path, source: Path) -> Result[Unit, Error] {
  let fixture = checkout(base, source, null)?
  fp"{fixture.repo}/owner-staged.txt".write("staged by the owner\n")?
  rig.git_ok(fixture.repo, ["add", "owner-staged.txt"])?
  let applied = toggle.apply(fixture.repo)?
  xsh_test.expect(applied, "the toggle turns Code Mode on")?
  xsh_test.same("staged", (staged(fixture)? |> sort()).join(","), ([toggle.SETTINGS, "owner-staged.txt"] |> sort()).join(","))?
  xsh_test.same("owner file", read(fixture, "owner-staged.txt")?, "staged by the owner\n")
}

proc test_refuses_unstaged_settings_edits(base: Path, source: Path) -> Result[Unit, Error] {
  let fixture = checkout(base, source, null)?
  let dirty = read(fixture)?.replace("\"DISABLE_ERROR_REPORTING\": \"1\"", with: "\"DISABLE_ERROR_REPORTING\": \"0\"")
  fp"{fixture.repo}/{toggle.SETTINGS}".write(dirty)?
  match toggle.apply(fixture.repo) {
    Err(toggle.ToggleError.Unstaged {..}) => {}
    else => { return Err(xsh_test.TestError.Failed("expected the unstaged-changes refusal")) }
  }
  xsh_test.same("settings", read(fixture)?, dirty)?
  xsh_test.same_int("staged", (staged(fixture)?).len(), 0)
}

proc is_override(failure: Error) -> Bool {
  match failure {
    toggle.ToggleError.Override {..} => true
    else => false
  }
}

proc test_refuses_an_explicit_override(base: Path, source: Path) -> Result[Unit, Error] {
  for value in ["\"0\"", "\"true\"", "1"] {
    let settings = "{\n  \"env\": {\n    \"CLAUDE_CODE_EXPERIMENTAL_CODE_MODE\": " + value + "\n  }\n}\n"
    let fixture = checkout(base, source, settings, tag: value)?
    match toggle.apply(fixture.repo) {
      Err(failure) => {
        xsh_test.expect(is_override(failure), f"expected the override refusal for {value}")?
        xsh_test.has(value, failure.message, "edit it by hand")?
      }
      Ok(_) => { return Err(xsh_test.TestError.Failed(f"the toggle accepted {value}")) }
    }
    xsh_test.same(value, read(fixture)?, settings)?
  }
  Ok()
}

proc test_refuses_settings_it_cannot_edit_line_by_line(base: Path, source: Path) -> Result[Unit, Error] {
  let no_block = "{\"env\": {\"A\": \"1\"}}"
  let fixture = checkout(base, source, no_block, tag: "block")?
  match toggle.apply(fixture.repo) {
    Err(toggle.ToggleError.NoBlock {..}) => {}
    else => { return Err(xsh_test.TestError.Failed("expected the one-env-block refusal")) }
  }
  xsh_test.same("single-line env", read(fixture)?, no_block)?
  let no_env = "{\n  \"model\": \"opus\"\n}\n"
  let second = checkout(base, source, no_env, tag: "env")?
  match toggle.apply(second.repo) {
    Err(toggle.ToggleError.NoEnv {..}) => {}
    else => { return Err(xsh_test.TestError.Failed("expected the env-object refusal")) }
  }
  xsh_test.same("no env", read(second)?, no_env)?
  let broken = checkout(base, source, "{", tag: "broken")?
  match toggle.apply(broken.repo) {
    Err(toggle.ToggleError.NotJson {..}) => {}
    else => { return Err(xsh_test.TestError.Failed("expected the not-JSON refusal")) }
  }
  xsh_test.same("broken", read(broken)?, "{")
}

proc test_status_and_cli(base: Path, source: Path, root: Str) -> Result[Unit, Error] {
  let fixture = checkout(base, source, null)?
  xsh_test.same_int("--status", toggle.run_cli(["--status"], fixture.repo), 0)?
  xsh_test.same_int("--bogus", toggle.run_cli(["--bogus"], fixture.repo), 2)?
  let launched = xsh_test.exec(["sh", f"{root}/tools/code-mode/toggle", "--bogus"], source)?
  xsh_test.same_int("cli exit", launched.code, 2)?
  xsh_test.has("cli usage", launched.err, "usage: toggle [--status]")?
  xsh_test.same_int("flip", toggle.run_cli([], fixture.repo), 0)?
  xsh_test.expect(toggle.enabled(read(fixture)?)?, "the toggle left Code Mode on")
}

proc test_shim_preserves_the_environment_opt_in(base: Path, source: Path) -> Result[Unit, Error] {
  let home = fp"{base}/home"
  let bin = fp"{home}/.local/bin"
  bin.mkdir(parents: true)?
  xsh_test.write_exec(fp"{bin}/harness-enabled", "#!/bin/sh\n[ \"$1\" = claude ]\n")?
  xsh_test.write_exec(fp"{bin}/agent-admit", "#!/bin/sh\nwhile [ \"$1\" != -- ]; do shift; done\nshift\nexec \"$@\"\n")?
  let probe = r"""#!/bin/sh
printf "%s|%s" "${CLAUDE_CODE_EXPERIMENTAL_CODE_MODE-unset}" "$*"
"""
  xsh_test.write_exec(fp"{bin}/claude", probe)?
  let shim = fp"{source}/dotfiles/base/.local/lib/harness-shims/claude"
  var base_overlay: Map[Str] = {}
  base_overlay["HOME"] = home.display()
  base_overlay["PATH"] = "/usr/bin:/bin"
  var with_one = base_overlay
  with_one[toggle.VARIABLE] = "1"
  var with_zero = base_overlay
  with_zero[toggle.VARIABLE] = "0"
  let argv = ["sh", shim.display(), "--resume", "x"]
  let on = xsh_test.exec(argv, source, overlay: with_one)?
  xsh_test.same_int("shim exit with 1: " + on.err, on.code, 0)?
  xsh_test.same("variable 1", on.out, "1|--resume x")?
  let off = xsh_test.exec(argv, source, overlay: with_zero)?
  xsh_test.same_int("shim exit with 0: " + off.err, off.code, 0)?
  xsh_test.same("variable 0", off.out, "0|--resume x")?
  let unset = xsh_test.exec(argv, source, overlay: base_overlay, drop: [toggle.VARIABLE])?
  xsh_test.same_int("shim exit unset: " + unset.err, unset.code, 0)?
  xsh_test.same("variable unset", unset.out, "unset|--resume x")
}

proc run_case(name: Str, root: Str) -> Result[Unit, Error] {
  let source = Path(root)
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let base = scratch.host_path()?
  match name {
    "on-adds-only-the-variable-and-stages-only-settings" => test_on_adds_only_the_variable_and_stages_only_settings(base, source)
    "shipped-settings-are-the-toggles-own-output" => test_shipped_settings_are_the_toggles_own_output(base, source)
    "on-off-on-restores-bytes" => test_on_off_on_restores_bytes(base, source)
    "off-when-the-variable-is-not-last" => test_off_when_the_variable_is_not_last(base, source)
    "leaves-existing-staged-work-alone" => test_leaves_existing_staged_work_alone(base, source)
    "refuses-unstaged-settings-edits" => test_refuses_unstaged_settings_edits(base, source)
    "refuses-an-explicit-override" => test_refuses_an_explicit_override(base, source)
    "refuses-settings-it-cannot-edit-line-by-line" => test_refuses_settings_it_cannot_edit_line_by_line(base, source)
    "status-and-cli" => test_status_and_cli(base, source, root)
    "shim-preserves-the-environment-opt-in" => test_shim_preserves_the_environment_opt_in(base, source)
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

const CASES = [
  "on-adds-only-the-variable-and-stages-only-settings", "shipped-settings-are-the-toggles-own-output", "on-off-on-restores-bytes",
  "off-when-the-variable-is-not-last", "leaves-existing-staged-work-alone", "refuses-unstaged-settings-edits",
  "refuses-an-explicit-override", "refuses-settings-it-cannot-edit-line-by-line", "status-and-cli",
  "shim-preserves-the-environment-opt-in",
]

let root = args[0]
let selected = if args.len() > 1 { args[1..] } else { CASES }
var failures = 0
for name in selected {
  if !rig.run_named(name, run_case(name, root)) { failures += 1 }
}
exit rig.finish(failures, selected.len())
