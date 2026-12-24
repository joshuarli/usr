use plan
use stdlib.git

type Claim = {brief: plan.Brief, nonce: Str}

proc invoke(store: Path, trust: Path, words: List[Str], reject = false) -> Result[Str] {
  let xsh = applet.current_exe()?
  let result = run.capture --text --timeout=15s $xsh tools/hillclimb/runner.xsh -- $store $trust @words
  fail f"unexpected outcome for {words.join(" ")}: {result.stderr} {result.stdout}" if result.status.ok == reject
  Ok(result.stdout)
}

proc commit(repo: Path, name: Str, content: Str) -> Result[Str] {
  (repo / name).write(content)
  run git -C $repo add .
  run git -C $repo -c user.name=Fixture -c "user.email=fixture@example.invalid" -c commit.gpgsign=false commit -qm fixture
  Ok(git.text(repo, ["rev-parse", "HEAD"])?.trim())
}

proc tip(store: Path) -> Result[Str] {
  Ok(git.text(store, ["rev-parse", "refs/heads/main"])?.trim())
}

tempdir dir {
  let store = dir / "integration.git"
  let trust = dir / "controller"
  let repo = dir / "worker"
  run git init -q -b main $trust
  run git init -q -b main $repo
  for name in ["verify.xsh", "review.xsh"] {
    (trust / name).write((p"tools/hillclimb/fixture" / name).read_text()?)
  }
  let _ = commit(trust, "plan.json", p"tools/hillclimb/fixture/plan.json".read_text()?)?
  let base = commit(repo, "source", "original")?
  let loose = dir / "loose.git"
  run git clone -q --bare --ref-format=files $repo $loose
  let _ = invoke(loose, trust, ["init"], reject: true)?
  run git clone -q --bare --ref-format=reftable $repo $store
  let spec = json.read(trust / "plan.json")?.require(plan.Plan)?
  let ids = ["fixture:parse", "fixture:cli", "fixture:help"]
  var units = spec.units
  let cli = units["cli"]
  units["cli"] = plan.UnitSpec(paths: ["parse/extra"], cases: cli.cases, needs: cli.needs, interfaces: [], stop: cli.stop)
  assert plan.validate(plan.Plan(version: 1, units:), ids) is Err(_)
  assert plan.validate(plan.Plan(2, spec.units), ids) is Err(_)
  units["cli"] = plan.UnitSpec(paths: cli.paths, cases: cli.cases, needs: ["cli"], interfaces: [], stop: cli.stop)
  let cyclic = plan.Plan(version: 1, units:)
  assert plan.validate(cyclic, ids) is Err(_)
  let _ = commit(trust, "plan.json", json.encode(cyclic)?)?
  let _ = invoke(store, trust, ["init"], reject: true)?
  let _ = commit(trust, "plan.json", p"tools/hillclimb/fixture/plan.json".read_text()?)?
  let urgent = plan.ready(spec, base, ids, ["fixture:help"], {})?
  assert urgent[0].unit == "help"
  let _ = invoke(store, trust, ["init"])?
  let first = invoke(store, trust, ["next"])?
  assert json.decode(first)?.require(plan.Brief)?.unit == "parse"
  assert invoke(store, trust, ["brief", "--unit", "parse"])? == first
  let _ = invoke(store, trust, ["claim", "--unit", "cli"], reject: true)?
  let old = json.decode(invoke(store, trust, ["claim", "--unit", "parse"])?)?.require(Claim)?
  let _ = invoke(store, trust, ["claim", "--unit", "parse"], reject: true)?
  let _ = invoke(store, trust, ["recover", "--unit", "parse", "--lease", "bad"], reject: true)?
  let _ = invoke(store, trust, ["recover", "--unit", "parse", "--lease", old.nonce])?
  let held = json.decode(invoke(store, trust, ["claim", "--unit", "parse"])?)?.require(Claim)?
  assert held.nonce != old.nonce
  let stale = json.decode(invoke(store, trust, ["claim", "--unit", "help"])?)?.require(Claim)?
  let bad = commit(repo, "parse", "wrong")?
  let good = commit(repo, "parse", "ready")?
  let outside = commit(repo, "help", "ready")?
  run git -C $store fetch -q $repo main
  let land = ["land", "--unit", "parse", "--lease", held.nonce, "--head"]
  let _ = invoke(store, trust, [@land, bad], reject: true)?
  let _ = invoke(store, trust, [@land, outside], reject: true)?
  let _ = invoke(store, trust, [@land, good], reject: true)?
  assert tip(store)? == base
  (store / "approval").write(bad)
  let _ = invoke(store, trust, [@land, good], reject: true)?
  (store / "approval").write(good)
  let _ = invoke(store, trust, ["accept", "--unit", "parse", "--lease", held.nonce, "--head", good])?
  assert tip(store)? == base
  (store / "race").write(outside)
  let _ = invoke(store, trust, [@land, good], reject: true)?
  assert tip(store)? == outside
  run git -C $store update-ref refs/heads/main $base $outside
  (store / "race").remove()
  let _ = invoke(store, trust, [@land, good])?
  assert tip(store)? == good
  (store / "approval").write(outside)
  let _ = invoke(store, trust, ["land", "--unit", "help", "--lease", stale.nonce, "--head", outside], reject: true)?
  assert tip(store)? == good
  let _ = invoke(store, trust, ["recover", "--unit", "help", "--lease", stale.nonce])?
  assert json.decode(invoke(store, trust, ["next"])?)?.require(plan.Brief)?.unit == "cli"
  let _ = invoke(store, trust, ["sweep"])?
  let _ = invoke(store, trust, ["qualify"], reject: true)?
  let _ = invoke(store, trust, ["replay", "--focus", "fixture:parse"])?
  let _ = invoke(store, trust, ["replay", "--focus", "fixture:absent"], reject: true)?
  let _ = invoke(store, trust, ["status"])?
  let _ = invoke(store, trust, ["blockers"])?
  let _ = invoke(store, trust, ["run"])?
  let fresh = json.decode(invoke(store, trust, ["claim", "--unit", "help"])?)?.require(Claim)?
  let _ = invoke(store, trust, ["land", "--unit", "help", "--lease", fresh.nonce, "--head", outside])?
  let last = json.decode(invoke(store, trust, ["claim", "--unit", "cli"])?)?.require(Claim)?
  let final_head = commit(repo, "cli", "ready")?
  run git -C $store fetch -q $repo main
  (store / "approval").write(final_head)
  let _ = invoke(store, trust, ["land", "--unit", "cli", "--lease", last.nonce, "--head", final_head])?
  let _ = invoke(store, trust, ["qualify"])?
  assert tip(store)? == final_head
  let _ = commit(trust, "tamper", "changed")?
  let _ = invoke(store, trust, ["status"], reject: true)?
}
