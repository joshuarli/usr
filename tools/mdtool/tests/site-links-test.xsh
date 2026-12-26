use links_cli
use markdown_links as links
use git_history

let temp = fs.tempdir()?
let base = temp.host_path()?
(base / "docs/content").mkdir()
let root = fs.open_root(base)?
let config = "base_url = 'https://baskingspot.dev/demo'\ntheme = 'baskingspot'\n[extra]\napi = true\n"
let index = "+++\ntitle = 'Demo'\n+++\n\n[api](api/)\n[bad](api/#compress.snappy)\n[ordinary](api.md#missing)\n[other](missing/)\n[escape](../../../outside)\n"
let page = "+++\ntitle = 'API reference'\ntemplate = 'api.html'\n+++\n\n# Present\n"
(base / "docs/config.toml").write(config)
(base / "docs/content/_index.md").write(index)
(base / "docs/content/api.md").write(page)
let names = ["docs/config.toml", "docs/content/_index.md", "docs/content/api.md"]
let inventory = links.context([], names, names)
let rows = links_cli.markdown(root, base, "docs/content/_index.md", index, null, inventory)?
assert [row.code for row in rows] == ["L002", "L002", "L001", "L001"]
assert rows[0].message == "fragment cannot be verified from template-generated API content"
assert rows[0].severity == "error"
assert rows[1].message.starts_with("fragment does not exist")
let template_anchors = index + "[stub](api/#present)\n[line](api/#L1)\n"
(base / "docs/content/_index.md").write(template_anchors)
let unverifiable = links_cli.markdown(root, base, "docs/content/_index.md", template_anchors, null, inventory)?
assert [row.code for row in unverifiable] == ["L002", "L002", "L001", "L001", "L002", "L002"]
assert unverifiable[-1].message == "fragment cannot be verified from template-generated API content"
let untitled = index.replace("title = 'Demo'\n", with: "")
(base / "docs/content/_index.md").write(untitled)
(base / "docs/content/api.md").write(page.replace("title = 'API reference'\n", with: ""))
let optional_titles = links_cli.markdown(root, base, "docs/content/_index.md", untitled, null, inventory)?
assert [row.code for row in optional_titles] == ["L002", "L002", "L001", "L001"]
(base / "docs/content/_index.md").write(index)
(base / "docs/content/api.md").write(page)
(base / "docs/content/api.md").write(page.replace("template = 'api.html'", with: "template = 'api.html'\nslug = 'other'"))
let override = links_cli.markdown(root, base, "docs/content/_index.md", index, null, inventory)?
assert [row.code for row in override] == ["L001", "L001", "L002", "L001", "L001"]
(base / "docs/content/api.md").write("+++\ntitle = [\n+++\n")
let malformed = links_cli.markdown(root, base, "docs/content/_index.md", index, null, inventory)?
assert [row.code for row in malformed] == ["L001", "L001", "L002", "L001", "L001"]
(base / "docs/content/api.md").write(page)
(base / "docs/config.toml").write("ignored_content = ['api.md']\n" + config)
let altered = links_cli.markdown(root, base, "docs/content/_index.md", index, null, inventory)?
assert [row.code for row in altered] == ["L001", "L001", "L002", "L001", "L001"]
(base / "docs/config.toml").write(config.replace("api = true", with: "api = false"))
let disabled = links_cli.markdown(root, base, "docs/content/_index.md", index, null, inventory)?
assert [row.code for row in disabled] == ["L001", "L001", "L002", "L001", "L001"]
(base / "docs/config.toml").write(config)
let moved = index.replace("title = 'Demo'", with: "title = 'Demo'\npath = 'elsewhere'")
(base / "docs/content/_index.md").write(moved)
let changed_index = links_cli.markdown(root, base, "docs/content/_index.md", moved, null, inventory)?
assert [row.code for row in changed_index] == ["L001", "L001", "L002", "L001", "L001"]
(base / "docs/content/_index.md").write(index)
let ambiguous = links.context([], names + ["docs/static/api/index.html"], names)
let collision = links_cli.markdown(root, base, "docs/content/_index.md", index, null, ambiguous)?
assert [row.code for row in collision] == ["L001", "L001", "L002", "L001", "L001"]
(base / "docs/static/api").mkdir()
(base / "docs/static/api/index.html").write("other\n")
let untracked_collision = links_cli.markdown(root, base, "docs/content/_index.md", index, null, inventory)?
assert [row.code for row in untracked_collision] == ["L001", "L001", "L002", "L001", "L001"]
(base / "docs/static/api/index.html").remove()
(base / "docs/static/api").remove()
(base / "docs/content/api.md").remove()
(base / "docs/content/api.md").symlink(to: p"../config.toml")
let link = links_cli.markdown(root, base, "docs/content/_index.md", index, null, inventory)?
assert [row.code for row in link] == ["L001", "L001", "L002", "L001", "L001"]
run git -C $base init -q
run git -C $base add docs
run git -C $base -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm symlink
let symlink_tree = git_history.open(base, "HEAD")?
(base / "docs/content/api.md").remove()
(base / "docs/content/api.md").write(page)
let historical_link = links_cli.markdown(root, base, "docs/content/_index.md", index, symlink_tree, inventory)?
assert [row.code for row in historical_link] == ["L001", "L001", "L002", "L001", "L001"]
run git -C $base add docs
run git -C $base -c user.name=Fixture -c "user.email=fixture@example.invalid" commit -qm regular
let regular_tree = git_history.open(base, "HEAD")?
(base / "docs/config.toml").write("invalid = [")
let historical = links_cli.markdown(root, base, "docs/content/_index.md", index, regular_tree, inventory)?
assert [row.code for row in historical] == ["L002", "L002", "L001", "L001"]
print "mdtool rendered site links passed"
