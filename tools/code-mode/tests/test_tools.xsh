##! The todo CLI pilot for Code Mode: a record one call returns feeds the next call without retyping.

use rig
use xsh_test

const TICKET = """{"priority": "P3", "title": "Probe", "area": "x", "where": "a.py", "problem": "p", "recommendation": "r", "fix_with": "f", "effort": "S"}"""
const TICKET_KEYS = ["priority", "title", "area", "where", "problem", "recommendation", "fix_with", "effort"]

type Rig = {todo: Str, root: Path}

type Refusal = {words: List[Str], data: Str}

proc todo(rig: Rig, words: List[Str], data: Str = "") -> Result[xsh_test.Run, Error] {
  xsh_test.exec([rig.todo] + words, rig.root, overlay: xsh_test.single("REPOMOD_ROOT", rig.root.display()), input: data, limit: 60s)
}

proc build(base: Path, source: Path) -> Result[Rig, Error] {
  let root = fp"{base}/repo"
  root.mkdir(parents: true)?
  fp"{root}/TODO.md".write("Prefix: TST\nNext: 1\n")?
  Ok(Rig(todo: f"{source}/dotfiles/base/.local/bin/todo", root: root))
}

proc object_of(text: Str) -> Result[Map[Any], Error] {
  Ok(json.decode(text)?.require(Map[Any])?)
}

proc field(record: Map[Any], key: Str) -> Result[Str, Error] {
  let value: Any = record.get(key) ?? null
  Ok(value.require(Str)?)
}

proc test_ids_flow_from_one_call_into_the_next(base: Path, source: Path) -> Result[Unit, Error] {
  let rig = build(base, source)?
  let added = todo(rig, ["add", "--json", "-"], TICKET)?
  xsh_test.same_int("add: " + added.err, added.code, 0)?
  let ticket = field(object_of(added.out)?, "id")?
  let edited = object_of(todo(rig, ["edit", ticket, "--json", "-"], "{\"effort\": \"L\"}")?.out)?
  xsh_test.same("edited id", field(edited, "id")?, ticket)?
  xsh_test.same("edited effort", field(edited, "effort")?, "L")?
  let shown = object_of(todo(rig, ["show", ticket, "--json"])?.out)?
  let wanted = object_of(TICKET)?
  for key in TICKET_KEYS {
    let expected = if key == "effort" { "L" } else { field(wanted, key)? }
    xsh_test.same(key, field(shown, key)?, expected)?
  }
  let listed = object_of(todo(rig, ["list", "--json"])?.out)?
  let tickets: Any = listed.get("tickets") ?? null
  let records = tickets.require(List[Map[Any]])?
  xsh_test.same_int("listed count", records.len(), 1)?
  xsh_test.same("listed id", field(records[0], "id")?, ticket)?
  let closed = todo(rig, ["close", ticket])?
  xsh_test.same_int("close", closed.code, 0)?
  let after = object_of(todo(rig, ["list", "--json"])?.out)?
  let remaining: Any = after.get("tickets") ?? null
  xsh_test.same_int("tickets after close", remaining.require(List[Map[Any]])?.len(), 0)
}

proc test_failures_exit_nonzero_without_writing(base: Path, source: Path) -> Result[Unit, Error] {
  let rig = build(base, source)?
  let before = fp"{rig.root}/TODO.md".read_text()?
  let cases = [
    Refusal(words: ["add", "--json", "-"], data: "{\"priority\": \"P9\"}"),
    Refusal(words: ["show", "TST-99", "--json"], data: ""),
    Refusal(words: ["edit", "TST-99", "--json", "-"], data: "{\"effort\": \"L\"}"),
  ]
  for item in cases {
    let words = item.words
    let result = todo(rig, words, item.data)?
    let label = words.join(" ")
    xsh_test.same_int(label, result.code, 1)?
    xsh_test.same(label + " stdout", result.out, "")?
    xsh_test.expect(result.err.starts_with("todo: "), f"{label}: stderr {result.err}")?
    xsh_test.same(label + " TODO.md", fp"{rig.root}/TODO.md".read_text()?, before)?
  }
  Ok()
}

proc run_case(name: Str, root: Str) -> Result[Unit, Error] {
  let scratch = fs.tempdir()?
  defer { scratch.close()? }
  let base = scratch.host_path()?
  match name {
    "ids-flow-from-one-call-into-the-next" => test_ids_flow_from_one_call_into_the_next(base, Path(root))
    "failures-exit-nonzero-without-writing" => test_failures_exit_nonzero_without_writing(base, Path(root))
    else => Err(xsh_test.TestError.Failed(f"unknown case: {name}"))
  }
}

const CASES = ["ids-flow-from-one-call-into-the-next", "failures-exit-nonzero-without-writing"]

let root = args[0]
let selected = if args.len() > 1 { args[1..] } else { CASES }
var failures = 0
for name in selected {
  if !rig.run_named(name, run_case(name, root)) { failures += 1 }
}
exit rig.finish(failures, selected.len())
