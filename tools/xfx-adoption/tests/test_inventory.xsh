##! Tests for tools/xfx-adoption/inventory.xsh: real repository plus negative fixtures.

error TestError = Failed(message: Str)

type Ran = {code: Int, out: Str, err: Str}

let source = Path(args[0])
let scratch = fs.tempdir()?
defer { scratch.close()? }
let temp = scratch.host_path()?

proc expect(label: Str, condition: Bool, detail: Str = "") -> Result[Unit, Error] {
  return Err(TestError.Failed(f"{label}: {detail}")) when !condition
  Ok()
}

proc host_triple() -> Result[Str, Error] {
  let host = run.capture --text uname -sm
  match host.stdout.trim() {
    "Darwin arm64" => Ok("aarch64-apple-darwin")
    "Linux x86_64" => Ok("x86_64-unknown-linux-musl")
    "Linux aarch64" => Ok("aarch64-unknown-linux-musl")
    "Linux arm64" => Ok("aarch64-unknown-linux-musl")
    else => Err(TestError.Failed(f"unsupported XSH host: {host.stdout.trim()}"))
  }
}

proc run_inventory(root: Path, corpus: Str = "", doc: Str = "") -> Result[Ran, Error] {
  let triple = host_triple()?
  var argv: List[Str] = ["sh", f"{source}/bootstrap/xsh-run", triple, f"{source}/bootstrap/xsh-runtime.lock",
                         f"{source}/tools/xfx-adoption/inventory.xsh", root.display()]
  if doc != "" {
    argv += [corpus, doc]
  }
  let ran = run.capture --text @argv
  let code = ran.status.exit_code()?
  Ok(Ran(code: code, out: ran.stdout, err: ran.stderr))
}

proc case_file(name: Str, relative: Str) -> Path {
  fp"{temp}/{name}/{relative}"
}

proc prepare(name: Str) -> Result[Path, Error] {
  let root = fp"{temp}/{name}"
  fp"{root}/docs/verification".mkdir(true)?
  let _ = fs.copy_file(fp"{source}/docs/xfx-xd-retirement-corpus.json", case_file(name, "docs/xfx-xd-retirement-corpus.json"))?
  let _ = fs.copy_file(fp"{source}/docs/verification/xfx-xd-inventory-2026-12-26.md", case_file(name, "docs/verification/xfx-xd-inventory-2026-12-26.md"))?
  Ok(root)
}

proc expect_failure(label: Str, root: Path, needle: Str) -> Result[Unit, Error] {
  let ran = run_inventory(root)?
  expect(label, ran.code != 0, f"expected failure, got exit {ran.code} out={ran.out.trim()}")?
  let combined = ran.out + ran.err
  expect(label, needle in combined, f"output lacks '{needle}': {combined.trim()}")?
  Ok()
}

proc expect_doc_failure(label: Str, doc: Path, needle: Str) -> Result[Unit, Error] {
  let ran = run_inventory(source, "", doc.display())?
  expect(label, ran.code != 0, f"expected failure, got exit {ran.code} out={ran.out.trim()}")?
  let combined = ran.out + ran.err
  expect(label, needle in combined, f"output lacks '{needle}': {combined.trim()}")?
  Ok()
}

proc real_repository() -> Result[Unit, Error] {
  let ran = run_inventory(source)?
  expect("real inventory passes", ran.code == 0, f"exit {ran.code}: {ran.err.trim()}")?
  expect("real corpus summary", "ok: corpus schema 1, 105 consumers, 9 gates" in ran.out, ran.out)?
  expect("real mapping summary", "ok: 105 corpus rows mapped to A0-A4 with matching replacements" in ran.out, ran.out)?
  expect("real citation summary", "citations resolve within file bounds" in ran.out, ran.out)?
  Ok()
}

proc wrong_schema() -> Result[Unit, Error] {
  let root = prepare("schema")?
  let corpus = case_file("schema", "docs/xfx-xd-retirement-corpus.json")
  let text = corpus.read_text()?
  corpus.write(text.replace("\"schema\": 1", with: "\"schema\": 2"))?
  expect_failure("wrong schema rejected", root, "corpus must have schema 1, 105 consumers and 9 gates")
}

proc wrong_counts() -> Result[Unit, Error] {
  let root = prepare("counts")?
  case_file("counts", "docs/xfx-xd-retirement-corpus.json").write("{\"schema\":1,\"gates\":[],\"consumers\":[]}\n")?
  expect_failure("counts rejected", root, "105 consumers and 9 gates")
}

proc missing_row() -> Result[Unit, Error] {
  let root = prepare("missing-row")?
  let doc = case_file("missing-row", "docs/verification/xfx-xd-inventory-2026-12-26.md")
  let kept = [line for line in doc.read_text()?.split("\n") if !line.starts_with("| FX-01 |")]
  doc.write(kept.join(separator: "\n"))?
  expect_failure("missing corpus row rejected", root, "missing corpus row for FX-01")
}

proc replacement_mismatch() -> Result[Unit, Error] {
  let root = prepare("replacement")?
  let doc = case_file("replacement", "docs/verification/xfx-xd-inventory-2026-12-26.md")
  let text = doc.read_text()?
  doc.write(text.replace("| FX-01 | xfx | A2 |", with: "| FX-01 | wrong | A2 |"))?
  expect_failure("replacement mismatch rejected", root, "does not match corpus")
}

proc invalid_slice() -> Result[Unit, Error] {
  let root = prepare("slice")?
  let doc = case_file("slice", "docs/verification/xfx-xd-inventory-2026-12-26.md")
  let text = doc.read_text()?
  doc.write(text.replace("| FX-01 | xfx | A2 |", with: "| FX-01 | xfx | A9 |"))?
  expect_failure("invalid slice rejected", root, "owning slice A9 is not one of A0-A4")
}

proc missing_cited_path() -> Result[Unit, Error] {
  let _ = prepare("missing-path")?
  let doc = case_file("missing-path", "docs/verification/xfx-xd-inventory-2026-12-26.md")
  let text = doc.read_text()?
  doc.write(text + "\n`tools/xfx-adoption/does-not-exist.xsh:1`\n")?
  expect_doc_failure("missing cited path rejected", doc, "missing cited path")
}

proc out_of_bounds_citation() -> Result[Unit, Error] {
  let _ = prepare("bounds")?
  let doc = case_file("bounds", "docs/verification/xfx-xd-inventory-2026-12-26.md")
  let text = doc.read_text()?
  doc.write(text + "\n`harnesses.json:999`\n")?
  expect_doc_failure("out-of-bounds line rejected", doc, "outside 1..")
}

proc backwards_range_citation() -> Result[Unit, Error] {
  let _ = prepare("range")?
  let doc = case_file("range", "docs/verification/xfx-xd-inventory-2026-12-26.md")
  let text = doc.read_text()?
  doc.write(text + "\n`harnesses.json:5-3`\n")?
  expect_doc_failure("backwards range rejected", doc, "outside 1..")
}

proc duplicate_row() -> Result[Unit, Error] {
  let root = prepare("duplicate")?
  let doc = case_file("duplicate", "docs/verification/xfx-xd-inventory-2026-12-26.md")
  let text = doc.read_text()?
  doc.write(text + "\n| FX-01 | xfx | A1 | x | y |\n")?
  expect_failure("duplicate mapping row rejected", root, "duplicate mapping row for FX-01")
}


proc optional_consumer_rejected() -> Result[Unit, Error] {
  let root = prepare("optional-consumer")?
  let corpus = case_file("optional-consumer", "docs/xfx-xd-retirement-corpus.json")
  let text = corpus.read_text()?
  corpus.write(text.replace("\"id\": \"FX-01\",\n      \"capability\": \"Bridge scout, mechanic and worker admission and execution through the FX ACP worker\",\n      \"incumbent\": \"fx\",\n      \"replacement\": \"xfx\",\n      \"required\": true,", with: "\"id\": \"FX-01\",\n      \"capability\": \"Bridge scout, mechanic and worker admission and execution through the FX ACP worker\",\n      \"incumbent\": \"fx\",\n      \"replacement\": \"xfx\",\n      \"required\": false,"))?
  expect_failure("non-required consumer rejected", root, "corpus consumer FX-01 is not required")
}

proc optional_gate_rejected() -> Result[Unit, Error] {
  let root = prepare("optional-gate")?
  let corpus = case_file("optional-gate", "docs/xfx-xd-retirement-corpus.json")
  let text = corpus.read_text()?
  corpus.write(text.replace("\"id\": \"G1\",\n      \"name\": \"corpus-complete\",\n      \"required\": true,", with: "\"id\": \"G1\",\n      \"name\": \"corpus-complete\",\n      \"required\": false,"))?
  expect_failure("non-required gate rejected", root, "corpus gate G1 is not required")
}

proc unbalanced_backticks_rejected() -> Result[Unit, Error] {
  let _ = prepare("unbalanced")?
  let doc = case_file("unbalanced", "docs/verification/xfx-xd-inventory-2026-12-26.md")
  let text = doc.read_text()?
  doc.write(text + "\n`tools/xfx-adoption/inventory.xsh:1`, tools/harnesses.json:999`\n")?
  expect_doc_failure("unbalanced backticks rejected", doc, "unbalanced backticks in line")
}

proc malformed_citation_rejected() -> Result[Unit, Error] {
  let _ = prepare("malformed")?
  let doc = case_file("malformed", "docs/verification/xfx-xd-inventory-2026-12-26.md")
  let text = doc.read_text()?
  doc.write(text + "\n`tools/xfx-adoption/inventory.xsh:1-`\n")?
  expect_doc_failure("malformed citation rejected", doc, "malformed citation")
}

proc escaping_citation_rejected() -> Result[Unit, Error] {
  let _ = prepare("escape")?
  let doc = case_file("escape", "docs/verification/xfx-xd-inventory-2026-12-26.md")
  let text = doc.read_text()?
  doc.write(text + "\n`../../../../../../etc/hosts:1`\n")?
  expect_doc_failure("dot-segment escape rejected", doc, "repository-relative without dot segments")
}


real_repository()?
print "ok: repository inventory passes"
wrong_schema()?
print "ok: rejects corpus schema mismatch"
wrong_counts()?
print "ok: rejects corpus count mismatch"
missing_row()?
print "ok: rejects missing corpus mapping row"
replacement_mismatch()?
print "ok: rejects replacement mismatch"
invalid_slice()?
print "ok: rejects invalid owning slice"
missing_cited_path()?
print "ok: rejects missing cited path"
out_of_bounds_citation()?
print "ok: rejects out-of-bounds citation line"
backwards_range_citation()?
print "ok: rejects backwards citation range"
duplicate_row()?
print "ok: rejects duplicate mapping row"
optional_consumer_rejected()?
print "ok: rejects non-required consumer"
optional_gate_rejected()?
print "ok: rejects non-required gate"
unbalanced_backticks_rejected()?
print "ok: rejects unbalanced backticks"
malformed_citation_rejected()?
print "ok: rejects malformed citation"
escaping_citation_rejected()?
print "ok: rejects dot-segment escape"
