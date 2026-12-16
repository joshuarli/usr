use metadata

let root = fs.open_root(Path(args[0]))?
let result = metadata.load(root)
match args[1] {
  "empty" => assert result? == metadata.empty()
  "valid" => {
    let value = result?
    assert value.sphinx.len() == 1 and value.sphinx[0].source == "docs"
    assert value.docstrings.len() == 1 and value.docstrings[0].line == 7
  }
  "refused" => assert result is Err(_)
  else => assert false
}
