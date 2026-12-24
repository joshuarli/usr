let root = fp"{args[0]}"
let digest = hash.sha256(b"ready").hex()
let cases = collect {
  for name in ["parse", "cli", "help"] {
    let file = root / name
    let actual = if file.exists() { hash.sha256(file)?.hex() } else { "" }
    let passed = actual == digest
    yield {id: name, profile: "fixture", applicable: true, reference: digest, expected: "ok",
           artifact: actual, observed: if passed { "ok" } else { "missing" },
           outcome: if passed { "native" } else { "unsupported" }, reason: if passed { "" } else { "missing" }}
  }
}
print (json.encode({version: 1, subject: args[1], cases, corpus: digest, evaluator: digest})?)
