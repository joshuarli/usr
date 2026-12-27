##! Markdown and MDX heading/anchor discovery for the XSH mdtool implementation.

## A source heading and its link destination.
export type Heading = {line: Int, level: Int, slug: Str, title: Str}
## Positioned headings and explicit/alternate link targets.
export type Anchors = {headings: List[Heading], extra: List[Str]}

const FENCE = rx"(?u)^\s{0,3}(`{3,}|~{3,})"
const ATX = rx"(?u)^\s{0,3}(#{1,6})\s+(.+?)\s*#*\s*$"
const SETEXT = rx"(?u)^\s{0,3}(=+|-+)\s*$"
const CUSTOM = rx"(?u)\s*\{#([\w-]+)\}$"
const COMPONENT_NAME = rx"""(?u)<[A-Z][\w.]*\s[^>]*?\bname=["']([^"']+)["'][^>]*>"""
const MDX_ATTRIBUTE = rx"""(?u)<(?:[A-Za-z][\w.]*\s[^>]*?\bid|a\s[^>]*?\bname|[A-Z][\w.]*\s[^>]*?\bname)=["']([^"']+)["']"""
const HTML_ANCHOR = rx"""(?iu)<a\s+(?:id|name)=["']([^"']+)["']"""
const TAG = rx"<[^>]*>"
const INLINE_LINK = rx"!?\[([^\]]*)\]\([^)]*\)"
const REFERENCE = rx"!?\[([^\]]*)\](?:\[[^\]]*\])?"
const EMPHASIS = rx"[`*~]"
const COMMON_EMPHASIS = rx"[`*_~]"
const LINK_TARGET = r"""$1"""
const SLUG_SCALAR = rx"(?u)[\w _-]"
const SPACES = rx"(?u)\s+"
const ASCII_STRIP = rx"[^\x00-\x7f]"
const MKDOCS_FILTER = rx"[^\w\s-]"
const MKDOCS_SEPARATOR = rx"[-\s]+"
const VITEPRESS_MARKS = rx"[̀-ͯ]"
const VITEPRESS_CONTROL = rx"[\x00-\x1f]"
const VITEPRESS_SEPARATOR = rx"""(?u)[\s~`!@#$%^&*()\-_+=\[\]{}|\\;:"'“”‘’<>,.?/]+"""
const REPEAT_DASH = rx"-{2,}"
const OUTER_DASH = rx"^-+|-+$"
const DIGIT_START = rx"(?u)^(\d)"

pure insert_unique(items: List[Str], item: Str) -> List[Str] {
  if item in items { items } else { items + [item] }
}

# Lower each retained original scalar independently; whole-string Unicode lowercasing
# changes final sigma, and filtering after lowercasing strips marks produced by İ.
pure lower_slug_scalars(text: Str) -> Str {
  let lowered = collect {
    for scalar in SLUG_SCALAR.find(text) {
      yield scalar.text.lower()
    }
  }
  lowered.join("")
}

## Match VitePress's narrow combining-mark removal rather than removing every Unicode mark.
export pure vitepress_slug(title: Str) -> Str {
  let unaccented = VITEPRESS_MARKS.replace(title.nfkd(), with: "")
  let without_controls = VITEPRESS_CONTROL.replace(unaccented, with: "")
  let separated = VITEPRESS_SEPARATOR.replace(without_controls, with: "-")
  let trimmed = OUTER_DASH.replace(REPEAT_DASH.replace(separated, with: "-"), with: "")
  DIGIT_START.replace(trimmed, with: r"""_${1}""").lower()
}

## Scan Markdown text without filesystem or subprocess access; style is "" for ordinary Markdown.
export proc scan(text: Str, mdx: Bool, style: Str) -> Anchors {
  let lines = text.lines()
  let vitepress = style in ["vitepress", "vuepress"]
  var headings: List[Heading] = []
  var extra: List[Str] = []
  var used: Map[Int] = {}
  var fence = ""
  for item in lines |> enumerate() {
    let i = item.index
    let line = item.value
    let fence_parts = FENCE.captures(line)
    if fence_parts.len() >= 2 {
      let token = fence_parts[1]
      if fence == "" {
        fence = token
      } else if token.starts_with(fence) {
        fence = ""
      }
      continue
    }
    if fence != "" { continue }
    let parts = ATX.captures(line)
    var level = 0
    var title = ""
    if parts.len() >= 3 {
      level = parts[1].byte_len()
      title = parts[2]
    } else if i + 1 < lines.len() and SETEXT.matches(lines[i+1]) {
      level = if "=" in lines[i+1] { 1 } else { 2 }
      title = line.trim()
    }
    if level == 0 or title == "" { continue }
    let custom = if mdx or style != "" { CUSTOM.captures(title) } else { [] }
    if custom.len() >= 2 { title = CUSTOM.replace(title, with: "") }
    if mdx and COMPONENT_NAME.matches(title) {
      let named = COMPONENT_NAME.replace(title, with: LINK_TARGET)
      let stripped = EMPHASIS.replace(TAG.replace(named, with: ""), with: "")
      let words = lower_slug_scalars(stripped).trim()
      extra = insert_unique(extra, SPACES.replace(words, with: "-"))
    }
    var visible = TAG.replace(title, with: "")
    visible = INLINE_LINK.replace(visible, with: LINK_TARGET)
    visible = REFERENCE.replace(visible, with: LINK_TARGET)
    visible = if mdx or style != "" { EMPHASIS.replace(visible, with: "") } else { COMMON_EMPHASIS.replace(visible, with: "") }
    let base = if vitepress {
      vitepress_slug(visible)
    } else if style == "mkdocs" {
      let ascii = ASCII_STRIP.replace(visible.nfkd(), with: "")
      let plain = MKDOCS_FILTER.replace(ascii, with: "").trim().lower()
      MKDOCS_SEPARATOR.replace(plain, with: "-")
    } else {
      lower_slug_scalars(visible.trim()).replace(" ", with: "-")
    }
    if custom.len() >= 2 {
      headings = headings + [Heading(line: i + 1, level: level, slug: custom[1], title: visible.trim())]
      continue
    }
    let seen = used.get(base) ?? 0
    used = used.set(base, seen + 1)
    let slug = if seen == 0 { base } else { f"{base}-{seen}" }
    headings = headings + [Heading(line: i + 1, level: level, slug: slug, title: visible.trim())]
  }
  let pattern = if mdx { MDX_ATTRIBUTE } else { HTML_ANCHOR }
  for found in pattern.find(text) {
    let cap = pattern.captures(found.text)
    if cap.len() >= 2 { extra = insert_unique(extra, cap[1]) }
  }
  Anchors(headings: headings, extra: extra)
}
