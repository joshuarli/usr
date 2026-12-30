##! Exercise todo against committed typed tickets in a disposable checkout.

error TypedError = Mismatch

type Ticket = {id: Str, priority: Str?, title: Str, status: Str, blocked_by: List[Str]}
type Listing = {repository_root: Str, tickets: List[Ticket]}

let launcher = Path(args[0])
let scratch = Path(env.get("TMPDIR")?).resolve()?
let temp = fs.tempdir_in(scratch)?
let root = temp.host_path()?.resolve()?
let parent = fp"{root}/parent"
let checkout = fp"{parent}/.work/wt/lane"
let input = fp"{root}/stdin"
let stale = "Prefix: TST\nNext: 12\n"

proc commit(message: Str) -> Result[Str, Error] {
  run git -C $checkout add -A
  run git -C $checkout -c user.name=t -c "user.email=t@example.invalid" commit -q -m $message
  Ok((run.text git -C $checkout rev-parse HEAD)?.trim())
}

proc todo(words: List[Str], request: Str = "", directory: Path = checkout) -> Result[Str, Error] {
  input.write(request)?
  let result = cd (directory) {
    env ({HOME: f"{root}/home", TODO_REPOS_ROOT: checkout.dirname().display()}) { run.capture --text $launcher @words < $input }?
  }?
  return Err(TypedError.Mismatch(result.stderr.trim())) unless result.status.ok
  Ok(result.stdout)
}

proc refused(words: List[Str], request: Str, expected: Str) -> Result[Unit, Error] {
  match todo(words, request) {
    Ok(_) => Err(TypedError.Mismatch(f"{words.join(separator: " ")}: expected a refusal"))
    Err(failure) => if failure.message.find(expected) == null { Err(TypedError.Mismatch(f"{words.join(separator: " ")}: {failure.message}")) } else { Ok() }
  }
}

proc main() -> Result[Unit, Error] {
  checkout.mkdir(parents: true)?
  fp"{parent}/TODO.md".write(stale)?
  run git -c init.templateDir= init -q -b main $checkout
  run git -C $checkout remote add origin https://github.com/example/typed.git
  fp"{checkout}/TODO.md".write(stale)?
  fp"{checkout}/src".write("before\n")?
  let _ = commit("legacy")?
  fp"{checkout}/TODO.md".remove()?
  let _ = commit("empty cutover")?
  let emptied = json.decode(todo(["list"])?)?.require(Listing)?
  assert emptied.repository_root == checkout.display() and emptied.tickets.is_empty()
  let _ = todo(["check"])?
  refused(["add", "--json", "-"], "{\"title\":\"First\",\"scope\":[\"src\"]}", "cannot see the published tickets")?
  run git -C $checkout update-ref refs/remotes/origin/main HEAD
  run git -C $checkout symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
  let _ = todo(["add", "--json", "-"], "{\"title\":\"First\",\"scope\":[\"src\"]}")?
  assert fp"{checkout}/work/tickets/TST-12.json".exists()?
  run git -C $checkout clean -qfd work
  fp"{checkout}/work/tickets".mkdir(parents: true)?
  fp"{checkout}/work/tickets/TST-3.json".write(json.encode({kind: "ticket", version: 2, ref: {repo: "example/typed", id: "TST-3"}, title: "Open", state: "open", scope: ["src"], priority: "P3"})?)?
  let _ = commit("cutover")?

  # TST-4 to TST-11 were closed before the cutover, so only the old header remembers them.
  let _ = todo(["add", "--json", "-"], "{\"title\":\"Next\",\"priority\":\"P1\",\"scope\":[\"src\"],\"depends_on\":[{\"repo\":\"example/typed\",\"id\":\"TST-3\"}]}")?
  assert fp"{checkout}/work/tickets/TST-12.json".exists()?
  assert fp"{parent}/TODO.md".read_text()? == stale
  refused(["add", "--json", "-"], "{\"title\":\"Uncommitted\"}", "dirty work inputs")?
  let _ = commit("file")?

  let listed = json.decode(todo(["list"])?)?.require(Listing)?
  assert [ticket.id for ticket in listed.tickets] == ["TST-12", "TST-3"]
  assert listed.tickets[0].blocked_by == ["dependency-unaccepted TST-3"]
  assert [ticket.id for ticket in json.decode(todo(["ready", "--json"])?)?.require(Listing)?.tickets] == ["TST-3"]
  assert todo(["show", "TST-12", "--json"])?.find("dependency-unaccepted") != null
  assert todo(["show", "TST-3"], directory: root)?.find("example/typed") != null
  assert todo(["check", "--json"])? == "{\"errors\":[],\"ok\":true}\n"
  refused(["show", "TST-4"], "", "TST-4: ticket not found")?
  refused(["block", "TST-3", "TST-12"], "", "does not apply to work/tickets")?
  refused(["close", "TST-3"], "", "close needs --json -")?

  let _ = todo(["edit", "TST-3", "--json", "-"], "{\"priority\":\"P0\"}")?
  let _ = commit("triage")?
  assert [ticket.id for ticket in json.decode(todo(["list"])?)?.require(Listing)?.tickets] == ["TST-3", "TST-12"]
  fp"{checkout}/src".write("after\n")?
  let done = commit("work")?
  let _ = todo(["close", "TST-3", "--json", "-"], json.encode({revision: done, verified: "src changed"})?)?
  let _ = commit("close")?
  assert [ticket.id for ticket in json.decode(todo(["ready"])?)?.require(Listing)?.tickets] == ["TST-12"]

  fp"{checkout}/TODO.md".write("Prefix: TST\nNext: 20\n")?
  let _ = commit("both")?
  refused(["add", "--json", "-"], "{\"title\":\"Both\",\"scope\":[\"src\"]}", "one backlog authority only")?
  refused(["list"], "", "one backlog authority only")?
  fp"{checkout}/TODO.md".remove()?
  let _ = commit("drop second authority")?
  let _ = todo(["add", "--json", "-"], "{\"title\":\"Both\",\"scope\":[\"src\"]}")?
  assert fp"{checkout}/work/tickets/TST-20.json".exists()?
  let _ = commit("file after one authority")?

  let inner = fp"{checkout}/vendor/inner"
  inner.mkdir(parents: true)?
  run git -c init.templateDir= init -q $inner
  assert todo(["add", "--json", "-"], "{\"title\":\"Wrong\",\"scope\":[\"src\"]}", directory: inner) is Err(_)
  assert !fp"{checkout}/work/tickets/TST-21.json".exists()?
  run rm -r fp"{checkout}/vendor"

  let fresh = fp"{parent}/fresh"
  fresh.mkdir()?
  run git -c init.templateDir= init -q $fresh
  assert todo(["list"], directory: fresh) is Err(_)

  # Only the merge deletes this backlog.
  run git -C $checkout switch -q --orphan merged
  fp"{checkout}/TODO.md".write("Prefix: TST\nNext: 30\n")?
  fp"{checkout}/src".write("base\n")?
  let _ = commit("base")?
  run git -C $checkout switch -q -c side
  fp"{checkout}/other".write("side\n")?
  let _ = commit("side")?
  run git -C $checkout switch -q merged
  fp"{checkout}/src".write("main\n")?
  let _ = commit("main")?
  run git -C $checkout merge -q --no-commit --no-ff side
  fp"{checkout}/TODO.md".remove()?
  run git -C $checkout update-ref refs/remotes/origin/main ${commit("merge")?}
  let _ = todo(["add", "--json", "-"], "{\"title\":\"Merged\",\"scope\":[\"src\"]}")?
  assert fp"{checkout}/work/tickets/TST-30.json".exists()?
  print "todo typed tickets: allocation, readiness, edit, closure and no ancestor fallback"
  Ok()
}

match main() {
  Ok(_) => exit 0
  Err(failure) => {
    eprint $failure.message
    exit 1
  }
}
