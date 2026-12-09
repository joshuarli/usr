##! Expose XSH link discovery, planning, apply and private journal directories as JSON for test_links.py.

use sync_links
use sync_ownership

type WireSnapshot = {kind: Str, dev: Int, ino: Int, mode: Int, mtime_ns: Int, text: Str?}
type WireAction = {kind: Str, path: Str, before: WireSnapshot, text: Str?}
type WirePlan = {target: Str, actions: List[WireAction], conflicts: List[Str], current: Int, pending: List[Str]}

proc wire(plan: sync_links.Plan) -> WirePlan {
  WirePlan(target: plan.target.display(), conflicts: plan.conflicts, current: plan.current,
           pending: [item.display() for item in plan.pending],
           actions: [WireAction(kind: action.kind, path: action.path.display(), text: action.text,
                                before: WireSnapshot(kind: action.before.kind, dev: action.before.dev, ino: action.before.ino,
                                                     mode: action.before.mode, mtime_ns: action.before.mtime_ns, text: action.before.text))
                     for action in plan.actions])
}

proc unwire(plan: WirePlan) -> sync_links.Plan {
  sync_links.Plan(target: Path(plan.target), conflicts: plan.conflicts, current: plan.current,
                  pending: [Path(item) for item in plan.pending],
                  actions: [sync_links.Action(kind: action.kind, path: Path(action.path), text: action.text,
                                              before: sync_links.Snapshot(kind: action.before.kind, dev: action.before.dev, ino: action.before.ino,
                                                                          mode: action.before.mode, mtime_ns: action.before.mtime_ns, text: action.before.text))
                            for action in plan.actions])
}

pure named(durability: fs.Durability) -> Str {
  if durability == .Barrier { "barrier" } else { "full" }
}

proc operate() -> Result[Str, Error] {
  match args[0] {
    "discover" => {
      let found = sync_links.discover(Path(args[1]), Path(args[2]), args[3])?
      json.encode({desired: [{relative: spec.relative, source: spec.source.display()} for spec in found.desired]})
    }
    "plan" => {
      let plan = sync_links.plan(sync_links.discover(Path(args[1]), Path(args[2]), args[3])?, Path(args[4]))?
      json.encode({plan: wire(plan), lines: sync_links.lines(plan), converged: sync_links.converged(plan)})
    }
    "apply" => {
      let plan = unwire(json.read(Path(args[1]))?.require(WirePlan)?)
      json.encode({performed: sync_links.apply(plan, Path(args[2]))?})
    }
    "ordering" => json.encode({durability: named(sync_links.ordering(args[1].parse_int()?, args[2].parse_int()?))})
    "ordering_for" => json.encode({durability: named(sync_links.ordering_for(Path(args[1]), Path(args[2]))?)})
    "private" => {
      match sync_ownership.make_private(Path(args[1])) {
        Ok(_) => json.encode({refused: null})
        Err(failure) => json.encode({refused: failure.message})
      }
    }
    else => Err(sync_links.LinkError.Invalid(f"unknown driver operation {args[0]}"))
  }
}

proc classify(failure: Error) -> Str {
  return "LinkError" when failure is sync_links.LinkError.Invalid
  return "LinkApplyError" when failure is sync_links.LinkError.Apply
  return "ValueError" when failure is sync_links.LinkError.Policy or failure is sync_links.LinkError.Journal
  return "FileNotFoundError" when failure.errno == 2
  "OSError"
}

match operate() {
  Ok(text) => print $text
  Err(failure) => {
    print (json.encode({error: classify(failure), message: failure.message})?)
    exit 1
  }
}
