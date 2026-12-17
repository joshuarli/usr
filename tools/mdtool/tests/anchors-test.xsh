use markdown_anchors as anchors

let ordinary = anchors.scan(r"""# Same
# Same
Setext
---
````
# Fake
```
# Still Fake
````
# [LEAF](foo)
<a ID="jump">
## OAuth / SSO Flows
""", false, "")
assert ordinary.headings == [
  anchors.Heading(line: 1, level: 1, slug: "same", title: "Same"),
  anchors.Heading(line: 2, level: 1, slug: "same-1", title: "Same"),
  anchors.Heading(line: 3, level: 2, slug: "setext", title: "Setext"),
  anchors.Heading(line: 10, level: 1, slug: "leaf", title: "LEAF"),
  anchors.Heading(line: 12, level: 2, slug: "oauth--sso-flows", title: "OAuth / SSO Flows"),
]
assert ordinary.extra == ["jump"]

let mdx = anchors.scan(r"""### Using <PlatformIdentifier name="ignore-spans" />
## Page {#A-name}
<SdkOption name="data_collection" type="dict">
""", true, "")
assert mdx.headings == [
  anchors.Heading(line: 1, level: 3, slug: "using", title: "Using"),
  anchors.Heading(line: 2, level: 2, slug: "A-name", title: "Page"),
]
assert mdx.extra == ["using-ignore-spans", "ignore-spans", "data_collection"]

let vitepress = anchors.scan("## 4: Café / ﬁsh\n## build.target", false, "vitepress")
assert vitepress.headings == [
  anchors.Heading(line: 1, level: 2, slug: "_4-cafe-fish", title: "4: Café / ﬁsh"),
  anchors.Heading(line: 2, level: 2, slug: "build-target", title: "build.target"),
]
let mkdocs = anchors.scan("## A / B: c.d", false, "mkdocs")
assert mkdocs.headings == [anchors.Heading(line: 1, level: 2, slug: "a-b-cd", title: "A / B: c.d")]
print "mdtool Markdown anchors passed"
