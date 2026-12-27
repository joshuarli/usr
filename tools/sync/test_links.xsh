##! XSH link reconciliation and adversarial filesystem safety cases.
##!
##! Every case runs in a fresh scratch home and Git repository, in process against sync_links and sync_ownership. The numbered cases mirror the historical sym shell scenarios without installing anything in the developer's HOME. The interrupted-journal cases restore a journal an earlier run left from `fixtures/test_links/` and check what recovery leaves behind.

use sync_links
use sync_ownership
use xsh_prepared as xp

const MODULE = "test_links"
const ZERO_STAGE = ".sync-link-00000000000000000000000000000000"
const SEED_PLACEHOLDER = "<fingerprint>"
const T44 = "XshLinkTests.test_44_persistence_failure_after_symlink_is_recovered"
const CORRUPTED = "XshLinkTests.test_a_corrupted_fixture_fails_the_replay"

type World = {root: Path, home: Path, owned: Path, found: Map[Str]}

proc git(w: World, arguments: List[Str]) -> Result[Unit, Error] {
  let ran = xp.exec(["/usr/bin/git"] + arguments, w.found, w.root)?
  xp.expect(ran.code == 0, f"git {arguments.join(separator: " ")}: {ran.err}")
}

proc world(c: xp.Case) -> Result[World, Error] {
  fp"{c.root}/dotfiles/base".mkdir(parents: true)?
  fp"{c.root}/dotfiles/linux".mkdir(parents: true)?
  let home = fp"{c.root}/home"
  home.mkdir()?
  let w = World(root: c.root, home: home, owned: fp"{c.root}/owned", found: xp.environment(c.root, {}, home: home)?)
  git(w, ["init", "-q", c.root.display()])?
  Ok(w)
}

pure owning(w: World, owned: Path) -> World {
  World(root: w.root, home: w.home, owned: owned, found: w.found)
}

proc source(w: World, relative: Str, text: Str = "content", layer: Str = "base") -> Result[Path, Error] {
  let location = fp"{w.root}/dotfiles/{layer}/{Path(relative)}"
  location.parent().mkdir(parents: true)?
  location.write(text)?
  Ok(location)
}

proc put(w: World, relative: Str, text: Str = "content", layer: Str = "base") -> Result[Unit, Error] {
  let _ = source(w, relative, text, layer)?
  Ok()
}

proc marker(w: World, relative: Str) -> Result[Unit, Error] {
  put(w, relative + "/.sym-dir", "")
}

proc track(w: World) -> Result[Unit, Error] {
  git(w, ["-C", w.root.display(), "add", "dotfiles/base", "dotfiles/linux"])
}

proc home_file(w: World, relative: Str) -> Path {
  fp"{w.home}/{Path(relative)}"
}

proc linked(location: Path) -> Bool {
  xp.kind_at(location) == "symlink"
}

proc live(location: Path) -> Bool {
  xp.followed_kind(location) != ""
}

proc point(location: Path) -> Result[Str, Error] {
  Ok(location.readlink()?.display())
}

proc relink(location: Path, text: Str) -> Result[Unit, Error] {
  location.unlink()?
  location.symlink(to: Path(text))
}

proc names_in(directory: Path) -> Result[List[Str], Error] {
  Ok([entry.name for entry in fs.children(directory)? |> collect()] |> sort() |> collect())
}

proc plan_in(w: World, root: Path, target: Path, platform: Str = "linux", host: Str = "fixture") -> Result[sync_links.Plan, Error] {
  let found = env (w.found) { sync_links.discover(root, target, platform, host: host)? }?
  Ok(env (w.found) { sync_links.plan(found, w.owned)? }?)
}

proc plan_at(w: World, target: Path) -> Result[sync_links.Plan, Error] {
  plan_in(w, w.root, target)
}

proc plan_of(w: World) -> Result[sync_links.Plan, Error] {
  plan_in(w, w.root, w.home)
}

proc apply(w: World, plan: sync_links.Plan) -> Result[List[Str], Error] {
  Ok(env (w.found) { sync_links.apply(plan, w.owned)? }?)
}

proc sync(w: World) -> Result[sync_links.Plan, Error] {
  let plan = plan_of(w)?
  xp.expect(plan.conflicts.len() == 0, "conflicts: " + plan.conflicts.join(separator: "; "))?
  let _ = apply(w, plan)?
  Ok(plan)
}

proc settle(w: World) -> Result[Unit, Error] {
  let _ = sync(w)?
  Ok()
}

proc converged_now(w: World) -> Result[Bool, Error] {
  Ok(sync_links.converged(plan_of(w)?))
}

proc classify(failure: Error) -> Str {
  return "LinkError" when failure is sync_links.LinkError.Invalid
  return "LinkApplyError" when failure is sync_links.LinkError.Apply
  return "ValueError" when failure is sync_links.LinkError.Policy or failure is sync_links.LinkError.Journal
  return "FileNotFoundError" when failure.errno == 2
  "OSError"
}

proc raised(label: Str, failure: Error, klass: Str, needle: Str) -> Result[Unit, Error] {
  let found = classify(failure)
  xp.expect(found == klass or (klass == "ValueError" and found == "LinkError"), f"{label}: expected {klass}, got {found}: {failure.message}")?
  if needle != "" { xp.has(label, failure.message, needle)? }
  Ok()
}

proc plan_raises(w: World, target: Path, klass: Str, needle: Str = "") -> Result[Unit, Error] {
  match plan_at(w, target) {
    Ok(_) => xp.fail("plan: expected a failure")
    Err(failure) => raised("plan", failure, klass, needle)
  }
}

proc apply_raises(w: World, plan: sync_links.Plan, klass: Str, needle: Str = "") -> Result[Unit, Error] {
  match apply(w, plan) {
    Ok(_) => xp.fail("apply: expected a failure")
    Err(failure) => raised("apply", failure, klass, needle)
  }
}

pure kinds(plan: sync_links.Plan) -> List[Str] {
  [action.kind for action in plan.actions]
}

pure acts(plan: sync_links.Plan) -> List[Str] {
  [f"{action.kind} {action.path}" for action in plan.actions]
}

pure paths(plan: sync_links.Plan) -> List[Str] {
  [action.path.display() for action in plan.actions]
}

proc claims(w: World) -> Result[List[Str], Error] {
  if xp.has_file(w.owned) { w.owned.read_lines() } else { Ok([]) }
}

proc proof_path(w: World) -> Path {
  Path(f"{w.owned}.verified.json")
}

proc proofs(w: World) -> Result[Map[Any], Error] {
  if !xp.has_file(proof_path(w)) { return Ok({}) }
  Ok(json.read(proof_path(w))?.require(Map[Any])?.get("entries")?.require(Map[Any])?)
}

proc switch_file(w: World, switches: Map[Bool]) -> Result[Unit, Error] {
  fp"{w.root}/harnesses.json".write(json.encode(switches)?)
}

pure every_switch(value: Bool) -> Map[Bool] {
  {name: value for name in sync_links.SWITCH_IDS}
}

pure named(durability: fs.Durability) -> Str {
  if durability == .Barrier { "barrier" } else { "full" }
}

proc mode_is(label: Str, location: Path, want: Int) -> Result[Unit, Error] {
  xp.same_int(label, xp.mode_at(location)?, want)
}

proc t01(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".bashrc")?
  let plan = plan_of(w)?
  xp.same_json("actions", kinds(plan), ["link"])?
  xp.expect(!live(home_file(w, ".bashrc")), "planning created .bashrc")?
  xp.expect(sync_links.lines(plan)[0].starts_with("LINK: "), "the first line is not a LINK line")?
  xp.expect(!xp.has_entry(w.owned), "planning wrote the ownership record")
}

proc t02(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".bashrc")?
  home_file(w, ".bashrc").write("foreign")?
  let plan = plan_of(w)?
  xp.expect(plan.conflicts.len() > 0, "a foreign file is not a conflict")?
  apply_raises(w, plan, "LinkApplyError")?
  xp.same("foreign file", home_file(w, ".bashrc").read_text()?, "foreign")
}

proc t03(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  plan_raises(w, fp"{w.home}/missing", "LinkError")
}

proc t04(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let src = source(w, ".config/mpv/mpv.conf", "x")?
  put(w, ".bashrc", "a")?
  track(w)?
  settle(w)?
  let nested = home_file(w, ".config/mpv/mpv.conf")
  xp.expect(linked(nested), "the nested file is not a link")?
  xp.same("nested target", nested.resolve()?.display(), src.display())?
  xp.same("relative text", point(home_file(w, ".bashrc"))?, sync_links.relpath(fp"{w.root}/dotfiles/base/.bashrc", w.home))
}

proc t05(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, "a")?
  put(w, "b")?
  home_file(w, "b").write("foreign")?
  apply_raises(w, plan_of(w)?, "LinkApplyError")?
  xp.expect(!live(home_file(w, "a")), "a was linked despite the conflict at b")
}

proc t06(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".config/mpv/mpv.conf")?
  settle(w)?
  xp.expect(converged_now(w)?, "the first repeat did not converge")?
  settle(w)?
  xp.same_int("file claims", [line for line in claims(w)? if line.starts_with("F\t")].len(), 1)
}

proc t07(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let src = source(w, ".bashrc")?
  home_file(w, ".bashrc").symlink(to: src)?
  xp.expect(converged_now(w)?, "an absolute link to the same source did not converge")?
  xp.expect(!xp.has_entry(w.owned), "a preexisting link was claimed")
}

proc t08(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".config/mpv/mpv.conf")?
  settle(w)?
  let lines = claims(w)?
  xp.expect(f"F\t{w.home}/.config/mpv/mpv.conf" in lines, "the link is not claimed")?
  xp.expect(f"E\t{w.home}/.config/mpv" in lines, "the mpv directory is not claimed")?
  xp.expect(f"E\t{w.home}/.config" in lines, "the config directory is not claimed")?
  xp.same_int("proofs", proofs(w)?.len(), 1)
}

proc t09(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".bashrc")?
  home_file(w, ".bashrc").symlink(to: fp"{w.root}/alien")?
  xp.expect(plan_of(w)?.conflicts.len() > 0, "an unmanaged link is not a conflict")
}

proc t10(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".config/mpv/mpv.conf")?
  fp"{w.home}/.config/mpv".mkdir(parents: true)?
  home_file(w, ".config/mpv/mpv.conf").write("foreign")?
  xp.expect(plan_of(w)?.conflicts.len() > 0, "an existing file is not a conflict")
}

proc t11(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  marker(w, "agent")?
  put(w, "agent/keep.txt")?
  put(w, "agent/generated.log")?
  put(w, "agent/.gitignore", "generated.log\n")?
  track(w)?
  settle(w)?
  xp.expect(linked(home_file(w, "agent")), "the directory is not a link")?
  xp.same_int("links in home", [entry for entry in fs.children(w.home)? |> collect() if entry.kind == "symlink"].len(), 1)?
  xp.expect(converged_now(w)?, "the directory link did not converge")
}

proc t12(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let dest = home_file(w, ".a/link")
  dest.parent().mkdir()?
  fp"{w.home}/.b/real".mkdir(parents: true)?
  home_file(w, ".b/real/g").write("g")?
  let location = fp"{w.root}/dotfiles/base/.a/link"
  location.parent().mkdir()?
  location.symlink(to: Path("../.b/real"))?
  put(w, ".b/real/f")?
  dest.symlink(to: Path("../.b/real"))?
  settle(w)?
  xp.same("link text", point(dest)?, "../.b/real")?
  xp.expect(linked(home_file(w, ".b/real/f")), "the file in the shared directory is not a link")?
  relink(dest, "../elsewhere")?
  xp.expect(plan_of(w)?.conflicts.len() > 0, "a retargeted link is not a conflict")
}

proc t13(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let location = fp"{w.root}/dotfiles/base/.a/link"
  location.parent().mkdir()?
  location.symlink(to: Path("../x/y"))?
  fp"{w.home}/.a".mkdir()?
  home_file(w, ".a/link").symlink(to: Path("../x/y"))?
  xp.expect(plan_of(w)?.conflicts.len() > 0, "a dangling existing link is not a conflict")
}

proc t14(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".tool/agent/settings.json")?
  fp"{w.home}/.tool".mkdir()?
  home_file(w, ".tool/agent").symlink(to: fp"{w.root}/dotfiles/base/.tool/agent")?
  let plan = plan_of(w)?
  xp.expect([item for item in plan.conflicts if "unsafe symlinked parent" in item].len() > 0, "the symlinked parent is not refused")?
  apply_raises(w, plan, "LinkApplyError")
}

proc t15(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".a/f")?
  let target = fp"{w.root}/outer/keep/home"
  target.mkdir(parents: true)?
  let _ = apply(w, plan_at(w, target)?)?
  xp.expect(linked(fp"{target}/.a/f"), "the link was not made in the outer target")?
  xp.expect(xp.has_dir(target), "the target directory is gone")
}

proc t16(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".cfg/keep")?
  put(w, ".cfg/skip.log")?
  put(w, ".cfg/café")?
  put(w, ".gitignore", "skip.log\n")?
  settle(w)?
  xp.expect(linked(home_file(w, ".cfg/keep")), "keep is not a link")?
  xp.expect(linked(home_file(w, ".cfg/café")), "the non-ASCII name is not a link")?
  xp.expect(!live(home_file(w, ".cfg/skip.log")), "an ignored file was linked")
}

proc t17(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let external = fp"{c.scratch}/non-git-links"
  fp"{external}/dotfiles/base/.a".mkdir(parents: true)?
  fp"{external}/dotfiles/base/.a/f".write("f")?
  fp"{external}/dotfiles/base/d".mkdir()?
  fp"{external}/dotfiles/base/d/.sym-dir".touch(create: true)?
  fp"{external}/dotfiles/base/d/g".write("g")?
  let outside = World(root: external, home: w.home, owned: w.owned, found: w.found.set("GIT_CEILING_DIRECTORIES", c.scratch.display()))
  let plan = plan_in(outside, external, w.home)?
  xp.same_int("actions", plan.actions.len(), 2)?
  let _ = apply(outside, plan)?
  xp.expect(linked(home_file(w, ".a/f")), "the file is not a link")?
  xp.expect(linked(home_file(w, "d")), "the directory is not a link")
}

proc t18(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  marker(w, ".a")?
  marker(w, ".a/inner")?
  put(w, ".a/inner/f")?
  xp.same_json("paths", paths(plan_of(w)?), [home_file(w, ".a").display()])
}

proc t19(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  marker(w, ".a")?
  home_file(w, ".a").symlink(to: fp"{w.root}/alien")?
  xp.expect(plan_of(w)?.conflicts.len() > 0, "a foreign directory link is not a conflict")
}

proc t20(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".f/g")?
  let actual = fp"{w.root}/real/tg"
  actual.mkdir(parents: true)?
  fp"{w.root}/target-link".symlink(to: actual)?
  let _ = apply(w, plan_at(w, fp"{w.root}/target-link")?)?
  xp.expect(linked(fp"{actual}/.f/g"), "the link was not made through the target link")
}

proc t21(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  marker(w, ".agents/skills")?
  put(w, ".agents/skills/keep")?
  let adapter = fp"{w.root}/dotfiles/base/.tool/skills"
  adapter.parent().mkdir()?
  adapter.symlink(to: Path("../.agents/skills"))?
  fp"{w.home}/.tool".mkdir()?
  home_file(w, ".tool/skills").symlink(to: Path("../.agents/skills"))?
  let plan = plan_of(w)?
  xp.expect(plan.conflicts.len() == 0, "conflicts: " + plan.conflicts.join(separator: "; "))?
  let _ = apply(w, plan)?
  xp.expect(live(home_file(w, ".tool/skills/keep")), "the skills directory does not resolve")
}

proc t22(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, "a")?
  let plan = plan_of(w)?
  xp.expect([action for action in plan.actions if !(action.path == w.home or action.path.starts_with(w.home))].len() == 0, "an action escapes the home")?
  xp.same_int("actions", plan.actions.len(), 1)
}

proc t23(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".cfg/f")?
  settle(w)?
  let before = w.owned.read_text()?
  settle(w)?
  xp.same("record", w.owned.read_text()?, before)
}

proc t24(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let src = source(w, ".cfg/f")?
  fp"{w.home}/.cfg".mkdir()?
  home_file(w, ".cfg/f").symlink(to: src)?
  settle(w)?
  xp.expect(!xp.has_entry(w.owned), "a preexisting correct link was claimed")
}

proc t27(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".keep")?
  let stale = source(w, ".stale")?
  settle(w)?
  home_file(w, ".unowned").symlink(to: fp"{w.root}/elsewhere")?
  stale.unlink()?
  let plan = plan_of(w)?
  xp.same_json("actions", kinds(plan), ["prune"])?
  let _ = apply(w, plan)?
  xp.expect(!linked(home_file(w, ".stale")), "the removed source's link is still there")?
  xp.expect(linked(home_file(w, ".keep")), "the kept link is gone")?
  xp.expect(linked(home_file(w, ".unowned")), "an unowned link was pruned")?
  xp.expect(f"F\t{w.home}/.stale" not in claims(w)?, "the pruned link is still claimed")
}

proc t28(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, "a\tb")?
  plan_raises(w, w.home, "LinkError")?
  xp.expect(!live(home_file(w, "a\tb")), "a tab name was linked")
}

proc t29(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  marker(w, ".cfg")?
  put(w, ".cfg/f")?
  let _ = apply(w, plan_of(w)?)?
  xp.expect(linked(home_file(w, ".cfg")), "the directory is not a link")
}

proc t30(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let target = fp"{w.root}/with\ttab"
  target.mkdir()?
  put(w, ".a")?
  plan_raises(w, target, "LinkError")
}

proc t31(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let src = source(w, ".moved")?
  settle(w)?
  let moved = fp"{w.root}/dotfiles/linux/.moved"
  src.rename(to: moved)?
  let plan = plan_of(w)?
  xp.same_json("actions", kinds(plan), ["replace"])?
  let _ = apply(w, plan)?
  xp.same("moved link", home_file(w, ".moved").resolve()?.display(), moved.display())?
  xp.expect(converged_now(w)?, "the move did not converge")
}

proc t32(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let stale = source(w, ".stale")?
  settle(w)?
  stale.unlink()?
  home_file(w, ".stale").unlink()?
  let plan = plan_of(w)?
  xp.same_json("actions", kinds(plan), ["forget"])?
  let _ = apply(w, plan)?
  xp.expect(f"F\t{w.home}/.stale" not in claims(w)?, "the absent link is still claimed")
}

proc t33(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".a")?
  let plan = plan_of(w)?
  home_file(w, ".a").write("foreign")?
  apply_raises(w, plan, "LinkApplyError", "changed since planning")?
  xp.same("foreign file", home_file(w, ".a").read_text()?, "foreign")
}

proc t34(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".a")?
  settle(w)?
  home_file(w, ".a").unlink()?
  home_file(w, ".a").write("custom")?
  put(w, ".b")?
  let plan = plan_of(w)?
  xp.expect(plan.conflicts.len() > 0, "a replaced owned path is not a conflict")?
  apply_raises(w, plan, "LinkApplyError")?
  xp.same("custom file", home_file(w, ".a").read_text()?, "custom")?
  xp.expect(!live(home_file(w, ".b")), ".b was linked despite the conflict")
}

proc t35(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".dup", layer: "base")?
  put(w, ".dup", layer: "linux")?
  plan_raises(w, w.home, "LinkError", "duplicate")
}

proc t36(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".dir/f")?
  home_file(w, ".dir").symlink(to: fp"{w.root}/outside")?
  fp"{w.root}/outside".mkdir()?
  xp.expect(plan_of(w)?.conflicts.len() > 0, "an escaping parent is not a conflict")?
  xp.expect(!live(fp"{w.root}/outside/f"), "a link escaped through the parent")
}

proc t37(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let src = source(w, ".a")?
  let destination = home_file(w, ".a")
  destination.symlink(to: src)?
  w.owned.write(f"F\t{destination}\n")?
  settle(w)?
  xp.expect(linked(destination), "an unknown legacy link was deleted")?
  xp.expect(destination.display() not in proofs(w)?, "a legacy link was given a proof")
}

proc t38(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".a")?
  settle(w)?
  let prior = w.owned.read_bytes()?
  let prior_proof = proof_path(w).read_bytes()?
  xp.expect(converged_now(w)?, "the repeat did not converge")?
  xp.expect(w.owned.read_bytes()? == prior, "validation rewrote the ownership record")?
  xp.expect(proof_path(w).read_bytes()? == prior_proof, "validation rewrote the proofs")
}

proc t39(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let src = source(w, ".gone")?
  settle(w)?
  src.unlink()?
  let destination = home_file(w, ".gone")
  destination.unlink()?
  let outside = fp"{w.root}/unmanaged"
  outside.write("keep")?
  destination.symlink(to: outside)?
  let plan = plan_of(w)?
  xp.expect(linked(destination), "the foreign link was removed")?
  xp.expect(destination.display() not in paths(plan), "the foreign link was planned for pruning")?
  xp.same("foreign target", destination.resolve()?.display(), outside.display())
}

proc t40(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".a/f")?
  let internal = fp"{w.home}/inside"
  internal.mkdir()?
  home_file(w, ".a").symlink(to: internal)?
  let plan = plan_of(w)?
  xp.expect(plan.conflicts.len() == 0, "conflicts: " + plan.conflicts.join(separator: "; "))?
  let _ = apply(w, plan)?
  xp.expect(linked(fp"{internal}/f"), "the link was not made inside the home")
}

proc t41(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".dir/f")?
  home_file(w, ".dir").mkdir()?
  let plan = plan_of(w)?
  home_file(w, ".dir").remove_dir()?
  let outside = fp"{w.root}/out"
  outside.mkdir()?
  home_file(w, ".dir").symlink(to: outside)?
  apply_raises(w, plan, "LinkApplyError")?
  xp.expect(!live(fp"{outside}/f"), "a link escaped through the swapped parent")
}

proc t42(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let src = source(w, ".gone")?
  settle(w)?
  let dest = home_file(w, ".gone")
  let original = point(dest)?
  dest.unlink()?
  dest.symlink(to: src)?
  xp.expect(point(dest)? != original, "the replacement link has the original text")?
  xp.expect(converged_now(w)?, "the replacement link did not converge")?
  src.unlink()?
  let plan = plan_of(w)?
  xp.expect(dest.display() not in paths(plan), "the replacement was planned for pruning")?
  let _ = apply(w, plan)?
  xp.expect(linked(dest), "the replacement link was removed")?
  xp.same("replacement text", point(dest)?, src.display())
}

proc t43(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let src = source(w, ".old")?
  let dest = home_file(w, ".old")
  dest.symlink(to: src)?
  w.owned.write(f"F\t{dest}\n")?
  src.unlink()?
  xp.expect(dest.display() not in paths(plan_of(w)?), "a legacy record authorized a prune")?
  xp.expect(linked(dest), "the legacy link was removed")
}

proc t69(c: xp.Case) -> Result[Unit, Error] {
  let w0 = world(c)?
  let state = fp"{c.root}/state"
  let w = owning(w0, fp"{state}/owned")
  put(w, ".tracked")?
  let plan = plan_of(w)?
  state.symlink(to: fp"{c.root}/absent/state")?
  match apply(w, plan) {
    Ok(_) => xp.fail("a journal write through a dangling directory link succeeded")?
    Err(failure) => raised("apply", failure, "OSError", "")?
  }
  xp.same_json("home", names_in(w.home)?, [])
}

proc t70(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".tracked")?
  let journal = Path(f"{w.owned}.pending-links")
  journal.mkdir()?
  fp"{journal}/.pending-abcdefgh".write("{\"path\": ")?
  home_file(w, ZERO_STAGE).symlink(to: fp"{w.root}/dotfiles/base/.tracked")?
  let plan = sync(w)?
  xp.expect(plan.pending.len() == 0, "the killed write left a pending link")?
  xp.expect(converged_now(w)?, "the run did not converge")?
  xp.same_json("home", names_in(w.home)?, [".tracked"])
}

proc t48(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".codex/AGENTS.md")?
  let adapter = fp"{w.root}/dotfiles/base/.claude/AGENTS.md"
  adapter.parent().mkdir()?
  adapter.symlink(to: Path("../.codex/AGENTS.md"))?
  track(w)?
  settle(w)?
  let dest = home_file(w, ".claude/AGENTS.md")
  xp.same("mirrored text", point(dest)?, "../.codex/AGENTS.md")?
  adapter.unlink()?
  let plan = plan_of(w)?
  xp.same_json("actions", acts(plan), [f"prune {dest}"])?
  let _ = apply(w, plan)?
  xp.expect(!linked(dest), "the mirrored link was not pruned")?
  xp.expect(linked(home_file(w, ".codex/AGENTS.md")), "the source link is gone")
}

proc t49(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let adapter = fp"{w.root}/dotfiles/base/.tool/rules.md"
  adapter.parent().mkdir(parents: true)?
  adapter.symlink(to: Path("../.shared/rules.md"))?
  track(w)?
  settle(w)?
  let dest = home_file(w, ".tool/rules.md")
  adapter.unlink()?
  xp.expect(dest.display() not in paths(plan_of(w)?), "a mirrored link was pruned although its target is not provided")
}

proc t50(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".codex/AGENTS.md")?
  track(w)?
  fp"{w.home}/.claude".mkdir()?
  let legacy = home_file(w, ".claude/AGENTS.md")
  legacy.symlink(to: Path("../.codex/AGENTS.md"))?
  let plan = plan_of(w)?
  xp.expect(f"prune {legacy}" in acts(plan), "the legacy adapter is not pruned")?
  let _ = apply(w, plan)?
  xp.expect(!linked(legacy), "the legacy adapter is still a link")?
  xp.expect(converged_now(w)?, "the prune did not converge")
}

proc t51(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  fp"{w.home}/.claude".mkdir()?
  let legacy = home_file(w, ".claude/AGENTS.md")
  legacy.symlink(to: Path("../my/AGENTS.md"))?
  xp.expect(legacy.display() not in paths(plan_of(w)?), "a foreign AGENTS.md link was planned")
}

proc t52(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  marker(w, ".agents/skills")?
  put(w, ".agents/skills/review/SKILL.md")?
  track(w)?
  settle(w)?
  xp.same("skills text", point(home_file(w, ".claude/skills"))?, "../.agents/skills")?
  xp.expect(live(home_file(w, ".claude/skills/review/SKILL.md")), "the skill does not resolve")?
  xp.expect(converged_now(w)?, "the skills link did not converge")
}

proc t53(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  marker(w, ".agents/skills")?
  put(w, ".agents/skills/review/SKILL.md")?
  track(w)?
  fp"{w.home}/.claude".mkdir()?
  home_file(w, ".claude/skills").symlink(to: Path("../.agents/skills"))?
  settle(w)?
  xp.expect(live(home_file(w, ".claude/skills/review/SKILL.md")), "the skill does not resolve")?
  xp.expect(converged_now(w)?, "the skills link did not converge")
}

proc t54(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  marker(w, ".agents/skills")?
  put(w, ".agents/skills/review/SKILL.md")?
  let adapter = fp"{w.root}/dotfiles/base/.claude/skills"
  adapter.parent().mkdir()?
  adapter.symlink(to: Path("../.agents/skills"))?
  track(w)?
  plan_raises(w, w.home, "LinkError")
}

proc t55(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".codex/AGENTS.md")?
  put(w, ".agents/instructions/bootstrap.md")?
  let adapter = fp"{w.root}/dotfiles/base/.claude/CLAUDE.md"
  adapter.parent().mkdir()?
  adapter.symlink(to: Path("../.agents/instructions/bootstrap.md"))?
  track(w)?
  fp"{w.home}/.claude".mkdir()?
  let dest = home_file(w, ".claude/CLAUDE.md")
  dest.symlink(to: Path("../.codex/AGENTS.md"))?
  let plan = plan_of(w)?
  xp.expect(plan.conflicts.len() == 0, "conflicts: " + plan.conflicts.join(separator: "; "))?
  xp.expect(f"replace {dest}" in acts(plan), "the legacy adapter is not retargeted")?
  let _ = apply(w, plan)?
  xp.same("retargeted text", point(dest)?, "../.agents/instructions/bootstrap.md")?
  xp.expect(converged_now(w)?, "the retarget did not converge")
}

proc t56(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".agents/instructions/bootstrap.md")?
  let adapter = fp"{w.root}/dotfiles/base/.claude/CLAUDE.md"
  adapter.parent().mkdir()?
  adapter.symlink(to: Path("../.agents/instructions/bootstrap.md"))?
  track(w)?
  fp"{w.home}/.claude".mkdir()?
  let dest = home_file(w, ".claude/CLAUDE.md")
  dest.symlink(to: Path("../my/CLAUDE.md"))?
  xp.expect(plan_of(w)?.conflicts.len() > 0, "unknown CLAUDE.md text is not a conflict")?
  xp.same("kept text", point(dest)?, "../my/CLAUDE.md")
}

proc t59(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  fp"{w.root}/.git/info/exclude".write("/scratch/\n")?
  let nested = fp"{w.root}/scratch/fixture"
  let src = fp"{nested}/dotfiles/base/.profile"
  src.parent().mkdir(parents: true)?
  src.write("managed")?
  let home = fp"{nested}/home"
  home.mkdir()?
  let found = env (w.found) { sync_links.discover(nested, home, "linux")? }?
  xp.same_json("sources", [spec.source.display() for spec in found.desired], [src.resolve()?.display()])
}

proc t60(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".pi/agent/agents/muse-scout.md")?
  put(w, ".pi/agent/agents/scout.md")?
  track(w)?
  settle(w)?
  let stale = home_file(w, ".pi/agent/agents/muse-scout.md")
  xp.expect(linked(stale), "the mirror is not a link")?
  fp"{w.root}/dotfiles/base/.pi/agent/agents/muse-scout.md".unlink()?
  w.owned.unlink()?
  proof_path(w).unlink()?
  let plan = plan_of(w)?
  xp.expect(f"prune {stale}" in acts(plan), "the unrecorded stale mirror is not pruned")?
  let _ = apply(w, plan)?
  xp.expect(!linked(stale), "the stale mirror is still a link")?
  xp.expect(linked(home_file(w, ".pi/agent/agents/scout.md")), "the live mirror is gone")
}

proc t61(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".pi/agent/agents/scout.md")?
  track(w)?
  settle(w)?
  let agents = home_file(w, ".pi/agent/agents")
  let foreign_elsewhere = fp"{agents}/elsewhere.md"
  foreign_elsewhere.symlink(to: fp"{w.root}/elsewhere")?
  let foreign_live = fp"{agents}/mirror.md"
  let live_source = source(w, ".shared/mirror.md")?
  foreign_live.symlink(to: live_source)?
  w.owned.unlink()?
  proof_path(w).unlink()?
  let seen = paths(plan_of(w)?)
  xp.expect(foreign_elsewhere.display() not in seen, "a foreign link was planned for pruning")?
  xp.expect(foreign_live.display() not in seen, "a live foreign link was planned for pruning")
}

proc t62(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  marker(w, ".agents/skills")?
  put(w, ".agents/skills/review/SKILL.md")?
  put(w, ".gemini/config/AGENTS.md")?
  track(w)?
  settle(w)?
  let keep = home_file(w, ".gemini/config/skills")
  keep.symlink(to: Path("../../.agents/skills"))?
  w.owned.unlink()?
  proof_path(w).unlink()?
  xp.expect(keep.display() not in paths(plan_of(w)?), "a live home-relative link was planned")?
  xp.expect(live(keep), "the live link was removed")
}

proc t63(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let switches = every_switch(true)
  switch_file(w, switches)?
  put(w, ".gemini/config/settings.json")?
  put(w, ".gemini/config/agents/usr-worker.md")?
  put(w, ".local/lib/harness-shims/agy")?
  settle(w)?
  let credentials = home_file(w, ".gemini/credentials.json")
  credentials.write("keep credentials")?
  let session = home_file(w, ".gemini/session.json")
  session.write("keep session")?
  switch_file(w, switches.set("antigravity", false))?
  settle(w)?
  xp.expect(!linked(home_file(w, ".gemini/config/settings.json")), "settings stayed linked")?
  xp.expect(!linked(home_file(w, ".gemini/config/agents/usr-worker.md")), "the worker stayed linked")?
  xp.expect(linked(home_file(w, ".local/lib/harness-shims/agy")), "the shim was unlinked")?
  xp.same("credentials", credentials.read_text()?, "keep credentials")?
  xp.same("session", session.read_text()?, "keep session")?
  switch_file(w, switches)?
  settle(w)?
  xp.expect(linked(home_file(w, ".gemini/config/agents/usr-worker.md")), "the worker was not restored")
}

proc t64(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".pi/agent/agents/devin-worker.md")?
  put(w, ".pi/agent/agents/worker.md")?
  put(w, ".pi/agent/settings.json")?
  put(w, ".agents/instructions/AGENTS.md")?
  put(w, ".codex/config.toml")?
  var switches = every_switch(true).set("devin", false).set("codex", false)
  switch_file(w, switches)?
  settle(w)?
  xp.expect(!linked(home_file(w, ".pi/agent/agents/devin-worker.md")), "the devin worker stayed linked")?
  xp.expect(linked(home_file(w, ".pi/agent/agents/worker.md")), "the worker was unlinked")?
  xp.expect(linked(home_file(w, ".agents/instructions/AGENTS.md")), "the shared contract was unlinked")?
  xp.expect(!linked(home_file(w, ".codex/config.toml")), "the codex config stayed linked")?
  switches = switches.set("opencode-go", false)
  switch_file(w, switches)?
  settle(w)?
  xp.expect(!linked(home_file(w, ".pi/agent/agents/worker.md")), "the worker stayed linked")?
  xp.expect(linked(home_file(w, ".pi/agent/settings.json")), "the Pi settings were unlinked")?
  switches = switches.set("pi", false)
  switch_file(w, switches)?
  settle(w)?
  xp.expect(!linked(home_file(w, ".pi/agent/settings.json")), "the Pi settings stayed linked")
}

proc t65(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  switch_file(w, every_switch(true))?
  let prefixes = [pair[0] for pair in sync_links.CONTEXT_HARNESSES]
  for prefix in prefixes { put(w, prefix + "/settings.json")? }
  marker(w, ".claude/agents")?
  put(w, ".claude/agents/custom.md")?
  put(w, ".agents/instructions/AGENTS.md")?
  put(w, ".fx/profiles/interactive/settings.json")?
  settle(w)?
  let xfx_profile = home_file(w, ".fx/profiles/interactive/settings.json")
  xp.expect(linked(xfx_profile), "the XFX profile was not linked")?
  switch_file(w, every_switch(true).set("fx", false))?
  settle(w)?
  xp.expect(linked(xfx_profile), "the XFX profile was unlinked with fx disabled")?
  switch_file(w, every_switch(true).set("xfx", false))?
  settle(w)?
  xp.expect(!linked(xfx_profile), "the XFX profile stayed linked with xfx disabled")?
  switch_file(w, every_switch(true))?
  settle(w)?
  xp.expect(linked(xfx_profile), "the XFX profile was not restored")?
  let replaced = home_file(w, prefixes[0] + "/settings.json")
  replaced.unlink()?
  replaced.symlink(to: fp"{w.root}/foreign")?
  switch_file(w, every_switch(false))?
  settle(w)?
  for prefix in prefixes {
    let location = home_file(w, prefix + "/settings.json")
    if location != replaced { xp.expect(!linked(location), f"{location} stayed linked")? }
  }
  xp.expect(linked(replaced), "the replaced foreign link was removed")?
  xp.same("foreign text", point(replaced)?, f"{w.root}/foreign")?
  xp.expect(!linked(home_file(w, ".claude/agents")), "the agents directory link stayed")?
  xp.expect(linked(home_file(w, ".agents/instructions/AGENTS.md")), "the shared contract was unlinked")?
  xp.expect(!linked(xfx_profile), "the XFX profile stayed linked with every switch off")
}

proc t66(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let reader = fp"{w.root}/tools/sync/harnesses.xsh"
  reader.parent().mkdir(parents: true)?
  reader.touch(create: true)?
  put(w, ".fx/settings.json")?
  plan_raises(w, w.home, "FileNotFoundError")?
  for value in ["{", "{\"codex\": false}"] {
    fp"{w.root}/harnesses.json".write(value)?
    plan_raises(w, w.home, "ValueError")?
  }
  xp.expect(!xp.has_entry(home_file(w, ".fx")), "a failed plan created .fx")
}

proc t71(c: xp.Case) -> Result[Unit, Error] {
  xp.same("same device", named(sync_links.ordering(7, 7)), "barrier")?
  xp.same("state 7, link 8", named(sync_links.ordering(7, 8)), "full")?
  xp.same("state 8, link 7", named(sync_links.ordering(8, 7)), "full")
}

proc t72(c: xp.Case) -> Result[Unit, Error] {
  if system.uname()?.sysname.lower() != "linux" {
    print "note: this case records Linux set-group-ID inheritance and needs a Linux host"
    return Ok()
  }
  let w = world(c)?
  let ran = xp.exec(["/bin/chmod", "2755", w.home.display()], w.found, c.root)?
  xp.expect(ran.code == 0, f"chmod: {ran.err}")?
  let probe = home_file(w, "probe")
  probe.mkdir()?
  let made = xp.mode_at(probe)?
  probe.remove_dir()?
  if made.bit_and(1024) == 0 {
    print "note: this filesystem does not pass a set-group-ID bit to new directories"
    return Ok()
  }
  put(w, ".config/mpv/mpv.conf")?
  settle(w)?
  for parent in [home_file(w, ".config"), home_file(w, ".config/mpv")] {
    xp.same_int(f"{parent} mode", xp.mode_at(parent)?, made)?
  }
  Ok()
}

proc t73(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let state = fp"{c.root}/state"
  state.mkdir()?
  xp.same("examinable", named(env (w.found) { sync_links.ordering_for(state, w.home)? }?), "barrier")?
  xp.same("missing", named(env (w.found) { sync_links.ordering_for(state, fp"{w.home}/gone")? }?), "full")
}

proc t74(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let made = home_file(w, "made")
  made.mkdir()?
  sync_ownership.set_directory_mode(made, 0o755)?
  let target = fp"{w.root}/elsewhere"
  target.mkdir()?
  sync_ownership.set_directory_mode(target, 0o755)?
  let swapped = home_file(w, "swapped")
  swapped.symlink(to: target)?
  let regular = home_file(w, "regular")
  regular.write("")?
  sync_ownership.make_private(made)?
  xp.same_int("made", xp.access_at(made)?, 0o700)?
  xp.has("symlink", refusal(swapped), "not a directory to set a mode on")?
  xp.same_int("target", xp.access_at(target)?, 0o755)?
  xp.has("file", refusal(regular), "not a directory to set a mode on")
}

proc refusal(location: Path) -> Str {
  match sync_ownership.make_private(location) {
    Ok(_) => ""
    Err(failure) => failure.message
  }
}

type Interrupted = {destination: Path, journal: Path}

proc entry_of(journal: Path) -> Result[Map[Any], Error] {
  Ok(json.read(journal)?.require(Map[Any])?)
}

proc stage_of(w: World, journal: Path) -> Result[Path, Error] {
  Ok(home_file(w, entry_of(journal)?.get("stage")?.require(Str)?))
}

proc swapped(seed: Any, root: Path) -> Result[Any, Error] {
  Ok(json.decode(json.encode(seed)?.replace(xp.ROOT_TOKEN, with: root.display()))?)
}

proc journaled(location: Path, device: Int, inode: Int) -> Result[Str, Error] {
  let meta = fs.stat(location)?
  xp.expect(meta.dev == device and meta.ino == inode, f"{location} is not the journaled link")?
  point(location)
}

proc journal_seed(w: World, journal: Path) -> Result[Any, Error] {
  mode_is("journal mode", journal, 0o600)?
  var entry = entry_of(journal)?
  let destination = Path(entry.get("path")?.require(Str)?)
  let stage = home_file(w, entry.get("stage")?.require(Str)?)
  let device = entry.get("device")?.require(Int)?
  let inode = entry.get("inode")?.require(Int)?
  var links: Map[Str] = {}
  if linked(stage) { links = links.set("stage", journaled(stage, device, inode)?) }
  if linked(destination) { links = links.set("destination", journaled(destination, device, inode)?) }
  xp.expect(links.len() > 0, "neither the stage nor the destination is a link")?
  entry = entry.remove("device").remove("inode").set("stage", ZERO_STAGE)
  var proof: Any = null
  if xp.has_file(proof_path(w)) {
    mode_is("proof mode", proof_path(w), 0o600)?
    let document = json.read(proof_path(w))?.require(Map[Any])?
    let entries = document.get("entries")?.require(Map[Any])?
    let claim = entries.get(destination.display())?.require(Map[Any])?
    xp.same("proof fingerprint", claim.get("fingerprint")?.require(Str)?, xp.fingerprint(destination, .File)? ?? "")?
    proof = document.set("entries", entries.set(destination.display(), claim.set("fingerprint", SEED_PLACEHOLDER)))
  }
  if xp.has_file(w.owned) { mode_is("record mode", w.owned, 0o600)? }
  Ok({journal: entry, links: links, claims: claims(w)?, proof: proof})
}

proc restore_journal_seed(w: World, seed: Map[Any]) -> Result[Path, Error] {
  let root = w.root.display()
  let entry = swapped(seed.get("journal")?, w.root)?.require(Map[Any])?
  let destination = Path(entry.get("path")?.require(Str)?)
  xp.same("journaled destination", destination.display(), home_file(w, ".tracked").display())?
  xp.same("journaled target", entry.get("target")?.require(Str)?, w.home.display())?
  xp.same("journaled stage", entry.get("stage")?.require(Str)?, ZERO_STAGE)?
  let stage = home_file(w, ZERO_STAGE)
  let links = swapped(seed.get("links")?, w.root)?.require(Map[Str])?
  if "stage" in links {
    stage.symlink(to: Path(links.get("stage")?))?
    if "destination" in links { fs.link(stage, destination)? }
  } else {
    destination.symlink(to: Path(links.get("destination")?))?
  }
  let meta = fs.stat(if "stage" in links { stage } else { destination })?
  let journal_dir = Path(f"{w.owned}.pending-links")
  journal_dir.mkdir()?
  sync_ownership.make_private(journal_dir)?
  let journal = fp"{journal_dir}/{hash.sha256(bytes.from_text(destination.display())).hex()}.json"
  journal.write(json.encode(entry.set("device", meta.dev).set("inode", meta.ino))? + "\n", mode: 0o600)?
  let lines = swapped(seed.get("claims")?, w.root)?.require(List[Str])?
  if lines.len() > 0 { w.owned.write(lines.join(separator: "\n") + "\n", mode: 0o600)? }
  let proof = seed.get("proof")?
  if proof != null {
    let document = swapped(proof, w.root)?.require(Map[Any])?
    let entries = document.get("entries")?.require(Map[Any])?
    let claim = entries.get(destination.display())?.require(Map[Any])?
    let current = xp.fingerprint(destination, .File)? ?? ""
    let restored = document.set("entries", entries.set(destination.display(), claim.set("fingerprint", current)))
    proof_path(w).write(json.encode(restored)? + "\n", mode: 0o600)?
  }
  Ok(journal)
}

proc interrupted(c: xp.Case, fixture: xp.Fixture, w: World) -> Result[Interrupted, Error] {
  put(w, ".tracked")?
  let seed = xp.given(fixture)?
  let journal = restore_journal_seed(w, seed.require(Map[Any])?)?
  let observed = journal_seed(w, journal)?
  let portable = json.decode(json.encode(observed)?.replace(w.root.display(), with: xp.ROOT_TOKEN))?
  xp.same_json("journal seed", portable, seed)?
  Ok(Interrupted(destination: home_file(w, ".tracked"), journal: journal))
}

proc recovered(c: xp.Case, fixture: xp.Fixture, w: World, found: Interrupted) -> Result[Unit, Error] {
  xp.expect(converged_now(w)?, "the plan did not converge after recovery")?
  xp.expect(found.destination.display() in proofs(w)?, "the recovered link has no proof")?
  xp.expect(!xp.has_entry(found.journal), "the journal was not removed")?
  xp.check(fixture, xp.tree(w.home, c.root)?)
}

proc t44(c: xp.Case, fixture: xp.Fixture) -> Result[Unit, Error] {
  let w = world(c)?
  let found = interrupted(c, fixture, w)?
  xp.expect(linked(found.destination), "the destination is not a link")?
  let pending = plan_of(w)?
  xp.same_json("pending", [item.display() for item in pending.pending], [found.destination.display()])?
  xp.expect(!sync_links.converged(pending), "a pending link converged")?
  xp.same_json("actions", kinds(pending), [])?
  let _ = apply(w, pending)?
  recovered(c, fixture, w, found)
}

proc t45(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let found = interrupted(c, c.fixture, w)?
  xp.expect(f"F\t{found.destination}" in claims(w)?, "the record lacks the link")?
  xp.expect(found.destination.display() not in proofs(w)?, "the link already has a proof")?
  let _ = apply(w, plan_of(w)?)?
  recovered(c, c.fixture, w, found)
}

proc t46(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let found = interrupted(c, c.fixture, w)?
  found.destination.unlink()?
  found.destination.symlink(to: fp"{w.root}/foreign")?
  apply_raises(w, plan_of(w)?, "LinkApplyError", "pending link destination changed")?
  xp.same("foreign link", sync_links.resolve(found.destination)?.display(), f"{w.root}/foreign")
}

proc t47(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let found = interrupted(c, c.fixture, w)?
  xp.expect(!live(found.destination), "the destination exists")?
  xp.expect(!converged_now(w)?, "the plan converged before the retry")?
  let stage = stage_of(w, found.journal)?
  let inode = fs.stat(stage)?.ino
  let _ = apply(w, plan_of(w)?)?
  xp.expect(linked(found.destination), "the destination is not a link")?
  xp.same_int("inode", fs.stat(found.destination)?.ino, inode)?
  recovered(c, c.fixture, w, found)
}

proc t57(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let found = interrupted(c, c.fixture, w)?
  xp.expect(linked(found.destination), "the destination is not a link")?
  xp.expect(found.destination.display() in proofs(w)?, "the destination has no proof")?
  xp.expect(!linked(stage_of(w, found.journal)?), "the stage is still a link")?
  let _ = apply(w, plan_of(w)?)?
  recovered(c, c.fixture, w, found)
}

proc t58(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let found = interrupted(c, c.fixture, w)?
  stage_of(w, found.journal)?.unlink()?
  let original = home_file(w, "original-link")
  found.destination.rename(to: original)?
  found.destination.symlink(to: original.readlink()?)?
  xp.same("same text", point(found.destination)?, point(original)?)?
  apply_raises(w, plan_of(w)?, "LinkApplyError", "pending link destination changed")?
  let tracked = fp"{w.root}/dotfiles/base/.tracked".display()
  xp.same("destination", found.destination.resolve()?.display(), tracked)?
  xp.same("original", original.resolve()?.display(), tracked)
}

proc a_corrupted_fixture_fails_the_replay(c: xp.Case) -> Result[Unit, Error] {
  let recorded = json.read(fp"{xp.fixtures()?}/{MODULE}/{T44}.json")?.require(List[Any])?
  let seed = recorded[0]
  let tree = recorded[1].require(Map[Str])?
  let directory = fp"{c.scratch}/corrupted"
  directory.mkdir(parents: true)?
  let document: List[Any] = [seed, tree.set(".tracked", tree.get(".tracked")? + " changed")]
  fp"{directory}/{T44}.json".write(json.encode(document)?)?
  let fixture = xp.open_fixture(MODULE, T44, c.root, fp"{c.scratch}/corrupted-observed", directory)?
  match t44(c, fixture) {
    Ok(_) => xp.fail("the corrupted recording replayed")
    Err(failure) => xp.has("corrupted", failure.message, "observation 2")
  }
}

proc t67(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".codex/AGENTS.md")?
  let adapter = fp"{w.root}/dotfiles/base/.config/tool/AGENTS.md"
  adapter.parent().mkdir(parents: true)?
  adapter.symlink(to: Path("../../.codex/AGENTS.md"))?
  track(w)?
  settle(w)?
  let dest = home_file(w, ".config/tool/AGENTS.md")
  xp.same("mirrored text", point(dest)?, "../../.codex/AGENTS.md")?
  adapter.unlink()?
  adapter.write("projection")?
  track(w)?
  let plan = plan_of(w)?
  xp.expect(plan.conflicts.len() == 0, "conflicts: " + plan.conflicts.join(separator: "; "))?
  xp.same_json("actions", acts(plan), [f"replace {dest}"])?
  let _ = apply(w, plan)?
  xp.same("projection", dest.read_text()?, "projection")?
  let projected = fs.stat(dest, follow_symlinks: true)?
  let original = fs.stat(adapter, follow_symlinks: true)?
  xp.expect(projected.dev == original.dev and projected.ino == original.ino, "the link does not name the projection")?
  let hand = home_file(w, ".config/other/AGENTS.md")
  hand.parent().mkdir(parents: true)?
  hand.symlink(to: Path("../../.codex/AGENTS.md"))?
  put(w, ".config/other/AGENTS.md", "projection")?
  track(w)?
  xp.expect(f"{hand} already exists and is not the declared link" in plan_of(w)?.conflicts, "a hand-made link was not refused")
}

proc t68(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".codex/AGENTS.md")?
  put(w, ".config/opencode/AGENTS.md", "projection")?
  put(w, ".fx/AGENTS.md", "projection")?
  track(w)?
  let old = home_file(w, ".config/opencode/AGENTS.md")
  old.parent().mkdir(parents: true)?
  old.symlink(to: Path("../../.codex/AGENTS.md"))?
  let other = home_file(w, ".fx/AGENTS.md")
  other.parent().mkdir(parents: true)?
  other.symlink(to: Path("../.codex/AGENTS.md.bak"))?
  let plan = plan_of(w)?
  xp.expect(f"replace {old}" in acts(plan), "the old adapter link is not replaced")?
  xp.same_json("conflicts", plan.conflicts, [f"{other} already exists and is not the declared link"])
}

proc t75(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".config/muse/settings.json", "{}")?
  put(w, ".config/muse/.settings.json.lock", "")?
  put(w, ".config/muse/.lock", "")?
  put(w, ".config/muse/notes.lock", "")?
  track(w)?
  let plan = sync(w)?
  xp.expect(plan.conflicts.len() == 0, "conflicts: " + plan.conflicts.join(separator: "; "))?
  xp.expect(linked(home_file(w, ".config/muse/settings.json")), "settings is not a link")?
  xp.expect(linked(home_file(w, ".config/muse/notes.lock")), "notes.lock is not a link")?
  xp.expect(linked(home_file(w, ".config/muse/.lock")), ".lock is not a link")?
  xp.expect(!xp.has_entry(home_file(w, ".config/muse/.settings.json.lock")), "an application lock file was linked")?
  home_file(w, ".config/muse/.settings.json.lock").write("held by muse")?
  xp.expect(converged_now(w)?, "a held application lock file broke convergence")
}

proc t76_darwin_generated_config_is_home_derived_owned_and_idempotent(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".codex/config.toml", "model = \"x\"\nnotify = [\"/Users/josh/notify\"]\n")?
  let plan = plan_in(w, w.root, w.home, "darwin")?
  xp.expect(plan.conflicts.len() == 0, "conflicts: " + plan.conflicts.join(separator: "; "))?
  xp.same_json("actions", kinds(plan), ["write"])?
  let _ = apply(w, plan)?
  let dest = home_file(w, ".codex/config.toml")
  xp.same("generated kind", xp.kind_at(dest), "file")?
  let text = dest.read_text()?
  let home = w.home.display()
  xp.has("relocated template", text, f"notify = [\"{home}/notify\"]")?
  xp.has("node_repl", text, "[mcp_servers.node_repl]")?
  xp.has("node_repl codex home", text, f"CODEX_HOME = \"{home}/.codex\"")?
  xp.has("node_repl trusted paths", text, f"NODE_REPL_TRUSTED_CODE_PATHS = \"{home}/.codex:/Applications/ChatGPT.app/Contents/Resources/cua_node/lib/node_modules\"")?
  xp.has("node_repl trusted services", text, f"NODE_REPL_TRUSTED_SERVICES = \"{{\\\"browser\\\":\\\"{home}/.codex/plugins/cache/openai-bundled/browser/26.1209.32027/scripts/browser-service.mjs\\\"}}\"")?
  xp.lacks("hard-coded codex home", text, "/Users/josh/.codex")?
  xp.lacks("hard-coded notify", text, "/Users/josh/notify")?
  let claims = claims(w)?
  xp.expect(f"F\t{dest}" in claims, "the generated config is not claimed as a file")?
  xp.expect(sync_ownership.owns(w.owned, "F", dest)?, "the generated config has no matching file proof")?
  let again = plan_in(w, w.root, w.home, "darwin")?
  xp.same_json("repeat actions", kinds(again), [])?
  xp.same_int("repeat current", again.current, 1)?
  put(w, ".codex/config.toml", "model = \"y\"\nnotify = [\"/Users/josh/notify\"]\n")?
  let update = plan_in(w, w.root, w.home, "darwin")?
  xp.same_json("update actions", kinds(update), ["replace"])?
  let _ = apply(w, update)?
  let changed = dest.read_text()?
  xp.has("new template", changed, "model = \"y\"")?
  xp.lacks("old template", changed, "model = \"x\"")?
  xp.has("updated node_repl", changed, "[mcp_servers.node_repl]")?
  xp.expect(sync_ownership.owns(w.owned, "F", dest)?, "the replaced config proof is stale")
}

proc t77_linux_links_common_config_without_node_repl(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".codex/config.toml", "model = \"x\"\n")?
  let plan = plan_in(w, w.root, w.home, "linux")?
  xp.expect(plan.conflicts.len() == 0, "conflicts: " + plan.conflicts.join(separator: "; "))?
  xp.same_json("actions", kinds(plan), ["link"])?
  let _ = apply(w, plan)?
  let dest = home_file(w, ".codex/config.toml")
  xp.expect(linked(dest), "the Linux config is not a link")?
  let text = dest.read_text()?
  xp.same("linked template", text, "model = \"x\"\n")?
  xp.lacks("Linux node_repl", text, "[mcp_servers.node_repl]")?
  xp.expect(sync_ownership.owns(w.owned, "F", dest)?, "the Linux link proof is stale")
}

proc t78_generated_config_conflicts_with_a_foreign_file(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".codex/config.toml", "model = \"x\"\n")?
  home_file(w, ".codex").mkdir(parents: true)?
  let dest = home_file(w, ".codex/config.toml")
  dest.write("custom", mode: 0o644)?
  let plan = plan_in(w, w.root, w.home, "darwin")?
  xp.same_json("conflicts", plan.conflicts, [f"{dest} already exists and is not the declared file"])?
  apply_raises(w, plan, "LinkApplyError")?
  xp.same("foreign file", dest.read_text()?, "custom")
}

proc t79_generated_config_migrates_an_owned_link_and_repairs_a_stale_proof(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".codex/config.toml", "model = \"x\"\n")?
  let linked_plan = plan_in(w, w.root, w.home, "linux")?
  let _ = apply(w, linked_plan)?
  let dest = home_file(w, ".codex/config.toml")
  xp.expect(linked(dest), "the old config is not a link")?
  let migrate = plan_in(w, w.root, w.home, "darwin")?
  xp.same_json("migrate actions", kinds(migrate), ["replace"])?
  let _ = apply(w, migrate)?
  xp.same("migrated kind", xp.kind_at(dest), "file")?
  xp.has("migrated node_repl", dest.read_text()?, "[mcp_servers.node_repl]")?
  xp.expect(sync_ownership.owns(w.owned, "F", dest)?, "the migrated config proof is stale")?
  let manifest = proof_path(w)
  let document = json.read(manifest)?.require(Map[Any])?
  let entries = document.get("entries")?.require(Map[Any])?
  let claim = entries.get(dest.display())?.require(Map[Any])?
  let stale = claim.set("fingerprint", "stale")?
  let updated = document.set("entries", entries.set(dest.display(), stale))?
  manifest.write(json.encode(updated)? + "\n")?
  let repair = plan_in(w, w.root, w.home, "darwin")?
  xp.same_json("repair actions", kinds(repair), ["prove"])?
  let _ = apply(w, repair)?
  xp.expect(sync_ownership.owns(w.owned, "F", dest)?, "the proof was not repaired")?
  let final = plan_in(w, w.root, w.home, "darwin")?
  xp.same_json("final actions", kinds(final), [])
}

proc t80_disabled_codex_prunes_only_the_owned_generated_config(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".codex/config.toml", "model = \"x\"\n")?
  switch_file(w, every_switch(true))?
  let created = plan_in(w, w.root, w.home, "darwin")?
  let _ = apply(w, created)?
  let dest = home_file(w, ".codex/config.toml")
  xp.same("generated kind", xp.kind_at(dest), "file")?
  switch_file(w, every_switch(true).set("codex", false))?
  let disable = plan_in(w, w.root, w.home, "darwin")?
  xp.same_json("disable actions", kinds(disable), ["prune"])?
  let _ = apply(w, disable)?
  xp.expect(!xp.has_entry(dest), "the owned generated config survived disabling codex")?
  xp.expect(f"F\t{dest}" not in claims(w)?, "the pruned config is still claimed")?
  xp.expect(dest.display() not in proofs(w)?, "the pruned config still has a proof")?
  switch_file(w, every_switch(true))?
  let enable = plan_in(w, w.root, w.home, "darwin")?
  xp.same_json("enable actions", kinds(enable), ["write"])?
  let _ = apply(w, enable)?
  xp.same("restored kind", xp.kind_at(dest), "file")?
  let foreign = world(c)?
  put(foreign, ".codex/config.toml", "model = \"x\"\n")?
  switch_file(foreign, every_switch(true).set("codex", false))?
  home_file(foreign, ".codex").mkdir(parents: true)?
  let kept = home_file(foreign, ".codex/config.toml")
  kept.write("foreign", mode: 0o644)?
  let preserve = plan_in(foreign, foreign.root, foreign.home, "darwin")?
  xp.same_json("foreign actions", kinds(preserve), [])?
  xp.expect(preserve.conflicts.len() == 0, "a disabled unowned file conflicted")?
  let _ = apply(foreign, preserve)?
  xp.same("foreign file", kept.read_text()?, "foreign")
}

proc t81_work_mcps_are_host_scoped(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let codex = ".codex/config.toml"
  let muse = ".config/muse/settings.json"
  let open = ".config/opencode/opencode.json"
  let claude = ".claude/settings.json"
  let work_names = ["devinfra-mcp", "gocd", "hex", "linear", "notion", "sentry", "slack"]
  let entries = work_names |> map { |name| f"\"{name}\": {{\"url\": \"https://example.invalid/mcp\"}}" } |> collect()
  let servers = (entries + ["\"agent-mail\": {\"command\": \"agent-mail\"}"]).join(separator: ",")
  let muse_source = "{\"model\": \"keep\", \"mcpServers\": {" + servers + "}}\n"
  let open_source = "{\"model\": \"keep\", \"mcp\": {\"servers\": {" + servers + "}}}\n"
  let claude_source = "{\"enabledPlugins\": {\"slack@claude-plugins-official\": true, \"clangd-lsp@claude-plugins-official\": true}}\n"
  let codex_source = "model = \"keep\"\n\n[mcp_servers.sentry]\nurl = \"https://example.invalid/mcp\"\n\n[mcp_servers.notion]\nurl = \"https://example.invalid/mcp\"\n\n[mcp_servers.agent-mail]\ncommand = \"agent-mail\"\n"
  put(w, codex, codex_source)?
  put(w, muse, muse_source)?
  put(w, open, open_source)?
  put(w, claude, claude_source)?
  track(w)?
  let plan = plan_in(w, w.root, w.home, "linux", host: "box")?
  xp.same_json("non-work writes", kinds(plan), ["write", "write", "write", "write"])?
  let _ = apply(w, plan)?
  for path in [muse, open] {
    let text = home_file(w, path).read_text()?
    for name in work_names {
      xp.lacks("work server", text, "\"" + name + "\"")?
    }
    xp.has("agent mail", text, "\"agent-mail\"")?
    xp.has("model preserved", text, "\"keep\"")?
  }
  let personal_codex = home_file(w, codex).read_text()?
  xp.lacks("sentry table", personal_codex, "[mcp_servers.sentry]")?
  xp.lacks("notion table", personal_codex, "[mcp_servers.notion]")?
  xp.has("agent mail", personal_codex, "[mcp_servers.agent-mail]")?
  xp.lacks("linux node repl", personal_codex, "[mcp_servers.node_repl]")?
  let plugins = json.decode(home_file(w, claude).read_text()?)?.require(Map[Any])?.get("enabledPlugins")?.require(Map[Any])?
  xp.expect(!plugins.get("slack@claude-plugins-official")?.require(Bool)?, "Slack plugin enabled off sentry")?
  xp.expect(plugins.get("clangd-lsp@claude-plugins-official")?.require(Bool)?, "unrelated plugin disabled")?
  xp.same_json("repeat actions", kinds(plan_in(w, w.root, w.home, "linux", host: "box")?), [])?
  let work = plan_in(w, w.root, w.home, "darwin", host: "sentry.local")?
  let _ = apply(w, work)?
  xp.same("muse work source", home_file(w, muse).read_text()?, muse_source)?
  xp.same("opencode work source", home_file(w, open).read_text()?, open_source)?
  xp.same("claude work source", home_file(w, claude).read_text()?, claude_source)?
  xp.has("work Codex sentry", home_file(w, codex).read_text()?, "[mcp_servers.sentry]")?
  xp.has("work Codex node repl", home_file(w, codex).read_text()?, "[mcp_servers.node_repl]")?
  xp.same_json("work repeat", kinds(plan_in(w, w.root, w.home, "darwin", host: "sentry.local")?), [])?
  let personal = plan_in(w, w.root, w.home, "darwin", host: "sentry-test")?
  let _ = apply(w, personal)?
  xp.lacks("no prefix match", home_file(w, codex).read_text()?, "[mcp_servers.sentry]")?
  xp.has("personal mac browser retained", home_file(w, codex).read_text()?, "[mcp_servers.node_repl]")?
  xp.same("tracked muse unchanged", fp"{w.root}/dotfiles/base/{Path(muse)}".read_text()?, muse_source)
}

proc t82_unproved_owned_generated_config_link_migrates(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let source_path = source(w, ".codex/config.toml", "model = \"x\"\n")?
  let dest = home_file(w, ".codex/config.toml")
  dest.parent().mkdir(parents: true)?
  dest.symlink(to: source_path)?
  w.owned.write(f"F\t{dest}\n")?
  let plan = plan_in(w, w.root, w.home, "darwin")?
  xp.same_json("migrate actions", kinds(plan), ["replace"])?
  let _ = apply(w, plan)?
  xp.same("migrated kind", xp.kind_at(dest), "file")?
  xp.has("migrated node_repl", dest.read_text()?, "[mcp_servers.node_repl]")?
  xp.expect(sync_ownership.owns(w.owned, "F", dest)?, "the migrated config proof is stale")?
  xp.same_json("repeat actions", kinds(plan_in(w, w.root, w.home, "darwin")?), [])
}

proc t83_unowned_source_symlink_migrates_to_generated_config(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let source_path = source(w, ".codex/config.toml", "model = \"x\"\n")?
  let dest = home_file(w, ".codex/config.toml")
  dest.parent().mkdir(parents: true)?
  dest.symlink(to: source_path)?
  let plan = plan_in(w, w.root, w.home, "darwin")?
  xp.same_json("migrate actions", kinds(plan), ["replace"])?
  let _ = apply(w, plan)?
  xp.same("migrated kind", xp.kind_at(dest), "file")?
  xp.expect(sync_ownership.owns(w.owned, "F", dest)?, "the migrated config proof is stale")?
  xp.same_json("repeat actions", kinds(plan_in(w, w.root, w.home, "darwin")?), [])
}

proc t84_restore_owned_codex_config(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  put(w, ".codex/config.toml", "model = \"x\"\n")?
  let dest = home_file(w, ".codex/config.toml")
  let _ = apply(w, plan_in(w, w.root, w.home, "darwin")?)?
  let original = dest.read_text()?
  dest.remove()?
  dest.write("model = \"local\"\n", mode: 0o600)?
  let restore = plan_in(w, w.root, w.home, "darwin")?
  xp.same_json("restore", kinds(restore), ["replace"])?
  let _ = apply(w, restore)?
  xp.same("restored config", dest.read_text()?, original)?
  xp.expect(sync_ownership.owns(w.owned, "F", dest)?, "stale config proof")?
  xp.same_json("repeat", kinds(plan_in(w, w.root, w.home, "darwin")?), [])?
  let claims = sync_ownership.load(w.owned)?
  let intent = sync_ownership.Claim(kind: "F", fingerprint: "")
  let manifest = json.read(proof_path(w))?.require(Map[Any])?
  proof_path(w).write(json.encode(manifest.set("entries", claims.set(dest.display(), intent)))?)?
  dest.write("custom")?
  let refused = plan_in(w, w.root, w.home, "darwin")?
  xp.same_json("uncompleted claim", refused.conflicts, [f"{dest} already exists and is not the declared file"])
}

# The state a run killed after journaling the replacement of `.tracked`, and before removing the old link, leaves behind.
proc killed_replacement(w: World) -> Result[Interrupted, Error] {
  put(w, ".tracked")?
  track(w)?
  settle(w)?
  let dest = home_file(w, ".tracked")
  let text = point(dest)?.replace("dotfiles/base", with: "dotfiles/linux")
  fp"{w.root}/dotfiles/base/.tracked".rename(to: fp"{w.root}/dotfiles/linux/.tracked")?
  track(w)?
  xp.same_json("actions", acts(plan_of(w)?), [f"replace {dest}"])?
  let stage = home_file(w, ZERO_STAGE)
  stage.symlink(to: Path(text))?
  let meta = fs.stat(stage, follow_symlinks: false)?
  let folder = Path(f"{w.owned}.pending-links")
  folder.mkdir()?
  sync_ownership.make_private(folder)?
  let journal = fp"{folder}/{hash.sha256(bytes.from_text(dest.display())).hex()}.json"
  journal.write(json.encode({path: dest.display(), target: w.home.display(), stage: ZERO_STAGE, text: text, device: meta.dev, inode: meta.ino})? + "\n",
                mode: 0o600)?
  Ok(Interrupted(destination: dest, journal: journal))
}

proc t85_killed_replacement_is_finished(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let found = killed_replacement(w)?
  let _ = apply(w, plan_of(w)?)?
  xp.same("link", sync_links.resolve(found.destination)?.display(), f"{w.root}/dotfiles/linux/.tracked")?
  xp.expect(!linked(home_file(w, ZERO_STAGE)), "the stage was left")?
  xp.expect(!xp.has_entry(found.journal), "the journal was not removed")?
  xp.expect(sync_ownership.owns(w.owned, "F", found.destination)?, "the finished link has no matching proof")?
  xp.expect(converged_now(w)?, "the plan did not converge after recovery")
}

proc t86_killed_replacement_keeps_a_link_the_user_changed(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let found = killed_replacement(w)?
  found.destination.unlink()?
  found.destination.symlink(to: fp"{w.root}/foreign")?
  apply_raises(w, plan_of(w)?, "LinkApplyError", "pending link destination changed")?
  xp.same("foreign link", point(found.destination)?, f"{w.root}/foreign")?
  found.destination.unlink()?
  found.destination.write("mine")?
  apply_raises(w, plan_of(w)?, "LinkApplyError", "pending link destination changed")?
  xp.same("foreign file", found.destination.read_text()?, "mine")
}

proc t87_journal_without_its_stage_is_dropped_and_redone(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let found = killed_replacement(w)?
  let old = point(found.destination)?
  home_file(w, ZERO_STAGE).unlink()?
  let _ = apply(w, plan_of(w)?)?
  xp.same("old link", point(found.destination)?, old)?
  xp.expect(!xp.has_entry(found.journal), "the journal was not removed")?
  let _ = apply(w, plan_of(w)?)?
  xp.same("link", sync_links.resolve(found.destination)?.display(), f"{w.root}/dotfiles/linux/.tracked")?
  xp.expect(converged_now(w)?, "the plan did not converge after the replacement was redone")
}

proc t88_journal_without_stage_or_destination_is_dropped_and_redone(c: xp.Case) -> Result[Unit, Error] {
  let w = world(c)?
  let found = killed_replacement(w)?
  home_file(w, ZERO_STAGE).unlink()?
  found.destination.unlink()?
  let _ = apply(w, plan_of(w)?)?
  let _ = apply(w, plan_of(w)?)?
  xp.same("link", sync_links.resolve(found.destination)?.display(), f"{w.root}/dotfiles/linux/.tracked")?
  xp.expect(!xp.has_entry(found.journal), "the journal was not removed")?
  xp.expect(converged_now(w)?, "the plan did not converge after the link was made again")
}

const CASES = [
  "XshLinkTests.test_01_clean_plan_and_no_mutation",
  "XshLinkTests.test_02_foreign_file_conflicts_even_in_plan",
  "XshLinkTests.test_03_target_must_exist",
  "XshLinkTests.test_04_nested_creates_relative_links",
  "XshLinkTests.test_05_no_partial_apply_when_one_conflict",
  "XshLinkTests.test_06_repeat_is_idempotent",
  "XshLinkTests.test_07_alternate_absolute_link_resolving_same_source",
  "XshLinkTests.test_08_nested_link_and_file_records",
  "XshLinkTests.test_09_unmanaged_symlink_is_conflict",
  "XshLinkTests.test_10_existing_non_symlink_is_conflict",
  "XshLinkTests.test_11_whole_directory_and_ignore",
  "XshLinkTests.test_12_source_link_with_matching_text_into_target",
  "XshLinkTests.test_13_unresolved_existing_dangling_link_conflicts",
  "XshLinkTests.test_14_symlinked_parent_outside_home_refused",
  "XshLinkTests.test_15_outside_ancestors_preserved",
  "XshLinkTests.test_16_gitignored_and_non_ascii",
  "XshLinkTests.test_17_non_git_discovery",
  "XshLinkTests.test_18_nested_markers_only_outer_link",
  "XshLinkTests.test_19_foreign_directory_link_conflicts",
  "XshLinkTests.test_20_symlinked_target_root_supported",
  "XshLinkTests.test_21_dangling_source_link_becomes_valid_after_directory_link",
  "XshLinkTests.test_22_no_path_traversal_through_discovery",
  "XshLinkTests.test_23_ownership_only_claims_created_entries",
  "XshLinkTests.test_24_preexisting_correct_link_unclaimed",
  "XshLinkTests.test_27_prune_removed_source_but_keep_unowned",
  "XshLinkTests.test_28_tab_name_rejected_before_changes",
  "XshLinkTests.test_29_backslash_in_tmp_directory_does_not_matter",
  "XshLinkTests.test_30_tab_target_is_rejected",
  "XshLinkTests.test_31_move_between_layers_is_one_reconcile",
  "XshLinkTests.test_32_absent_records_are_forgotten",
  "XshLinkTests.test_33_injected_foreign_file_at_apply_is_preserved",
  "XshLinkTests.test_34_previously_owned_path_replaced_with_file_is_preserved",
  "XshLinkTests.test_35_overlapping_layer_link_claims_rejected",
  "XshLinkTests.test_36_existing_parent_escape_blocked",
  "XshLinkTests.test_37_unknown_legacy_owned_link_not_deleted_while_source_exists",
  "XshLinkTests.test_38_validate_mode_does_not_rewrite_ownership",
  "XshLinkTests.test_39_prune_never_removes_a_replaced_foreign_symlink",
  "XshLinkTests.test_40_internal_parent_symlink_stays_confined",
  "XshLinkTests.test_41_reject_changed_parent_between_plan_and_apply",
  "XshLinkTests.test_42_same_source_replacement_never_pruned_as_owned",
  "XshLinkTests.test_43_legacy_record_cannot_authorize_prune",
  "XshLinkTests.test_44_persistence_failure_after_symlink_is_recovered",
  "XshLinkTests.test_45_manifest_failure_after_record_is_recovered",
  "XshLinkTests.test_46_recovery_never_adopts_foreign_replacement",
  "XshLinkTests.test_47_retry_create_with_existing_stage_relinks_original_inode",
  "XshLinkTests.test_48_prune_removed_layer_symlink_mirrored_into_target",
  "XshLinkTests.test_49_mirrored_link_kept_when_target_no_longer_provided",
  "XshLinkTests.test_50_legacy_claude_agents_adapter_pruned_even_unrecorded",
  "XshLinkTests.test_51_legacy_claude_agents_path_kept_when_not_the_old_adapter",
  "XshLinkTests.test_52_claude_skills_link_is_declared_without_a_layer_file",
  "XshLinkTests.test_53_claude_skills_link_from_old_layer_symlink_is_kept",
  "XshLinkTests.test_54_layer_file_at_code_declared_link_is_rejected",
  "XshLinkTests.test_55_legacy_claude_md_adapter_retargeted_even_unrecorded",
  "XshLinkTests.test_56_claude_md_with_unknown_text_still_conflicts",
  "XshLinkTests.test_57_deleted_stage_with_journal_finishes_owned_destination",
  "XshLinkTests.test_58_deleted_stage_refuses_same_text_foreign_destination",
  "XshLinkTests.test_59_root_nested_in_another_repos_ignored_scratch_still_discovers_layers",
  "XshLinkTests.test_60_unrecorded_stale_mirror_is_pruned",
  "XshLinkTests.test_61_unrecorded_stale_prune_ignores_foreign_and_live_links",
  "XshLinkTests.test_62_unrecorded_live_home_relative_link_is_kept",
  "XshLinkTests.test_63_disabled_harness_unlinks_only_managed_context_and_restores_it",
  "XshLinkTests.test_64_pi_profiles_follow_provider_switches_and_shared_contract_survives",
  "XshLinkTests.test_65_all_disabled_harness_context_including_directory_links_is_absent",
  "XshLinkTests.test_66_declared_switchboard_must_validate_before_link_changes",
  "XshLinkTests.test_67_mirrored_layer_symlink_replaced_by_a_file_retargets_the_owned_link",
  "XshLinkTests.test_68_unproven_old_contract_adapter_link_is_replaced_only_with_its_exact_text",
  "XshLinkTests.test_69_journal_failure_removes_the_staged_link",
  "XshLinkTests.test_70_killed_journal_write_neither_wedges_plan_nor_leaves_its_stage",
  "XshLinkTests.test_71_journal_and_ownership_writes_need_a_full_flush_only_across_devices",
  "XshLinkTests.test_72_link_parents_keep_the_set_group_id_bit_their_home_passes_down",
  "XshLinkTests.test_73_a_link_directory_that_cannot_be_examined_gets_a_full_flush",
  "XshLinkTests.test_74_private_directories_refuse_a_symlink_or_a_file",
  "XshLinkTests.test_75_hidden_lock_files_are_never_linked",
  "XshLinkTests.test_76_darwin_generated_config_is_home_derived_owned_and_idempotent",
  "XshLinkTests.test_77_linux_links_common_config_without_node_repl",
  "XshLinkTests.test_78_generated_config_conflicts_with_a_foreign_file",
  "XshLinkTests.test_79_generated_config_migrates_an_owned_link_and_repairs_a_stale_proof",
  "XshLinkTests.test_80_disabled_codex_prunes_only_the_owned_generated_config",
  "XshLinkTests.test_81_work_mcps_are_host_scoped",
  "XshLinkTests.test_82_unproved_owned_generated_config_link_migrates",
  "XshLinkTests.test_83_unowned_source_symlink_migrates_to_generated_config",
  "XshLinkTests.test_84_restore_owned_codex_config",
  "XshLinkTests.test_85_killed_replacement_is_finished",
  "XshLinkTests.test_86_killed_replacement_keeps_a_link_the_user_changed",
  "XshLinkTests.test_87_journal_without_its_stage_is_dropped_and_redone",
  "XshLinkTests.test_88_journal_without_stage_or_destination_is_dropped_and_redone",
]
const REPLAY_CASES = [CORRUPTED]

proc dispatch(c: xp.Case) -> Result[Unit, Error] {
  match c.name {
    "XshLinkTests.test_01_clean_plan_and_no_mutation" => t01(c)
    "XshLinkTests.test_02_foreign_file_conflicts_even_in_plan" => t02(c)
    "XshLinkTests.test_03_target_must_exist" => t03(c)
    "XshLinkTests.test_04_nested_creates_relative_links" => t04(c)
    "XshLinkTests.test_05_no_partial_apply_when_one_conflict" => t05(c)
    "XshLinkTests.test_06_repeat_is_idempotent" => t06(c)
    "XshLinkTests.test_07_alternate_absolute_link_resolving_same_source" => t07(c)
    "XshLinkTests.test_08_nested_link_and_file_records" => t08(c)
    "XshLinkTests.test_09_unmanaged_symlink_is_conflict" => t09(c)
    "XshLinkTests.test_10_existing_non_symlink_is_conflict" => t10(c)
    "XshLinkTests.test_11_whole_directory_and_ignore" => t11(c)
    "XshLinkTests.test_12_source_link_with_matching_text_into_target" => t12(c)
    "XshLinkTests.test_13_unresolved_existing_dangling_link_conflicts" => t13(c)
    "XshLinkTests.test_14_symlinked_parent_outside_home_refused" => t14(c)
    "XshLinkTests.test_15_outside_ancestors_preserved" => t15(c)
    "XshLinkTests.test_16_gitignored_and_non_ascii" => t16(c)
    "XshLinkTests.test_17_non_git_discovery" => t17(c)
    "XshLinkTests.test_18_nested_markers_only_outer_link" => t18(c)
    "XshLinkTests.test_19_foreign_directory_link_conflicts" => t19(c)
    "XshLinkTests.test_20_symlinked_target_root_supported" => t20(c)
    "XshLinkTests.test_21_dangling_source_link_becomes_valid_after_directory_link" => t21(c)
    "XshLinkTests.test_22_no_path_traversal_through_discovery" => t22(c)
    "XshLinkTests.test_23_ownership_only_claims_created_entries" => t23(c)
    "XshLinkTests.test_24_preexisting_correct_link_unclaimed" => t24(c)
    "XshLinkTests.test_27_prune_removed_source_but_keep_unowned" => t27(c)
    "XshLinkTests.test_28_tab_name_rejected_before_changes" => t28(c)
    "XshLinkTests.test_29_backslash_in_tmp_directory_does_not_matter" => t29(c)
    "XshLinkTests.test_30_tab_target_is_rejected" => t30(c)
    "XshLinkTests.test_31_move_between_layers_is_one_reconcile" => t31(c)
    "XshLinkTests.test_32_absent_records_are_forgotten" => t32(c)
    "XshLinkTests.test_33_injected_foreign_file_at_apply_is_preserved" => t33(c)
    "XshLinkTests.test_34_previously_owned_path_replaced_with_file_is_preserved" => t34(c)
    "XshLinkTests.test_35_overlapping_layer_link_claims_rejected" => t35(c)
    "XshLinkTests.test_36_existing_parent_escape_blocked" => t36(c)
    "XshLinkTests.test_37_unknown_legacy_owned_link_not_deleted_while_source_exists" => t37(c)
    "XshLinkTests.test_38_validate_mode_does_not_rewrite_ownership" => t38(c)
    "XshLinkTests.test_39_prune_never_removes_a_replaced_foreign_symlink" => t39(c)
    "XshLinkTests.test_40_internal_parent_symlink_stays_confined" => t40(c)
    "XshLinkTests.test_41_reject_changed_parent_between_plan_and_apply" => t41(c)
    "XshLinkTests.test_42_same_source_replacement_never_pruned_as_owned" => t42(c)
    "XshLinkTests.test_43_legacy_record_cannot_authorize_prune" => t43(c)
    "XshLinkTests.test_44_persistence_failure_after_symlink_is_recovered" => t44(c, c.fixture)
    "XshLinkTests.test_45_manifest_failure_after_record_is_recovered" => t45(c)
    "XshLinkTests.test_46_recovery_never_adopts_foreign_replacement" => t46(c)
    "XshLinkTests.test_47_retry_create_with_existing_stage_relinks_original_inode" => t47(c)
    "XshLinkTests.test_48_prune_removed_layer_symlink_mirrored_into_target" => t48(c)
    "XshLinkTests.test_49_mirrored_link_kept_when_target_no_longer_provided" => t49(c)
    "XshLinkTests.test_50_legacy_claude_agents_adapter_pruned_even_unrecorded" => t50(c)
    "XshLinkTests.test_51_legacy_claude_agents_path_kept_when_not_the_old_adapter" => t51(c)
    "XshLinkTests.test_52_claude_skills_link_is_declared_without_a_layer_file" => t52(c)
    "XshLinkTests.test_53_claude_skills_link_from_old_layer_symlink_is_kept" => t53(c)
    "XshLinkTests.test_54_layer_file_at_code_declared_link_is_rejected" => t54(c)
    "XshLinkTests.test_55_legacy_claude_md_adapter_retargeted_even_unrecorded" => t55(c)
    "XshLinkTests.test_56_claude_md_with_unknown_text_still_conflicts" => t56(c)
    "XshLinkTests.test_57_deleted_stage_with_journal_finishes_owned_destination" => t57(c)
    "XshLinkTests.test_58_deleted_stage_refuses_same_text_foreign_destination" => t58(c)
    "XshLinkTests.test_59_root_nested_in_another_repos_ignored_scratch_still_discovers_layers" => t59(c)
    "XshLinkTests.test_60_unrecorded_stale_mirror_is_pruned" => t60(c)
    "XshLinkTests.test_61_unrecorded_stale_prune_ignores_foreign_and_live_links" => t61(c)
    "XshLinkTests.test_62_unrecorded_live_home_relative_link_is_kept" => t62(c)
    "XshLinkTests.test_63_disabled_harness_unlinks_only_managed_context_and_restores_it" => t63(c)
    "XshLinkTests.test_64_pi_profiles_follow_provider_switches_and_shared_contract_survives" => t64(c)
    "XshLinkTests.test_65_all_disabled_harness_context_including_directory_links_is_absent" => t65(c)
    "XshLinkTests.test_66_declared_switchboard_must_validate_before_link_changes" => t66(c)
    "XshLinkTests.test_67_mirrored_layer_symlink_replaced_by_a_file_retargets_the_owned_link" => t67(c)
    "XshLinkTests.test_68_unproven_old_contract_adapter_link_is_replaced_only_with_its_exact_text" => t68(c)
    "XshLinkTests.test_69_journal_failure_removes_the_staged_link" => t69(c)
    "XshLinkTests.test_70_killed_journal_write_neither_wedges_plan_nor_leaves_its_stage" => t70(c)
    "XshLinkTests.test_71_journal_and_ownership_writes_need_a_full_flush_only_across_devices" => t71(c)
    "XshLinkTests.test_72_link_parents_keep_the_set_group_id_bit_their_home_passes_down" => t72(c)
    "XshLinkTests.test_73_a_link_directory_that_cannot_be_examined_gets_a_full_flush" => t73(c)
    "XshLinkTests.test_74_private_directories_refuse_a_symlink_or_a_file" => t74(c)
    "XshLinkTests.test_75_hidden_lock_files_are_never_linked" => t75(c)
    "XshLinkTests.test_76_darwin_generated_config_is_home_derived_owned_and_idempotent" => t76_darwin_generated_config_is_home_derived_owned_and_idempotent(c)
    "XshLinkTests.test_77_linux_links_common_config_without_node_repl" => t77_linux_links_common_config_without_node_repl(c)
    "XshLinkTests.test_78_generated_config_conflicts_with_a_foreign_file" => t78_generated_config_conflicts_with_a_foreign_file(c)
    "XshLinkTests.test_79_generated_config_migrates_an_owned_link_and_repairs_a_stale_proof" => t79_generated_config_migrates_an_owned_link_and_repairs_a_stale_proof(c)
    "XshLinkTests.test_80_disabled_codex_prunes_only_the_owned_generated_config" => t80_disabled_codex_prunes_only_the_owned_generated_config(c)
    "XshLinkTests.test_81_work_mcps_are_host_scoped" => t81_work_mcps_are_host_scoped(c)
    "XshLinkTests.test_82_unproved_owned_generated_config_link_migrates" => t82_unproved_owned_generated_config_link_migrates(c)
    "XshLinkTests.test_83_unowned_source_symlink_migrates_to_generated_config" => t83_unowned_source_symlink_migrates_to_generated_config(c)
    "XshLinkTests.test_84_restore_owned_codex_config" => t84_restore_owned_codex_config(c)
    "XshLinkTests.test_85_killed_replacement_is_finished" => t85_killed_replacement_is_finished(c)
    "XshLinkTests.test_86_killed_replacement_keeps_a_link_the_user_changed" => t86_killed_replacement_keeps_a_link_the_user_changed(c)
    "XshLinkTests.test_87_journal_without_its_stage_is_dropped_and_redone" => t87_journal_without_its_stage_is_dropped_and_redone(c)
    "XshLinkTests.test_88_journal_without_stage_or_destination_is_dropped_and_redone" => t88_journal_without_stage_or_destination_is_dropped_and_redone(c)
    "XshLinkTests.test_a_corrupted_fixture_fails_the_replay" => a_corrupted_fixture_fails_the_replay(c)
    else => xp.fail(f"unknown case: {c.name}")
  }
}

exit xp.suite(MODULE, CASES, REPLAY_CASES, dispatch, args)
