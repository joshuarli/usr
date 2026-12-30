use policy_cli
use policy_data as data
use policy_fixture as fixture
use toggle_core
use xsh_test

type Checkout = {root: Path, paths: List[Str]}
type Subject = {id: data.Switch, on: Bool, projection: Str}
type OtherClaim = {schema_version: Int, area: Str, owner: Str, branch: Str?, worktree: Str, pid: Int, host: Str, started: Str, started_epoch_ms: Int}

const CONFIG = "harnesses.json"
const CODE_MODE = "tools/pi/codemode-policy.json"
const SUBJECTS: List[Subject] = [
  Subject(id: .SubagentBridge, on: false, projection: fixture.BRIDGE_README),
  Subject(id: .DevinFree, on: true, projection: fixture.SKILL_PATH),
  Subject(id: .CodexBridgeWorker, on: true, projection: fixture.BRIDGE_README),
]
const CASES = [
  "two-toggles-restore-files-and-index",
  "unrelated-work-survives-a-toggle",
  "unstaged-or-untracked-affected-files-are-refused",
  "staged-authored-edits-survive-both-directions",
  "stale-projections-and-another-claim-refuse-a-toggle",
  "runtime-selection-is-idempotent-and-changes-one-switch",
  "code-mode-changes-only-its-own-switch",
  "invalid-code-mode-policies-are-refused",
  "code-mode-keeps-unrelated-work-and-refuses-unstaged-edits",
  "unknown-commands-print-usage-through-the-launcher",
]

let source = p".".resolve()?

proc git(at: Checkout, argv: List[Str]) -> Result[Str, Error] {
  let result = xsh_test.exec(["git", "-C", f"{at.root}", @argv], at.root)?
  xsh_test.same_int(f"git {argv[0]}: {result.err}", result.code, 0)?
  Ok(result.out.trim())
}

proc read(at: Checkout, path: Str) -> Result[Str, Error] {
  fp"{at.root}/{path}".read_text()
}

proc save(at: Checkout, path: Str, text: Str) -> Result[Unit, Error] {
  fp"{at.root}/{path}".write(text)?
  Ok()
}

proc checkout(root: Path, id: data.Switch, on: Bool, code_mode: Str) -> Result[Checkout, Error] {
  let switches = data.parse_switches(fp"{source}/{CONFIG}".read_text()?)?
  root.mkdir()?
  let paths = [@fixture.populate(source, root, data.policy_for(data.with_switch(switches, id, on), data.ROUTE_IDS))?, CONFIG]
  let at = Checkout(root:, paths:)
  fp"{root}/tools/pi".mkdir(parents: true)?
  for {key: path, value: text} in {
    [CODE_MODE]: code_mode, ".gitignore": ".work/\n", "owner-staged.txt": "original staged file\n", "owner-unstaged.txt": "original unstaged file\n",
  } { save(at, path, text)? }
  let _ = git(at, ["init", "-q"])?
  let _ = git(at, ["config", "user.name", "Toggle Test"])?
  let _ = git(at, ["config", "user.email", "toggle-test@example.invalid"])?
  let _ = git(at, ["add", "."])?
  let _ = git(at, ["-c", "core.hooksPath=/dev/null", "commit", "-qm", "fixture"])?
  Ok(at)
}

proc subject_checkout(root: Path, subject: Subject) -> Result[Checkout, Error] {
  checkout(root, subject.id, subject.on, "{\"enabled\": true}\n")
}

proc staged(at: Checkout) -> Result[List[Str], Error] {
  let names = git(at, ["diff", "--cached", "--name-only"])?
  Ok(if names == "" { [] } else { names.split("\n") |> sort-by . })
}

proc unstaged(at: Checkout, want: Str) -> Result[Unit, Error] {
  xsh_test.same("unstaged files", git(at, ["diff", "--name-only"])?, want)
}

proc index(at: Checkout) -> Result[Str, Error] {
  git(at, ["write-tree"])
}

proc refused(label: Str, outcome: Result[toggle_core.Change, Error], needle: Str) -> Result[Unit, Error] {
  match outcome {
    Ok(_) => xsh_test.expect(false, f"{label}: changed the switch")
    Err(failure) => xsh_test.has(label, failure.message, needle)
  }
}

proc flipped(at: Checkout, id: data.Switch, on: Bool) -> Result[List[Str], Error] {
  let change = toggle_core.set_switch(at.root, id, null)?
  xsh_test.expect(change.enabled == on, f"{id} ended {change.enabled}")?
  Ok(change.paths)
}

proc round_trip(root: Path, subject: Subject) -> Result[Unit, Error] {
  let at = subject_checkout(root, subject)?
  let before = fixture.snapshot(at.root, at.paths)?
  let tree = index(at)?
  let config = read(at, CONFIG)?
  let paths = flipped(at, subject.id, !subject.on)?
  xsh_test.same("config", read(at, CONFIG)?, config.replace(f"\"{subject.id}\": {subject.on}", with: f"\"{subject.id}\": {!subject.on}"))?
  xsh_test.expect(CONFIG in paths and fixture.SKILL_PATH in paths, f"changed {paths.join(", ")}")?
  xsh_test.expect(staged(at)? == (paths |> sort-by .), "staged files differ from the reported ones")?
  unstaged(at, "")?
  let _ = flipped(at, subject.id, subject.on)?
  xsh_test.expect(fixture.snapshot(at.root, at.paths)? == before, "files were not restored")?
  xsh_test.same("index", index(at)?, tree)?
  xsh_test.expect(staged(at)? == [], "files are still staged")?
  unstaged(at, "")
}

proc unrelated_work(root: Path, subject: Subject) -> Result[Unit, Error] {
  let at = subject_checkout(root, subject)?
  save(at, "owner-staged.txt", "owner staged change\n")?
  let _ = git(at, ["add", "owner-staged.txt"])?
  save(at, "owner-unstaged.txt", "owner unstaged change\n")?
  save(at, "owner-untracked.txt", "owner untracked file\n")?
  let owned = git(at, ["diff", "--cached", "--", "owner-staged.txt"])?
  let tree = index(at)?
  let paths = flipped(at, subject.id, !subject.on)?
  xsh_test.expect(staged(at)? == ([@paths, "owner-staged.txt"] |> sort-by .), "staged files differ from the reported ones")?
  xsh_test.same("owner diff", git(at, ["diff", "--cached", "--", "owner-staged.txt"])?, owned)?
  unstaged(at, "owner-unstaged.txt")?
  xsh_test.same("untracked", git(at, ["ls-files", "--others", "--exclude-standard"])?, "owner-untracked.txt")?
  let _ = flipped(at, subject.id, subject.on)?
  xsh_test.same("index", index(at)?, tree)?
  unstaged(at, "owner-unstaged.txt")
}

proc dirty_projection(root: Path, subject: Subject) -> Result[Unit, Error] {
  root.mkdir()?
  for untracked in [false, true] {
    let at = subject_checkout(fp"{root}/{untracked}", subject)?
    save(at, subject.projection, read(at, subject.projection)? + "\nOwner-authored note.\n")?
    if untracked { let _ = git(at, ["rm", "-q", "--cached", subject.projection])? }
    let before = fixture.snapshot(at.root, at.paths)?
    let tree = index(at)?
    refused(f"untracked {untracked}", toggle_core.set_switch(at.root, subject.id, null), if untracked { "did not match any file" } else { "Stage or stash unstaged changes" })?
    xsh_test.expect(fixture.snapshot(at.root, at.paths)? == before, "a refused toggle changed a file")?
    xsh_test.same("index", index(at)?, tree)?
  }
}

proc staged_edits(root: Path, subject: Subject) -> Result[Unit, Error] {
  let at = subject_checkout(root, subject)?
  let authored = read(at, subject.projection)? + "\nOwner-authored staged note.\n"
  save(at, subject.projection, authored)?
  let _ = git(at, ["add", subject.projection])?
  let tree = index(at)?
  let _ = flipped(at, subject.id, !subject.on)?
  xsh_test.has("staged note", git(at, ["show", f":{subject.projection}"])?, "Owner-authored staged note")?
  let _ = flipped(at, subject.id, subject.on)?
  xsh_test.same("projection", read(at, subject.projection)?, authored)?
  xsh_test.same("index", index(at)?, tree)
}

proc stale_or_claimed(root: Path, subject: Subject) -> Result[Unit, Error] {
  let at = subject_checkout(root, subject)?
  let current = read(at, fixture.JSON_PATH)?
  save(at, fixture.JSON_PATH, current + "\n")?
  let before = fixture.snapshot(at.root, at.paths)?
  let tree = index(at)?
  refused("stale", toggle_core.set_switch(at.root, subject.id, null), "Stale policy outputs")?
  xsh_test.expect(fixture.snapshot(at.root, at.paths)? == before, "a refused toggle changed a file")?
  xsh_test.same("stale index", index(at)?, tree)?
  save(at, fixture.JSON_PATH, current)?
  let config = read(at, CONFIG)?
  let other = fp"{at.root}/.work/other"
  let _ = git(at, ["worktree", "add", "-q", "--detach", f"{other}"])?
  let now = time.now()
  let claims = fp"{at.root}/.work/policy-claim"
  claims.mkdir(parents: true)?
  fp"{claims}/claim.json".write(json.encode(OtherClaim(schema_version: 1, area: "policy", owner: "session:toggle-other", branch: null,
    worktree: f"{other.resolve()?}", pid: 1, host: system.hostname()?, started: time.format_ms(now, "%Y-%m-%dT%H:%M:%S.%3NZ", utc: true)?, started_epoch_ms: now), pretty: true)?)?
  refused("claimed", toggle_core.set_switch(at.root, subject.id, null), "policy claim held by another live session")?
  xsh_test.same("claimed config", read(at, CONFIG)?, config)?
  xsh_test.same("claimed index", index(at)?, tree)
}

proc runtime_selection(root: Path) -> Result[Unit, Error] {
  let at = checkout(root, .FxWorker, false, "{\"enabled\": true}\n")?
  let config = read(at, CONFIG)?
  let before = fixture.snapshot(at.root, at.paths)?
  let tree = index(at)?
  xsh_test.same_int("pi", policy_cli.run_cli(["runtime", "pi"], at.root)?, 0)?
  xsh_test.same("unchanged index", index(at)?, tree)?
  xsh_test.same_int("fx", policy_cli.run_cli(["runtime", "fx"], at.root)?, 0)?
  xsh_test.same("fx config", read(at, CONFIG)?, config.replace("\"fx-worker\": false", with: "\"fx-worker\": true"))?
  let selected = index(at)?
  xsh_test.expect(selected != tree and CONFIG in staged(at)?, "selecting fx staged nothing")?
  let again = toggle_core.set_switch(at.root, .FxWorker, true)?
  xsh_test.expect(again == toggle_core.Change(enabled: true, paths: []), "selecting fx twice changed files")?
  xsh_test.same("fx index", index(at)?, selected)?
  xsh_test.same_int("back", policy_cli.run_cli(["runtime", "pi"], at.root)?, 0)?
  xsh_test.expect(fixture.snapshot(at.root, at.paths)? == before, "files were not restored")?
  xsh_test.same("restored index", index(at)?, tree)
}

proc code_mode_switch(root: Path) -> Result[Unit, Error] {
  let current = fp"{source}/{CODE_MODE}".read_text()?
  let at = checkout(root, .FxWorker, false, current)?
  let tree = index(at)?
  let off = toggle_core.toggle_pi_code_mode(at.root)?
  xsh_test.expect(off == toggle_core.Change(enabled: false, paths: [CODE_MODE]), "off changed other files")?
  xsh_test.same("off", read(at, CODE_MODE)?, current.replace("\"enabled\": true", with: "\"enabled\": false"))?
  xsh_test.expect(staged(at)? == [CODE_MODE], "off staged other files")?
  let on = toggle_core.toggle_pi_code_mode(at.root)?
  xsh_test.expect(on == toggle_core.Change(enabled: true, paths: [CODE_MODE]), "on changed other files")?
  xsh_test.same("on", read(at, CODE_MODE)?, current)?
  xsh_test.same("index", index(at)?, tree)
}

proc invalid_code_mode(root: Path) -> Result[Unit, Error] {
  root.mkdir()?
  let policies: Map[Str] = {empty: "{}", quoted: "{\"enabled\":\"true\"}", repeated: "{\"enabled\":true,\"enabled\":false}"}
  for {key: name, value: text} in policies {
    let at = checkout(fp"{root}/{name}", .FxWorker, false, text)?
    let tree = index(at)?
    refused(name, toggle_core.toggle_pi_code_mode(at.root), "must contain one enabled boolean")?
    xsh_test.same(name, read(at, CODE_MODE)?, text)?
    xsh_test.same(name, index(at)?, tree)?
  }
}

proc code_mode_unrelated(root: Path) -> Result[Unit, Error] {
  let at = checkout(root, .FxWorker, false, "{\n  \"enabled\": true\n}\n")?
  save(at, "owner-staged.txt", "owner change\n")?
  let _ = git(at, ["add", "owner-staged.txt"])?
  let _ = toggle_core.toggle_pi_code_mode(at.root)?
  xsh_test.expect(staged(at)? == ["owner-staged.txt", CODE_MODE], "off staged other files")?
  let _ = toggle_core.toggle_pi_code_mode(at.root)?
  xsh_test.expect(staged(at)? == ["owner-staged.txt"], "on left files staged")?
  let dirty = "{\n  \"enabled\": false\n}\n"
  save(at, CODE_MODE, dirty)?
  refused("dirty", toggle_core.toggle_pi_code_mode(at.root), "Stage or stash")?
  xsh_test.same("dirty", read(at, CODE_MODE)?, dirty)
}

proc unknown_commands() -> Result[Unit, Error] {
  for argv in [[], ["toggle"], ["toggle", "codex"], ["toggle", "devin-free", "extra"], ["generate", "--write"], ["generate", "--check", "--json"],
               ["runtime"], ["runtime", "unknown"], ["runtime", "fx", "pi"]] {
    let result = xsh_test.exec(["sh", f"{source}/tools/policy/policy.sh", @argv], source)?
    let label = f"[{argv.join(" ")}]"
    xsh_test.same_int(label, result.code, 2)?
    xsh_test.has(label, result.err, "usage: sh tools/policy/policy.sh COMMAND")?
    xsh_test.same(label, result.out, "")?
  }
  let help = xsh_test.exec(["sh", f"{source}/tools/policy/policy.sh", "--help"], source)?
  xsh_test.same_int("help", help.code, 0)?
  xsh_test.has("help", help.out, "generate --check")
}

proc each_subject(name: Str, scratch: Path) -> Result[Unit, Error] {
  for subject in SUBJECTS {
    let root = fp"{scratch}/{subject.id}"
    let outcome = match name {
      "two-toggles-restore-files-and-index" => round_trip(root, subject)
      "unrelated-work-survives-a-toggle" => unrelated_work(root, subject)
      "unstaged-or-untracked-affected-files-are-refused" => dirty_projection(root, subject)
      "staged-authored-edits-survive-both-directions" => staged_edits(root, subject)
      "stale-projections-and-another-claim-refuse-a-toggle" => stale_or_claimed(root, subject)
      else => Err(xsh_test.TestError.Failed("unknown case"))
    }
    match outcome {
      Ok(_) => {}
      Err(failure) => { return Err(xsh_test.TestError.Failed(f"{subject.id}: {failure.message}")) }
    }
  }
}

proc dispatch(name: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let temp = scratch.host_path()?
  let root = fp"{temp}/checkout"
  match name {
    "runtime-selection-is-idempotent-and-changes-one-switch" => runtime_selection(root)
    "code-mode-changes-only-its-own-switch" => code_mode_switch(root)
    "invalid-code-mode-policies-are-refused" => invalid_code_mode(root)
    "code-mode-keeps-unrelated-work-and-refuses-unstaged-edits" => code_mode_unrelated(root)
    "unknown-commands-print-usage-through-the-launcher" => unknown_commands()
    else => each_subject(name, temp)
  }
}

let wanted = if args.len() > 0 { args } else { CASES }
var failures = 0
for name in wanted {
  if !xsh_test.report(name, dispatch(name)) { failures += 1 }
}
exit 1 when failures > 0
print f"{wanted.len()} cases passed"
