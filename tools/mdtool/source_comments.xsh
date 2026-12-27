##! Lexical source comments. Python docstrings stay explicit metadata.

use prose_pointers as pointers

const NEWLINE = rx"\n"
const HASH = ["py", "sh", "bash", "toml", "yaml", "yml", "mk", "rb"]
const DASH = ["sql", "lua"]
const CHAR_LITERAL = ["rs", "c", "h", "cc", "cpp", "go", "java"]
const BLOCK_COMMENT = r"/\*(?s:.*?)(?:\*/|\z)"
const HTML_COMMENT = r"<!--(?s:.*?)(?:-->|\z)"
const RAW_STRING = r"""(?<!\w)r(#*)"(?s:.*?)(?:"\1|\z)"""
const CHAR = r"'\\u\{[0-9a-fA-F]+\}'|'\\x[0-9a-fA-F]{2}'|'\\[^\n]'|'[^'\\\n]'|'"
const WORD_APOSTROPHE = r"[^\W_]'"
const TRIPLE = r"QQQ(?:[^Q\\]|\\(?s:.)|Q(?!QQ))*(?:QQQ|\\?\z)"
const MULTILINE = r"Q(?:[^Q\\]|\\(?s:.))*(?:Q|\\?\z)"
const SINGLE_LINE = r"Q(?:[^Q\\\n]|\\(?s:.))*Q?"

pure marker(ext: Str) -> Str {
  if ext in HASH { "#" } else if ext in DASH { "--" } else if ext == "html" { "<!--" } else { "//" }
}

pure quoted(quote: Str, multiline: Bool) -> Str {
  let body = if multiline { MULTILINE } else { SINGLE_LINE }
  TRIPLE.replace("Q", with: quote) + "|" + body.replace("Q", with: quote)
}

pure pattern(ext: Str) -> Str {
  let shell = ext in ["sh", "bash"]
  var rules = []
  if ext == "html" {
    rules += [HTML_COMMENT]
  } else {
    if ext not in HASH and ext not in DASH { rules += [BLOCK_COMMENT] }
    rules += [if ext in HASH { "#[^\\n]*" } else if ext in DASH { "--[^\\n]*" } else { "//[^\\n]*" }]
  }

  if ext == "rs" { rules += [RAW_STRING] }
  if ext in CHAR_LITERAL { rules += [CHAR] }
  if (ext in HASH or ext in DASH) and ext != "py" { rules += [WORD_APOSTROPHE] }
  rules += [quoted("\"", shell or ext == "rs")]
  if ext not in CHAR_LITERAL { rules += [quoted("'", shell)] }
  rules += [quoted("`", true)]
  "(?u)" + rules.join("|")
}

## Extract comments in source order without interpreting source code or docstrings.
export pure comments(file: Str, text: Str) -> Result[List[pointers.Comment], Error] {
  if ! pointers.eligible(file) { return Ok([]) }
  let ext = file.lower().split(".")[-1]
  let lexer = regex.compile(pattern(ext))?
  let opener = marker(ext)
  let block = ext not in HASH and ext not in DASH and ext != "html"
  let newlines = NEWLINE.find(text)
  var out: List[pointers.Comment] = []
  var before = 0
  for hit in lexer.find(text) {
    let source = hit.text
    let body = if block and source.starts_with("/*") {
      if source.byte_len() >= 4 and source.ends_with("*/") {
        source.byte_slice(2, length: source.byte_len() - 4)
      } else {
        source.byte_slice(2)
      }
    } else if source.starts_with(opener) {
      if ext == "html" {
        if source.byte_len() >= 7 and source.ends_with("-->") {
          source.byte_slice(4, length: source.byte_len() - 7)
        } else {
          source.byte_slice(4)
        }
      } else {
        source.byte_slice(opener.byte_len())
      }
    } else {
      continue
    }

    while before < newlines.len() and newlines[before].start < hit.start { before += 1 }
    out += [pointers.Comment(line: before + 1, text: body)]
  }

  Ok(out)
}
