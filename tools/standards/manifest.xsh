##! Encode native hook trigger metadata.

## Parsed gitignore pattern as consumed by usr-hook.
export type Glob = {anchored: Bool, body: Str, dir: Bool, negated: Bool}
## One conjunction of conditions in manifest version 1.
export type Rule = {content: List[Str], paths: List[Glob], shebang: List[Str]}

proc exact(pattern: Str, token: Regex) -> Bool {
  let body = if pattern.starts_with("(?i)") { pattern[4..] } else { pattern }
  let parts = [item.text for item in token.find(body)]
  var atom = false
  var depth = 0
  var consumed = 0
  for part in parts {
    consumed += part.byte_len()
    if part == "(" or part == "(?:" {
      depth += 1
      atom = false
    } else if part == ")" {
      depth -= 1
      return false when depth < 0
      atom = true
    } else if part in ["^", "$", "|", "\\b", "\\B"] {
      atom = false
    } else if part[0..1] in ["*", "+", "?", "{"] {
      return false when !atom
      atom = false
    } else {
      atom = true
    }
  }
  depth == 0 and consumed == body.byte_len()
}

## Render a standard with its digest and native regex eligibility.
export proc entry(name: Str, digest: Str, rules: List[Rule]) -> Result[Str, Error] {
  let literal = r"""\\(?:[\\.^$*+?()\[\]{}|/"'#&~ntrfv-]|x[0-7][0-9a-fA-F])"""
  let single = "(?:" + literal + r"""|[^\[\]&~^\\-])"""
  let bracket = r"""\[\^?(?:-|""" + single + "(?:-" + single + r""")?|\\[sdwSDW])(?:""" + single + "(?:-" + single + r""")?|\\[sdwSDW])*-?\]"""
  let token = regex.compile(bracket + "|" + literal + r"""|\\[bBsdwSDW]|\(\?:|(?:[*+?]|\{[0-9]{1,3}(?:,[0-9]{0,3})?\})\??|[^\[\]{}\\*+?]""")?
  let non_ascii = regex.compile("[^ -~]")?
  let simple = regex.compile("^[A-Za-z0-9_./*?-]+$")?
  var native = true
  for rule in rules {
    for glob in rule.paths {
      if !simple.matches(glob.body) { native = false }
    }
    for pattern in rule.content + rule.shebang {
      if non_ascii.matches(pattern) or !exact(pattern, token) { native = false }
    }
  }
  json.encode({exact: native, name: name, sha256: digest, triggers: rules})
}
