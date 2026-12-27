use source

let canonical = Path(args[0]).resolve()?
let root = fs.open_root(canonical)?
assert source.read(root, canonical, p"child/guide.md")? == bytes.from_text("# Guide\n")
assert source.read(root, canonical, p"alias.md")? == bytes.from_text("# Guide\n")
assert source.read(root, canonical, p"link-directory/guide.md")? == bytes.from_text("# Guide\n")
assert source.read(root, canonical, p"outside.md") is Err(_)
assert source.read(root, canonical, p"empty.md")? == bytes.from_text("")
assert source.read(root, canonical, p"binary.md")? == null
assert source.read(root, canonical, p"large.md")? == null
assert source.read(root, canonical, p"child") is Err(_)
assert source.read(root, canonical, p"pipe.md") is Err(_)
assert source.read(root, canonical, p"missing.md") is Err(_)
print "mdtool bounded reads passed"
