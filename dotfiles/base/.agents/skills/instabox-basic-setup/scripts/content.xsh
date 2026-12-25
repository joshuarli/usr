##! Config file transformation for direct sandbox copies: nothing here prints a file's content.

use lib

## A transformed config file, or the reason it cannot be copied.
export type ContentResult = {text: Str, secrets: Int, macos: Int, signing: Int, insteadOf: Int, error: Str?}

const TAG = "[instabox-basic-setup]"
const IS_COMMENT_RX = rx"""^\s*(?:#|;|--|")"""
const SECTION_RX = rx"""^\s*\[([^\]]*)\]"""
const GPGSIGN_RX = rx"""(?i)^\s*gpgsign\s*=\s*(?:true|yes|on|1)\s*$"""
const INSTEAD_OF_RX = rx"""(?i)^\s*(?:push)?insteadof\s*="""
const URL_SECTION_RX = rx"""(?i)^url\s+"(?:git@|ssh://)"""

proc error_result(message: Str) -> ContentResult {
  ContentResult(text: "", secrets: 0, macos: 0, signing: 0, insteadOf: 0, error: message)
}

proc comment_style(path: Str) -> Str {
  let base = Path(path).basename()
  var ext = ""
  let count = base.count_chars()
  var index = count - 1
  while index > 0 {
    if base[index..index + 1] == "." {
      ext = base[index..count]
      break
    }
    index -= 1
  }
  if ext == ".lua" { "--" } else if ext == ".vim" or base == ".vimrc" or base == ".gvimrc" { "\"" } else { "#" }
}

proc is_comment(line: Str) -> Bool {
  IS_COMMENT_RX.matches(line)
}

proc scrub_text(text: Str, path: Str, home: Str?) -> ContentResult {
  let style = comment_style(path)
  var secrets = 0
  var macos = 0
  var out: List[Str] = []
  for line in text.split("\n") {
    if lib.secret_value(line) or (lib.secret_key_line(line) and !is_comment(line)) {
      secrets += 1
      out += [f"{style} {TAG} removed a line that looked like a credential"]
    } else if lib.macos_only(line) and !is_comment(line) {
      macos += 1
      out += [f"{style} {TAG} macOS only: {line.trim()}"]
    } else if home != null and !home.is_empty() {
      out += [line.split(home).join(separator: lib.BOX_HOME)]
    } else {
      out += [line]
    }
  }
  ContentResult(text: out.join(separator: "\n"), secrets: secrets, macos: macos, signing: 0, insteadOf: 0, error: null)
}

proc gitconfig_text(text: Str, home: Str?) -> ContentResult {
  let scrubbed = scrub_text(text, ".gitconfig", home)
  var section = ""
  var signing = 0
  var instead_of = 0
  var out: List[Str] = []
  for line in scrubbed.text.split("\n") {
    let header = SECTION_RX.captures(line)
    if header.len() > 1 { section = header[1].trim() }
    if is_comment(line) {
      out += [line]
    } else if GPGSIGN_RX.matches(line) {
      signing += 1
      out += [f"# {TAG} signing off (no signing key on the box): {line.trim()}"]
    } else if INSTEAD_OF_RX.matches(line) and URL_SECTION_RX.matches(section) {
      instead_of += 1
      out += [f"# {TAG} no SSH key on the box: {line.trim()}"]
    } else {
      out += [line]
    }
  }
  ContentResult(text: out.join(separator: "\n"), secrets: scrubbed.secrets, macos: scrubbed.macos, signing: signing,
                insteadOf: instead_of, error: null)
}

## Returns the transformed content of one file item or its error.
export proc file_content(file: lib.FileRef, home: Str? = null) -> ContentResult {
  var data: Bytes = b""
  match Path(file.src).read_bytes() {
    Ok(found) => { data = found }
    Err(failure) => {
      return error_result(f"{file.src}: {lib.errno_code(failure.errno)}")
    }
  }
  if data.split(b"\x00").len() > 1 {
    return error_result(f"{file.src}: a binary file (config copying supports UTF-8 text only)")
  }
  var text = ""
  match data.utf8() {
    Ok(decoded) => { text = decoded }
    Err(_) => { return error_result(f"{file.src}: invalid UTF-8 text") }
  }
  if file.transform == "gitconfig" { return gitconfig_text(text, home) }
  if file.transform == "raw" {
    var suspicious = lib.secret_value(text)
    if !suspicious {
      for line in text.split("\n") {
        if lib.secret_key_line(line) {
          suspicious = true
          break
        }
      }
    }
    if suspicious { return error_result(f"{file.src}: possible credential in structured config; review it separately") }
    return ContentResult(text: text, secrets: 0, macos: 0, signing: 0, insteadOf: 0, error: null)
  }
  scrub_text(text, file.path, home)
}
