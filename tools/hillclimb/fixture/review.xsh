let store = fp"{args[0]}"
let approval = (store / "approval").read_text()?
if (store / "race").exists() {
  let other = (store / "race").read_text()?
  run git -C $store update-ref refs/heads/main $other
}
print (json.encode({base: args[1], head: approval, controller: args[3], approved: true, reviewer: "test", evidence: "fixture"})?)
